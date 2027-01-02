import AVFoundation
import Foundation
import KinofinKit
import Observation
#if os(iOS)
import UIKit
#endif

/// Why a title failed or stalled, in the player's own words, for diagnosing it from the device's log.
private let playerLog = KinofinLog(category: "player")

#if canImport(VideoToolbox)
import VideoToolbox
#endif

/// One title playing on the phone. The server describes what each engine can play, and either engine reports the
/// playback position so Resume works on every device.
@MainActor @Observable public final class TouchPlayerModel: Identifiable {
    public nonisolated let id = UUID()
    public let copy: PlayableCopy
    public let item: BaseItem
    public let deviceIdiom: DeviceIdiom
    /// The show, or the film's title: the controls' first line.
    public var title: String { item.seriesName ?? item.name }
    /// "S4, E7  Don't Do Anything Rash" for an episode, or "Special 1" and its name; nil for a film.
    public var episodeLine: (code: String, name: String)? {
        guard item.type == .episode, item.parentIndexNumber != nil, item.indexNumber != nil else { return nil }
        return (Spoilers.number(item), item.name)
    }

    /// The Now Playing artwork: a film's poster; for an episode the show's backdrop, as its still could spoil it.
    public var artworkRequest: URLRequest? { artworkRequest(for: item) }

    /// Up Next's too: the next title's own, which for the same show's next episode is the same backdrop.
    package func artworkRequest(for item: BaseItem) -> URLRequest? {
        guard let ref = SystemNowPlaying.artworkReference(for: item) else { return nil }
        let client = item.serverID == copy.serverID ? client : clients[item.serverID] ?? client
        var request = URLRequest(url: ref.url(baseURL: client.baseURL))
        request.setValue(client.identity.authorization(token: client.token), forHTTPHeaderField: "Authorization")
        return request
    }

    /// What plays the title: AVPlayer or mpv, as `engineKind` says. AVPlayer's is kept across new streams, but for one
    /// that came loaded in a player of its own (`swap`).
    public private(set) var engine: (any PlaybackEngine)?
    private var avEngine: AVPlayerEngine? { engine as? AVPlayerEngine }
    /// The AVPlayer playing, for what the system builds on it: the picture's layer, Picture in Picture and AirPlay.
    public var avPlayer: AVPlayer? { avEngine?.player }
    public private(set) var engineKind: Engine = .avPlayer
    public private(set) var engineReason: String?
    public var keepsHDRInMPV: Bool { engineKind == .mpv && copy.isHDR && method != .transcode }
    private var hasEngine: Bool { engine != nil }
    private var playsInMPV: Bool { hasEngine && engineKind == .mpv }
    private var mpvUsesSourceTracks: Bool { playsInMPV && PlayerPolicy.usesSourceTracks(method) }
    private(set) var airPlayVideo = false
    /// Not from a server that only this device can ask (`AVPlayer.airPlaysVideo`).
    public var airPlaysVideo: Bool { localManifest != nil || !ServerAccess.isGuarded(client.baseURL) }
    /// Where the stream playing is fetched from (`PlaybackSession.route`).
    @ObservationIgnored private var route: URL?

    private var localNeedsMPV: Bool {
        guard let manifest = localManifest else { return false }
        return standardFailed || SavedFile(store: localStore, manifest: manifest).needsMPV(streams, audio: audioIndex)
    }
    public private(set) var time: Double = 0 { didSet { extras.follow(time) } }
    public private(set) var duration: Double
    public private(set) var buffered: Double = 0
    public private(set) var isPlaying = false {
        didSet {
            session.paused = !isPlaying
            if let live { notePlaying(live) }
        }
    }
    public private(set) var isBuffering = true
    /// The spinner over the picture, by `PlayerSpinner`: not for the moment AVPlayer waits on every resume.
    public private(set) var showsSpinner = true
    /// A new stream is being fetched and loaded beside the one that plays on (a quality pick, a track that needs
    /// another stream, recovery). The old stream is healthy, so `isBuffering` and `showsSpinner` stay false for the
    /// whole wait; without this nothing said the pick was heard. Kept apart from `isBuffering`, which would stop the
    /// new stream loading beside the old one and count as a stall.
    public private(set) var isSwitching = false
    /// Back in the app, the sound plays and the picture still isn't there: a channel's takes up to ten seconds, first
    /// an old one, then black. Said once it lasts, and no wait either. Paused, a channel has none until it plays on.
    public var lacksPicture: Bool { pictureIsLate && showsPlaying }
    private var pictureIsLate = false
    /// What the last press asked for, shown at once until AVPlayer's own status agrees (or doesn't come).
    public private(set) var intendsToPlay: Bool?
    /// Play/pause as every control draws it: the press's answer first, then the player's. Until a stream lands the
    /// player says paused, or nothing (mpv), and what the title will do counts: a press then paused nothing.
    public var showsPlaying: Bool { intendsToPlay ?? (opening ? playsOn : isPlaying) }
    /// A stream is on its way: the first, or one asked for again.
    package var opening: Bool { (!seekLanded || brokeDown) && error == nil && question == nil }
    /// Whether the picture runs, and with it the clock others show (the Lock Screen): not while a stream that broke is
    /// asked for again, though the button says that the title plays on.
    public var pictureRuns: Bool { showsPlaying && isPlaying && !isBuffering }

    /// Whether the title opened in time: it plays, or stands paused as was asked meanwhile.
    func waitUntilPlaying(until deadline: Date, while isCurrent: @MainActor () -> Bool) async -> Bool {
        await PlaybackConfirmation.wait(until: deadline, while: isCurrent) {
            !isBuffering && (isPlaying || !playsOn) ? true : nil
        } ?? false
    }
    /// A TV channel's: what is on, how far behind the broadcast it is, and its place at the server. nil for every other
    /// title.
    package let live: LivePlayback?
    public var isLive: Bool { live != nil }
    /// Chapters, scene thumbnails and picture subtitles, as they come in.
    package let extras: PlayerExtras
    public var chapters: [(start: Double, name: String)] { extras.chapters }
    public var currentChapter: Int? { extras.currentChapter }
    public var chapterStarts: [Double] { extras.chapterStarts }
    public private(set) var subtitleIndex: Int?
    public private(set) var audioIndex: Int?
    public private(set) var streams: [MediaStream] = []
    /// Shown late (positive) or early, per show.
    public private(set) var subtitleOffset: Double
    public private(set) var audioOffset: Double
    public private(set) var fills: Bool
    /// The text subtitles AVPlayer hands over, and a downloaded file's own: always drawn here, so they move up over the
    /// controls, except in Picture in Picture and over AirPlay.
    package let subtitles = TextSubtitles(scale: SubtitleStyle.touchScale)
    /// The text subtitle lines due now, when the app draws them, whichever player has the title.
    public var cues: [SubtitleCue] { engine?.cues ?? [] }
    /// The picture's own size, for placing subtitles on it.
    public var videoSize: CGSize { engine?.videoSize ?? .zero }
    /// Skips, Up Next, Still Watching and the sleep timer.
    package let session: PlaybackSession
    public var offer: SegmentAction? { session.offer }
    public var skipLeft: Double? { session.skipLeft }
    public var skipped: MediaSegment.Kind? { session.skipped }
    /// A double tap's run, for the quiet hint.
    public private(set) var run: SeekRun?
    /// Touch and hold: playing at `PlayerGestures.holdRate` until it lifts.
    public private(set) var holding = false
    public private(set) var error: String?
    /// Played to the end; the player closes.
    public private(set) var ended = false
    /// The timeline is held: the Skip Recap countdown waits, and reports wait for where it lands.
    public var scrubbing = false { didSet { updateSubtitleLayout() } }
    /// The active engine draws subtitles in Picture in Picture.
    public var pictureInPicture = false {
        didSet {
            pictureMoved()
            if !pictureInPicture, wifiWaits { Task { await networkChanged(onCellular: false) } }
        }
    }
    /// The boolean requests audio session activation before publishing Now Playing.
    @ObservationIgnored public var onNowPlayingChange: ((Bool) -> Void)?
    /// Apple's player for the stream about to open, to be shown at once.
    @ObservationIgnored public var onPlayer: ((AVPlayer) -> Void)?
    /// An mpv layer about to draw before it is on screen, to be given the screen's size: its first picture is drawn at the
    /// size the layer has by then, and stood small in a corner.
    @ObservationIgnored public var onWarmUp: ((CALayer) -> Void)?

    public var localManifest: DownloadManifest?
    public var allowsSubtitleSearch: Bool { localManifest == nil }
    public var allowsQualityChange: Bool { localManifest == nil }
    public func offersPictureInPicture(supported: Bool) -> Bool { supported && !keepsHDRInMPV }

    @discardableResult public func skipInPictureInPicture(by interval: CMTime) -> Bool {
        guard !isLive else { return false }
        guard playsInMPV, !stopped, let offset = PictureInPicturePlayback.skipOffset(interval, step: prefs.seekStep),
            PlaybackClock.seekTarget(time + offset, duration: duration) != time else { return false }
        seek(by: offset)
        return true
    }
    public var localStore = DownloadStore()
    @ObservationIgnored weak var localDownloads: TouchDownloads?
    @ObservationIgnored public var closed: ((Int64, Int64, Int64?) async -> Void)?
    @ObservationIgnored private var client: JellyfinClient
    @ObservationIgnored private let startPosition: PlaybackStart
    @ObservationIgnored private let prefs: Preferences
    @ObservationIgnored private let makePlayer: @MainActor (URL) -> AVPlayer
    @ObservationIgnored private let makeMPV: (@MainActor (MPVMedia) -> any PlaybackEngine)?
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var startTicks: Int64 = 0
    package let reporter: PlaybackReporter
    public private(set) var method: PlayMethod?
    @ObservationIgnored private var limit: Int?
    private var streamBitrate: Int?
    private var seekLanded = false
    @ObservationIgnored private var seekingTo: Double?
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var progress: Task<Void, Never>?
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var runEnd: Task<Void, Never>?
    @ObservationIgnored private var wasPlaying = false
    @ObservationIgnored private var stalls: [ContinuousClock.Instant] = []
    @ObservationIgnored private var seekedAt: ContinuousClock.Instant?
    @ObservationIgnored private var slow: Task<Void, Never>?
    @ObservationIgnored private var stepDown: Task<Void, Never>?
    @ObservationIgnored private var choseQuality = false
    @ObservationIgnored private var speedBeforeHold: Float = 1
    @ObservationIgnored private var spinnerDelay: Task<Void, Never>?
    @ObservationIgnored private var pictureWait: Task<Void, Never>?
    @ObservationIgnored private var intentEnd: Task<Void, Never>?
    public private(set) var speed: Float = 1

    public init(
        copy: PlayableCopy, item: BaseItem, client: JellyfinClient, start: PlaybackStart, prefs: Preferences = .shared,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        makePlayer: @escaping @MainActor (URL) -> AVPlayer = { AVPlayer.opening($0) },
        makeMPV: (@MainActor (MPVMedia) -> any PlaybackEngine)? = Engines.mpv, deviceIdiom: DeviceIdiom? = nil,
        now: @escaping () -> Date = { .now }
    ) {
        (self.copy, self.item, self.client, self.startPosition, self.prefs) = (copy, item, client, start, prefs)
        (self.sleep, self.makePlayer, self.makeMPV) = (sleep, makePlayer, makeMPV)
        noticeTimer = PlayerNoticeTimer(sleep: sleep)
        session = PlaybackSession(prefs: prefs, now: now, sleep: sleep)
        live =
            item.type == .channel
            ? LivePlayback(channel: item, serverID: copy.serverID, client: client, now: now, sleep: sleep) : nil
        extras = PlayerExtras(client: client, copy: copy, subtitles: subtitles)
        reporter = PlaybackReporter(client: client, copy: copy, item: item, session: session, defaults: prefs.defaults)
        #if os(iOS)
        self.deviceIdiom = deviceIdiom ?? .current
        #else
        self.deviceIdiom = deviceIdiom ?? .phone
        #endif
        let length = item.type == .channel ? 0 : item.runTimeTicks ?? copy.source.runTimeTicks ?? 0
        duration = Double(length) / Double(PlaybackClock.tick)
        let key = SubtitleSync.key(serverID: copy.serverID, seriesID: item.seriesID, itemID: copy.itemID)
        let changes = PlayerMemory(preferences: prefs).changes(for: key)
        subtitleOffset = changes.subtitleOffset
        audioOffset = changes.audioOffset
        speed = item.type == .channel ? 1 : changes.speed
        fills = changes.fills
        subtitles.offset = subtitleOffset
        subtitles.style = prefs.subtitleStyle
        reporter.state = { [weak self] in
            guard let self else { return nil }
            // As the button says: Play and Pause on another device are one toggle, and that goes by the button.
            return .init(
                position: reportPosition, playing: showsPlaying, volume: volume, muted: muted,
                tracks: TrackChoice(audio: audioIndex, subtitle: subtitleIndex))
        }
        extras.pgsTrack = { [weak self] in
            guard let self, engineKind == .avPlayer, !airPlayVideo, isPGS(subtitleIndex) else { return nil }
            return PlayerPolicy.track(subtitleIndex, type: .subtitle, in: streams)
        }
        extras.text = { [weak self] in
            guard let self, engineKind == .avPlayer, !airPlayVideo, localManifest == nil,
                PlayerPolicy.usesSourceTracks(method)
            else { return nil }
            return extras.drawn(subtitleIndex, in: streams)
        }
        extras.pgsFailed = { [weak self] in self?.subtitleUnavailable() }
        // A channel's clock starts anew with each stream, so a stop is always at the same place (`StreamOutage`).
        session.position = { [weak self] in
            guard let self, !isLive else { return (0, 0) }
            return (time, duration)
        }
        session.next = { [weak self] in self?.nextEpisode }
        session.isEpisode = item.type == .episode
        session.seek = { [weak self] in self?.seekOnEngine(to: $0) }
        session.pause = { [weak self] in
            guard let self else { return }
            self.endIntent()
            self.engine?.pause()
            self.isPlaying = false
        }
        session.applyVolume = { [weak self] in self?.writeVolume() }
        session.onRefused = { [weak self] in self?.streamRefused() }
        session.onPlayNext = { [weak self] in self?.playEpisode?($0, $1, $2) }
        // Known before anything is asked of the server: the timeline never draws 0:00 on a resume while `start()`
        // waits on the network check.
        startTicks = PlaybackClock.startTicks(start, rewind: prefs.resumeRewind)
        time = Double(startTicks) / Double(PlaybackClock.tick)
        live?.tooLong = { [weak self] in self?.noPictureInTime() }
        live?.onProgram = { [weak self] in self?.onNowPlayingChange?(false) }
        #if os(iOS)
        live?.hidden = { UIApplication.shared.applicationState == .background }
        #endif
    }

    #if DEBUG
    /// Test fixture state without opening a title.
    public func freeze(
        time: Double, duration: Double, buffered: Double, chapters: [(Double, String)], playing: Bool,
        offer: SegmentAction? = nil, skipLeft: Double? = nil, skipped: MediaSegment.Kind? = nil,
        run: SeekRun? = nil, holding: Bool = false, stops: Bool = true
    ) {
        (self.time, self.duration, self.buffered, isPlaying, isBuffering) = (time, duration, buffered, playing, false)
        showsSpinner = false
        extras.chapters = chapters.map { (start: $0.0, name: $0.1) }
        (self.run, self.holding) = (run, holding)
        session.freezeOffers(offer: offer, left: skipLeft, skipped: skipped)
        stopped = stops
    }
    #endif

