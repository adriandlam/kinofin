import Foundation
import KinofinKit

/// Decisions shared by the players. Device capabilities, engine events, and effects are supplied by the callers.
public enum PlayerPolicy {
    public static func tracks(
        _ streams: [MediaStream], prefs: TrackPrefs, audioDescription: Bool, requested: (audio: Int?, subtitle: Int?)
    ) -> TrackChoice {
        // The audio asked for comes first: subtitles nobody picked go by the language that is heard.
        let audio = track(requested.audio, type: .audio, in: streams)?.index
            ?? AudioDescription.preferredIndex(streams, language: prefs.audioLanguage, enabled: audioDescription)
        var choice = TrackDefaults.choose(streams, prefs: prefs, audio: audio)
        if let subtitle = requested.subtitle {
            if subtitle < 0 { choice.subtitle = nil }
            else if track(subtitle, type: .subtitle, in: streams) != nil { choice.subtitle = subtitle }
        }
        return choice
    }

    /// Retain the last audible/visible picks until the new stream opens.
    public struct TrackChange {
        public private(set) var previous: TrackChoice?

        public init() {}

        public mutating func stage(_ current: TrackChoice) {
            if previous == nil { previous = current }
        }

        /// For a subtitle that can't be shown. That isn't the person's Off, and was saved as one, for every film to come,
        /// when it happened while another stream loaded.
        public mutating func dropSubtitle() { previous?.subtitle = nil }

        public mutating func takePrevious() -> TrackChoice? {
            defer { previous = nil }
            return previous
        }

        public mutating func commit(_ current: TrackChoice) -> (audio: Bool, subtitle: Bool) {
            guard let previous = takePrevious() else { return (false, false) }
            return (previous.audio != current.audio, previous.subtitle != current.subtitle)
        }

        /// A subtitle that shows at once, while another sound can still be on its way: that one may never come, and the
        /// sound that plays stays the one to go back to. Whether the subtitle is another one.
        public mutating func commitSubtitle(_ current: TrackChoice) -> Bool {
            guard let before = takePrevious() else { return false }
            if before.audio != current.audio { previous = .init(audio: before.audio, subtitle: current.subtitle) }
            return before.subtitle != current.subtitle
        }
    }

    /// A track picked on one copy, found on another copy's file: indices differ between files, so the same language
    /// (for subtitles, SDH and forced alike when that file has one). Subtitles off stay off (-1); no match, nil, and
    /// that copy's defaults choose.
    public static func carried(_ index: Int?, type: StreamKind, from streams: [MediaStream], to other: [MediaStream]) -> Int? {
        guard let index else { return type == .subtitle ? -1 : nil }
        guard let picked = track(index, type: type, in: streams) else { return nil }
        let language = TrackLabels.languageCode(picked.language)
        let same = other.filter { $0.type == type && TrackLabels.languageCode($0.language) == language }
        let alike = same.filter { TrackDefaults.isSDH($0) == TrackDefaults.isSDH(picked) && ($0.isForced == true) == (picked.isForced == true) }
        // By name too: a commentary shares its language with the film's own track, which comes first.
        let twins = alike.filter { $0.title == picked.title && $0.channels == picked.channels }
        return (twins.first { $0.index == index } ?? twins.first ?? alike.first ?? same.first)?.index
    }

    /// The scene-thumbnail sheets to let go once more than `keep` are held: the farthest from the one just loaded.
    public static func sheetsToDrop(_ held: some Collection<Int>, near index: Int, keep: Int) -> [Int] {
        Array(held.sorted { abs($0 - index) < abs($1 - index) }.dropFirst(keep))
    }

    public static func track(_ index: Int?, type: StreamKind, in streams: [MediaStream]) -> MediaStream? {
        streams.first { $0.index == index && $0.type == type }
    }

    public static func isPGS(_ index: Int?, in streams: [MediaStream]) -> Bool {
        track(index, type: .subtitle, in: streams)?.codec?.lowercased() == "pgssub"
    }

    /// A picture track. Text comes as a file of its own from the server; this one is only in the film.
    public static func isPicture(_ index: Int?, in streams: [MediaStream]) -> Bool {
        track(index, type: .subtitle, in: streams).map { PlaybackDecision.textFormat($0) == nil } ?? false
    }

    /// A text track inside the film, which mpv can read there too. One beside the film is only the server's to give.
    public static func isTextInFilm(_ index: Int?, in streams: [MediaStream]) -> Bool {
        guard let track = track(index, type: .subtitle, in: streams) else { return false }
        return track.isExternal != true && PlaybackDecision.textFormat(track) != nil
    }

