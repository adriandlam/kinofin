import Foundation

/// What decides the tracks a title starts with: one default for everything.
public struct TrackPrefs: Equatable, Sendable {
    public var audioLanguage: String?
    public var subtitleLanguage: String?
    public var subtitlesOn: Bool
    public var showSDH: Bool
    /// With subtitles on, they show only when the audio isn't in this language; in it, only the forced track does.
    /// The default audio language: a show's own audio pick doesn't change it.
    public var ownLanguage: String?
    /// The name of the subtitles picked last ("Signs"), which tells several in one language apart: "" for a track
    /// without one, nil for none picked.
    public var subtitleTitle: String?
    /// How many before it had the same name, or none either: 1 for "English 2". Known only for the show or film it was
    /// picked in; in another film the first of them is as good a guess.
    public var subtitlePlace = 0

    public init(
        audioLanguage: String?, subtitleLanguage: String?, subtitlesOn: Bool, showSDH: Bool, ownLanguage: String? = nil,
        subtitleTitle: String? = nil
    ) {
        self.audioLanguage = audioLanguage
        self.subtitleLanguage = subtitleLanguage
        self.subtitlesOn = subtitlesOn
        self.showSDH = showSDH
        self.ownLanguage = ownLanguage
        self.subtitleTitle = subtitleTitle
    }
}

public struct TrackChoice: Equatable, Sendable {
    public var audio: Int?
    public var subtitle: Int?

    public init(audio: Int?, subtitle: Int?) {
        self.audio = audio
        self.subtitle = subtitle
    }
}

public enum TrackDefaults {
    /// The audio as `PlaybackDecision` picks it in the preferred language; subtitles only when on, in the preferred
    /// language or else the audio's, plain before SDH unless SDH is asked for, and of several the one named as the last
    /// picked, else the first. Never a commentary by its name: its lines go with its sound, and audio is remembered by
    /// language alone. Off, a forced track in the audio's language still shows: the lines spoken in another one.
    /// On only for other languages, audio in yours is off, and the subtitles for the rest are in yours unless another is
    /// set.
    public static func choose(_ streams: [MediaStream], prefs: TrackPrefs) -> TrackChoice {
        let audio = PlaybackDecision.preferredAudioIndex(streams, language: prefs.audioLanguage)
        return choose(streams, prefs: prefs, audio: audio)
    }

    /// A platform can supply its own audio default and still use the same subtitle rules.
    public static func choose(_ streams: [MediaStream], prefs: TrackPrefs, audio: Int?) -> TrackChoice {
        // By type too: a Smaller download numbers its audio 1, as a subtitle file beside it can be.
        let spoken = streams.first { $0.type == .audio && $0.index == audio }?.language
        let subtitles = streams.filter { $0.type == .subtitle }
        let forced = { TrackLabels.tracks(subtitles.filter { $0.isForced == true }, in: $0).first?.index }
        let mine = prefs.ownLanguage
        // Audio of no known language isn't taken for another: untagged audio is most often the library's own.
        let foreign = TrackLabels.languageCode(spoken).map { $0 != TrackLabels.languageCode(mine) } ?? false
        guard prefs.subtitlesOn, mine == nil || foreign else { return TrackChoice(audio: audio, subtitle: forced(spoken)) }
        let language = prefs.subtitleLanguage ?? mine ?? spoken
        let candidates = TrackLabels.tracks(subtitles.filter { $0.isForced != true }, in: language)
        let alike = candidates.filter { isSDH($0) == prefs.showSDH }
        let named = alike.filter {
            ($0.title ?? "") == prefs.subtitleTitle && !($0.title ?? "").localizedCaseInsensitiveContains("commentary")
        }
        let pick = named.first { TrackLabels.place($0, among: streams) == prefs.subtitlePlace }
            ?? named.first ?? alike.first ?? candidates.first
        return TrackChoice(audio: audio, subtitle: pick?.index)
    }