    /// The Lock Screen's Next waits for them.
    public private(set) var episodes: [BaseItem] = [] { didSet { onNowPlayingChange?(false) } }
    public private(set) var episodesLoading = false
    public private(set) var episodesFailed = false
    /// A download's `episodes` are the show's, as its server lists them, not only the downloaded ones.
    @ObservationIgnored private(set) var knowsShow = false
    public var upNext: BaseItem? { session.upNext }
    public var countingDown: Bool { session.countingDown }
    public var countdownDeadline: Date? { session.countdownDeadline }
    public var asksStillWatching: Bool { session.asksStillWatching }
    public var panelOpen = false
    public private(set) var question: String?
    public var confirmPlaybackTitle: String { pendingSDR?.kind == .mpv ? PlayerPolicy.playAnyway : "Play in SDR" }
    public var notice: String? { noticeTimer.text }
    public var noticeRevision: Int { noticeTimer.revision }
    private let noticeTimer: PlayerNoticeTimer
    public private(set) var pickedQuality: Quality?
    var manualQuality: Quality? { choseQuality ? pickedQuality : nil }
    /// The opening quality is reused when the same stream needs to be reopened.
    private var streamQuality: Quality?
    /// The phone is on cellular, and Settings has a quality of its own for that.
    private var cellularQuality = false
    /// The phone is back on Wi-Fi, and its quality waits for Picture in Picture to close.
    @ObservationIgnored private var wifiWaits = false
    @ObservationIgnored var serverSpeed: ServerSpeed?
    var automaticBitrateLimit: Int?
    public var quality: Quality {
        guard localManifest == nil else { return .original }
        return PlayerPolicy.quality(configured: streamQuality ?? prefs.quality, picked: pickedQuality, automatic: automaticBitrateLimit)
    }
    /// The Quality menu's checked row, and Playback Info's: what plays, so a start made lighter for the connection isn't
    /// checked as Original.
    package var checkedQuality: Quality {
        guard copy.source.supportsTranscoding else { return .original }
        if fitsLink { return limit.map(Quality.limit) ?? quality }
        // As on the Mac: a limit in Settings caps only a conversion, so with none the file plays as it is.
        if pickedQuality == nil, limit == nil, case .limit = quality { return .original }
        return quality
    }
    package var qualityRows: [QualityRow] {
        QualityRow.rows(
            bitrate: streamBitrate ?? copy.source.bitrate, hdr: copy.isHDR, converts: copy.source.supportsTranscoding,
            current: checkedQuality)
    }
    private var forcedQualityLimit: Int? {
        PlayerPolicy.forcedLimit(quality: quality, picked: pickedQuality, automatic: automaticBitrateLimit,
            cellular: cellularQuality, bitrate: streamBitrate ?? copy.source.bitrate)
    }
    /// The film weighs more than Settings lets cellular carry, whatever the speed test read.
    private var overCellularLimit: Bool {
        PlayerPolicy.forcedLimit(
            quality: streamQuality ?? prefs.quality, picked: nil, automatic: nil, cellular: cellularQuality,
            bitrate: streamBitrate ?? copy.source.bitrate) != nil
    }
    public var countdownSeconds: Int { prefs.countdown }
    public var reasons: [String] = []
    /// The text subtitle the stream was asked for with.
    private var listedSubtitle: Int?
    @ObservationIgnored public var playEpisode: ((_ episode: BaseItem, _ fromStart: Bool, _ unattended: Int) -> Void)?
    /// Another copy plays instead: the copy, where to start, why (the notice's words), and the audio and subtitles
    /// picked here, found on that copy's file (as `requestedTracks`).
    @ObservationIgnored public var fallback: ((PlayableCopy, Int64, String, (audio: Int?, subtitle: Int?)) -> Void)?
    /// Playing through a playlist: what follows, in order. Up Next and Next follow it, not the show's order, and an
    /// empty queue has nothing after it. Nil: a show's next episode follows.
    public var queue: [BaseItem]?
    /// Every server's: a collection's queue goes from one to another.
    @ObservationIgnored var clients: [String: JellyfinClient] = [:]
    @ObservationIgnored private var handedOff = false
    @ObservationIgnored public var scrobble: @MainActor (TraktScrobble.Action, Double) -> Void = { _, _ in }
    public var alternatives: [PlayableCopy] = []
    @ObservationIgnored private var starting = false
    /// Whether the next stream to land plays: what was last asked for, so a press while one loads is kept.
    @ObservationIgnored private var resumesAfterSwap = true
    /// Whether the title plays on in another player. A stream that broke says nothing of a pause.
    var playsOn: Bool { !session.asleep && (seekLanded && !brokeDown ? showsPlaying : intendsToPlay ?? resumesAfterSwap) }
    /// A new stream is loading beside the one playing (`preroll`).
    @ObservationIgnored private var swapping = false
    /// The stream playing failed or ended early. It reads as paused then: only a press says whether to play on.
    private var brokeDown: Bool {
        get { session.broken }
        set { session.broken = newValue }
    }
    /// The stream was loaded before it took over: no spinner for the moment it takes to start.
    @ObservationIgnored private var openedWarm = false
    private var pendingSDR: Opened?
    private var acceptedSDR = false
    @ObservationIgnored private var trackChanges = PlayerPolicy.TrackChange()
    /// The quality of the stream playing, and whether a person chose it, while another is asked for.
    @ObservationIgnored private var previousQuality: (picked: Quality?, chosen: Bool)?
    /// What the file itself played under until a conversion was asked for in its place: that one hasn't played yet.
    @ObservationIgnored private var fileQuality: (picked: Quality?, chosen: Bool, standardFailed: Bool)?
    private var reloadGeneration = 0
    /// The stream stopped, and is being asked for again.
    public var recovering: Bool { session.recovering && error == nil }
    private var hasSteadySample = false
    private var movedAt: (bytes: Int64, seconds: Double)?
    /// The network the stream was opened on, by the speed test's name for it. nil once the phone has left it.
    private var openedOn: String?
    /// The speed test gave way to the film (`begin`). The next film that goes by it makes its own.
    @ObservationIgnored private var untested = false
    /// The last minute's steady ticks: what a stall's step down fits to, as on the Mac.
    @ObservationIgnored private var gauge = LinkGauge()
    @ObservationIgnored private var roomy = RoomyLink()
    /// The original back on offer after the quality was lowered, as on the Mac.
    package private(set) var keepUp: KeepUpOffer?
    package func closeOffer() { keepUp = nil }

    // MARK: Opening

    @ObservationIgnored public var requestedTracks: (audio: Int?, subtitle: Int?) = (nil, nil)
    @ObservationIgnored private var audioChange: Task<Void, Never>?

    public func start() async {
        // Left as it opened, a channel waits for Play, not for its screen to come back.
        guard engine == nil, !stopped, !starting, !isLeft else { return }
        starting = true
        if isLive { openingStream = false }
        let generation = reloadGeneration
        // Left meanwhile, a channel may be on its way again by now: that start is another one's.
        func isMine() -> Bool { !isLive || generation == reloadGeneration }
        defer { if isMine() { starting = false } }
        guard await prepare(), isMine() else { return }
        // On its way already: sooner there than anything begun now.
        await onItsWay?.value
        guard !stopped, !Task.isCancelled else { return }
        let ready = takeReady()
        let result =
            if let ready { Result<Opened, any Error>.success(ready.opened) } else { await open(at: startTicks) }
        guard !stopped, !Task.isCancelled, isMine() else {
            ready?.close()
            return
        }
        guard case .success(let opened) = result else { showOpenError(result); return }
        guard clearsHDR(opened) else {
            ready?.close()
            return
        }
        await playOpened(opened, ready)
    }

    /// What it opens with, as things are now: the quality, the tracks and the place. False once it is closed.
    private func prepare() async -> Bool {
        #if os(iOS)
        if localManifest == nil {
            let onCellular = if prefs.cellularQuality != nil { await isOnCellularNetwork() } else { false }
            guard !stopped, !Task.isCancelled else { return false }
            useQuality(onCellular: onCellular)
        }
        #endif
        streams = copy.source.mediaStreams
        let tracks = prefs.tracks(forShow: syncKey)
        let choice = PlayerPolicy.tracks(streams, prefs: tracks, audioDescription: prefs.preferAudioDescription, requested: requestedTracks)
        (audioIndex, subtitleIndex) = (choice.audio, choice.subtitle)
        startTicks = PlaybackClock.startTicks(startPosition, rewind: prefs.resumeRewind)
        time = Double(startTicks) / Double(PlaybackClock.tick)
        return true
    }

    // MARK: Opened ahead

    var leavesLineFree: Bool {
        PlayerPolicy.leavesLineFree(at: time, duration: duration, buffered: buffered, waits: isBuffering)
    }

    /// The title open and paused in a player nobody sees, and what it was opened with.
    private struct Ready {
        let opened: Opened
        let audio: Int?, subtitle: Int?, quality: Quality, limit: Int?, ticks: Int64
        var player: AVPlayer?
        var engine: (any PlaybackEngine)?
        /// How far mpv has come. Still loading after `stallLimit`, it takes over as it is and goes on from there.
        var state = WarmUp.ready

        @MainActor func close() {
            player?.replaceCurrentItem(with: nil)
            engine?.close()
        }
    }
    @ObservationIgnored private var ready: Ready?
    /// While it is being opened ahead.
    @ObservationIgnored private var onItsWay: Task<Void, Never>?
    /// Its Play has come: it is opened to the end whatever it was opened for.
    @ObservationIgnored var isTaken = false