    /// How long mpv waits for a text track as a file from the server alone, before a second player opens the film with
    /// the track inside it. The first time, the server reads the whole film to take its text out: at the 115 MB/s
    /// measured, 70 s for 8 GB and 9 min for 60.
    package static let servedSubtitleWait: Duration = .seconds(1)

    public static func usesSourceTracks(_ method: PlayMethod?) -> Bool { method == .directPlay }

    /// Whether a converted stream in mpv must be asked for again to go from one subtitle to another: only when the
    /// server draws one of them into the picture. A text track is its own file beside the stream.
    public static func subtitleReopens(from old: Int?, to new: Int?, in streams: [MediaStream], reasons: [String]) -> Bool {
        func isText(_ index: Int) -> Bool {
            track(index, type: .subtitle, in: streams).flatMap(PlaybackDecision.textFormat) != nil
        }
        // `PlaybackDecision` keeps a subtitle reason only for one that is burned in.
        return reasons.contains { $0.hasPrefix("Subtitle") } || ![old, new].compactMap(\.self).allSatisfy(isText)
    }

    /// Whether Apple's player goes between these subtitles without a new stream: in a file played as it is, between
    /// none, a text track, and a picture track, which the app draws itself (as the Mac's `PlayerModel`). AVPlayer shows
    /// the text inside the file, and the app what lies beside it, where it draws (`drawsText`). A converted stream may
    /// have it burned in, so it is asked for again.
    public static func switchesInFile(
        from old: Int?, to new: Int?, in streams: [MediaStream], method: PlayMethod?, drawsText: Bool = true
    ) -> Bool {
        func shows(_ index: Int?) -> Bool {
            guard let track = track(index, type: .subtitle, in: streams) else { return index == nil }
            return isPGS(index, in: streams)
                || isPlainText(index, in: streams) && (drawsText || track.isExternal != true)
        }
        return usesSourceTracks(method) && shows(old) && shows(new)
    }

    /// A text track with no looks of its own: ASS keeps its looks in mpv.
    package static func isPlainText(_ index: Int?, in streams: [MediaStream]) -> Bool {
        guard let track = track(index, type: .subtitle, in: streams) else { return false }
        return PlaybackDecision.textFormat(track) != nil && !EngineChoice.keepsStyle(track)
    }

    /// Whether Apple's player shows this subtitle, or none, in the converted stream it plays: the one that stream was asked
    /// for with (`asked`, `PlaybackDecision.listedSubtitle`), or any its playlist names (`names`). A whole new stream took
    /// 4 to 30 s and 60 to 100 MB (measured).
    public static func switchesInStream(
        to new: Int?, asked: Int?, names: Set<String>, in streams: [MediaStream]
    ) -> Bool {
        guard let new else { return asked != nil || !names.isEmpty }
        return new == asked || servedName(new, in: streams).map(names.contains) == true
    }

    /// The name a converted stream's playlist gives a text track. nil for a picture, for ASS, whose looks go there (mpv
    /// plays it), and for one of two of the same name, of which AVPlayer lists only the first.
    public static func servedName(_ index: Int?, in streams: [MediaStream]) -> String? {
        let texts = streams.filter { PlaybackDecision.textFormat($0) != nil }
        guard let track = texts.first(where: { $0.index == index }), !EngineChoice.keepsStyle(track),
            texts.count(where: { $0.displayTitle == track.displayTitle }) == 1
        else { return nil }
        return track.displayTitle
    }

    public static func subtitleOption(_ index: Int, in streams: [MediaStream], optionCount: Int) -> Int? {
        let tracks = streams.filter { $0.type == .subtitle && $0.isExternal != true }
        guard tracks.count == optionCount else { return nil }
        return tracks.firstIndex { $0.index == index }
    }

    public static func quality(configured: Quality, picked: Quality?, automatic: Int?) -> Quality {
        if let picked { return picked }
        guard case .limit(let cap) = configured, let automatic else { return configured }
        return .limit(min(cap, automatic))
    }

    /// `cellular`: the limit is Settings' own for cellular. It is there to save data, so it holds for a file that weighs
    /// more (`bitrate`) and would be played as it is, too.
    public static func forcedLimit(
        quality: Quality, picked: Quality?, automatic: Int?, cellular: Bool = false, bitrate: Int? = nil
    ) -> Int? {
        guard case .limit(let cap) = quality,
            picked != nil || automatic != nil || convertsToKeepUp(automatic: cellular, cap: cap, bitrate: bitrate) else { return nil }
        return cap
    }

    /// Settings cap conversions. A menu choice, a stall recovery or cellular supplies its cap on the first request.
    public static func conversionLimit(quality: Quality, method: PlayMethod) -> Int? {
        guard case .limit(let cap) = quality, method == .transcode else { return nil }
        return cap
    }