    /// C: subtitles off if a full track is showing, else on. On is the track your defaults pick, or the first full one
    /// when none is in your language; off keeps the forced track (foreign dialogue), and a forced track alone is off.
    public static func toggled(_ current: Int?, in streams: [MediaStream], prefs: TrackPrefs) -> Int? {
        let showing = streams.contains { $0.index == current && $0.type == .subtitle && $0.isForced != true }
        var wanted = prefs
        wanted.subtitlesOn = !showing
        wanted.ownLanguage = nil
        let pick = choose(streams, prefs: wanted).subtitle
        if showing { return pick }
        return pick ?? streams.first { $0.type == .subtitle && $0.isForced != true }?.index ?? current
    }

    /// The track after `current` of one type, for S and A: subtitles run through Off; audio wraps.
    public static func next(after current: Int?, in streams: [MediaStream], type: StreamKind) -> Int? {
        let tracks = streams.filter { $0.type == type }.map(\.index)
        let order: [Int?] = type == .subtitle ? [nil] + tracks : tracks
        guard !order.isEmpty, let at = order.firstIndex(of: current) else { return tracks.first ?? current }
        return order[(at + 1) % order.count]
    }

    /// The language becomes the audio default.
    public static func remember(audio: MediaStream, in prefs: Preferences) {
        prefs.audioLanguage = audio.language
    }

    /// A pick in a show's episode is that show's alone (`show` is `SubtitleSync.key`); with no show, the default's.
    public static func remember(audio: MediaStream, forShow show: String?, in prefs: Preferences) {
        guard let show else { return remember(audio: audio, in: prefs) }
        prefs.rememberTracks(["audio": audio.language ?? ""], forShow: show)
    }

    /// `among`: the file's tracks, and `film` its own key, where a film keeps its pick's place.
    public static func remember(
        subtitle: MediaStream?, among streams: [MediaStream] = [], forShow show: String?, film: String? = nil,
        in prefs: Preferences
    ) {
        if let key = show ?? film, let subtitle {
            prefs.rememberTracks(["place": TrackLabels.place(subtitle, among: streams)], forShow: key)
        }
        guard let show else { return remember(subtitle: subtitle, in: prefs) }
        guard let subtitle, subtitle.isForced != true else { return prefs.rememberTracks(["on": false], forShow: show) }
        prefs.rememberTracks(
            ["on": true, "subtitle": subtitle.language ?? "", "title": subtitle.title ?? "", "sdh": isSDH(subtitle)],
            forShow: show)
    }

    /// A subtitle track's language, its name and whether it is SDH become the default. Off turns subtitles off, and so
    /// does a forced track: it is what off still shows.
    public static func remember(subtitle: MediaStream?, in prefs: Preferences) {
        guard let subtitle, subtitle.isForced != true else {
            prefs.subtitlesOn = false
            return
        }
        prefs.subtitlesOn = true
        prefs.subtitleLanguage = subtitle.language
        prefs.subtitleTitle = subtitle.title ?? ""
        prefs.showSDH = isSDH(subtitle)
    }

    public static func isSDH(_ stream: MediaStream) -> Bool {
        stream.isHearingImpaired == true || [stream.title, stream.displayTitle].contains { $0?.range(of: "SDH", options: .caseInsensitive) != nil }
    }
}

public enum AudioTrackMatch {
    static func embeddedStreams(_ streams: [MediaStream]) -> [MediaStream] {
        streams.filter { $0.type == .audio && $0.isExternal != true }
    }

    static func languageIndex(_ language: String?, in options: [String?]) -> Int? {
        guard let code = TrackLabels.languageCode(language) else { return nil }
        return options.firstIndex { TrackLabels.languageCode($0) == code }
    }

    /// AVFoundation may expose fewer audio options than Jellyfin lists.
    public static func audibleIndex(for index: Int, streams: [MediaStream], languages: [String?]) -> Int? {
        let audio = embeddedStreams(streams)
        guard let position = audio.firstIndex(where: { $0.index == index }) else { return nil }
        let wanted = TrackLabels.languageCode(audio[position].language)
        let samePosition = languages.indices.contains(position)
        let positional = samePosition ? TrackLabels.languageCode(languages[position]) : nil
        if languages.count == audio.count, wanted == nil || positional == nil || wanted == positional { return position }
        if let matching = languageIndex(audio[position].language, in: languages) { return matching }
        return samePosition && (wanted == nil || positional == nil) ? position : nil
    }
}