    /// Opens the title out of sight, for `start()` to take over: while `last` shows its credits, or while the title's page
    /// stands open (`last` is nil, and `fit` gives the picture its size). Opened only then, the picture was two seconds away
    /// at 60 ms and thirteen at 400. Only a file that plays as it is, so that no server converts for somebody who doesn't
    /// watch it, and nothing the person would be asked about first. False: it opens as ever.
    func openAhead(
        beside last: TouchPlayerModel?, fit: ((CALayer) -> Void)? = nil, while wanted: @escaping @MainActor () -> Bool
    ) async -> Bool {
        guard engine == nil, ready == nil, onItsWay == nil, !starting, localManifest == nil, !isLive
        else { return false }
        // Of its own: whoever asked may go, and Play still wants it.
        let work = Task {
            await openOutOfSight(beside: last, fit: last?.onWarmUp ?? fit) { [weak self] in
                self?.isTaken == true || wanted()
            }
        }
        onItsWay = work
        await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            Task { @MainActor [weak self] in if self?.isTaken == false { work.cancel() } }
        }
        onItsWay = nil
        return ready != nil
    }

    private func openOutOfSight(
        beside last: TouchPlayerModel?, fit: ((CALayer) -> Void)?, while wanted: @escaping @MainActor () -> Bool
    ) async {
        guard await prepare(), wanted(), case .success(let opened) = await open(at: startTicks), !stopped, wanted(),
            opened.decision.method == .directPlay, !(copy.isHDR && opened.kind == .mpv),
            // Apple's player takes all the line gives, whatever it is told: 123 MB in fifteen seconds of a page. Only the
            // card's episode, which is as good as watched, is worth that.
            last != nil || opened.kind == .mpv
        else { return }
        let at = time
        var ready = Ready(
            opened: opened, audio: audioIndex, subtitle: subtitleIndex, quality: quality, limit: forcedQualityLimit,
            ticks: startTicks)
        if opened.kind == .avPlayer {
            let player = makePlayer(opened.decision.url)
            // As little as mpv (`makeEngine`), until its engine sets what it holds.
            player.currentItem?.preferredForwardBufferDuration = 6
            // Play may come any moment, and takes it as it is by then.
            ready.player = await AVPlayerEngine.preroll(
                player, at: { at }, for: .seconds(AVPlayerEngine.handoverAhead), while: wanted)
        } else if let engine = makeEngine(opened, ahead: true) {
            ready.engine = engine
            fit?(engine.layer)
            ready.state = await engine.warmUp(at: { at }, while: wanted, sleep: sleep)
            engine.onEvent = { [weak self] in
                switch $0 {
                case .landed, .jumped: self?.ready?.state = .ready
                case .failed: self?.ready?.state = .failed
                default: break
                }
            }
        }
        guard !stopped, wanted(), ready.state != .failed, ready.player != nil || ready.engine != nil
        else { return ready.close() }
        self.ready = ready
    }

    /// Whether this is the title `play` is about to open, from the same file at the same place.
    func opens(_ copy: PlayableCopy, at start: PlaybackStart, on client: JellyfinClient) -> Bool {
        (ready != nil || onItsWay != nil) && self.copy == copy && startPosition == start
            && self.client.baseURL == client.baseURL
            && self.client.token == client.token
    }

    /// What was opened ahead, while it is still what would be opened now: other tracks, another quality or place, or a
    /// connection lost since, and it opens as ever. The limit too: the same one for both networks holds for more on cellular.
    private func takeReady() -> Ready? {
        guard let ready else { return nil }
        self.ready = nil
        var fits =
            !airPlayVideo && ready.state != .failed && ready.player?.currentItem?.status != .failed && ready.audio == audioIndex
            && ready.subtitle == subtitleIndex && ready.quality == quality && ready.limit == forcedQualityLimit
            && ready.ticks == startTicks
        #if os(iOS)
        // In the background iOS refuses the drawing: a player made there comes without its picture (`makeEngine`).
        if UIApplication.shared.applicationState == .background { fits = false }
        #endif
        if !fits { ready.close() }
        return fits ? ready : nil
    }

    private func playOpened(_ opened: Opened, _ ready: Ready? = nil) async {
        begin(opened)
        let warm = ready.flatMap { ready in ready.engine.map { ($0, ready.state) } }
        guard install(opened, loaded: ready?.player, warm: warm) else { return }
        requestedTracks = (nil, nil)
        loadExtras()
        await startReports()
    }

    /// mpv for the stream, set as playback is; not started. `ahead`: it loads some seconds of film, not all it has room
    /// for, until it plays.
    private func makeEngine(_ opened: Opened, ahead: Bool = false, warmsUp: Bool = false) -> (any PlaybackEngine)? {
        guard let make = makeMPV else { return nil }
        let streams = opened.source.mediaStreams.isEmpty ? streams : opened.source.mediaStreams
        var sidecars: [Int: URL] = [:]
        if let manifest = localManifest {
            sidecars = SavedFile(store: localStore, manifest: manifest).sidecars
        } else {
            sidecars = PlaybackDecision.sidecars(
                streams, picked: subtitleIndex, method: opened.decision.method, baseURL: opened.route)
        }
        var media = MPVMedia(
            url: opened.decision.url, sidecars: sidecars, itemID: copy.itemID, isMP4: opened.source.isMP4)
        if ahead { media.opensAhead(of: opened.source) }
        // Closed again beside the film that plays, it would take that one's sound along.
        if warmsUp { media.opensSilently = true }
        media.isLive = isLive
        if PlayerPolicy.usesSourceTracks(opened.decision.method) { media.picked = (audioIndex, subtitleIndex, streams) }
        media.takeSegments(from: client, of: opened.source) { [weak session] in session?.refuse($0) }
        // One that takes over from another goes on at its frame. Warming up beside it, it seeks there once it has
        // opened, so everything from the keyframe to the place it opens at was loaded for a landing nobody sees.
        media.onKeyframe =
            warmsUp
            || engine == nil
                && PlaybackClock.opensOnKeyframe(startPosition, at: startTicks, rewind: prefs.resumeRewind)
        let engine = make(media)
        applySettings(to: engine)
        #if os(iOS)
        // The next episode, or a reload, opened in the background: no notification follows, so it starts without
        // its picture. The surface brings the picture back.
        if UIApplication.shared.applicationState == .background {
            (engine as? any SampleBufferPlaybackEngine)?.setPictureShown(false)
        }
        #endif
        return engine
    }

    /// How it sounds and how its lines look: on a new engine, and again as one loaded beside another takes over, since
    /// what was changed meanwhile went only to the one playing.
    private func applySettings(to engine: any PlaybackEngine) {
        engine.volume = effectiveVolume
        #if os(iOS)
        engine.setNightAudio(prefs.nightAudio)
        engine.setVolumeBoost(prefs.volumeBoost)
        #endif
        engine.setSubtitleStyle(prefs.subtitleStyle ?? .system())
        engine.setDelays(audio: audioOffset, subtitle: subtitleOffset)
    }

    /// `loaded`, `warm`: the stream's player, loaded already beside the one it replaces.
    @discardableResult private func install(_ opened: Opened, loaded: AVPlayer? = nil, warm: (any PlaybackEngine, WarmUp)? = nil) -> Bool {
        let seconds = Double(startTicks) / Double(PlaybackClock.tick)
        if opened.kind == .mpv {
            guard let engine = warm?.0 ?? makeEngine(opened) else { error = Self.cannotPlay; return false }
            self.engine = engine
            if warm != nil { applySettings(to: engine) }
            updateSubtitleLayout()
            engine.onEvent = { [weak self] in self?.handle($0) }
            loadPGS()
            switch warm?.1 {
            case .ready: handle(.landed)
            case .loading:
                engine.catchUp { [weak self] in self?.time ?? seconds }
                // Refused meanwhile, it isn't asked for again, and nobody would say so: its time begins now.
                if session.refused == opened.decision.url { session.refuse(opened.decision.url) }
            // Asked for again in the open, where its failure is handled.
            case .failed, nil: engine.start(at: seconds)
            }
            // A film's opening is mpv's own to give up on. A channel without a picture is AVPlayer's to try.
            if isLive { watchOpening() }
        } else {
            if loaded == nil { beginStream(opened, at: seconds) }
            let player = loaded ?? makePlayer(opened.decision.url)
            let engine = AVPlayerEngine(player: player, subtitles: subtitles, rules: .touch, prerolled: loaded != nil)
            self.engine = engine
            engine.volume = effectiveVolume
            engine.onEvent = { [weak self] in self?.handle($0) }
            loadPGS()
            // On screen first, then sought: a player given its picture layer later shows nothing new until the video's
            // next whole frame, a second or more away.
            onPlayer?(engine.player)
            engine.start(at: seconds)
        }
        return true
    }

    /// Not for AirPlay, where the TV asks the server itself.
    private func beginStream(_ opened: Opened, at seconds: Double) {
        guard !airPlayVideo else { return }
        session.begin(opened.decision.url, at: seconds, of: opened.source, from: client)
    }

    private func startReports() async {
        await reporter.announce()
        guard !stopped else { return }
        progress = Task { [weak self, sleep] in
            while !Task.isCancelled {
                do { try await sleep(PlayerPolicy.progressInterval) } catch { return }
                self?.noteRate()
                self?.beat()
                await self?.reporter.progress(regular: true)
            }
        }
    }

    private var lastMPVLoading: ContinuousClock.Instant?

    /// AVPlayer and mpv say the same things, but each is answered by rules of its own: their waits, what their landing
    /// means and how they fail differ.
    private func handle(_ event: EngineEvent) {
        // A channel's engine stays for its last picture once it was let go. What it says then is no news, but for AVPlayer
        // playing: somebody pressed Play outside the app (the TV's remote), and it has nothing to play on from.
        guard !stopped, live?.isLetGo != true else {
            if isLeft, engineKind == .avPlayer, case .state(let state) = event, state != .paused {
                engine?.pause()
                goLive()
            }
            return
        }
        switch event {
        case .time(let seconds, let duration, let buffered):
            if let duration { updateDuration(duration) }
            self.buffered = buffered
            tick(seconds)
        case .state(let state): if engineKind == .mpv { mpvStateChanged(state) } else { stateChanged(state) }
        case .landed:
            if engineKind == .mpv { mpvLanded() } else { landed() }
            // As when it turns lighter mid-film: unsaid, a film only looked worse than usual (owner, 2026-12-23).
            // Once: another audio track opens the same stream again.
            if fitsLink, !toldOfLink {
                toldOfLink = true
                showNotice(Self.lowered, for: .seconds(5))
            }
        case .jumped:
            seekingTo = nil
            if engineKind == .mpv {
                if let landed = engine?.currentTime, landed.isFinite { time = landed }
                isBuffering = false
                spin(.hidden)
            } else {
                updateBuffering()
            }
            onNowPlayingChange?(engineKind == .mpv)
            Task { await reporter.progress() }
        #if os(iOS)
        case .audioReconfigured: onNowPlayingChange?(true)
        #endif
        case .ended: reachedEnd()
        case .failed: if engineKind == .mpv { mpvFailed() } else { fail(openingAV: !standardStarted) }
        case .loading: lastMPVLoading = .now
        case .arriving(let pace): if seekLanded ? isPlaying : resumesAfterSwap { fellBehind(opening: pace) }
        case .picture(let isUp): wait(forPicture: !isUp)
        }
    }

    private func mpvStateChanged(_ state: EngineState) {
        let waiting: Bool
        switch state {
        case .playing: isPlaying = !session.asleep; waiting = false
        case .paused: isPlaying = false; waiting = false
        case .waiting: waiting = true
        }
        isBuffering = !seekLanded || waiting || seekingTo != nil
        if seekLanded, !waiting, intendsToPlay == isPlaying { endIntent() }
        if seekLanded, waiting != stalling {
            stalling = waiting
            noteStall(waiting ? AutomaticKeepUp.wait(afterPlaying: true, ahead: buffered - time) : nil)
        }
        spin(PlayerSpinner.decide(waiting: isBuffering, opening: !seekLanded, seeking: seekingTo != nil, at: time,
            loadedThrough: buffered > time ? buffered : nil))
        reportPlaying(isPlaying, waiting: waiting)
        onNowPlayingChange?(seekLanded && state == .playing)
    }

    private func mpvLanded() {
        guard let engine else { return }
        seekLanded = true; seekingTo = nil
        plays()
        isPlaying = session.canResume() && resumesAfterSwap; isBuffering = false
        spin(.hidden)
        onNowPlayingChange?(true)
        engine.rate = holding ? PlayerGestures.holdRate : speed
        if let live {
            slow?.cancel()
            live.landed()
        }
        Task {
            guard !stopped, self.engine === engine else { return }
            var shown = true
            if mpvUsesSourceTracks, !isLive {
                let selected = audioChange != nil
                    ? true : await engine.selectInPlace(audio: audioIndex, subtitle: nil, streams: streams, changed: [.audio])
                if !selected, self.engine === engine { showNotice(AudioTrackMatch.unavailable, for: .seconds(5)) }
                shown = await engine.selectInPlace(audio: audioIndex, subtitle: subtitleIndex, streams: streams, changed: [.subtitle])
            } else {
                // Its text tracks are files of their own; any other is in the picture.
                shown = PlayerPolicy.track(subtitleIndex, type: .subtitle, in: streams).flatMap(PlaybackDecision.textFormat) == nil
            }
            guard !stopped, self.engine === engine else { return }
            if session.canResume(), intendsToPlay ?? resumesAfterSwap { engine.play() }
            // Not in the stream: asked of the server.
            if !shown { showSubtitle(replacing: subtitleIndex) }
            await reporter.progress()
        }
    }

    private func mpvFailed() {
        if let live { return channelFailed(live) }
        // A stream loading beside this one takes over.
        if swapping { brokeDown = true; return }
        if current?.decision.url == session.refused {
            brokeDown = true
            if goesBack() { return }
        }
        if localNeedsMPV || (localManifest != nil && avoidMPV) {
            reporter.noteFailed(engine?.failure, limit: limit)
            error = Self.downloadFailed
        } else if !avoidMPV, !standardFailed {
            // A passing mpv fault doesn't cost the show mpv on the next play.
            (avoidMPV, brokeDown) = (true, true)
            // An error is in the shared report: why, and never which title.
            playerLog.error("\(self.engine?.failure ?? "mpv gave no error", privacy: .public); reopening with AVPlayer")
            Task { await reload() }
        } else { fail() }
    }

    private static let cannotPlay = "This title can’t play on this device."
    package static let limited = "Using the playback quality limit."
    private static let fitted = "Converted to fit this connection"
    package static let lowered = "Lowered quality for a slow connection"
    /// The stream is lighter than the original because of what the connection tested at.
    @ObservationIgnored private var fitsLink = false
    @ObservationIgnored private var toldOfLink = false
    private static let downloadFailed = PlaybackFailure.download

    private struct Opened {
        let info: PlaybackInfo
        var source: MediaSource
        var decision: PlaybackDecision
        let limit: Int?
        let kind: Engine
        /// What the player fetches it all from (`PlaybackSession.route`).
        let route: URL
        var limitedByServer = false
        /// Lighter than the original because of what the connection tested at.
        var fitsLink = false
        /// The film comes under another name, through this device (`RenamedFilm`).
        var renamed: RenamedFilm?
        var reason: String
    }

    private enum OpeningError: Error { case unavailable }

    private func showOpenError(_ result: Result<Opened, any Error>) {
        guard case .failure(let failure) = result else { return }
        if isLive {
            var words: String? = PlaybackFailure.opening(failure, server: copy.serverName, at: client.baseURL)
            if case JellyfinError.server = failure { words = nil }
            return endChannel(PlaybackFailure.facts(failure), saying: words)
        }
        if failOver() { return }
        reporter.noteFailed(
            failure is OpeningError ? PlaybackFailure.noStream : PlaybackFailure.facts(failure), limit: forcedQualityLimit)
        // A server that may not convert has only the file, which is over the limit.
        if failure is OpeningError, pickedQuality == nil, overCellularLimit {
            error = "\(copy.serverName) can’t lower this title’s quality to your limit. Change Quality on Cellular in Settings › Playback."
            return
        }
        error =
            failure is OpeningError && !cantConvert
            ? Self.cannotPlay
            : PlaybackFailure.opening(failure, server: copy.serverName, at: client.baseURL)
    }

    private func open(at ticks: Int64) async -> Result<Opened, any Error> {
        let canUseMPV = !airPlayVideo && !avoidMPV && makeMPV != nil

        // Not gated to iOS: the Mac never plays through this model, but its tests drive the phone's switch from mpv
        // to AVPlayer, which needs mpv chosen first.
        func prefersMPVForAudio(_ method: PlayMethod) -> Bool {
            canUseMPV && TouchEngineChoice.prefersMPVForAudio(nightAudio: prefs.nightAudio, volumeBoost: prefs.volumeBoost,
                isHDR: copy.isHDR, method: method)
        }

        if let manifest = localManifest {
            return Result {
                Opened(info: PlaybackInfo(mediaSources: [copy.source], playSessionID: UUID().uuidString), source: copy.source,
                    decision: .localFile(try localStore.fileURL(manifest)), limit: nil,
                    kind: localNeedsMPV || prefersMPVForAudio(.directPlay) ? .mpv : .avPlayer, route: client.baseURL,
                    reason: "Playing the downloaded file.")
            }
        }
        // Nobody is signed out: a server's sign-in is held back until it has answered as itself.
        guard let token = client.token else { return .failure(JellyfinError.unreachable) }
        if let live { return await openChannel(live) }
        // The speed test's cap in force, on a server that may not convert the picture: it has nothing lighter. Another
        // server that has the film may, and comes first; with none, the film plays as if nothing had been read.
        if automaticBitrateLimit != nil, pickedQuality == nil, forcedQualityLimit != nil, !converts {
            guard nextCopy == nil else { return .failure(OpeningError.unavailable) }
            automaticBitrateLimit = nil
        }
        let route = await session.route(to: client)
        let sourceID = PlayerPolicy.sourceID(copy)
        let (audio, subtitle, quality, airPlay) = (audioIndex, subtitleIndex, quality, airPlayVideo)
        let drawsText = drawsText
        let av1 = VTCapabilities.av1
        let clients = [copy.serverID: client]
        let speedDeadline = ContinuousClock.now + .seconds(5)
        // A film that plays untested goes on so when it is reopened, as for a subtitle only mpv draws: a test beside it
        // would read low, and it came lighter for nothing. Nor is one tested that the line carried twice over the last
        // time: too heavy after all, it steps down by itself, as an MP4 does. From a server that may not convert it
        // can't: with another that has the film, a slow line has to show before it plays.
        func carried(_ bitrate: Int?) -> Bool {
            !standardFailed && (converts || nextCopy == nil || (bitrate ?? .max) <= LinkSpeed.floor)
                && serverSpeed?.carries(bitrate, from: copy.serverID, client) == true
        }
        if canUseMPV, quality == .original, !(untested || carried(copy.source.bitrate)) || standardFailed {
            serverSpeed?.start(clients)
        }
        // Picked in the menu, Original is the picture as it is, whatever the server's own limit says (owner, 2026-12-06:
        // the person's choice plays), also over AirPlay and with HDR, which are AVPlayer's.
        let original = choseQuality && quality == .original

        func ask(_ kind: Engine, cap: Int? = nil, converting: Bool = false) async throws -> Opened {
            // AVPlayer on the phone plays what it plays on the Mac.
            let profile: DeviceProfile =
                kind == .mpv
                ? .mpv(maxBitrate: cap)
                : airPlay
                    ? .airPlay(maxBitrate: cap)
                    : .standard(av1: av1, rangeType: copy.videoRangeType, maxBitrate: cap, drawsText: drawsText)
            // Not over AirPlay: a TV can't come to this device for the film. Nor an SDR one, which is mpv's: its page opens
            // it there ahead, so Play took no time. In Apple's player it took one second at 60 ms, and six at 400.
            let look = kind == .avPlayer && !airPlay && copy.isHDR ? session.look(into: copy, on: client) : nil
            let info = try await client.playbackInfo(itemID: copy.itemID, mediaSourceID: sourceID, audioIndex: audio,
                subtitleIndex: subtitle, startTicks: ticks, profile: profile, converting: converting)
            // From one that can't convert it is the picture as it is, too, whatever the server's own limit says.
            let answer = await session.stream(
                info, copy: copy, baseURL: route, token: token, engine: kind, audio: audio,
                original: original || cap == nil && cantConvert, look: look)
            try Task.checkCancellation()
            guard let (source, decision, renamed) = answer,
                !cantConvert || choseQuality || airPlay || decision.method != .transcode
            else { throw OpeningError.unavailable }
            return Opened(
                info: info, source: source, decision: decision, limit: cap, kind: kind, route: renamed?.route ?? route,
                limitedByServer: cap == nil && PlayerPolicy.bitrateLimited(decision), renamed: renamed, reason: "")
        }

        func mpvPlaylist(_ opened: Opened) -> Opened? {
            guard opened.decision.url.pathExtension.lowercased() == "m3u8",
                let (_, decision) = PlayerPolicy.stream(opened.info, copy: copy, baseURL: route, token: token,
                    engine: .mpv, audio: audio, original: false),
                decision.method != .directPlay else { return nil }
            return Opened(info: opened.info, source: opened.source, decision: decision, limit: opened.limit, kind: .mpv,
                route: route, limitedByServer: opened.limitedByServer, reason: opened.reason)
        }

        func originalQuality(
            over av: Opened?, asked: Opened? = nil, preferMPV: Bool, preferMPVForAudio: Bool = false
        ) async throws -> Opened? {
            // Picked in the menu, it is the file whatever the test read, too. So it is where the server may not convert
            // the picture: what it sends for a slow line is the same one, and was called lighter. Not once AVPlayer
            // couldn't play it: another server that has the film then comes first, below.
            // By what the server says the file is now, and by what a page's own test may have read meanwhile.
            let asItIs =
                choseQuality || carried(av?.source.bitrate ?? copy.source.bitrate)
                || av != nil && !standardFailed && !converts
            var speed = serverSpeed?.rates(for: clients)[copy.serverID]
            if speed == nil, preferMPV, !asItIs {
                if !untested { serverSpeed?.start(clients) }
                speed = await serverSpeed?.rates(for: clients, waitingUntil: speedDeadline)[copy.serverID]
            }
            let probe = av == nil ? try await ask(.mpv) : asked
            let source = av?.source ?? probe?.source ?? copy.source
            let limited = av?.limitedByServer ?? probe?.limitedByServer ?? false
            let bitrate = source.bitrate ?? copy.source.bitrate
            let stream = asItIs ? .original : TouchEngineChoice.mpvStream(limited: limited, speed: speed, bitrate: bitrate)
            try Task.checkCancellation()
            switch stream {
            case .original:
                // The line carries it, and only the server's limit was in the way: HDR is AVPlayer's here too. mpv asked
                // whether to play a film whose HDR may not look right.
                if limited, copy.isHDR, !standardFailed, var av,
                    let (_, decision) = PlayerPolicy.stream(av.info, copy: copy, baseURL: route, token: token,
                        engine: .avPlayer, audio: audio, original: true),
                    decision.method != .transcode
                {
                    (av.decision, av.limitedByServer, av.reason) = (decision, false, "Keeps the video’s HDR.")
                    return av
                }
                guard preferMPV || preferMPVForAudio else { return nil }
                if limited, let opened = av ?? probe {
                    var direct = source
                    direct.supportsDirectPlay = true
                    if let decision = PlaybackDecision.decide(direct, itemID: copy.itemID, baseURL: route,
                        token: token, mpv: true), decision.method == .directPlay
                    {
                        return Opened(info: opened.info, source: source, decision: decision, limit: nil, kind: .mpv,
                            route: route, limitedByServer: true, reason: "Plays the original file")
                    }
                }
                var mpv: Opened
                if let probe { mpv = probe } else { mpv = try await ask(.mpv) }
                if mpv.decision.method == .directPlay {
                    mpv.reason = "Plays the original file"
                    return mpv
                }
                if preferMPV, mpv.limitedByServer || standardFailed, var playlist = mpvPlaylist(mpv) {
                    playlist.reason = mpv.limitedByServer ? Self.fitted : "The Standard Player couldn’t open this title."
                    return playlist
                }
            case .converted(let cap):
                guard preferMPV || bitrate.map({ $0 > 0 }) == true else { return nil }
                // Jellyfin uses the lower of its remote limit and the cap in the profile.
                let capped: Opened? = if let cap { try? await ask(.mpv, cap: cap, converting: true) } else { nil }
                try Task.checkCancellation()
                let serverPlaylist = limited ? (av ?? probe).flatMap(mpvPlaylist) : nil
                if var playlist = capped.flatMap(mpvPlaylist) ?? serverPlaylist {
                    playlist.fitsLink = cap != nil
                    playlist.reason = Self.fitted
                    // The numbers behind the choice, for Playback Info: the speed test is short and can read low.
                    if let speed, let bitrate, bitrate > 0 {
                        playlist.reason += ": it tested at \(KeepUpOffer.bitrateLabel(speed)) and this file is \(KeepUpOffer.bitrateLabel(bitrate))."
                    }
                    return playlist
                }
            }
            return nil
        }

        // ASS keeps its style at a lower quality too: mpv plays the server's conversion and draws the track from a file of
        // its own beside it. In AVPlayer the same line changed its look and its size with the quality. An HDR copy is
        // AVPlayer's at every quality, and so are its lines.
        let styled = canUseMPV && !copy.isHDR && EngineChoice.keepsStyle(PlayerPolicy.track(subtitle, type: .subtitle, in: streams))
        // The speed test's cap, where it is nobody's choice.
        func fits(_ cap: Int) -> Bool {
            pickedQuality == nil && cap == automaticBitrateLimit && (streamQuality ?? prefs.quality) != .limit(cap)
        }
        do {
            if let cap = forcedQualityLimit {
                let converting = PlayerPolicy.convertsToKeepUp(automatic: !choseQuality, cap: cap, bitrate: streamBitrate ?? copy.source.bitrate)
                var opened = try await ask(styled || canUseMPV && standardFailed ? .mpv : .avPlayer, cap: cap, converting: converting)
                if opened.kind == .avPlayer, !converting, !opened.limitedByServer, prefersMPVForAudio(opened.decision.method),
                    let mpv = try? await ask(.mpv, cap: cap), mpv.decision.method == .directPlay
                {
                    opened = mpv
                }
                // The connection's cap where it is tighter than the one in Settings.
                opened.fitsLink = converting && fits(cap)
                opened.reason = airPlay ? "AirPlay video is active." : styled ? EngineChoice.ownStyle
                    : opened.fitsLink ? Self.fitted : Self.limited
                return .success(opened)
            }
            // What is mpv's anyway, such as an MKV, the server is asked about for mpv alone. AVPlayer's answer came
            // first, the same film repackaged, and was put aside: 0.43 s of an MKV's start at 200 ms (2026-12-31). Not
            // HDR, which AVPlayer shows once it is repackaged, nor where another server may make it lighter for a slow
            // line.
            if canUseMPV, quality == .original, !standardFailed, !copy.isHDR, converts || nextCopy == nil,
                TouchEngineChoice.isForMPV(copy.source, audio: audio)
            {
                do {
                    let asked = try await ask(.mpv)
                    if let mpv = try await originalQuality(over: asked, asked: asked, preferMPV: true) {
                        return .success(mpv)
                    }
                } catch is OpeningError {
                } catch let error as JellyfinError where error != .unreachable {
                    // The server answered, only not for mpv: AVPlayer is asked about next.
                }
            }
            var av = try await ask(.avPlayer)
            if let cap = PlayerPolicy.conversionLimit(quality: quality, method: av.decision.method) {
                av = try await ask(.avPlayer, cap: cap)
            }
            let limited = av.limit != nil || av.limitedByServer
            let subtitleStream = (av.source.mediaStreams + streams).first { $0.index == subtitle && $0.type == .subtitle }
            let audioStream = (av.source.mediaStreams + streams).first { $0.index == audio && $0.type == .audio }
            let preservesHDR = copy.isHDR && av.decision.method != .transcode
            let mpvReason = TouchEngineChoice.mpvReason(av.decision, copy: copy, subtitle: subtitleStream, audio: audioStream,
                limited: limited)
            let audioPrefersMPV = !limited && prefersMPVForAudio(av.decision.method)
            // Not where AVPlayer keeps the HDR: the speed test is short and can read far under the line, and the film was
            // then converted, or asked about as one that can't show its HDR. Too heavy for the line, it steps down itself.
            if canUseMPV, quality == .original, standardFailed || !preservesHDR,
                let mpv = try? await originalQuality(
                    over: av, preferMPV: standardFailed || mpvReason != nil || (limited && !preservesHDR),
                    preferMPVForAudio: audioPrefersMPV)
            {
                return .success(mpv)
            }
            if canUseMPV, case .limit(let cap) = quality {
                if standardFailed {
                    var mpv: Opened
                    if let playlist = mpvPlaylist(av) { mpv = playlist } else { mpv = try await ask(.mpv, cap: cap) }
                    mpv.reason = "The Standard Player couldn’t open this title."
                    return .success(mpv)
                }
                if limited, styled, var mpv = try? await ask(.mpv, cap: cap) {
                    mpv.reason = EngineChoice.ownStyle
                    return .success(mpv)
                }
                if mpvReason != nil || audioPrefersMPV, var mpv = try? await ask(.mpv), mpv.decision.method == .directPlay {
                    mpv.reason = mpvReason ?? "Uses your audio settings."
                    return .success(mpv)
                }
            }
            if standardFailed, !airPlay { throw OpeningError.unavailable }
            if airPlay { av.reason = "AirPlay video is active." }
            else if limited { av.reason = Self.limited }
            else if avoidMPV { av.reason = "Switched players after a playback error." }
            else if preservesHDR { av.reason = "Keeps the video’s HDR." }
            return .success(av)
        } catch {
            if error is OpeningError, canUseMPV {
                switch quality {
                case .original:
                    if let mpv = try? await originalQuality(over: nil, preferMPV: true) { return .success(mpv) }
                case .limit(let cap):
                    if var mpv = try? await ask(.mpv, cap: cap) {
                        mpv.fitsLink = fits(cap)
                        mpv.reason = "The Standard Player couldn’t open this title."
                        return .success(mpv)
                    }
                }
                // A server that may not convert has only the file. It plays, though it is over what the connection
                // tested at or over Settings' limit, which is for conversions. One picked here holds, and cellular's.
                // Not HDR, as on the Mac. Nor with another server to go on from: that one may make it lighter for a
                // slow line.
                if !copy.isHDR, nextCopy == nil,
                    forcedQualityLimit == nil || pickedQuality == nil && !overCellularLimit,
                    var mpv = try? await ask(.mpv), mpv.decision.method == .directPlay
                {
                    mpv.reason = "Plays the original file"
                    return .success(mpv)
                }
            }
            return .failure(error)
        }
    }

    /// mpv, but for AirPlay, and once mpv has shown nothing.
    private func openChannel(_ live: LivePlayback) async -> Result<Opened, any Error> {
        let kind: Engine = airPlayVideo || avoidMPV || makeMPV == nil ? .avPlayer : .mpv
        let (limit, generation) = (forcedQualityLimit, reloadGeneration)
        let route = await session.route(to: client)
        // Closed or left meanwhile, it has been let go already, and nobody would close what this opens.
        guard !stopped, generation == reloadGeneration, !Task.isCancelled else { return .failure(CancellationError()) }
        var reason = avoidMPV ? "Switched players after a playback error." : ""
        if airPlayVideo { reason = "AirPlay video is active." } else if limit != nil { reason = Self.limited }
        do {
            let stream = try await live.tune(
                for: kind, airPlay: airPlayVideo, limit: limit, client: client, baseURL: route)
            return .success(
                Opened(
                    info: stream.info, source: stream.source, decision: stream.decision, limit: limit, kind: kind,
                    route: route, reason: reason))
        } catch { return .failure(error) }
    }

    /// A new play session.
    private func begin(_ opened: Opened) {
        // What was opened and why, so a phone's log answers "why is this buffering" without a debugger.
        let video = opened.source.mediaStreams.first { $0.type == .video }
        playerLog.notice("""
            Opened \(self.copy.itemID, privacy: .public) from \(self.copy.serverID, privacy: .public): \
            engine \(String(describing: opened.kind), privacy: .public), method \(String(describing: opened.decision.method), privacy: .public)\(opened.renamed == nil ? "" : ", renamed", privacy: .public), \
            server reasons \(opened.decision.reasons.joined(separator: ","), privacy: .public), limit \(opened.limit ?? 0, privacy: .public) \
            (by server: \(opened.limitedByServer, privacy: .public)), file \(opened.source.container ?? "?", privacy: .public) \
            \(video?.codec ?? "?", privacy: .public) \(opened.source.bitrate ?? 0, privacy: .public) b/s, why: \(opened.reason, privacy: .public)
            """)
        if let live {
            live.opened()
            time = 0
        }
        current = opened
        engineKind = opened.kind
        route = opened.route
        fitsLink = opened.fitsLink
        engineReason = opened.reason.isEmpty ? nil : opened.reason
        stalling = false
        stalls = []
        wait(forPicture: false)
        streamBitrate = opened.source.bitrate ?? copy.source.bitrate
        reasons = opened.decision.reasons
        listedSubtitle = opened.decision.listedSubtitle
        session.tookOver(opened.decision.url, in: opened.kind)
        if method != .transcode {
            // A limit carried over from the last title has the file to go back to as well.
            let carried = method == nil && choseQuality && pickedQuality != .original
            let before = previousQuality ?? (carried ? (nil, false) : nil)
            let converted = opened.decision.method == .transcode
            fileQuality = converted ? before.map { ($0.picked, $0.chosen, standardFailed) } : nil
            if fileQuality != nil { session.forgetStop() }
        }
        (previousQuality, asksForFile) = (nil, false)
        hasSteadySample = false
        roomy.begin()
        movedAt = nil
        openedOn = serverSpeed?.path
        method = opened.decision.method
        limit = opened.limit
        // Not a channel's, which are all numbered -1: there is nothing to pick.
        if !opened.source.mediaStreams.isEmpty, !isLive { streams = opened.source.mediaStreams }
        session.servedSubtitle = nil
        reporter.begin(
            session: opened.info.playSessionID, decision: opened.decision, engine: opened.kind, streams: streams,
            position: startTicks, playing: playsOn, bitrate: streamBitrate, limit: limit, choice: engineReason,
            liveStreamID: isLive ? opened.source.liveStreamID : nil)
        // mpv loads its subtitles as files of their own, which carry no such stamps.
        if opened.kind == .avPlayer { subtitles.readServerShift(of: opened.decision, from: client) }
        // AVPlayer's film has no use for the speed test and gets the line to itself: AVPlayer judges it as it opens. Beside a
        // test an MP4 ran 1.3 s later at 10 Mbit/s, and 4.9 s later at 6 (measured on a Mac, 2026-12-27).
        if opened.kind == .avPlayer, serverSpeed?.callOff(copy.serverID, client) == true { untested = true }
    }

    /// The opening seek landed: play, and pick the tracks a file played as it is holds itself.
    private func landed() {
        guard !stopped, let engine else { return }
        seekLanded = true
        // A reopen's first wait is weighed by what this stream has loaded, not the last one.
        buffered = avEngine?.loadedThrough(time) ?? time
        // The wait before the first frame is the stream opening, not playback falling behind: it offers no lighter
        // stream, and it is given up only once nothing arrives. Every open on one of the owner's servers "stalled"
        // within 340 ms of landing, was offered away at 5 s and started over at 15 s (2026-12-12).
        // Only when it is about to play: a reopen that lands paused has no opening wait, and its first wait after
        // Play is counted like any other.
        let plays = session.canResume() && resumesAfterSwap
        stalling = plays
        slow?.cancel()
        if plays { watchOpening() }
        // Play first, then judge the wait, as `setPlaying` and `mpvLanded` do. Judged while still paused, the opening
        // spinner hid here and came back 500 ms later for the wait that follows on every open, with the Play glyph
        // showing in between until the player's own state arrived.
        if plays { isPlaying = true; playOn() } else { engine.pause(); isPlaying = false }
        updateBuffering()
        onNowPlayingChange?(true)
        Task {
            await showPickedSubtitle()
            guard self.engine === engine, PlayerPolicy.usesSourceTracks(method), audioChange == nil, let audioIndex
            else { return }
            _ = await engine.selectInPlace(audio: audioIndex, subtitle: nil, streams: streams, changed: [.audio])
        }
    }

    private func watchOpening() {
        slow?.cancel()
        slow = Task { [weak self, sleep] in
            let bytes = self?.transferred.bytes ?? 0
            do { try await sleep(KeepUpOffer.stallLimit) } catch { return }
            guard !Task.isCancelled, let self, self.isBuffering else { return }
            // mpv has a channel's bytes at once or makes nothing of them.
            if isLive, playsInMPV { return fail() }
            await self.giveUpWhenQuiet(since: bytes)
        }
    }

    private func playOn() {
        engine?.rate = holding ? PlayerGestures.holdRate : speed
        engine?.play()
    }

    // MARK: A TV channel

    /// The pause off screen that lets it go in a moment (`leaveSoon`).
    @ObservationIgnored private var leaving: Task<Void, Never>?

    /// Let go, and nothing is on its way: only Play opens it again.
    private var isLeft: Bool { live?.isLetGo == true && !openingStream && !starting && !brokeDown }

    /// Whoever paused it: the button, a call, the sleep timer or the engine.
    private func notePlaying(_ live: LivePlayback) {
        live.playing(isPlaying || opening)
        if isPlaying || live.isLetGo { return stay() }
        if live.hidden() { leaveSoon() }
    }

    /// Paused with the app off screen, a channel is let go: iOS suspends the app soon after, and the server would keep the
    /// tuner for minutes. Not in the same moment: an engine whose broadcast breaks off pauses before it says so, and that
    /// is asked for again. And while Picture in Picture shows it, a short pause goes on where it was: another engine
    /// closes that window.
    package func leaveSoon() {
        guard let live, leaving == nil, !live.isLetGo, isPaused else { return }
        let wait = Duration.seconds(pictureInPicture ? 20 : 1)
        let sleepAgain = live.staysAwake()
        leaving = Task { [weak self, sleep] in
            // After the letting go, which keeps the app awake for itself.
            defer { sleepAgain() }
            guard (try? await sleep(wait)) != nil, !Task.isCancelled, let self else { return }
            leaving = nil
            if live.hidden(), !live.isLetGo, isPaused { leaveChannel() }
        }
    }

    /// By the engine, and as it opens by what was asked for.
    private var isPaused: Bool { !(opening ? playsOn : isPlaying) }

    private func stay() {
        leaving?.cancel()
        leaving = nil
    }

    /// With each regular report.
    private func beat() {
        guard let live else { return }
        if live.beat() {
            leaveChannel()
        } else if pictureRuns {
            // It has no clock for `countPlayed` to go by.
            session.onPlayed?()
            session.onPlayed = nil
        }
    }

    /// To the broadcast as it is now, and Play once the channel was let go. A new stream each time: nothing in the one
    /// playing leads there.
    public func goLive() {
        guard live != nil, !stopped, error == nil else { return }
        session.noteInput()
        session.wake()
        if isLeft {
            intend(true)
            resumesAfterSwap = true
            isBuffering = true
            spin(.now)
            if interrupted != nil { onNowPlayingChange?(true) }
            (interrupted, pausedItselfAt) = (nil, nil)
        } else {
            if !showsPlaying { setPlaying(true) }
            // One on its way opens at the broadcast too. Asked for anew, it would only come later.
            guard !openingStream else { return }
            // Refused, the one playing goes on, and a notice says so.
            rememberBeforeReload()
        }
        // On its way for the first time: that is at the broadcast.
        guard hasEngine || !starting else { return }
        // Until the task below begins too: nothing but `leaveChannel` calls it off.
        openingStream = true
        Task { if hasEngine { await reload() } else { await start() } }
    }

    /// Pauses a channel and gives its tuner back; the last picture stays. nil for a film. The task ends when the server
    /// has its Close.
    @discardableResult public func leaveChannel() -> Task<Void, Never>? {
        guard let live else { return nil }
        guard !stopped else { return live.letGo(after: nil) }
        // What is on its way finds out by it, and opens nothing.
        reloadGeneration += 1
        (openingStream, isSwitching, starting, brokeDown) = (false, false, false, false)
        slow?.cancel()
        // First: the pause below would come back here, off screen.
        let closing = live.letGo(after: reporter.leave(at: 0))
        endIntent()
        engine?.pause()
        isPlaying = false
        (resumesAfterSwap, seekLanded, stalling, isBuffering) = (false, false, false, false)
        // The next Play opens it as if for the first time: one that shows nothing isn't a drop to reconnect from.
        session.played = false
        spin(.hidden)
        onNowPlayingChange?(false)
        return closing
    }

    /// Whatever stopped it or kept it from opening: the engine, its end, or a wait given up on.
    private func channelFailed(_ live: LivePlayback) {
        guard error == nil, !live.isLetGo else { return }
        let failure = engine?.failure
        if engineKind == .mpv, !session.played, !avoidMPV {
            avoidMPV = true
            slow?.cancel()
            // Its picture, should it still come, isn't the one waited for now.
            engine?.onEvent = nil
            playerLog.error("\(failure ?? "no picture in mpv", privacy: .public); reopening with AVPlayer")
            Task { await reload() }
            return
        }
        // A stream asked for takes over either way.
        guard !openingStream else {
            brokeDown = true
            return
        }
        guard session.played else { return endChannel(failure) }
        playerLog.notice("Asking again for the channel: \(failure ?? "no error given", privacy: .public)")
        brokeDown = true
        slow?.cancel()
        live.letGo(after: reporter.leave(at: 0))
        if !session.reconnect({ [weak self] in await self?.reload() }) { endChannel(failure) }
    }

    /// 45 seconds after Play, 20 off screen.
    private func noPictureInTime() {
        guard !stopped, error == nil else { return }
        // The picture is there: another quality is what takes so long, or the channel was paused as it opened, when
        // AVPlayer doesn't say so.
        let shows = avPlayer.map {
            $0.currentItem?.status == .readyToPlay && $0.timeControlStatus != .waitingToPlayAtSpecifiedRate
        }
        if seekLanded, !brokeDown, shows ?? hasEngine { live?.landed() } else { endChannel("no picture in time") }
    }

    /// It won't open, or stopped for good. The player closes with the sentence. Let go before that: off screen nobody
    /// hears of the sentence until iOS has suspended the app.
    private func endChannel(_ why: String?, saying words: String? = nil) {
        leaveChannel()
        reporter.noteFailed(why, limit: limit)
        error = words ?? PlaybackFailure.channel(item.name, server: copy.serverName)
    }

    // MARK: Watching AVPlayer

    private func tick(_ clock: Double) {
        guard clock.isFinite, !stopped, session.follows(clock) else { return }
        time = seekingTo ?? clock
        session.tick(held: scrubbing || panelOpen, speed: segmentSpeed)
    }

    private func stateChanged(_ state: EngineState) {
        if state == .playing {
            standardStarted = true
            plays()
        }
        if state == .playing, seekLanded { resumesAfterSwap = true }
        // Not as it lands, which AVPlayer does before anything has come.
        if state == .playing, seekLanded { live?.landed() }
        // Resumed from outside the app (Picture in Picture's own button, the TV's remote): awake again.
        if state == .playing, seekLanded { session.wake() }
        let playing = state != .paused && !session.asleep
        if state != .playing { hasSteadySample = false }
        if playing != isPlaying {
            isPlaying = playing
            if !playing { pausedItselfAt = .now }
        }
        // The player now says what the press asked: it takes over. A stale "paused" from before the press doesn't.
        if intendsToPlay == playing { endIntent() }
        updateBuffering()
        if seekLanded, state == .waiting(AVPlayer.WaitingReason.toMinimizeStalls.rawValue) {
            // One wait is one stall: this runs for each of the player's changes during it, and two at a title's start
            // used to count as falling behind before a frame had played.
            if !stalling {
                stalling = true
                let wait = AutomaticKeepUp.wait(afterPlaying: true, ahead: buffered - time)
                if wait == .starved { diagnose(avPlayer?.currentItem, why: "stalled") }
                noteStall(wait)
            }
        } else if state == .playing || (state == .paused && standardStarted) {
            stalling = false
            noteStall(nil)
        }
        reportPlaying(state == .playing, waiting: state.waits)
        onNowPlayingChange?(false)
    }

    private func reportPlaying(_ playing: Bool, waiting: Bool) {
        guard let action = PlayerPolicy.scrobble(playing: playing, wasPlaying: wasPlaying, landed: seekLanded, waiting: waiting) else { return }
        wasPlaying = playing
        scrobble(action, percent)
        Task { await reporter.progress() }
    }

    /// Asked of AVPlayer as it is now; mpv says when it waits (`mpvStateChanged`).
    private func updateBuffering() {
        guard let avEngine, !isLeft else { return }
        let waiting = avEngine.player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        isBuffering = !seekLanded || waiting || seekingTo != nil
        let at = seekingTo ?? time
        spin(PlayerSpinner.decide(waiting: isBuffering, opening: !seekLanded && !openedWarm, seeking: seekingTo != nil, at: at,
            loadedThrough: avEngine.loadedThrough(at)))
    }

    private var reportPosition: Int64 {
        guard !isLive else { return 0 }
        // A stream that stopped before it landed may have been sought since: `time` is where, its start isn't.
        return PlaybackClock.reportTicks(
            current: PlaybackClock.ticks(time), start: startTicks,
            seekLanded: seekLanded || brokeDown, seekingTo: seekingTo)
    }

    /// One delayed task for a wait that may be a stall, cancelled the moment playback goes on.
    private func spin(_ decision: PlayerSpinner.Decision) {
        switch decision {
        case .hidden, .now:
            spinnerDelay?.cancel(); spinnerDelay = nil
            if showsSpinner != (decision == .now) { showsSpinner = decision == .now }
        case .after(let delay):
            guard !showsSpinner, spinnerDelay == nil else { return }
            spinnerDelay = Task { [weak self, sleep] in
                do { try await sleep(delay) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.spinnerDelay = nil
                if self.isBuffering { self.showsSpinner = true }
            }
        }
    }

    private func wait(forPicture isGone: Bool) {
        pictureWait?.cancel()
        pictureIsLate = false
        guard isGone else { return }
        pictureWait = Task { [weak self, sleep] in
            do { try await sleep(PlayerSpinner.coveredDelay) } catch { return }
            if !Task.isCancelled { self?.pictureIsLate = true }
        }
    }

    private func endIntent() {
        intentEnd?.cancel(); intentEnd = nil
        intendsToPlay = nil
    }

    /// The press's answer stands for a moment; if the player never agrees (it couldn't start), its own state shows.
    private func intend(_ play: Bool) {
        intendsToPlay = play
        intentEnd?.cancel()
        intentEnd = Task { [weak self, sleep] in
            do { try await sleep(.seconds(1.5)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.intentEnd = nil
            self.intendsToPlay = nil
        }
    }

    public func streamFailed() { fail() }

    /// `quiet`: given up, as nothing comes of it. That is the connection, also before it has landed, and not a stream
    /// AVPlayer can't open.
    private func fail(openingAV: Bool = false, quiet: Bool = false) {
        guard !stopped else { return }
        if let live { return channelFailed(live) }
        brokeDown = true
        // A stream asked for, or loading beside this one, takes over either way; starting over would throw it away.
        guard !recovering, !openingStream, !swapping else { return }
        let (code, http) = diagnose(avPlayer?.currentItem, why: "failed")
        if goesBack() { return }
        let mpvIsNext = avPlayer != nil && !airPlayVideo && !avoidMPV && !standardFailed && makeMPV != nil
        let opening = mpvIsNext && (openingAV || !seekLanded && !quiet)
        // AVPlayer lands before anything has come, so its landing alone is no sign that the title opened.
        let midway = (seekLanded || quiet) && (session.played || !openingAV)
        // Whatever it was, from here on the film plays as it would without another name.
        if current?.renamed != nil {
            session.renames = false
            if !midway {
                Task { await reload() }
                return
            }
        }
        // A new stream that stops where the last one did is tried again before mpv or another server's copy is: the
        // connection is likelier at fault. A downloaded file has no connection.
        let again = session.played && session.stoppedBefore
        if again ? localManifest == nil : midway && !opening,
            session.reconnect({ [weak self] in await self?.reload() })
        {
            playerLog.notice("Reloading \(self.copy.itemID, privacy: .public) from \(self.copy.serverID, privacy: .public) at \(self.time, privacy: .public) s")
        } else if opening || mpvIsNext && !session.played && method == .directStream && copy.isAV1 {
            // AV1 that the server copied, too: asked for long enough, and nothing but its subtitle came.
            standardFailed = true
            Task { await reload() }
        } else if !goesBack(last: true), !failOver() {
            reporter.noteFailed(engine?.failure, limit: limit)
            error = localManifest != nil ? Self.downloadFailed
                : PlaybackFailure.text(server: copy.serverName, landed: midway || again, code: code, http: http)
        }
    }

    /// The server's converter doesn't work (`PlaybackSession.brokenConverter`), or is to be left out for once.
    private var cantConvert: Bool { asksForFile || session.brokenConverter == copy.serverID }
    /// The file itself is asked for, in place of a stream that didn't come (`goesBack`).
    @ObservationIgnored private var asksForFile = false
    /// Whether the server makes lighter streams. Not one that may not for this person, nor one that can't.
    private var converts: Bool { copy.source.supportsTranscoding && !cantConvert }

    /// There is a picture, and nothing to go back to any more.
    private func plays() {
        session.plays(current?.decision.url)
        fileQuality = nil
    }

    /// The time a stream has once the server said that it can't make it is over (`refusalWait`).
    private func streamRefused() {
        guard !stopped, !swapping, !openingStream, current?.decision.url == session.refused else { return }
        // mpv doesn't tell its bytes, but lands only once the film is there.
        if engine?.transferred.map({ $0.bytes > 0 }) ?? seekLanded {
            session.refused = nil
        } else if engineKind == .mpv {
            mpvFailed()
        } else {
            // Once the title has played it is asked for again first: a conversion before it may have held the only
            // converter there is.
            fail(openingAV: !session.played)
        }
    }

    /// The server can't make this stream, asked for in place of the file itself: the file plays on under the quality it
    /// had. One asked for because the speed test read low gives way to it too. So does a stream that won't open for the
    /// second time, as mpv doesn't say why, or that nothing else is left to try for (`last`).
    private func goesBack(last: Bool = false) -> Bool {
        guard method == .transcode else { return false }
        let (refused, chosen) = (current?.decision.url == session.refused, choseQuality)
        // On cellular by now, the file can weigh more than Settings lets it carry there.
        let mayPlay = fileQuality?.picked != nil || !overCellularLimit
        if let fileQuality, refused || mayPlay && (last || session.stoppedBefore) {
            (pickedQuality, choseQuality, standardFailed) = fileQuality
        } else if !refused || session.played || chosen || cantConvert {
            return false
        }
        // One that nobody picked was said to be lowered.
        if chosen { showNotice(PlaybackFailure.change, for: .seconds(5)) } else { noticeTimer.hide() }
        session.drop(current?.decision.url, of: copy.serverID)
        // It may be mpv that couldn't open the conversion: the file is another matter.
        avoidMPV = false
        // Nothing plays now: from another conversion, where the server has no more than that, there is no way back.
        method = nil
        Task { await reload(asFile: true) }
        return true
    }

    /// Whether the stream loading beside the one playing is still to take over. Not one that the server says it can't
    /// make, nor a lighter one that mpv couldn't open (`failed`) and gives no reason for: the film was gone 45 s after
    /// a lower quality was picked on a server whose converter breaks. A conversion makes way as before, as it may hold
    /// the only converter there is.
    private func comes(_ opened: Opened, failed: Bool = false) -> Bool {
        let refused = session.refused == opened.decision.url || failed && opened.decision.method == .transcode
        return !refused || method == .transcode || brokeDown
    }

    /// Logs what the engine knows of the trouble, in numbers (`PlaybackFailure.facts`): the shared report has the log,
    /// and AVPlayer's own words can quote the file. Returns the code and HTTP status the alert shows.
    @discardableResult private func diagnose(_ item: AVPlayerItem?, why: String) -> (code: Int?, http: Int?) {
        playerLog.error("""
            The stream \(why, privacy: .public) at \(self.time, privacy: .public) s: \
            \(self.engine?.failure ?? "no error given", privacy: .public)
            """)
        let event = item?.errorLog()?.events.last
        let http = PlaybackFailure.httpStatus(logStatus: event?.errorStatusCode, comment: event?.errorComment)
        return (event?.errorStatusCode ?? (item?.error as NSError?)?.code, http)
    }

    /// Short of the file’s length, try to recover the stream before ending.
    private func reachedEnd() {
        if let live { return channelFailed(live) }
        if PlayerSessionRules.endsEarly(at: time, runtime: duration), !session.stoppedBefore {
            fail()
            return
        }
        seekingTo = nil
        if session.holdsAtEnd() { return }
        ended = true
    }

    // MARK: Controls

    public private(set) var volume: Float = 1
    public private(set) var muted = false

    public func setVolume(_ value: Float) {
        volume = min(max(value, 0), 1)
        muted = false
        applyVolume()
    }


    private var effectiveVolume: Float { muted ? 0 : session.effectiveVolume(volume) }

    private func writeVolume() { engine?.volume = effectiveVolume }

    private func applyVolume() {
        writeVolume()
        Task { await reporter.progress() }
    }

    public func reportNow() { Task { await reporter.progress() } }

    public func remote(_ command: RemoteCommand, from serverID: String) {
        TargetCommandRouter.control(command, from: serverID, player: .init(
            server: copy.serverID, isOpen: hasEngine, isPlaying: showsPlaying, isMuted: muted, seekStep: Double(prefs.seekStep),
            previous: queue == nil ? PlayerPolicy.previous(at: time, item: item, episodes: episodes) : nil,
            setPlaying: { if self.showsPlaying != $0 { self.togglePlayback() } },
            seekTo: { self.seek(to: $0) }, seekBy: { self.seek(by: $0) },
            setVolume: { self.setVolume($0) }, changeVolume: { self.setVolume(self.volume + $0) },
            setMuted: { self.muted = $0; self.applyVolume() },
            selectAudio: { self.select(audio: $0); return true }, selectSubtitle: { self.select(subtitle: $0); return true },
            playNext: { [self] in
                guard let nextEpisode, playEpisode != nil else { return false }
                session.play(nextEpisode)
                return true
            },
            play: { [self] episode in
                guard let playEpisode else { return false }
                playEpisode(episode, false, 0)
                return true
            },
            noteInput: { self.session.noteInput() }, reportNow: { self.reportNow() }))
    }

    public func togglePlayback() {
        // Before the server has answered there is no player yet: the title opens as was asked.
        guard hasEngine || opening else { return }
        session.noteInput()
        let play = !showsPlaying
        if play { session.wake() }
        setPlaying(play)
    }

    private func setPlaying(_ play: Bool) {
        if play, isLeft { return goLive() }
        // The button answers the press at once; the engine's state confirms it a moment later. A stream that broke
        // plays nothing, whatever is pressed.
        intend(play)
        isPlaying = play && hasEngine && !brokeDown
        resumesAfterSwap = play
        // The sound a call took is taken back before the engine plays.
        if play, interrupted != nil { onNowPlayingChange?(true) }
        (interrupted, pausedItselfAt) = (nil, nil)
        if play { playAgain() } else { engine?.pause() }
        // Paused as it took over, a stream that hasn't landed was left alone (`swap`). From here on it is waited for.
        if play, !seekLanded, reloadGeneration > 0, !brokeDown, engineKind == .avPlayer, !swapping, !openingStream {
            watchOpening()
        }
        updateBuffering()
        // The server hears of a press as the state changes, which it doesn't while a stream is on its way.
        if opening { reportNow() }
    }

    /// The app is in front again. iOS takes the relay's socket while the app is suspended, as it is soon after a pause: it
    /// listens again before a seek asks it for more.
    public func cameBack() {
        if hasEngine, comesThroughHere { Task { await routeNow() } }
    }

    private var comesThroughHere: Bool { !airPlaysVideo || current?.renamed != nil }

    private func routeNow() async -> URL {
        guard let film = current?.renamed else { return await session.route(to: client) }
        return await film.listen() ?? client.baseURL
    }

    /// Played from the lock screen, the app didn't come to the front. The relay nearly always listens where it was;
    /// anywhere else the stream has to be opened again.
    private func playAgain() {
        guard comesThroughHere, let engine else { return playOn() }
        Task {
            let now = await routeNow()
            // Paused again meanwhile. Not `isPlaying`: a "paused" from before this press may only now have come.
            guard !stopped, self.engine === engine, resumesAfterSwap else { return }
            if now == route { playOn() } else { fail() }
        }
    }

    /// A call, Siri, an alarm or headphones gone took the sound, and nothing has played since: whether the title was
    /// playing then.
    @ObservationIgnored private var interrupted: Bool?
    /// AVPlayer stopped with no Pause pressed here. A call does that before the app is told of it; Picture in Picture's
    /// own Pause does too.
    @ObservationIgnored private var pausedItselfAt: ContinuousClock.Instant?

    /// mpv hears nothing of it: its picture stood still, waiting for the sound, with Pause showing.
    package func interruptionBegan(now: ContinuousClock.Instant = .now) {
        let justPaused = pausedItselfAt.map { now - $0 < .seconds(2) } == true
        // AVPlayer's pause for the call has let a channel go already, off screen.
        let settled = (seekLanded || isLeft) && !brokeDown
        let playing = settled ? showsPlaying || justPaused : intendsToPlay ?? resumesAfterSwap
        let resumes = interrupted == true || playing
        setPlaying(false)
        interrupted = resumes
    }

    /// Plays on only what was playing, and only when the system says to.
    package func interruptionEnded(shouldResume: Bool) {
        guard let resumes = interrupted else { return }
        interrupted = false
        if resumes, shouldResume, session.canResume() { setPlaying(true) }
    }

    /// Pause from the Lock Screen, headphones or Siri, who has the sound as it passes this on: the title is paused for
    /// that already, and stays paused when Siri goes (Apple, "Handling Interruptions from Siri").
    package func pause() {
        if showsPlaying { togglePlayback() } else if interrupted != nil { interrupted = false }
    }

    /// The system's media services restarted, and no player made before works. The title opens again where it was in a
    /// new one, paused: Apple asks that nothing plays until a person says so.
    package func mediaServicesReset() {
        guard hasEngine, error == nil else { return }
        setPlaying(false)
        // A channel that was let go is opened again by Play, and by nothing else.
        guard !isLeft else {
            (interrupted, playerLost) = (false, true)
            return
        }
        (interrupted, playerLost, brokeDown) = (false, true, true)
        Task { await reload() }
    }

    /// Settings' quality for the network the phone is on.
    func useQuality(onCellular: Bool) {
        streamQuality = PlaybackSettingsPresentation.quality(
            wifi: prefs.quality, cellular: prefs.cellularQuality, onCellular: onCellular)
        cellularQuality = onCellular && prefs.cellularQuality != nil
    }

    /// The phone moved between Wi-Fi and cellular: Settings' quality for that network, as if the title had started on
    /// it. A pick made for the title holds; a quality that came down by itself comes down to the limit too.
    func networkChanged(onCellular: Bool) async {
        // The original was offered for what Wi-Fi carried.
        if onCellular { keepUp = nil }
        guard hasEngine, localManifest == nil else { return }
        // The original may need the other player, which closes Picture in Picture. The limit saves data: it doesn't wait.
        wifiWaits = pictureInPicture && cellularQuality && !onCellular
        guard !wifiWaits else { return }
        // One limit for both networks still holds for more on cellular.
        let before = (quality, forcedQualityLimit)
        useQuality(onCellular: onCellular)
        if !choseQuality, case .limit(let lowered) = pickedQuality, case .limit(let cap) = streamQuality, cap < lowered {
            pickedQuality = streamQuality
        }
        if (quality, forcedQualityLimit) != before { await reload(unlessSame: true) }
    }

    public func seek(to seconds: Double, near: Bool = false) {
        guard hasEngine else { return }
        session.noteInput()
        seekOnEngine(to: seconds, near: near)
    }

    private func seekOnEngine(to seconds: Double, near: Bool = false) {
        guard let engine, !isLive else { return }
        let target = PlaybackClock.seekTarget(seconds, duration: duration)
        seekedAt = .now
        hasSteadySample = false
        time = target
        seekingTo = target
        updateBuffering()
        onNowPlayingChange?(false)
        subtitles.flush()
        if near { engine.seek(near: target) } else { engine.seek(to: target) }
    }

    /// A skip button or a double tap; a run one way adds up for the hint.
    public func seek(by seconds: Double) {
        guard !isLive else { return }
        run = SeekRun.adding(seconds, to: run)
        runEnd?.cancel()
        runEnd = Task { [weak self, sleep] in
            do { try await sleep(SeekRun.window) } catch { return }
            self?.run = nil
        }
        seek(to: time + seconds)
    }

    public func chapter(_ direction: Int) {
        if let target = PlaybackClock.chapterTarget(from: time, chapters: chapterStarts, direction: direction) { seek(to: target) }
    }

    /// Touch and hold: 2× until it lifts, then the speed before.
    public func hold(_ on: Bool) {
        // Paused, a hold does nothing: there is nothing to hurry.
        guard on != holding, !on || isPlaying && !isLive else { return }
        holding = on
        if on { speedBeforeHold = speed }
        // Paused too: Picture in Picture's and the TV's Play resume at the engine's rate.
        engine?.rate = on ? PlayerGestures.holdRate : speedBeforeHold
    }

    /// The chapter the timeline is over, for the scrub preview.
    public func chapterName(at seconds: Double) -> String? {
        extras.chapters.last { $0.start <= seconds }?.name
    }

    // MARK: Skipping

    private func updateDuration(_ length: Double) {
        guard length.isFinite, length > 0, !isLive else { return }
        duration = length
        session.updateDuration(length)
    }

    private var segmentSpeed: Double { Double(holding ? PlayerGestures.holdRate : speed) }

    public func checkSegments() { session.checkSegments(held: scrubbing || panelOpen, speed: segmentSpeed) }

    // MARK: Keeping up

    /// Two starved waits close together, or one long wait, can trigger a lower cap.
    private var stalling = false
    private func noteStall(_ wait: AutomaticKeepUp.Wait?) {
        guard localManifest == nil, !swapping else { return }
        slow?.cancel()
        slow = nil
        guard let wait else { return }
        // One right after a seek says nothing about the link, but a server that is gone must end it all the same.
        let counts = AutomaticKeepUp.record(wait, at: .now, afterSeek: &seekedAt, stalls: &stalls)
        let repeated = counts && stalls.count >= 2
        if repeated { fellBehind() }
        slow = Task { [weak self, sleep] in
            let bytes = self?.transferred.bytes ?? 0
            if counts, !repeated {
                do { try await sleep(KeepUpOffer.longStall) } catch { return }
                guard !Task.isCancelled else { return }
                self?.fellBehind(longWait: true)
            }
            do { try await sleep(counts && !repeated ? KeepUpOffer.stallLimit - KeepUpOffer.longStall : KeepUpOffer.stallLimit) } catch { return }
            guard !Task.isCancelled, let self, self.isBuffering else { return }
            await self.giveUpWhenQuiet(since: bytes)
        }
    }

    /// Ends a wait that has run a whole `stallLimit`, unless the stream is still arriving, or its server slow to begin
    /// (`waitsToBegin`): then it is left another limit, and asked again. On a link slower than the file one piece of the server's stream takes longer than
    /// the limit, and starting over throws away what came in and restarts the server's work: one of the owner's
    /// servers was given up at 15 s with 5.4 MB of its first piece in, every time (2026-12-12). mpv says `.loading`
    /// instead.
    private func giveUpWhenQuiet(since start: Int64) async {
        var bytes = start
        while true {
            let now = transferred.bytes
            var goesOn = now > bytes || lastMPVLoading.map { ContinuousClock.now - $0 < KeepUpOffer.stallLimit } ?? false
            if !goesOn { goesOn = await engine?.waitsToBegin(on: client) == true }
            guard !Task.isCancelled, isBuffering else { return }
            guard goesOn else { return fail(quiet: true) }
            bytes = now
            do { try await sleep(KeepUpOffer.stallLimit) } catch { return }
            guard !Task.isCancelled, isBuffering else { return }
        }
    }

    private var transferred: (bytes: Int64, seconds: Double) { engine?.transferred ?? (0, 0) }

    /// `opening`: the pace of a stream that hasn't played yet. One that comes in slower than it plays is too heavy.
    private func fellBehind(longWait: Bool = false, opening pace: Int? = nil) {
        guard !isLive else { return }
        // mpv has played what the app handed it to open with, and has had nothing from the server since. FFmpeg finds no
        // way there, as with a certificate only the phone trusts, and asks on in silence: the next stream is AVPlayer's.
        if pace == nil, playsInMPV, !mpvUsesSourceTracks, localManifest == nil, !standardFailed,
            engine?.observedBitrate == nil
        {
            avoidMPV = true
        }
        let current = AutomaticKeepUp.current(limit: limit, quality: quality, bitrate: streamBitrate)
        if let pace, pace >= current { return }
        let waits = stalls.count
        stalls = []
        // A server that may not convert has nothing lighter to send.
        guard stepDown == nil, !openingStream, !stopped, error == nil, hasEngine, converts else { return }
        guard
            let fit = gauge.stepDown(
                starvedWaits: waits, longWait: longWait || pace != nil, manual: choseQuality, downloaded: localManifest != nil,
                current: current, engine: pace ?? engine?.observedBitrate, remembered: prefs.streamRate(for: copy.serverID))
        else { return }
        stepDown = Task { [weak self] in
            guard let self else { return }
            defer { self.stepDown = nil }
            guard !Task.isCancelled, !self.choseQuality, !self.openingStream, !self.stopped else { return }
            self.serverSpeed?.forget(self.copy.serverID, self.client)
            await self.changeQuality(.limit(fit), automaticDrop: true)
        }
    }

    /// Each 10 s tick: what the link carried, remembered for the server, as the Mac remembers it.
    func noteRate() {
        guard localManifest == nil, !isLive else { return }
        // Left for good: back on it, mpv's fastest second can still be the other network's.
        if serverSpeed?.path != openedOn { openedOn = nil }
        let active = isPlaying && seekLanded && seekingTo == nil && !isBuffering
        let moved = engine?.transferred
        defer { hasSteadySample = active; movedAt = moved }
        let seen = if let moved { AutomaticKeepUp.rate(from: movedAt, to: moved) } else { engine?.observedBitrate }
        guard hasSteadySample, active, let seen, seen > 0 else { return }
        // mpv doesn't count: its figure is its fastest fill, enough to offer more by and not the link's pace.
        if moved != nil {
            gauge.add(seen)
            prefs.rememberStreamRate(seen, for: copy.serverID)
        }
        // mpv's fastest second can be a burst of several times that pace, so half of it, and nothing once the phone has
        // changed networks.
        if let serverSpeed, serverSpeed.path == openedOn {
            serverSpeed.carried(moved == nil ? seen / 2 : seen, from: copy.serverID, client)
        }
        // Not where the speed test made it lighter: `seen` can be mpv's one fastest second, which says less than the test.
        // Nor where nothing did: a server that may not convert sends the file, whatever the limit.
        let offer = roomy.offer(
            seen: seen, original: streamBitrate ?? copy.source.bitrate,
            lighter: limit != nil && forcedQualityLimit != nil && !fitsLink, allowed: streamQuality ?? prefs.quality)
        if let offer { keepUp = offer }
    }

    private func changeQuality(_ quality: Quality, automaticDrop: Bool = false) async {
        rememberBeforeReload()
        (pickedQuality, keepUp) = (quality, nil)
        await reload(automaticDrop: automaticDrop)
    }

    public func setAirPlayVideo(_ active: Bool) async {
        guard !stopped, active != airPlayVideo else { return }
        // Nothing is drawn over a TV's picture: subtitles drawn here until now are asked of the server.
        let drawsSubtitle = localManifest == nil && (extras.pgsTrack() != nil || extras.text() != nil)
        airPlayVideo = active
        pictureMoved()
        guard !localNeedsMPV, hasEngine else { return }
        if active, engineKind == .mpv || openingStream || drawsSubtitle || current?.renamed != nil {
            airPlayReopenedStream = true
            await reload()
        } else if !active, airPlayReopenedStream {
            airPlayReopenedStream = false
            await reload()
        }
    }

    private var airPlayReopenedStream = false
    private var openingStream = false
    /// The stream playing.
    @ObservationIgnored private var current: Opened?
    /// The stream loading is the one playing, opened again for another track.
    @ObservationIgnored private var opensAgain = false
    /// mpv is closing for the stream that takes its place.
    @ObservationIgnored private var closing = false
    /// mpv failed on this title's stream once; AVPlayer plays the rest of it.
    private var avoidMPV = false

    /// The player was made before the system's media services restarted: the next stream gets a new one.
    private var playerLost = false
    private var standardFailed = false
    private var standardStarted = false

    /// `unlessSame`: not when the server would send what plays already, and nothing else asked for it. `again`: the
    /// stream playing, for another track in it. `asFile`: the file itself, even where a limit asks for less. A stream
    /// that failed may have failed for the connection, and a film that has to wait still turns lighter after it.
    private func reload(
        automaticDrop: Bool = false, unlessSame: Bool = false, again: Opened? = nil, asFile: Bool = false
    ) async {
        // Another quality or TV picked for a channel that was let go counts once Play opens it again.
        guard hasEngine, !stopped, !isLeft else { return }
        var automaticDrop = automaticDrop
        reloadGeneration += 1
        let generation = reloadGeneration
        // Another pick as mpv closes for the one before: nothing plays on any more. Not told so, the film stood still
        // for good when the server refused that pick.
        if closing { (closing, brokeDown) = (false, true) }
        openingStream = true
        (opensAgain, asksForFile) = (again != nil, asFile)
        isSwitching = true
        // The one loading, if any, is dropped: the old stream's trouble counts again until the next one loads.
        swapping = false
        if airPlayVideo { airPlayReopenedStream = true }
        defer { if reloadGeneration == generation { openingStream = false; isSwitching = false } }
        pendingSDR = nil
        question = nil
        playerLog.notice("Reload \(generation, privacy: .public)\(self.recovering ? " to recover" : "", privacy: .public) at \(self.time, privacy: .public) s")
        let refused = { @MainActor in ServerAccess.refusesHeaders(at: self.client.baseURL) }
        let result: Result<Opened, any Error> = await session.ask(refused: refused) {
            guard !stopped, generation == reloadGeneration else { return .failure(CancellationError()) }
            // Stopped while a lower quality was asked for: the connection went, it wasn't slow. It comes back as it was.
            if automaticDrop, brokeDown {
                automaticDrop = false
                restoreBeforeReload()
            }
            if localManifest == nil {
                guard let now = await session.client(after: client) else { return .failure(JellyfinError.unreachable) }
                (client, extras.client, reporter.client) = (now, now, now)
                // A channel that was closed or left while its server was looked for has been let go already.
                if isLive, stopped || generation != reloadGeneration { return .failure(CancellationError()) }
            }
            // Asked for anew, a film that plays well could come in a lighter form: the speed read since counts there.
            if let again, await session.route(to: client) == again.route { return .success(again) }
            opensAgain = false
            return await open(at: reportPosition)
        }
        guard !stopped, generation == reloadGeneration, !Task.isCancelled else { return }
        guard case .success(let opened) = result else { return stays(result, quietly: automaticDrop) }
        if unlessSame, !brokeDown, trackChanges.previous == nil, opened.kind == engineKind,
            opened.decision.method == method, opened.limit == limit
        {
            live?.landed()
            return
        }
        guard clearsHDR(opened) else { return }
        await swap(to: opened, automaticDrop: automaticDrop)
    }

    /// The stream asked for won't come: the one playing goes on under the choices it had.
    private func stays(_ result: Result<Opened, any Error>, quietly: Bool) {
        let changed = restoreBeforeReload()
        // A channel has nothing to go on with before its picture, nor once it was let go.
        if isLive, !seekLanded { return showOpenError(result) }
        if brokeDown {
            showOpenError(result)
        } else if airPlayVideo {
            showNotice("Couldn’t start AirPlay video.", for: .seconds(5))
        } else if changed, !quietly {
            showNotice(PlaybackFailure.change, for: .seconds(5))
        }
        live?.landed()
    }

    private func swap(to opened: Opened, automaticDrop: Bool = false) async {
        let (old, again) = (engine, opensAgain)
        // The old stream plays on while the new one loads; a later reload, or a stop, drops the one loading.
        let generation = reloadGeneration
        // Only a picture that isn't waiting is worth keeping: a starved stream holds the link the new one needs, and a
        // dead one holds "Reconnecting" up. Those are replaced at once.
        // `avoidMPV` with mpv still here: mpv is what failed.
        // Not a channel, whose provider may allow one line.
        let prerolls = !isLive && !airPlayVideo && !brokeDown && !isBuffering && (!playsInMPV || !avoidMPV)
        var preloaded: AVPlayer?
        var warm: (any PlaybackEngine, WarmUp)?
        if prerolls {
            slow?.cancel()
            swapping = true
            if opened.kind == .avPlayer {
                beginStream(opened, at: time)
                preloaded = await AVPlayerEngine.preroll(
                    makePlayer(opened.decision.url), at: { time }, plays: { pictureRuns },
                    while: { [self] in generation == reloadGeneration && !stopped && comes(opened) })
            } else if let engine = makeEngine(opened, warmsUp: true) {
                onWarmUp?(engine.layer)
                // Picture in Picture's window belongs to the player it shows (`opensBeside`), also when it opens only now.
                let state = await engine.warmUp(
                    at: { time },
                    while: {
                        generation == reloadGeneration && !stopped && !Task.isCancelled && comes(opened)
                            && !(again && pictureInPicture)
                    }, sleep: sleep)
                warm = (engine, state)
                // The film plays here, so it is a second connection that finds no way: this player changes it itself.
                // Nor does the picture stand still for words that aren't ready in time: the server sends them too.
                let words = opensForSubtitle && PlayerPolicy.isTextInFilm(subtitleIndex, in: streams)
                let fails = state == .failed || state == .loading && words || pictureInPicture
                if fails, again, !brokeDown, generation == reloadGeneration, !stopped, let old {
                    engine.close()
                    swapping = false
                    return await changeTracks(in: old)
                }
            }
            if generation == reloadGeneration, !stopped, !comes(opened, failed: warm?.1 == .failed) {
                warm?.0.close()
                swapping = false
                session.drop(opened.decision.url, of: copy.serverID)
                client.endConversion(of: opened.decision, session: opened.info.playSessionID)
                // A wait that began meanwhile went unnoted.
                if stalling { noteStall(AutomaticKeepUp.wait(afterPlaying: true, ahead: buffered - time)) }
                return stays(.failure(JellyfinError.server(status: 500)), quietly: automaticDrop)
            }
            // Its last frame stays up meanwhile, until the new picture is in place.
            if !stopped, generation == reloadGeneration, playsInMPV {
                // Closed under a subtitle still on its way, it would be asked for in yet another stream.
                session.servedSubtitle = nil
                // From here on this player is gone: a pick made now opens the next one, and none goes back to it.
                (opensAgain, closing) = (false, true)
                await old?.closeAndWait()
            }
            if generation == reloadGeneration { (swapping, closing) = (false, false) }
        }
        if isLive, !(opened.kind == .avPlayer && old === avEngine && !playerLost) {
            if !brokeDown { resumesAfterSwap = seekLanded ? showsPlaying : intendsToPlay ?? resumesAfterSwap }
            // From here on there is nothing to go back to, should another quality picked meanwhile be refused.
            brokeDown = true
            await old?.closeAndWait()
            await reporter.freeLine(of: current?.source)
        }
        guard !stopped, generation == reloadGeneration, engine === old else {
            warm?.0.close()
            if prerolls { client.endConversion(of: opened.decision, session: opened.info.playSessionID) }
            return
        }
        let changed = trackChanges.commit(.init(audio: audioIndex, subtitle: subtitleIndex))
        if changed.audio { rememberAudio() }
        if changed.subtitle { rememberSubtitle() }
        let ticks = reportPosition
        if warm?.1 == .ready, warm?.0.isNear(time) == false { warm?.1 = .loading }
        if !brokeDown { resumesAfterSwap = seekLanded ? showsPlaying : intendsToPlay ?? resumesAfterSwap }
        brokeDown = false
        slow?.cancel()
        lastMPVLoading = nil
        startTicks = ticks
        seekingTo = nil
        seekLanded = false
        standardStarted = false
        isBuffering = true
        // The new stream takes over here and `spin` speaks for it from now on. `reload` only returns after the
        // server has answered the playback report below, which would leave the spinner over the new picture, and the
        // new stream's own trouble unheard.
        (isSwitching, openingStream) = (false, false)
        openedWarm = preloaded != nil || warm?.1 == .ready
        spin(openedWarm ? .after(PlayerSpinner.delay) : .now)
        // mpv draws its own. Over Apple's player `loadPGS` says whether the track is another one.
        if opened.kind == .mpv { extras.pgs = [] }
        // AVPlayer's stream goes into the player it has, unless the new one came loaded in a player of its own. Nor from or
        // to a film that comes through this device: AirPlay is watched for beside that player (`PlayerSurfaceHandle`).
        let sameWay = (current?.renamed == nil) == (opened.renamed == nil)
        let kept = opened.kind == .avPlayer && preloaded == nil && !playerLost && sameWay ? avEngine : nil
        playerLost = false
        if kept == nil {
            // Ready, the new picture takes this one's place; until then its last frame stays up.
            if openedWarm, let avEngine { avEngine.letGo() } else { old?.close() }
            engine = nil
        }
        begin(opened)
        if let kept {
            loadPGS()
            let seconds = Double(ticks) / Double(PlaybackClock.tick)
            beginStream(opened, at: seconds)
            await kept.replace(with: opened.decision.url, at: seconds)
        } else {
            install(opened, loaded: preloaded, warm: warm)
            // The views know a new engine by its identity: it can't be made where the old one was.
            withExtendedLifetime(old) {}
        }
        // Loaded, its seek can wait for good on a server that hangs, with nobody watching until it lands. So can that of
        // the one asked for after it, which goes into the player there is.
        if opened.kind == .avPlayer, resumesAfterSwap { watchOpening() }
        if automaticDrop { showNotice(Self.lowered, for: .seconds(5)) }
        // A slow playback report must not delay the next stall decision.
        await reporter.announce(leftAt: ticks, waits: !automaticDrop, again: again)
    }

    // MARK: Chapters, scenes, picture subtitles

    private func loadExtras() {
        if let manifest = localManifest {
            extras.chapters = PlayerPolicy.chapters(item.chapters ?? [])
            // The server's own, else those the file names in its chapters, as when it is streamed.
            if let segments = localStore.segments(for: manifest), !segments.isEmpty { session.use(segments) }
            else { session.useNamedSegments(for: item) }
            if let seriesID = manifest.seriesID {
                episodes = SavedFile(store: localStore, manifest: manifest, among: localDownloads?.finished ?? []).episodes
                // The whole show once its server says: what isn't downloaded streams from there, and Up Next has no
                // gaps to step over. No answer leaves the downloads, without a word.
                tasks.append(Task { [weak self, client] in
                    guard let all = try? await client.episodes(seriesID: seriesID), let self,
                        all.contains(where: { $0.id == self.item.id }) else { return }
                    (knowsShow, episodes) = (true, all)
                })
            }
            return
        }
        if !isLive {
            let segments: Task<Void, Never> = Task { [weak session, client, itemID = copy.itemID] in
                await session?.loadSegments(from: client, itemID: itemID)
            }
            tasks.append(segments)
            extras.load(for: session, of: item, after: segments)
        }
        #if os(iOS)
        tasks.append(Task { [weak self] in
            for await path in bitrateNetworkPaths() where path != nil {
                await self?.networkChanged(onCellular: isOnCellularNetwork())
            }
        })
        #endif
        if item.seriesID != nil { tasks.append(Task { [weak self] in await self?.loadEpisodes() }) }
    }

    private func isPGS(_ index: Int?) -> Bool {
        PlayerPolicy.isPGS(index, in: streams)
    }

    private func loadLocalSubtitles() {
        guard engineKind == .avPlayer else { return }
        guard let manifest = localManifest else { (subtitles.file, extras.pgs) = (nil, []); return }
        (subtitles.file, extras.pgs) = SavedFile(store: localStore, manifest: manifest).subtitle(subtitleIndex, in: streams)
    }

    /// The subtitle picked is a file of its own beside the downloaded one.
    private var picksLocalFile: Bool {
        localManifest != nil && SavedFile.isFile(subtitleIndex, in: streams)
    }

    /// The subtitles Kinofin draws itself over AVPlayer: a download's sidecar file, or a picture track from the
    /// server. Called wherever AVPlayer gets a new item, so a switch from mpv or a reopened stream brings them back.
    private func loadPGS() {
        if localManifest != nil { loadLocalSubtitles() } else { extras.loadPGS() }
    }

    // MARK: Text subtitles

    /// Kinofin draws the text beside a file Apple's player plays. Not where mpv can play the film with it: an SDR one
    /// starts sooner there (1.5 s, not 2.7, at 60 ms and 40 Mbit/s), and its lines follow into Picture in Picture.
    private var drawsText: Bool { copy.isHDR || avoidMPV || makeMPV == nil }

    /// A file played as it is picks its own tracks in place, and Kinofin draws the rest (`extras`); a stream marks the
    /// asked-for subtitle as its default. false: AVPlayer doesn't list this track, and mpv is there to show it.
    @discardableResult private func showPickedSubtitle() async -> Bool {
        let picked = picksLocalFile || extras.text() != nil ? nil : subtitleIndex
        if PlayerPolicy.usesSourceTracks(method) {
            let engine = engine
            let shown = await engine?.selectInPlace(
                audio: nil, subtitle: picked, streams: streams, changed: [.subtitle])
            // A stream that took over meanwhile says the same as a track that isn't listed.
            guard shown == false, localManifest == nil, let picked, picked == subtitleIndex,
                PlayerPolicy.isPlainText(picked, in: streams), self.engine === engine, !openingStream
            else { return true }
            guard drawsText else { return false }
            extras.draw(unlisted: picked)
        } else {
            engine?.showServedSubtitle(
                isPGS(picked) ? nil : picked, asked: listedSubtitle, in: streams, of: copy, from: client
            ) { [weak self] in
                if let self, subtitleIndex == picked { subtitleUnavailable() }
            }
        }
        return true
    }

    /// In Picture in Picture and over AirPlay only AVPlayer can draw the lines.
    private func pictureMoved() {
        subtitles.pictureInPicture = pictureInPicture || airPlayVideo
        updateSubtitleLayout()
    }

    // MARK: Reporting

    /// Closes the picture first, then tells the server where playback got to; the caller waits for that report, unless
    /// `waits` is false: then it goes on by itself, and one the server doesn't take still reaches the queue.
    /// `handsOver`: another title is open already and plays next, once this one has let go of the sound (`closeAndWait`).
    public func stop(waits: Bool = true, handsOver: Bool = false) async {
        guard !stopped else { return }
        stopped = true
        ready?.close()
        ready = nil
        reporter.noteClosed()
        audioChange?.cancel()
        audioChange = nil
        session.stop()
        // Resumed at 85% and never opened, a stop would have Trakt count it as watched.
        if session.played { scrobble(.stop, percent) }
        progress?.cancel()
        slow?.cancel()
        stepDown?.cancel()
        runEnd?.cancel()
        noticeTimer.cancel()
        tasks.forEach { $0.cancel() }
        extras.stop()
        let position = reportPosition
        if handsOver { await engine?.closeAndWait() } else { engine?.close() }
        (engine, current) = (nil, nil)
        subtitles.stop()
        // Nobody waits for a channel's Stopped or its Close, and no download keeps its place.
        if let live {
            stay()
            live.letGo(after: reporter.end(at: 0))
            return
        }
        // Nothing played (closed at the question about HDR): a download keeps the place it has, as on the Mac.
        guard let report = reporter.end(at: position) else { return }
        // A download knows its place at once, as on the Mac: a server out of reach held the report for up to eighteen
        // seconds, and the film opened again meanwhile went back to its old place.
        if waits, localManifest == nil { await report.value }
        await closed?(position, PlaybackClock.ticks(duration), session.creditsTicks)
        if waits { await report.value }
    }

    public func inherit(quality: Quality?, timer: SleepTimer?, plays: Bool = true) {
        resumesAfterSwap = plays
        pickedQuality = quality
        if quality != nil { choseQuality = true }
        if let timer, SleepTimer.choices(live: isLive).contains(timer.choice) {
            session.setSleepTimer(timer.choice, until: timer.until)
        }
    }
    public func showNotice(_ text: String, for duration: Duration) {
        noticeTimer.show(text, for: duration)
    }
    public var moveItem: MergedItem?
    public func pauseForMove() -> Int64 {
        // As a press does, which holds for a title still on its way here: it started as it landed, beside the other's.
        setPlaying(false)
        guard !isLive else { return 0 }
        let now = brokeDown ? time : seekingTo ?? engine?.currentTime ?? time
        return PlaybackClock.ticks(now.isFinite ? now : time)
    }
    /// A move that didn't happen: playing on here again, as before it paused.
    public func resumeAfterMove() {
        endIntent()
        if !isPlaying, session.canResume() { setPlaying(true) }
    }
    public func searchSubtitles(language: String) async throws -> [RemoteSubtitle] {
        guard allowsSubtitleSearch else { return [] }
        return try await client.searchSubtitles(itemID: copy.itemID, language: language)
    }
    public func downloadSubtitle(_ subtitle: RemoteSubtitle) async throws {
        guard allowsSubtitleSearch else { throw JellyfinError.decoding }
        let added = try await SubtitleSearch.addedTrack(
            subtitle, client: client, copy: copy, streams: streams, sleep: sleep, while: { !stopped })
        guard !stopped else { return }
        audioIndex = SubtitleSearch.moved(audioIndex, from: streams, by: added)
        subtitleIndex = SubtitleSearch.moved(subtitleIndex, from: streams, by: added)
        listedSubtitle = SubtitleSearch.moved(listedSubtitle, from: streams, by: added)
        streams = added.streams
        guard playsInMPV else { select(subtitle: added.index); return }
        // The server may number its subtitle files anew with one more: nothing loaded before can be trusted.
        rememberBeforeReload()
        subtitleIndex = added.index
        await reload()
    }
    public var artworkClient: JellyfinClient { client }
    public func loadEpisodes() async {
        guard localManifest == nil, let series = item.seriesID, !episodesLoading else { return }
        episodesLoading = true; episodesFailed = false
        defer { episodesLoading = false }
        do { episodes = try await client.episodes(seriesID: series) }
        catch { if !Task.isCancelled { episodesFailed = true } }
    }
    public var percent: Double { PlayerPolicy.percent(time: time, duration: duration) }
    public var syncKey: String { SubtitleSync.key(serverID: copy.serverID, seriesID: item.seriesID, itemID: copy.itemID) }
    private var playerMemory: PlayerMemory { PlayerMemory(preferences: prefs) }

    public func setFills(_ value: Bool) {
        fills = value
        playerMemory.remember(fills, at: \.fills, for: syncKey)
    }

    public func setAudioOffset(_ value: Double) {
        audioOffset = SubtitleSync.stepped(value, by: 0, step: SubtitleSync.audioStep)
        engine?.setDelays(audio: audioOffset, subtitle: subtitleOffset)
        playerMemory.remember(audioOffset, at: \.audioOffset, for: syncKey)
    }

    public func applyPlaybackSettings() {
        #if os(iOS)
        engine?.setNightAudio(prefs.nightAudio)
        engine?.setVolumeBoost(prefs.volumeBoost)
        #endif
    }

    public func setSubtitleOffset(_ value: Double) {
        subtitleOffset = SubtitleSync.stepped(value, by: 0)
        engine?.setDelays(audio: audioOffset, subtitle: subtitleOffset)
        playerMemory.remember(subtitleOffset, at: \.subtitleOffset, for: syncKey)
        subtitles.offset = subtitleOffset
    }

    public func stepSubtitleOffset(by direction: Int) -> Bool {
        let next = SubtitleSync.stepped(subtitleOffset, by: direction)
        guard next != subtitleOffset else { return false }
        setSubtitleOffset(next)
        return true
    }

    public func finishTimelineScrub(at target: Double?) {
        if let target {
            let near = PlaybackClock.landsNear(target, from: time, duration: duration, chapters: chapterStarts)
            seek(to: target, near: near)
        }
        scrubbing = false
    }
    /// How much of the screen's foot the controls or the Up Next card cover.
    private var clearance: Double = PlayerGestures.controlsClearance
    public func setSubtitleClearance(_ value: Double) { clearance = value; updateSubtitleLayout() }
    /// The picture as the view lays it out, in points: the lines mpv draws are lifted as the app's own are, and mpv
    /// can't see the controls.
    private var picture: (height: Double, spaceBelow: Double) = (0, 0)
    public func setPicture(height: Double, spaceBelow: Double) {
        picture = (height, spaceBelow)
        updateSubtitleLayout()
    }
    public func updateSubtitleLayout() {
        let lift = PlayerGestures.subtitleLiftShare(pictureHeight: picture.height, spaceBelow: picture.spaceBelow, clearing: clearance)
        // Held, the timeline shows its scene where the lines would be. Picture in Picture is started from the controls,
        // which its window hasn't got.
        let lifted = clearance > 0 && !scrubbing && !pictureInPicture
        engine?.setSubtitlePosition(max(prefs.subtitlePosition, lifted ? lift : 0))
    }
    /// For the lines a player draws itself: the app's own follow Settings.
    public func setSubtitleStyle(_ style: SubtitleStyle?) {
        subtitles.style = style
        engine?.setSubtitleStyle(style ?? .system())
    }
    public func setSpeed(_ value: Float) {
        guard !isLive else { return }
        speed = PlayerSessionRules.speeds.min { abs($0 - value) < abs($1 - value) } ?? 1
        playerMemory.remember(speed, at: \.speed, for: syncKey)
        if !holding { engine?.rate = speed }
    }
    public func select(subtitle: Int?) {
        guard !isLive else { return }
        // A file played as it is has its text tracks inside for Apple's player to show, and Kinofin draws PGS over it
        // (`PhonePGSLines`): it plays on. Asked for again, the film went from AVPlayer to mpv, or the frame froze.
        // Not on a TV, where nothing is drawn over the picture: reopened, the server draws it in.
        // Nor does a converted stream reopen for a text track it lists, or for none.
        let listed =
            !PlayerPolicy.usesSourceTracks(method)
            && PlayerPolicy.switchesInStream(
                to: subtitle, asked: listedSubtitle, names: engine?.servedSubtitles ?? [], in: streams)
        // Nor in a stream another is about to take over from: that one was asked for without this pick.
        if !playsInMPV, !airPlayVideo, hasEngine, localManifest == nil, trackChanges.previous == nil, !openingStream,
            !brokeDown,
            listed
                || PlayerPolicy.switchesInFile(
                    from: subtitleIndex, to: subtitle, in: streams, method: method, drawsText: drawsText)
        {
            let previous = subtitleIndex
            subtitleIndex = subtitle
            rememberSubtitle()
            loadPGS()
            Task {
                guard await !showPickedSubtitle(), !stopped, trackChanges.previous == nil else {
                    return await reporter.progress()
                }
                subtitleIndex = previous
                rememberBeforeReload()
                subtitleIndex = subtitle
                reloadAfterTrackChange()
            }
            return
        }
        // A converted stream in mpv goes on as it is when the server draws neither track into it.
        // With another stream asked for or loading beside this one, that one must be asked for again with the new track.
        // Nor is anything picked in a stream that stopped: the next one is asked for with it.
        if subtitle == nil { dropSubtitlePlayer() }
        let beside = opensBeside(subtitle != subtitleIndex && PlayerPolicy.isPicture(subtitle, in: streams))
        let inFile = !openingStream && !swapping && !beside && mpvUsesSourceTracks
        let inPlace = !brokeDown && (inFile || (playsInMPV && seekLanded && !openingStream
            && trackChanges.previous == nil
            && !PlayerPolicy.subtitleReopens(from: subtitleIndex, to: subtitle, in: streams, reasons: reasons)))
        let reopens = !inPlace && localManifest == nil && hasEngine
        if reopens { rememberBeforeReload() }
        let previous = subtitleIndex
        subtitleIndex = subtitle
        if !reopens { rememberSubtitle() }
        if inPlace {
            // Before the stream lands, landing picks it.
            if seekLanded { showSubtitle(replacing: previous) }
            return
        }
        if localManifest != nil {
            loadLocalSubtitles()
            Task { await showPickedSubtitle() }
            return
        }
        reloadAfterTrackChange(beside: beside)
    }
    /// Shows the ticked subtitle in mpv while the picture plays on: a text track is loaded as its own file from the
    /// server, as another track inside the stream stops the picture. The lines already showing stay until it is here.
    /// One inside the film isn't waited for alone: from `servedSubtitleWait` on a second player opens the film with it,
    /// as for a picture subtitle, and the first of the two to have it shows it.
    private func showSubtitle(replacing previous: Int?) {
        guard let engine else { return }
        let index = subtitleIndex
        let inFilm = previous != index && mpvUsesSourceTracks && PlayerPolicy.isTextInFilm(index, in: streams)
        session.servedSubtitle = Task {
            // The last pick wins, Off included.
            @MainActor func current() -> Bool {
                !Task.isCancelled && !stopped && self.engine === engine && subtitleIndex == index
            }
            @MainActor func reopen(beside: Bool) {
                subtitleIndex = previous
                rememberBeforeReload()
                subtitleIndex = index
                // In a task of its own: the next stream ends this one, and so does the next pick.
                reloadAfterTrackChange(beside: beside)
            }
            /// True while a second player opens the film. None can over a picture that waits, or in Picture in Picture.
            @MainActor func opensFilm() -> Bool {
                guard inFilm, opensBeside(true) else { return false }
                if !openingStream { reopen(beside: true) }
                return true
            }
            guard current() else { return }
            var added = false
            if localManifest == nil {
                // Again each second, until one can.
                let late = Task {
                    while inFilm, (try? await sleep(PlayerPolicy.servedSubtitleWait)) != nil, current(), !opensFilm() {}
                }
                defer { late.cancel() }
                added = await engine.addServedSubtitle(
                    index, in: streams, of: copy, from: client, for: session, converted: !mpvUsesSourceTracks)
                guard current(), added || !opensFilm() else { return }
            }
            var shown = false
            // A converted stream's own tracks aren't the file's, so only an added file is looked for there.
            if index == nil || added || mpvUsesSourceTracks {
                shown = await engine.selectInPlace(audio: audioIndex, subtitle: index, streams: streams, changed: [.subtitle])
                guard current() else { return }
            }
            if !shown, !mpvUsesSourceTracks, previous != index { return reopen(beside: false) }
            if shown { dropSubtitlePlayer() } else { subtitleUnavailable() }
            Task { await reporter.progress() }
        }
    }

    /// A second player opens the film for another subtitle, and for no other sound.
    private var opensForSubtitle: Bool {
        guard openingStream, opensAgain, let previous = trackChanges.previous else { return false }
        return previous.audio == audioIndex
    }

    /// That one isn't needed: the player on screen shows the subtitle, or none is wanted any more. It is if that player
    /// broke down.
    private func dropSubtitlePlayer() {
        guard opensForSubtitle, !brokeDown else { return }
        reloadGeneration += 1
        (openingStream, swapping, isSwitching) = (false, false, false)
        _ = trackChanges.commit(.init(audio: audioIndex, subtitle: subtitleIndex))
        previousQuality = nil
    }

    /// Unticked, so nothing claims subtitles that aren't there.
    private func subtitleUnavailable() {
        trackChanges.dropSubtitle()
        subtitleIndex = nil
        showNotice(SubtitleTrackMatch.unavailable, for: .seconds(5))
    }

    public func select(audio: Int) {
        guard !isLive else { return }
        audioChange?.cancel()
        // While another stream is loading, a pick is asked for again with the new track, not made in place on the one
        // about to go: the answer on its way was asked for with the old one.
        let item = avPlayer?.currentItem
        let beside = opensBeside(audio != audioIndex)
        if PlayerPolicy.usesSourceTracks(method), !brokeDown, let engine,
            !openingStream, playsInMPV ? !swapping && !beside : item != nil && trackChanges.previous == nil
        {
            audioChange = Task {
                defer { if !Task.isCancelled { audioChange = nil } }
                guard !Task.isCancelled, self.engine === engine else { return }
                let selected = await engine.selectInPlace(audio: audio, subtitle: subtitleIndex, streams: streams, changed: [.audio])
                guard !Task.isCancelled, !stopped, self.engine === engine, avPlayer?.currentItem === item
                else { return }
                await finishAudioChange(audio, selected: selected)
            }
            return
        }
        audioChange = nil
        guard localManifest == nil else { return }
        rememberBeforeReload()
        audioIndex = audio
        reloadAfterTrackChange(beside: beside)
    }

    private func finishAudioChange(_ audio: Int, selected: Bool) async {
        guard selected else { showNotice(AudioTrackMatch.unavailable, for: .seconds(5)); return }
        audioIndex = audio
        rememberAudio()
        await reporter.progress()
    }
    /// The keyboard's C, S and A, from the iPad's Playback menu or the iPhone's keys, as on the Mac.
    public func toggleSubtitles() {
        select(subtitle: TrackDefaults.toggled(subtitleIndex, in: streams, prefs: prefs.tracks(forShow: syncKey)))
    }
    public func nextSubtitle() { select(subtitle: TrackDefaults.next(after: subtitleIndex, in: streams, type: .subtitle)) }
    public func nextAudio() {
        if let index = TrackDefaults.next(after: audioIndex, in: streams, type: .audio) { select(audio: index) }
    }
    public func hasTrack(_ type: StreamKind) -> Bool { streams.contains { $0.type == type } }

    /// Whether a second player opens the film for a track picked now, as one does for another quality. For another
    /// sound, or a subtitle read from the film (`reads`), mpv throws away all it has loaded and reads it again: from a
    /// server 60 ms away the picture stood still for 2 s, on a slow line for 4. Not in Picture in Picture, whose window
    /// belongs to the player it shows.
    private func opensBeside(_ reads: Bool) -> Bool {
        guard mpvUsesSourceTracks, localManifest == nil, seekLanded, !brokeDown, !pictureInPicture else { return false }
        // Picked while one loads for the last pick: that one is replaced.
        return openingStream || swapping ? opensAgain : reads && !isBuffering
    }

    private func changeTracks(in engine: any PlaybackEngine) async {
        _ = await engine.selectInPlace(audio: audioIndex, subtitle: subtitleIndex, streams: streams, changed: [.audio])
        guard !stopped, self.engine === engine else { return }
        let changed = trackChanges.commit(.init(audio: audioIndex, subtitle: subtitleIndex))
        if changed.audio { rememberAudio() }
        if changed.subtitle { rememberSubtitle() }
        previousQuality = nil
        showSubtitle(replacing: subtitleIndex)
        await reporter.progress()
    }

    private func reloadAfterTrackChange(beside: Bool = false) {
        // Supersede the in-flight request before it can commit selections from an earlier request.
        reloadGeneration += 1
        let generation = reloadGeneration
        // With the tracks as they are now: a subtitle found since has moved their numbers.
        var again = beside ? current : nil
        again?.source.mediaStreams = streams
        Task { [again] in
            guard reloadGeneration == generation else { return }
            await reload(again: again)
        }
    }

    private func rememberAudio() {
        if let stream = streams.first(where: { $0.type == .audio && $0.index == audioIndex }) {
            TrackDefaults.remember(audio: stream, forShow: item.seriesID == nil ? nil : syncKey, in: prefs)
        }
    }

    private func rememberSubtitle() {
        TrackDefaults.remember(subtitle: streams.first { $0.type == .subtitle && $0.index == subtitleIndex },
            among: streams, forShow: item.seriesID == nil ? nil : syncKey, film: syncKey, in: prefs)
    }

    private func rememberBeforeReload() {
        guard hasEngine, trackChanges.previous == nil else { return }
        trackChanges.stage(.init(audio: audioIndex, subtitle: subtitleIndex))
        previousQuality = (pickedQuality, choseQuality)
    }

    /// The choices of the stream still playing, when the one asked for didn't come; false with none to put back.
    @discardableResult private func restoreBeforeReload() -> Bool {
        guard let previous = trackChanges.takePrevious() else { return false }
        (audioIndex, subtitleIndex) = (previous.audio, previous.subtitle)
        if let previousQuality { (pickedQuality, choseQuality) = previousQuality }
        previousQuality = nil
        return true
    }
    public func chooseQuality(_ value: Quality) async {
        guard allowsQualityChange else { showNotice("Playing the downloaded copy.", for: .seconds(5)); return }
        rememberBeforeReload()
        choseQuality = true
        stepDown?.cancel()
        await changeQuality(value)
    }

    private func clearsHDR(_ opened: Opened) -> Bool {
        guard !acceptedSDR, !isLive else { return true }
        // A download is the same file every time: asked once.
        if localManifest != nil, playerMemory.changes(for: syncKey).playsHDRInMPV == true { return true }
        if forcedQualityLimit != nil { return true }
        if airPlayVideo { return true }
        let losesHDR = opened.decision.method == .transcode || opened.kind == .mpv
        if copy.isHDR, opened.kind == .mpv, losesHDR, alternatives.isEmpty {
            question = PlayerPolicy.hdrInMPV(on: deviceIdiom)
            pendingSDR = opened
            return false
        }
        let plan = PlayerPolicy.hdrPlan(copy: copy, alternatives: alternatives, decision: opened.decision,
            losesHDR: losesHDR, device: deviceIdiom)
        switch plan {
        case .fallBack(let other, let reason): handOff(to: other, reason: reason); return false
        case .ask(let text, _): question = text; pendingSDR = opened; return false
        default: return true
        }
    }
    public func acceptSDR() async {
        guard let pending = pendingSDR else { return }
        pendingSDR = nil; question = nil; acceptedSDR = true
        if localManifest != nil { playerMemory.remember(true, at: \.playsHDRInMPV, for: syncKey) }
        if hasEngine { return await swap(to: pending) }
        // The button is a press of Play, whatever was pressed while the server was asked.
        if !showsPlaying { togglePlayback() }
        await playOpened(pending)
    }
    public func declineSDR() {
        pendingSDR = nil; question = nil
        // With the old stream stopped there is nothing to go back to.
        if !hasEngine || brokeDown { ended = true } else { restoreBeforeReload() }
    }
    package var nextEpisode: BaseItem? {
        if let queue { return queue.first }
        return PlayerPolicy.episode(item, in: episodes, directly: localManifest != nil && !knowsShow)
    }

    /// Another copy picks up where this one left off.
    private func handOff(to other: PlayableCopy, reason: String) {
        let tracks = (PlayerPolicy.carried(audioIndex, type: .audio, from: streams, to: other.source.mediaStreams),
            PlayerPolicy.carried(subtitleIndex, type: .subtitle, from: streams, to: other.source.mediaStreams))
        fallback?(other, PlaybackClock.ticks(time), reason, tracks)
    }

    /// The copy that takes over when this one won't open: none while a stream plays, which goes on as it is.
    private var nextCopy: PlayableCopy? {
        guard !handedOff, fallback != nil, !hasEngine || brokeDown else { return nil }
        return alternatives.first { $0.serverID != copy.serverID }
    }

    /// A copy that won't open, or keep streaming after its own recovery, hands over to a copy on another server
    /// before the error shows. Each copy is tried once: TouchPlayback leaves the tried ones out of `alternatives`.
    private func failOver() -> Bool {
        guard let other = nextCopy else { return false }
        handedOff = true
        playerLog.notice("Failing over from \(self.copy.serverID, privacy: .public) to \(other.serverID, privacy: .public)")
        handOff(to: other, reason: "\(copy.serverName) couldn’t play it.")
        return true
    }

    #if DEBUG
    public func freezeEngine(_ kind: Engine) {
        engineKind = kind
        engineReason = kind == .mpv ? "These subtitles keep their own style." : nil
    }
    public func freezeMethod(_ method: PlayMethod) { self.method = method }
    public func freezePanels(episodes: [BaseItem], streams: [MediaStream], next: BaseItem? = nil, asks: Bool = false) {
        self.episodes = episodes; self.streams = streams
        session.freezeUpNext(next, asks: asks)
        audioIndex = streams.first { $0.type == .audio }?.index
        subtitleIndex = streams.first { $0.type == .subtitle }?.index
    }
    #endif


}

/// Whether this device decodes AV1 in hardware: only then is it asked for as it is.
enum VTCapabilities {
    static var av1: Bool {
        #if canImport(VideoToolbox)
        VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)
        #else
        false
        #endif
    }
}