    public static func bitrateLimited(_ decision: PlaybackDecision) -> Bool {
        decision.reasons.contains("ContainerBitrateExceedsLimit") || decision.reasons.contains("VideoBitrateNotSupported")
    }

    public static func convertsToKeepUp(automatic: Bool, cap: Int, bitrate: Int?) -> Bool {
        automatic && (bitrate.map { $0 > cap } ?? true)
    }

    /// `original`: as in `PlaybackDecision.decide`. Every caller says, as the Mac's lost it unseen (2026-12-14).
    public static func stream(
        _ info: PlaybackInfo, copy: PlayableCopy, baseURL: URL, token: String,
        engine: Engine, audio: Int?, original: Bool, renamed: URL? = nil
    ) -> (MediaSource, PlaybackDecision)? {
        guard let source = info.mediaSources.first(where: { $0.id == sourceID(copy) }) ?? info.mediaSources.first else { return nil }
        var requested = source
        // A playlist must name the requested audio, even when PlaybackInfo returns the default index.
        if let audio, var path = source.transcodingURL.flatMap({ URLComponents(string: $0) }) {
            let key = "AudioStreamIndex"
            path.queryItems = (path.queryItems ?? []).filter { $0.name.caseInsensitiveCompare(key) != .orderedSame }
                + [URLQueryItem(name: key, value: String(audio))]
            requested.transcodingURL = path.string
        }
        guard
            let decision = PlaybackDecision.decide(
                requested, itemID: copy.itemID, baseURL: baseURL, token: token, original: original, mpv: engine == .mpv,
                renamed: renamed)
        else { return nil }
        return (source, decision)
    }

    public static func sourceID(_ copy: PlayableCopy) -> String { copy.source.id ?? copy.itemID }

    public static func item(for copy: PlayableCopy, in items: [ItemCopy]) -> BaseItem? {
        items.first { $0.serverID == copy.serverID && $0.item.id == copy.itemID }?.item
    }

    public static func resume(in item: MergedItem, explicit: Int64?, fromBeginning: Bool = false) -> Int64? {
        fromBeginning ? nil : explicit ?? item.resumeTicks
    }

    public static func hdrPlan(
        copy: PlayableCopy, alternatives: [PlayableCopy], decision: PlaybackDecision,
        losesHDR: Bool, device: DeviceIdiom
    ) -> PlaybackPlan {
        PlaybackChoice.plan(chosen: copy, copies: [copy] + alternatives, unreachable: [], device: device,
            reencodesVideo: { $0 == copy && losesHDR },
            why: decision.reasons.contains { $0.hasPrefix("Subtitle") } ? .subtitles : .format)
    }

    /// The title playing has loaded to its end, or far enough: the line is free for the next one.
    package static func leavesLineFree(at time: Double, duration: Double, buffered: Double, waits: Bool) -> Bool {
        duration > 0 && !waits && (buffered >= duration - 3 || buffered - time >= 60)
    }

    /// Asked before an HDR file that only mpv can open: its button is Play Anyway.
    package static let playAnyway = "Play Anyway"
    package static func hdrInMPV(on device: DeviceIdiom) -> String {
        "HDR may not look right on \(FirstRunPresentation.devicePhrase(device)). \(playAnyway)?"
    }

    /// Every chapter by name; one the file leaves without is called by its number. A single one from the start is the
    /// whole title, and none.
    public static func chapters(_ chapters: [Chapter]) -> [(start: Double, name: String)] {
        guard chapters.count > 1 || (chapters.first?.startPositionTicks ?? 0) > PlaybackClock.tick else { return [] }
        return chapters.enumerated().map { index, chapter in
            let start = Double(chapter.startPositionTicks) / Double(PlaybackClock.tick)
            let name = chapter.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (start, name.isEmpty ? String(localized: "Chapter \(index + 1)") : name)
        }
    }

    public static func namedSegments(_ item: BaseItem, duration: Double, hasServerSegments: Bool) -> [MediaSegment] {
        guard !hasServerSegments, item.type == .episode else { return [] }
        return MediaSegment.named(item.chapters ?? [], duration: duration)
    }

    public static func episode(
        _ current: BaseItem, in episodes: [BaseItem], previous: Bool = false, directly: Bool = false
    ) -> BaseItem? {
        let steps = episodeCopies(episodes, current: current)
        return previous ? UpNext.previous(before: current, in: steps) : UpNext.next(after: current, in: steps, directly: directly)
    }

    /// Previous: the episode before when within `restartGrace` of the start, else nil, which restarts this one.
    public static func previous(at time: Double, item: BaseItem?, episodes: [BaseItem]) -> BaseItem? {
        guard time <= PlayerSessionRules.restartGrace, let item, item.type == .episode else { return nil }
        return episode(item, in: episodes, previous: true)
    }