/// A track's name in the player: its language, plus what tells it apart only when another track shares the language.
/// Never a codec.
public enum TrackLabels {
    /// Compare the displayed language so untagged and "und" tracks, or "fre" and "fra" tracks, get distinct labels.
    public static func label(_ stream: MediaStream, among streams: [MediaStream]) -> String {
        let (label, place) = placed(stream, among: streams)
        // Still the same as an earlier twin: a number tells them apart ("Czech", "Czech 2").
        return place > 0 ? "\(label) \(place + 1)" : label
    }

    /// How many before it read the same: 1 for "Czech 2".
    static func place(_ stream: MediaStream, among streams: [MediaStream]) -> Int { placed(stream, among: streams).place }

    private static func placed(_ stream: MediaStream, among streams: [MediaStream]) -> (label: String, place: Int) {
        let name = language(stream.language)
        let twins = streams.filter { $0.type == stream.type && language($0.language) == name }
        let label = base(stream, twins: twins.count)
        let same = twins.filter { base($0, twins: twins.count) == label }
        return (label, same.firstIndex { $0.index == stream.index } ?? 0)
    }

    private static func base(_ stream: MediaStream, twins: Int) -> String {
        let name = language(stream.language)
        guard twins > 1 else { return name }
        let title = stream.title?.trimmingCharacters(in: .whitespaces) ?? ""
        let detail: String?
        if stream.type == .audio {
            detail = title.localizedCaseInsensitiveContains("commentary") ? "Commentary" : channels(stream.channels)
        } else {
            detail = TrackDefaults.isSDH(stream) ? "SDH" : stream.isForced == true ? "Forced" : nil
        }
        if let detail { return "\(name) \(detail)" }
        // The track's own title ("Simplified", "Chinese (Traditional)"), when it says more than the language.
        guard !title.isEmpty, title.caseInsensitiveCompare(name) != .orderedSame else { return name }
        return title.localizedCaseInsensitiveContains(name) ? title : "\(name) \(title)"
    }

    private static func channels(_ count: Int?) -> String? {
        switch count {
        case 1: "Mono"
        case 2: "Stereo"
        case 6: "5.1"
        case 8: "7.1"
        default: nil
        }
    }

    /// Jellyfin names languages in ISO 639-2, some in the bibliographic form ("fre") Foundation doesn't know.
    private static let bibliographic = [
        "alb": "sqi", "arm": "hye", "baq": "eus", "bur": "mya", "chi": "zho", "cze": "ces", "dut": "nld", "fre": "fra",
        "geo": "kat", "ger": "deu", "gre": "ell", "ice": "isl", "mac": "mkd", "may": "msa", "per": "fas", "rum": "ron",
        "slo": "slk", "tib": "bod", "wel": "cym",
        // Not ISO's: what Jellyfin 10.10 calls a file named pt-BR, pt-PT or fr-CA. Later servers write the name's own.
        "pob": "pt-BR", "pop": "pt-PT", "frc": "fr-CA",
    ]

    /// One code for a language however it is written ("ger", "deu", "de"), to compare tracks by.
    public static func languageCode(_ tag: String?) -> String? {
        guard let tag, !tag.isEmpty else { return nil }
        let language = Locale.Language(identifier: tag).languageCode?.identifier.lowercased()
        guard let language, language != "und" else { return nil }
        let code = Locale.Language(identifier: bibliographic[language] ?? language).languageCode?.identifier
        // Norwegian tracks are tagged as one of its two written forms as often as plain Norwegian.
        return code == "nb" || code == "nn" ? "no" : code
    }

    /// The tracks in a language: those tagged exactly so ("pt-br"), else any of it, since servers write "deu" where
    /// Settings keeps "ger".
    static func tracks(_ streams: [MediaStream], in language: String?) -> [MediaStream] {
        let exact = streams.filter { $0.language == language }
        guard exact.isEmpty, let code = languageCode(language) else { return exact }
        return streams.filter { languageCode($0.language) == code }
    }

    public static func language(_ code: String?) -> String {
        guard let code, !code.isEmpty, code != "und" else { return "Unknown" }
        let normal = bibliographic[code.lowercased()] ?? code
        return Locale.current.localizedString(forLanguageCode: normal)?.capitalized(with: .current) ?? code
    }
}
