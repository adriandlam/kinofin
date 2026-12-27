import Foundation
import KinofinKit

/// Audio and subtitles picked on a title's page before Play. A track's number belongs to one file, so the picks keep the
/// copy they were made on, and in any other file the same tracks are looked up (`on`).
public struct TrackPicks: Equatable, Sendable {
    public let copy: PlayableCopy
    public let audio: Int?
    /// -1 is Off, as every Play sends it.
    public let subtitle: Int?

    public init(copy: PlayableCopy, audio: Int? = nil, subtitle: Int? = nil) {
        self.copy = copy; self.audio = audio; self.subtitle = subtitle
    }

    /// The same tracks in `other`'s file: a smaller download, or another server's copy. nil for what wasn't picked and for
    /// what that file hasn't got: its defaults choose.
    public func on(_ other: PlayableCopy) -> (audio: Int?, subtitle: Int?) {
        func same(_ index: Int?, _ type: StreamKind) -> Int? {
            guard let index, index >= 0 else { return index }
            return PlayerPolicy.carried(index, type: type, from: copy.source.mediaStreams, to: other.source.mediaStreams)
        }
        return (same(audio, .audio), same(subtitle, .subtitle))
    }

    /// The picks as `other`'s file numbers them, once that is the copy chosen. nil when it has none of them.
    public func moved(to other: PlayableCopy) -> TrackPicks? {
        let (audio, subtitle) = on(other)
        return audio == nil && subtitle == nil ? nil : TrackPicks(copy: other, audio: audio, subtitle: subtitle)
    }

    /// The copy they were picked on, among those a Play found.
    public func listed(in copies: [PlayableCopy]) -> PlayableCopy? {
        copies.first { $0 == copy } ?? copies.first { $0.id == copy.id }
    }

    /// Remembered as a pick in the player is, once `playing` opens: an episode's for its show, a film's as the default.
    public func remember(for item: BaseItem, on playing: PlayableCopy, in prefs: Preferences) {
        let key = SubtitleSync.key(serverID: playing.serverID, seriesID: item.seriesID, itemID: playing.itemID)
        let show = item.seriesID == nil ? nil : key
        let (audio, subtitle) = on(playing)
        if let track = PlayerPolicy.track(audio, type: .audio, in: playing.source.mediaStreams) {
            TrackDefaults.remember(audio: track, forShow: show, in: prefs)
        }
        if let subtitle {
            let streams = playing.source.mediaStreams
            let track = PlayerPolicy.track(subtitle, type: .subtitle, in: streams)
            TrackDefaults.remember(subtitle: track, among: streams, forShow: show, film: key, in: prefs)
        }
    }
}

/// The line under Play on a title's page: the copy, audio and subtitles it starts with, and what else each could be.
public struct PageTracks: Equatable, Sendable {
    /// The copy that plays: the rows' numbers are its file's.
    public let copy: PlayableCopy
    /// Each empty when there is nothing to choose.
    public let copies: [PageSourceRow]
    public let audio: [NowPlayingTrackRow]
    public let subtitles: [NowPlayingTrackRow]
    /// What the line says will play: "4K HDR" among several copies, "English 5.1", "Off". nil for what goes without
    /// saying, and for what another device decides.
    public let quality: String?
    /// Whose copy it is, once one was picked and more than one server has the title (owner, 2026-12-24: "Can we select
    /// which server to play?").
    public let server: String?
    public let audioName: String?
    public let subtitleName: String?