    /// The episodes Next and Previous step through. Another item for this same episode (a second file Jellyfin lists
    /// as its own episode) is left out, so neither steps onto the episode playing.
    public static func episodeCopies(_ episodes: [BaseItem], current: BaseItem) -> [BaseItem] {
        guard let number = current.indexNumber else { return episodes }
        let season = current.parentIndexNumber ?? 0
        return episodes.filter { $0.id == current.id || $0.indexNumber != number || ($0.parentIndexNumber ?? 0) != season }
    }

    public enum Next: Equatable { case none, hide, show(countDown: Bool), countDown, stopCounting }

    /// `speed`: at half speed the last eight seconds are four of the title's. `hasNext` is asked last, once there is
    /// something to do: finding the next one goes through every episode, and this is asked ten times a second all film long.
    public static func upNext(
        at time: Double, duration: Double, credits: Double?, countdown: Int, isEpisode: Bool, showing: Bool,
        hasNext: @autoclosure () -> Bool, dismissed: Bool, sleepsAtEnd: Bool, speed: Double = 1
    ) -> Next {
        guard duration > 0, !dismissed, !sleepsAtEnd else { return .none }
        let start = UpNext.start(duration: duration, outroStart: credits)
        // A film may have a scene after its credits: what a playlist plays next waits for the end.
        let countsFrom = UpNext.countdownStart(duration: duration, outroStart: isEpisode ? credits : nil, countdown: Double(countdown) * speed)
        let counts = time >= countsFrom
        let step: Next =
            if !showing, time >= start {
                .show(countDown: counts)
            } else if showing, time < start - 1 {
                .hide
            } else if showing, time < countsFrom - 1 {
                // Gone back to before it counts, the card still up: it would play the next one over the end.
                .stopCounting
            } else {
                showing && counts ? .countDown : .none
            }
        return step != .none && hasNext() ? step : .none
    }

    public static func rollsIntoNext(kind: MediaSegment.Kind, end: Double, duration: Double) -> Bool {
        kind == .outro && duration > 1 && SegmentPlan.closes(end: end, duration: duration)
    }

    public static func canCountDown(autoplay: Bool, hasNext: Bool, countingDown: Bool, asksStillWatching: Bool) -> Bool {
        autoplay && hasNext && !countingDown && !asksStillWatching
    }

    public static func watched(ticks: Int64, item: BaseItem?, copy: PlayableCopy, credits: Int64?, at: Date) -> StateChange.Kind? {
        StateChange.Kind.afterPlaying(ticks: ticks, runtime: item?.runTimeTicks ?? copy.source.runTimeTicks ?? 0, credits: credits, at: at)
    }

    public static func percent(time: Double, duration: Double) -> Double {
        duration > 0 ? min(max(time / duration * 100, 0), 100) : 0
    }

    public static func scrobble(playing: Bool, wasPlaying: Bool, landed: Bool, waiting: Bool) -> TraktScrobble.Action? {
        guard landed, !waiting, playing != wasPlaying else { return nil }
        return playing ? .start : .pause
    }

    public static let progressInterval: Duration = .seconds(10)

    public static func report(
        copy: PlayableCopy, session: String, method: PlayMethod, position: Int64, playing: Bool,
        volume: Float, muted: Bool, tracks: TrackChoice
    ) -> PlaybackReport {
        let report = PlaybackReport(itemID: copy.itemID, mediaSourceID: sourceID(copy), playSessionID: session,
            positionTicks: position, isPaused: !playing, playMethod: method, audioStreamIndex: tracks.audio,
            subtitleStreamIndex: tracks.subtitle)
        return update(report, position: position, playing: playing, volume: volume, muted: muted, tracks: tracks)
    }

    public static func update(
        _ report: PlaybackReport, position: Int64, playing: Bool, volume: Float, muted: Bool, tracks: TrackChoice
    ) -> PlaybackReport {
        var report = report
        report.positionTicks = position
        report.isPaused = !playing
        report.volumeLevel = Int(min(max(volume, 0), 1) * 100)
        report.isMuted = muted
        (report.audioStreamIndex, report.subtitleStreamIndex) = (tracks.audio, tracks.subtitle)
        return report
    }

    /// Reports for an opening or replacing session wait until its Started report has been delivered.
    public struct Progress {
        public var announcedSession: String?
        private var sending = false
        private var again = false

        public init() {}

        public mutating func begin(session: String?) -> Bool {
            guard let session, session == announcedSession else { return false }
            if sending { again = true; return false }
            sending = true
            return true
        }

        public mutating func next(session: String?) -> Bool {
            defer { again = false }
            return again && session != nil && session == announcedSession
        }

        public mutating func end() { sending = false }
    }
}
