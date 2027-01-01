import AVFoundation
import KinofinKit
import Observation
#if os(iOS)
import UIKit
#endif

/// AVPlayer as a `PlaybackEngine`, for the Mac, the iPhone and the iPad; `Rules` says where they differ. Observable for
/// `player`, which a new stream replaces on the Mac and AirPlay's button follows.
@MainActor @Observable package final class AVPlayerEngine: PlaybackEngine {
    /// What each platform asks of AVPlayer, where they differ.
    package struct Rules: Sendable {
        /// Seconds loaded ahead; 0 leaves it to AVPlayer.
        package var forwardBuffer: TimeInterval
        /// How many times a second the clock is told.
        let ticks: CMTimeScale
        /// `replace` puts a new stream into the same AVPlayer, which AirPlay, Picture in Picture and the system's Now
        /// Playing follow. Otherwise it loads in a player of its own and takes over once it is ready. The phone does
        /// that too while a picture is up, but there the model loads it (`preroll`) and gives it an engine of its own:
        /// the stream before may be mpv's.
        package var keepsPlayer: Bool
        /// The engine's own layer shows the picture. The phone's surface has one, which lets go of the player in the
        /// background so the sound plays on: a second layer holding it would pause it there.
        let showsPicture: Bool
        /// AirPlay may take the picture.
        package var externalPlayback: Bool
        /// The opening seek is asked for at once, not when the item has loaded, so loading begins where it goes.
        let seeksBeforeLoading: Bool
        /// The opening seek's timescale. The phone's is the one `preroll` seeks by, as in build 21: a stream handed
        /// over loaded can stand exactly where its opening seek goes. With the Mac's finer one the phone said it was
        /// buffering about 0.2 s longer after such a handover (simulator, 2026-12-20); this was the one difference
        /// from build 21 on that path, taken for the cause without a second measurement.
        let startScale: CMTimeScale
        /// Acts on AVPlayer's waits: the first play after landing starts with whatever is loaded, a cautious wait is
        /// played through, and bytes arriving during one are told (`.loading`). The phone's model times the waits as
        /// AVPlayer makes them (its opening wait, spinner, stalls and giving up), so there they are left alone, but
        /// for one: a stream handed over loaded (`prerolled`) starts its first play at once, as the Mac's does.
        let actsOnWaits: Bool
        /// Tells of jumps nobody here asked for (Picture in Picture's skip buttons).
        let hearsTimeJumps: Bool

        package static let mac = Rules(
            // A minute ahead, as mpv's cache holds roughly (Plezy); AVPlayer's own choice kept less, and a hiccup
            // stalled.
            forwardBuffer: 60,
            // Ten times a second: the timeline, segments and PGS subtitles all read this clock.
            ticks: 10,
            keepsPlayer: false, showsPicture: true, externalPlayback: false, seeksBeforeLoading: false,
            startScale: 10_000_000, actsOnWaits: true, hearsTimeJumps: true)
        /// The iPhone and iPad.
        package static let touch = Rules(
            forwardBuffer: 0, ticks: 4, keepsPlayer: true, showsPicture: false, externalPlayback: true,
            seeksBeforeLoading: true, startScale: 600, actsOnWaits: false, hearsTimeJumps: false)
    }

    package private(set) var player: AVPlayer
    @ObservationIgnored package let video = AVPlayerLayer()
    package var layer: CALayer { video }
    @ObservationIgnored package var onEvent: (@MainActor (EngineEvent) -> Void)?

    @ObservationIgnored package var rules: Rules
    @ObservationIgnored private let subtitles: TextSubtitles
    @ObservationIgnored private let make: @MainActor (URL) -> AVPlayer
    /// Where the opening seek goes.
    @ObservationIgnored private var startAt = CMTime.zero
    @ObservationIgnored private var seeked = false
    /// The opening seek landed: the clock is this stream's.
    @ObservationIgnored private var landed = false
    /// The opening seek may land `early`: set for a title that is resumed (`PlaybackClock.opensOnKeyframe`). On the Mac
    /// only. The iPhone leaves the first play to AVPlayer, whose own wait then began later: on 40 Mbit/s the picture
    /// moved after 2.0 s instead of 1.25.
    @ObservationIgnored package var opensOnKeyframe = false
    /// The first play after landing starts at once, with whatever is loaded: play() first waits until AVPlayer judges
    /// the stream will keep up, which on a stream the server is still starting took seconds (owner: slow to start).
    @ObservationIgnored private var fresh = false
    /// The player came from `preroll`, loaded past the playhead: its first play starts at once, whatever the rules,
    /// so the sound comes back without AVPlayer's own wait after a quality or track change.
    @ObservationIgnored private var prerolled: Bool
    /// Where the last seek is headed until it lands; counted, so only the last one's landing is told.
    @ObservationIgnored private var seekingTo: Double?
    @ObservationIgnored private var seeks = 0
    /// Where the last seek went, landed or not.
    @ObservationIgnored private var sought = 0.0
    /// Counts new streams: a later one (a second pick, a recovery) wins over one still loading.
    @ObservationIgnored private var replaces = 0
    @ObservationIgnored private var closed = false
    /// Counts the picks of each kind of track: one still waiting on the file gives way to a later one.
    @ObservationIgnored private var picks: [StreamKind: Int] = [:]
    /// The current item has failed. It can say so twice, by its status and by not playing to its end.
    @ObservationIgnored private var failed = false
    /// Since when on its clock a renamed film plays without its first picture, and what one would come out of
    /// (`missesPicture`).
    @ObservationIgnored private var unseen: (since: Double, output: AVPlayerItemVideoOutput?)?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var itemObservations: [NSKeyValueObservation] = []
    @ObservationIgnored private var itemNotifications: [NSObjectProtocol] = []
    /// Once a second during a wait: whether bytes still arrive, and whether enough is loaded to play on.
    @ObservationIgnored private var waitCheck: Task<Void, Never>?
    /// Once a second until the item first plays: how fast it comes in.
    @ObservationIgnored private var openingCheck: Task<Void, Never>?
    /// Waits for the server to have the stream's subtitles; over with the item they are for.
    @ObservationIgnored private var servedSubtitle: Task<Void, Never>?
    @ObservationIgnored package private(set) var servedSubtitles: Set<String> = []

    /// `make` opens each new stream `replace` asks for; tests replace it.
    package init(
        player: AVPlayer, subtitles: TextSubtitles, rules: Rules = .mac, prerolled: Bool = false,
        make: @escaping @MainActor (URL) -> AVPlayer = { AVPlayer.opening($0) }
    ) {
        (self.player, self.subtitles, self.rules, self.make) = (player, subtitles, rules, make)
        self.prerolled = prerolled
        Self.leaveTracks(to: player)
        allowExternalPlayback()
        video.backgroundColor = CGColor(gray: 0, alpha: 1)
        if rules.showsPicture { video.player = player }
    }

    /// The model picks the tracks, and AVPlayer none: by itself it turned on the subtitles a playlist marks as its default,
    /// and held the picture until the server had them (`showServedSubtitle`).
    private static func leaveTracks(to player: AVPlayer) { player.appliesMediaSelectionCriteriaAutomatically = false }

    /// Before the item is ready, so that loading begins where the film is: it began at the film's beginning, and a server
    /// that converts began there too, and then once more here.
    private static func load(_ player: AVPlayer, at time: CMTime) {
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func allowExternalPlayback() {
        if !player.airPlaysVideo {
            player.allowsExternalPlayback = false
        } else if rules.externalPlayback {
            player.allowsExternalPlayback = true
        }
    }

    package var currentTime: Double? {
        let time = player.currentTime()
        return landed && time.isNumeric ? time.seconds : nil
    }

    package var cues: [SubtitleCue] { subtitles.cues }
    package var videoSize: CGSize { subtitles.videoSize }

    /// Bits per second over the whole session's transfers.
    package var observedBitrate: Int? { Self.seen(transfers) }

    package var transferred: (bytes: Int64, seconds: Double)? {
        (transfers.reduce(0) { $0 + $1.bytes }, transfers.reduce(0) { $0 + $1.seconds })
    }

    /// The item's error, then the last of its error log: a stream that stopped midway can have only that.
    package var failure: String? {
        let event = player.currentItem?.errorLog()?.events.last
        let http = PlaybackFailure.httpStatus(logStatus: event?.errorStatusCode, comment: event?.errorComment)
        let facts = [
            player.currentItem?.error.map(PlaybackFailure.facts),
            event.map { "\($0.errorDomain) \($0.errorStatusCode)" }, http.map { "HTTP \($0)" },
        ].compactMap { $0 }
        return facts.isEmpty ? nil : facts.joined(separator: ", ")
    }

    private var transfers: [(bytes: Int64, seconds: Double)] {
        (player.currentItem?.accessLog()?.events ?? []).map { ($0.numberOfBytesTransferred, $0.transferDuration) }
    }

    /// Bits per second over the whole session's transfers; nil under 15 s of them, which is mostly the server starting.
    nonisolated package static func seen(_ events: [(bytes: Int64, seconds: Double)]) -> Int? {
        let bytes = events.reduce(0) { $0 + $1.bytes }, seconds = events.reduce(0) { $0 + $1.seconds }
        return seconds >= 15 ? Int(Double(bytes) * 8 / seconds) : nil
    }

    /// Play resumes at this rate, not at 1.
    package var rate: Float {
        get { player.defaultRate }
        set {
            player.defaultRate = newValue
            if player.timeControlStatus != .paused { player.rate = newValue }
        }
    }

    package var volume: Float {
        get { player.volume }
        set { player.volume = newValue }
    }

    package var muted: Bool {
        get { player.isMuted }
        set { player.isMuted = newValue }
    }

    package func start(at seconds: Double) {
        startAt = CMTime(seconds: seconds, preferredTimescale: rules.startScale)
        watch()
        if rules.seeksBeforeLoading {
            seekToStart()
        } else if seconds > 0 {
            // It lands once the item is ready, as before (`seekToStart`), and loading begins there already: it loaded the
            // film's beginning first, and had a server that converts begin there and then once more here.
            player.seek(to: startAt, toleranceBefore: opensOnKeyframe ? early : .zero, toleranceAfter: .zero)
        }
    }

    /// How far before its place a jump or an opening may land that needn't end at the very frame. For that one AVPlayer
    /// loads everything since the keyframe, now and then with the sound running ahead: an MP4 of 4.4 Mbit/s stood still
    /// for 1.1 s after a jump on a line of 40, and for 3.8 on one of 10. From the keyframe it was 0.8 and 1.9 s, and the
    /// Mac's opening 0.8 and 2.4 instead of 1.5 and 5.7 (2026-12-27). None for a file here, nor for a stream the server
    /// converts: a jump in one won nothing, and its opening took up to twice as long.
    private var early: CMTime {
        guard let url = (player.currentItem?.asset as? AVURLAsset)?.url, !url.isFileURL,
            url.pathExtension.lowercased() != "m3u8"
        else { return .zero }
        return CMTime(seconds: 10, preferredTimescale: 600)
    }

    private func seekToStart() {
        seeked = true
        let player = player, item = player.currentItem
        let before = opensOnKeyframe ? early : .zero
        // Only for the opening: a later stream in this player goes on at the film's frame.
        opensOnKeyframe = false
        player.seek(to: startAt, toleranceBefore: before, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.player === player, player.currentItem === item else { return }
                // A prerolled stream that ran out of time loading is not played at once: started on next to nothing it
                // would wait again, and after playing that wait counts as the link falling behind (`AutomaticKeepUp`).
                let loaded = self.prerolled && AutomaticKeepUp.wait(afterPlaying: true, ahead: self.ahead) != .starved
                // Only this stream's first landing: a later one in the same player (`replace`) opens as any other.
                self.prerolled = false
                (self.landed, self.fresh) = (true, self.rules.actsOnWaits || loaded)
                self.send(.landed)
            }
        }
    }

    package func play() {
        if fresh {
            fresh = false
            player.playImmediately(atRate: rate)
        } else {
            player.play()
        }
    }

    package func pause() {
        fresh = false
        player.pause()
    }

    package func seek(to seconds: Double) { seek(to: seconds, before: .zero) }

    package func seek(near seconds: Double) { seek(to: seconds, before: early) }

    private func seek(to seconds: Double, before: CMTime) {
        // Made while the stream opens: its opening seek is still to come, and took playback back to the old place.
        if !seeked {
            startAt = CMTime(seconds: seconds, preferredTimescale: rules.startScale)
            opensOnKeyframe = before != .zero
        }
        (seekingTo, sought) = (seconds, seconds)
        seeks += 1
        let seek = seeks
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        player.seek(to: time, toleranceBefore: before, toleranceAfter: .zero) { [weak self] _ in
            // Landed or failed, the clock is the player's again; one called off by a later seek leaves that one's hold.
            Task { @MainActor in
                guard let self, seek == self.seeks else { return }
                self.seekingTo = nil
                self.send(.jumped)
            }
        }
    }

    package func setFills(_ fills: Bool) { video.videoGravity = fills ? .resizeAspectFill : .resizeAspect }

    /// The new stream loads in a player of its own while the old one plays on, or holds its frame, and takes over once
    /// it stands at the same moment: the picture never goes black between them. One that hasn't loaded within
    /// `KeepUpOffer.stallLimit` takes over as it is, and lands (`.landed`) once it can. Returns once it has taken over.
    /// With `Rules.keepsPlayer` the item is swapped in the player instead, which plays or waits as it did, and lands.
    package func replace(
        with url: URL, at seconds: Double, while wanted: @escaping @MainActor () -> Bool = { true }
    ) async {
        replaces += 1
        if rules.keepsPlayer {
            unwatch()
            (seeked, landed, seekingTo) = (false, false, nil)
            seeks += 1
            player.replaceCurrentItem(with: AVPlayerItem(opening: url))
            allowExternalPlayback()
            start(at: seconds)
            return
        }
        let turn = replaces, old = player
        let next = make(url)
        Self.leaveTracks(to: next)
        func current() -> Bool { turn == replaces && !closed && !Task.isCancelled && wanted() }
        let at = CMTime(seconds: seconds, preferredTimescale: 10_000_000)
        let before = seeks
        // Mid-seek the old clock still says where it was: the new one goes where the seek went. A failed stream's clock
        // stands where it broke, one still opening has none, and both drop their seeks: one made from here on is the
        // new stream's.
        func here() -> CMTime {
            if failed || !landed { return seeks == before ? at : CMTime(seconds: sought, preferredTimescale: 600) }
            return seekingTo.map { CMTime(seconds: $0, preferredTimescale: 600) } ?? old.currentTime()
        }
        next.currentItem?.preferredForwardBufferDuration = rules.forwardBuffer
        let ready = await Self.loadBeside(
            next, at: here, plays: { self.landed && !self.failed && old.timeControlStatus == .playing }, while: current)
        guard current() else {
            next.replaceCurrentItem(with: nil)
            return
        }
        // Still loading, it opens where the old one is, as a first opening does.
        startAt = here()
        unwatch()
        // Paused, not emptied: the video surface keeps its frame up until the new one draws, then lets it go.
        old.pause()
        (next.defaultRate, next.volume, next.isMuted) = (old.defaultRate, old.volume, old.isMuted)
        player = next
        allowExternalPlayback()
        video.player = next
        (seeked, landed, fresh, seekingTo) = (ready, ready, ready, nil)
        seeks += 1
        watch()
        switch next.currentItem?.status {
        // Told once the caller has taken the new stream on: it then fails a stream that never began, not this one.
        case .failed: Task { @MainActor [weak self] in self?.itemFailed() }
        // Loaded, but the seek came to nothing: no news of the item comes any more to start the next (`itemChanged`).
        case .readyToPlay where !ready: seekToStart()
        default: break
        }
    }

    /// A seek waits on the server's conversion too, and for good on a server that hangs: once `waits` is false the item's
    /// are cancelled, and return. To be cancelled when they have.
    private static func endSeeks(
        of item: AVPlayerItem, once waits: @escaping @MainActor () -> Bool
    ) -> Task<Void, Never> {
        Task {
            while waits() { try? await Task.sleep(for: .milliseconds(50)) }
            if !Task.isCancelled { item.cancelPendingSeeks() }
        }
    }

    /// Loads `next` where the old stream is (`here`), and returns whether it stands there. While the old one `plays` on,
    /// this one is sent after it only once `handoverAhead` seconds have come past that place, or `limit` is over: the pick
    /// shows that much later, for a shorter silence at the cut. Sent sooner, to where nothing had come yet, AVPlayer began
    /// anew 15 s before, and a converting server's converter with it: from one twice as fast as the film a lighter stream
    /// needed 11 to 15 s, or wasn't there in time and stood still for 8 s more (macOS 27.0, 2026-12-31).
    ///
    /// One that isn't there within `stallLimit` takes over as it is, and opens as a first stream does. `wanted` turns
    /// false when a later pick replaces this one.
    private static func loadBeside(
        _ next: AVPlayer, at here: @MainActor () -> CMTime, plays: @MainActor () -> Bool,
        for limit: Duration = KeepUpOffer.stallLimit, while wanted: @escaping @MainActor () -> Bool
    ) async -> Bool {
        guard let item = next.currentItem else { return false }
        var at = here()
        load(next, at: at)
        let deadline = ContinuousClock.now + KeepUpOffer.stallLimit
        // ponytail: polled, not observed; 50 ms is under a frame's notice next to the server's start.
        func waits() -> Bool { ContinuousClock.now < deadline && wanted() && !Task.isCancelled }
        while item.status == .unknown, waits() { try? await Task.sleep(for: .milliseconds(50)) }
        guard item.status == .readyToPlay else { return false }
        let end = endSeeks(of: item, once: waits)
        defer { end.cancel() }
        let opened = ContinuousClock.now
        while waits() {
            // A channel's clocks don't compare.
            while waits(), item.duration.isNumeric, ContinuousClock.now - opened < limit {
                // Measured from where the old stream is now, which moves on: AVPlayer's own "likely to keep up" speaks
                // for the paused player's position, which the old stream is leaving behind.
                let now = here()
                let runs = plays()
                // Paused, it stands where this one loads. One that ran out of film is saved by any that has come.
                if !runs, now == at { break }
                let loaded = loaded(item)
                // Near the end there is less than that left to load.
                let enough = runs ? min(handoverAhead, (item.duration - now).seconds - 1) : 0
                let come = loaded.first { $0.contains(now.seconds) }
                if let come, come.upperBound - now.seconds >= enough { break }
                // The old stream was sought away: load from where it is. Not when it has only played past what has come:
                // this one gets there too, and sooner than anew.
                let comes = loaded.contains { $0.lowerBound...($0.upperBound + 15) ~= now.seconds }
                if abs((now - at).seconds) > handoverAhead, !comes {
                    at = now
                    load(next, at: at)
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            let place = here()
            guard waits(), await next.seek(to: place, toleranceBefore: .zero, toleranceAfter: .zero) else { break }
            // Unless the old one was sought in that moment.
            if abs((here() - place).seconds) < 1 { return true }
        }
        return false
    }

    /// The phone's new stream in a player of its own, loaded beside the old one as `replace` does on the Mac. Handed over
    /// ready, the picture changes within a frame, and its engine can play at once (`prerolled`); handed over at once, the
    /// last frame stood still while the server started converting (TestFlight build 7, 2026-12-17: "switching subtitles
    /// freezes the frame"). The whole player takes over, as on the Mac: its item handed to the one playing ended the
    /// app ("An AVPlayerItem cannot be associated with more than one instance of AVPlayer", 2026-12-19), as AVPlayer
    /// lets go of an item a moment after it is told to.
    package static func preroll(
        _ scratch: AVPlayer, at here: @MainActor () -> Double, plays: @MainActor () -> Bool = { true },
        for limit: Duration = KeepUpOffer.stallLimit, while wanted: @escaping @MainActor () -> Bool
    ) async -> AVPlayer? {
        guard let item = scratch.currentItem else { return nil }
        scratch.allowsExternalPlayback = false
        leaveTracks(to: scratch)
        _ = await loadBeside(
            scratch, at: { CMTime(seconds: here(), preferredTimescale: 600) }, plays: plays, for: limit, while: wanted)
        // One that already failed is made anew, so the engine's status watch (new values only) sees it fail.
        return item.status == .failed ? nil : scratch
    }

    /// Seconds loaded past the old stream's position before the next one takes over. Twice what a wait needs
    /// under the playhead not to count as starved (`AutomaticKeepUp.wait`), as the last seeks and the handover use
    /// some up. Not measured on a device: lower it if picks feel late, raise it if the new stream waits after the cut.
    nonisolated static let handoverAhead: Double = 4

    /// A file played as it is switches tracks in place when AVPlayer sees the same ones as the server.
    package func selectInPlace(audio: Int?, subtitle: Int?, streams: [MediaStream], changed: Set<StreamKind>) async -> Bool {
        var inPlace = true
        for type in changed.sorted(by: { $0.rawValue < $1.rawValue }) where !(await select(type, wanted: type == .audio ? audio : subtitle, streams: streams)) {
            inPlace = false
        }
        return inPlace
    }

    private func select(_ type: StreamKind, wanted: Int?, streams: [MediaStream]) async -> Bool {
        guard let item = player.currentItem else { return false }
        let pick = picks[type, default: 0] + 1
        picks[type] = pick
        let audible = type == .audio
        guard let group = try? await item.asset.loadMediaSelectionGroup(for: audible ? .audible : .legible),
            !Task.isCancelled, !closed, player.currentItem === item else { return false }
        // `closed`: let go at a handover, this engine keeps its item, and the stream that took over shares `subtitles`.
        // A later pick answers for this one: the opening's doesn't undo the person's.
        guard pick == picks[type] else { return true }
        // Nor Apple's automatic subtitles (iOS 27): they stand in the list with the file's own, which are all the server
        // counts.
        let options = audible ? group.options : group.options.filter {
            !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) && !$0.hasMediaCharacteristic(.machineGenerated)
        }
        // The app draws PGS over the picture, so no track in the file shows beside it.
        guard let wanted, audible || !PlayerPolicy.isPGS(wanted, in: streams) else {
            if group.allowsEmptySelection { show(nil, in: group, of: item) }
            return true
        }
        if audible {
            guard let index = AudioTrackMatch.audibleIndex(for: wanted, streams: streams,
                languages: options.map({ $0.extendedLanguageTag ?? $0.locale?.identifier }))
            else { return false }
            item.select(options[index], in: group)
            return true
        }
        guard let at = PlayerPolicy.subtitleOption(wanted, in: streams, optionCount: options.count) else { return false }
        let changes = item.currentMediaSelection.selectedMediaOption(in: group) != options[at]
        show(options[at], in: group, of: item)
        // The opening's own pick is an item's first, and its lines come.
        if changes, pick > 1 { readAgain(item) }
        return true
    }

    /// A subtitle picked while a film played from a server stayed away for minutes: AVPlayer doesn't go back over what
    /// it has loaded for the new track. A seek to where it is makes it, from memory: the line is there at once, for a
    /// picture that stands still for 0.13 s (macOS 27.0, 2026-12-27: without it, 3 of 4 picks brought no line in 145 s).
    /// A file on this device brings its lines by itself.
    private func readAgain(_ item: AVPlayerItem) {
        guard landed, seekingTo == nil, (item.asset as? AVURLAsset)?.url.isFileURL != true else { return }
        player.seek(to: player.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero) { _ in }
    }

    /// Deselected, a file's subtitles hand over nothing more, so lines the app holds would stay on screen. The track
    /// already showing hands its lines over once, so for that one they are kept.
    private func show(_ option: AVMediaSelectionOption?, in group: AVMediaSelectionGroup, of item: AVPlayerItem) {
        let changes = item.currentMediaSelection.selectedMediaOption(in: group) != option
        // Told Off where nothing is on, with little loaded ahead as after a change of quality, AVPlayer began anew 15 s
        // back, and a converting server's converter with it: 1.2 to 2.9 s of a picture that stood still (macOS 27.0,
        // 2026-12-31). What an item says before it is ready may be wrong for a moment, so there it is told.
        guard changes || option != nil || item.status != .readyToPlay else { return }
        item.select(option, in: group)
        // A downloaded title's own lines are the app's to look up again: paused, no tick would bring them back.
        if changes {
            subtitles.flush()
            subtitles.clockMoved()
        }
    }

    /// Served as HLS, the playlist lists every text subtitle the file has (Jellyfin 12.4) and marks the one asked for
    /// DEFAULT, which AVFoundation names `defaultOption`: shown, or none. The list's first was another track whenever
    /// the pick wasn't the file's first text subtitle.
    package func showServedSubtitle(
        _ shown: Bool, named name: String?, once ready: @escaping @MainActor () async -> Bool
    ) {
        servedSubtitle?.cancel()
        servedSubtitle = Task { [item = player.currentItem] in
            guard let item, let group = try? await item.asset.loadMediaSelectionGroup(for: .legible), !Task.isCancelled
            else { return }
            var named: [String: AVMediaSelectionOption] = [:]
            for option in group.options {
                let titles = AVMetadataItem.metadataItems(
                    from: option.commonMetadata, filteredByIdentifier: .commonIdentifierTitle)
                if let title = try? await titles.first?.load(.stringValue) { named[title] = option }
            }
            guard !Task.isCancelled else { return }
            servedSubtitles = Set(named.keys)
            if shown {
                // Lines the server draws into the picture aren't in the list, where AVPlayer puts closed captions by
                // itself. Asked for them, the server would read the whole film.
                guard let option = name == nil ? group.defaultOption : name.flatMap({ named[$0] }),
                    option.mediaType != .closedCaption
                else { return }
                // The one showing stays until then, and goes with one the server can't make.
                let has = await ready()
                if !Task.isCancelled { show(has ? option : nil, in: group, of: item) }
            } else if group.allowsEmptySelection {
                show(nil, in: group, of: item)
            }
        }
    }

    package func close() {
        letGo()
        player.replaceCurrentItem(with: nil)
    }

    /// `close()` with the last frame left up: the next stream is loaded already, and its picture takes this one's place.
    package func letGo() {
        closed = true
        onEvent = nil
        player.pause()
        unwatch()
    }

    private func send(_ event: EngineEvent) { onEvent?(event) }

    // MARK: Watching

    private func watch() {
        let interval = CMTime(value: 1, timescale: rules.ticks)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, time.isNumeric else { return }
                // Before the landing is known: a download that lands paused gets no later tick to show its line by.
                self.subtitles.clockMoved()
                guard self.landed else { return }
                if self.missesPicture(at: time.seconds) { return self.itemFailed() }
                let duration = self.player.currentItem.map(\.duration).flatMap { $0.isNumeric && $0.seconds > 0 ? $0.seconds : nil }
                self.send(.time(time.seconds, duration: duration, buffered: time.seconds + self.ahead))
            }
        }
        observations.append(
            // @Sendable: key-value changes can arrive off the main thread (see NowPlaying.artwork).
            player.observe(\.timeControlStatus, options: [.new]) { @Sendable [weak self] _, _ in
                Task { @MainActor in self?.statusChanged() }
            })
        // The reason can change during a wait that is already going.
        observations.append(
            player.observe(\.reasonForWaitingToPlay, options: [.new]) { @Sendable [weak self] _, _ in
                Task { @MainActor in self?.playThroughCaution() }
            })
        watchItem()
    }

    /// The current item's load, jumps and end.
    private func watchItem() {
        subtitles.attach(to: player.currentItem, of: player)
        servedSubtitles = []
        guard let item = player.currentItem else { return }
        (failed, picks) = (false, [:])
        unseen = (item.asset as? AVURLAsset).flatMap { RenamedFilm.at($0.url) }.map { _ in (-.infinity, nil) }
        item.preferredForwardBufferDuration = rules.forwardBuffer
        itemObservations.append(
            item.observe(\.status, options: [.new]) { @Sendable [weak self] _, _ in
                Task { @MainActor in self?.itemChanged() }
            })
        let center = NotificationCenter.default
        if rules.hearsTimeJumps {
            itemNotifications.append(
                center.addObserver(forName: AVPlayerItem.timeJumpedNotification, object: item, queue: .main) {
                    [weak self] _ in
                    // A seek of ours says so when it lands; this is anyone else's (Picture in Picture's skip buttons).
                    MainActor.assumeIsolated { if self?.seekingTo == nil { self?.send(.jumped) } }
                })
        }
        // Without it, segments the server stopped serving left a frozen frame: AVPlayer pauses and the stall timer stops.
        itemNotifications.append(
            center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.itemFailed() }
            })
        itemNotifications.append(
            center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.send(.ended) }
            })
        openingCheck = Task { [weak self] in
            var pace = OpeningPace()
            let began = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                // One that landed paused loads as much as it wants and stops: no wait, and no pace.
                guard let self, !Task.isCancelled,
                    !self.landed || self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate else { return }
                let bytes = self.transfers.reduce(0) { $0 + $1.bytes }
                if let pace = pace.pace(total: bytes, now: ContinuousClock.now - began) { self.send(.arriving(pace)) }
            }
        }
    }

    private func unwatch() {
        servedSubtitle?.cancel()
        openingCheck?.cancel()
        waitCheck?.cancel()
        waitCheck = nil
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        observations.removeAll()
        subtitles.detach()
        itemObservations.removeAll()
        itemNotifications.forEach(NotificationCenter.default.removeObserver)
        itemNotifications.removeAll()
    }

    private func itemChanged() {
        guard let item = player.currentItem else { return }
        switch item.status {
        case .readyToPlay where !seeked: seekToStart()
        case .failed: itemFailed()
        default: break
        }
        if rules.actsOnWaits { statusChanged() }
    }

    /// Three seconds of a renamed film (`RenamedFilm`) and not one picture. Apple's player says nothing of a picture it
    /// can't decode, and plays its sound alone (macOS 27).
    private func missesPicture(at time: Double) -> Bool {
        guard let (since, output) = unseen, let item = player.currentItem else { return false }
        let rate = item.tracks.first { $0.assetTrack?.mediaType == .video }?.currentVideoFrameRate ?? 0
        guard rate == 0, output?.hasNewPixelBuffer(forItemTime: player.currentTime()) != true else {
            if let output { item.remove(output) }
            unseen = nil
            return false
        }
        var waits = player.timeControlStatus == .playing
        #if os(iOS)
        // None is decoded there.
        if UIApplication.shared.applicationState == .background { waits = false }
        #endif
        // A jump starts the count anew.
        guard waits, (since...since + 3.5).contains(time) else {
            unseen?.since = time
            return false
        }
        // The rate is 0 as well while nobody sees the window, and there one still comes out of this.
        if output == nil, time - since > 1.5 {
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
            item.add(output)
            unseen?.output = output
        }
        return time - since > 3
    }

    /// Told once for an item: a model that has begun to recover from it took the second for another break.
    private func itemFailed() {
        guard !failed else { return }
        failed = true
        send(.failed)
    }

    private func statusChanged() {
        playThroughCaution()
        checkWhileWaiting()
        let state: EngineState =
            switch player.timeControlStatus {
            case .paused: .paused
            case .playing: .playing
            default: .waiting(player.reasonForWaitingToPlay?.rawValue)
            }
        send(.state(state))
    }

    /// AVPlayer waits until it judges the stream will keep up, even with plenty loaded; with this much it plays on.
    /// Apple: without that waiting, playback "will start immediately ... as long as the playback buffer is not empty".
    nonisolated package static func playsThrough(_ reason: AVPlayer.WaitingReason?, ahead: Double) -> Bool {
        reason == .toMinimizeStalls && ahead >= 10
    }

    private func playThroughCaution() {
        guard rules.actsOnWaits, landed, player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
            Self.playsThrough(player.reasonForWaitingToPlay, ahead: ahead)
        else { return }
        player.playImmediately(atRate: rate)
    }

    /// AVPlayer tells nothing while a wait goes on: the loaded end and the bytes moved, looked at once a second, say
    /// whether the link still delivers (the model's stall deadline starts over), and the play-through rule gets its
    /// chance as video piles up.
    private func checkWhileWaiting() {
        guard rules.actsOnWaits, player.timeControlStatus == .waitingToPlayAtSpecifiedRate else {
            waitCheck?.cancel()
            waitCheck = nil
            return
        }
        guard waitCheck == nil else { return }
        waitCheck = Task { [weak self] in
            var last = self?.arrived
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                self.playThroughCaution()
                let now = self.arrived
                if let last, now != last { self.send(.loading) }
                last = now
            }
        }
    }

    /// How far the playhead's range reaches, and the bytes this stream has moved: either growing is bytes arriving.
    private var arrived: (end: Double, bytes: Int64) {
        let time = player.currentTime()
        return (time.isNumeric ? time.seconds + ahead : 0, transfers.reduce(0) { $0 + $1.bytes })
    }

    /// Seconds loaded past the playhead in the range it is in.
    private var ahead: Double { Self.ahead(loaded, at: player.currentTime().seconds) }

    /// Where the loaded stretch holding `time` ends; nil when `time` isn't loaded.
    package func loadedThrough(_ time: Double) -> Double? { loaded.first { $0.contains(time) }?.upperBound }

    private var loaded: [ClosedRange<Double>] { player.currentItem.map(Self.loaded) ?? [] }

    private static func loaded(_ item: AVPlayerItem) -> [ClosedRange<Double>] {
        item.loadedTimeRanges.map(\.timeRangeValue).compactMap { range in
            range.start.isNumeric && range.end.isNumeric && range.start <= range.end
                ? range.start.seconds...range.end.seconds : nil
        }
    }

    /// Seconds loaded past `time` in the range it is in: a range further on, left by a seek back, isn't ahead.
    nonisolated package static func ahead(_ ranges: [ClosedRange<Double>], at time: Double) -> Double {
        ranges.first { $0.contains(time) }.map { $0.upperBound - time } ?? 0
    }
}

extension AVPlayer {
    /// A TV fetches AirPlay's picture itself, and can't reach this device's relay to a server (`ServerRelay`). The sound
    /// still goes there, as this device sends that.
    package var airPlaysVideo: Bool { (currentItem?.asset as? AVURLAsset).map { ServerRelay.made($0.url) } != true }

    /// With the film's index, if its page has read it (`FilmIndex`).
    public static func opening(_ url: URL) -> AVPlayer {
        AVPlayer(playerItem: AVPlayerItem(opening: url))
    }
}

extension AVPlayerItem {
    convenience init(opening url: URL) { self.init(asset: FilmIndex.film(at: url)) }
}