    /// nil with one copy, one audio track and no subtitles. `prefs`, as the players read them, so what is ticked is what
    /// plays. `elsewhere`: another device plays it and has defaults of its own, so only what was picked is ticked.
    public init?(_ copy: PlayableCopy?, among copies: [PageSourceRow], picks: TrackPicks?, prefs: TrackPrefs,
        audioDescription: Bool, elsewhere: Bool = false) {
        guard let copy else { return nil }
        let streams = copy.source.mediaStreams
        let picked: (audio: Int?, subtitle: Int?) = picks?.on(copy) ?? (nil, nil)
        let starts = PlayerPolicy.tracks(streams, prefs: prefs, audioDescription: audioDescription, requested: picked)
        func rows(subtitle: Bool, _ selected: Int?) -> [NowPlayingTrackRow] {
            NowPlayingTrackColumn.make(streams: streams, subtitle: subtitle, selected: selected, preferredLanguages: [], expanded: true).rows
        }
        let audio = rows(subtitle: false, elsewhere ? picked.audio : starts.audio)
        // No track is number -2: neither Off nor any other is ticked for a device that hasn't been told.
        let subtitles = rows(subtitle: true, elsewhere ? picked.subtitle ?? -2 : starts.subtitle)
        self.copy = copy
        self.copies = copies.count { $0.copy != nil } > 1 ? copies : []
        self.audio = audio.count > 1 ? audio : []
        self.subtitles = subtitles.count > 1 ? subtitles : []
        guard !self.copies.isEmpty || !self.audio.isEmpty || !self.subtitles.isEmpty else { return nil }
        let chosen = self.copies.contains { $0.copy != nil && $0.selected }
        quality = self.copies.isEmpty || elsewhere && !chosen ? nil : copy.touchQuality
        server = chosen && Set(self.copies.compactMap(\.copy?.serverID)).count > 1 ? copy.serverName : nil
        // The only track, and nobody knows its language: "Unknown" helps nobody.
        let named = audio.count > 1 || streams.contains { $0.type == .audio && TrackLabels.languageCode($0.language) != nil }
        audioName = named ? audio.first(where: \.selected)?.label : nil
        subtitleName = self.subtitles.first(where: \.selected)?.label
    }

    /// The page's title: its picks, and what is remembered for its show.
    @MainActor public init?(of page: TitlePageModel, playing copy: PlayableCopy?, among copies: [PageSourceRow], elsewhere: Bool = false,
        prefs: Preferences = .shared) {
        let show = copy.flatMap { PlayerPolicy.item(for: $0, in: page.merged.copies)?.seriesID }
        var tracks = prefs.tracks(forShow: copy.map {
            SubtitleSync.key(serverID: $0.serverID, seriesID: show, itemID: $0.itemID)
        })
        // A film's audio is the default from Play on (`TrackPicks.remember`), so its language is the one that then goes
        // without subtitles.
        if show == nil, prefs.onlyForeignAudio, let copy,
            let audio = PlayerPolicy.track(page.picks?.on(copy).audio, type: .audio, in: copy.source.mediaStreams) {
            tracks.ownLanguage = audio.language
        }
        self.init(copy, among: copies, picks: page.picks, prefs: tracks,
            audioDescription: prefs.preferAudioDescription, elsewhere: elsewhere)
    }

    /// The copy as the line has it, the longest first: "4K Dolby Vision, Bristol", then on a narrow iPhone "4K, Bristol", then
    /// the server alone. The last is empty with no server to name.
    public var copyNames: [String] {
        guard let quality else { return [""] }
        let short = quality.prefix { $0 != " " }
        return [[quality, server], [String(short), server], [server]].map { $0.compactMap(\.self).joined(separator: ", ") }
            .reduce(into: []) { if $0.last != $1 { $0.append($1) } }
    }

    /// What can be chosen, in place of the names when there are none to say yet, and for VoiceOver.
    public var title: String {
        switch (audio.isEmpty, subtitles.isEmpty) {
        case (false, false): String(localized: "Audio & Subtitles")
        case (false, true): String(localized: "Audio")
        case (true, false): String(localized: "Subtitles")
        case (true, true): String(localized: "Copy")
        }
    }

    /// What VoiceOver says plays: "4K HDR, Bristol, Audio: English 5.1, Subtitles: Off".
    public var spoken: String {
        [quality, server, audioName.map { String(localized: "Audio: \($0)") }, subtitleName.map { String(localized: "Subtitles: \($0)") }]
            .compactMap(\.self).joined(separator: ", ")
    }
}

extension PageRules {
    /// "Ends at 9:42 PM": when `item` is over with Play pressed now, from where it resumes, at the speed `copy` was last
    /// played at (a show's is the show's). nil with no length known.
    @MainActor public static func endsAt(_ item: MergedItem, playing copy: PlayableCopy? = nil, now: Date = .now,
        prefs: Preferences = .shared) -> String? {
        let playing = item.copies.first { $0.serverID == copy?.serverID && $0.item.id == copy?.itemID } ?? item.copies[0]
        let key = SubtitleSync.key(serverID: playing.serverID, seriesID: playing.item.seriesID, itemID: playing.item.id)
        let speed = PlayerMemory(preferences: prefs).changes(for: key).speed
        return PlaybackClock.end(runtime: runtime(of: item, playing: copy), from: item.resumeTicks, speed: Double(speed), now: now)
            .map(PlaybackClock.endsAt)
    }
}
