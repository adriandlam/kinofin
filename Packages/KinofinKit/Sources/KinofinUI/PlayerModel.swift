import AVFoundation
import CoreAudio
import Foundation
import KinofinKit
import KinofinModels
import Observation
import VideoToolbox

/// One title playing: asks the server how to serve the copy, opens the URL in a `PlaybackEngine` at the chosen
/// start position, and tells the server where playback is: at the start, every 10 s, on pause and seek, and
/// at the end.
@MainActor @Observable final class PlayerModel {
    let copy: PlayableCopy
    let title: String
    /// The title playing, for the heading and the Episodes button; nil in tests.
    let item: BaseItem?
    /// A TV channel: what is on, and its place at the server. nil for everything else, which plays as it always did.
    let live: LivePlayback?
    var isLive: Bool { live != nil }
    private(set) var engine: (any PlaybackEngine)?
    /// AVPlayer when it plays the title: AirPlay's button routes it.
    var player: AVPlayer? { (engine as? AVPlayerEngine)?.player }
    /// Where playback is, in seconds, for the timeline.
    private(set) var time: Double = 0 { didSet { extras.follow(time) } }
    /// The title's length in seconds; 0 until known.
    private(set) var duration: Double = 0
    /// How far the player has loaded, in seconds.
    private(set) var buffered: Double = 0
    /// Playing, or waiting to play; false when paused.
    private(set) var isPlaying = false {
        didSet {
            session.paused = !isPlaying
            // One that is still opening is no pause: it lands at the broadcast.
            live?.playing(isPlaying || opening)
        }
    }
    /// Play/pause as every control draws it. Until a stream lands the player says paused, or nothing (mpv), and what
    /// the title will do counts: the button said Play beside the spinner, and the first press on it paused nothing.
    var showsPlaying: Bool { opening && error == nil ? wantsPlaying && !session.asleep : isPlaying }
    /// A stream is on its way: the first, or one asked for again.
    private var opening: Bool { !seekLanded || session.broken }
    /// Whether the picture runs, and with it the clock others show (Control Center): not while a stream that broke is
    /// asked for again, though the button says that the title plays on.
    var pictureRuns: Bool { showsPlaying && isPlaying && !isBuffering }
    /// Where chapters start, in seconds.
    var chapters: [Double] { extras.chapterStarts }
    /// Chapters, scene thumbnails and picture subtitles, as they come in.
    let extras: PlayerExtras
    /// The playing title's tracks, and the ones chosen.
    private(set) var streams: [MediaStream] = []
    private(set) var audioIndex: Int?
    private(set) var subtitleIndex: Int?
    /// Counts the player's jumps in time (seeks, skips), so Now Playing can follow them.
    private(set) var jumps = 0
    /// How the server serves the copy, and why it converts; for the playback info panel.
    private(set) var method: PlayMethod?
    private(set) var reasons: [String] = []
    /// The text subtitle the stream was asked for with.
    private var listedSubtitle: Int?
    /// The bitrate the server was asked to keep this stream under, when it was: Settings' limit on a conversion, or
    /// the Playback menu's. nil plays the file's own.
    private(set) var limit: Int?
    /// This copy would be re-encoded to SDR and no other copy avoids it: asked before it plays.
    private(set) var question: String?
    /// Another copy plays instead, from where this one is; the library opens it with a corner card.
    private(set) var fallback: Fallback?
    /// Seconds the subtitles are shown late, early when negative: for dialogue the file's subtitles miss. Remembered
    /// for the show (a film: the title) on this server.
    private(set) var subtitleOffset: Double = 0
    /// Text subtitles while they are moved: AVPlayer can't move its own, so the app draws them then.
    @ObservationIgnored let subtitles = TextSubtitles()

    // MARK: Engine

    /// What plays the title. AVPlayer unless mpv was asked for, or would keep what AVPlayer loses (`EngineChoice`).
    private(set) var engineKind: Engine = .avPlayer
    /// Why mpv plays it, in words; nil under AVPlayer, or when the person chose mpv.
    private(set) var mpvReason: String?
    /// Seconds the audio is played late, early when negative; mpv only. Remembered as the subtitle delay is.
    private(set) var audioOffset: Double = 0
    /// Playback › Reduce Loud Sounds, for every title; mpv only.
    private(set) var reduceLoudSounds = false
    var mpvAvailable: Bool { mpv != nil }
    nonisolated static let mpvLimits = "Picture in Picture and AirPlay video aren’t available with mpv."
    /// Not from a server that only this Mac can ask (`AVPlayer.airPlaysVideo`).
    var airPlaysVideo: Bool { saved != nil || !ServerAccess.isGuarded(client.baseURL) }
    /// AirPlay's list of TVs opens. A TV fetches the film itself and can't come to this Mac for it: one that comes under
    /// another name (`RenamedFilm`) is asked of its server from here on, which repackages it.
    func airPlayOpens() {
        // Again after a time its server had no answer, not while one is on its way.
        guard current?.renamed != nil, session.renames || !openingStream, let engine = engine as? AVPlayerEngine
        else { return }
        session.renames = false
        // In the player the list is for: a TV picked before the server has answered is this one's.
        (engine.rules.keepsPlayer, engine.rules.externalPlayback) = (true, true)
        Task { await reload() }
    }
    @ObservationIgnored private let mpv: (@MainActor (MPVMedia) -> any PlaybackEngine)?

    /// The engine the person picked, for this show or in Settings; nil leaves it to `EngineChoice`.
    private var asked: Engine? {
        guard mpv != nil else { return .avPlayer }
        if let engine = prefs.engine(for: syncKey) { return engine }
        switch prefs.engineSetting {
        case .automatic: return nil
        case .avPlayer: return .avPlayer
        case .mpv: return .mpv
        }
    }

    /// The engine playing now; `engineKind` is the one being opened while a switch waits on the server.
    private var liveKind: Engine { engine is AVPlayerEngine ? .avPlayer : .mpv }
    /// Where the stream playing is fetched from (`PlaybackSession.route`).
    @ObservationIgnored private var liveRoute: URL?
    /// What Play with mpv or AVPlayer changed, put back when the SDR question it raised is cancelled.
    @ObservationIgnored private var unswitch: (kind: Engine, saved: Engine?, reason: String?)?

    /// Play with mpv, or with AVPlayer: the other engine from where playback is, remembered for the show. AVPlayer
    /// asks first when it would re-encode HDR, as at the start.
    func switchEngine() async {
        guard mpv != nil, engine != nil, !stopped, error == nil, question == nil, !isLive else { return }
        if engineKind == .mpv, needsMPV { return say("Only mpv can play this file.") }
        unswitch = (engineKind, prefs.engine(for: syncKey), mpvReason)
        engineKind = engineKind == .mpv ? .avPlayer : .mpv
        prefs.setEngine(engineKind, for: syncKey)
        mpvReason = nil
        await reload()
    }

    /// The audio a step (50 ms) later for each of `steps`, earlier when negative; mpv only.
    func moveAudio(by steps: Int) {
        setAudioOffset(SubtitleSync.stepped(audioOffset, by: steps, step: SubtitleSync.audioStep))
    }

    func resetAudioOffset() { setAudioOffset(0) }

    /// The Sync slider's value, held to its range; the model takes the nearest step.
    var audioSlider: Double {
        get { min(max(audioOffset, SubtitleSync.sliderRange.lowerBound), SubtitleSync.sliderRange.upperBound) }
        set { setAudioOffset(SubtitleSync.stepped(newValue, by: 0, step: SubtitleSync.audioStep)) }
    }

    /// The audio playing is Dolby Digital or Dolby Digital Plus, whose mix carries the compression Reduce Loud Sounds
    /// applies.
    var dolbyAudio: Bool {
        let audio = streams.filter { $0.type == .audio }
        let playing = audio.first { $0.index == audioIndex } ?? audio.first { $0.isDefault == true } ?? audio.first
        return ["ac3", "eac3"].contains(playing?.codec?.lowercased())
    }

    func toggleReduceLoudSounds() {
        guard engineKind == .mpv else { return }
        reduceLoudSounds.toggle()
        prefs.reduceLoudSounds = reduceLoudSounds
        if let engine { applyAudioSettings(to: engine) }
    }

    /// Night Audio and Volume Boost, as Settings has them now: in the title playing too. Night Audio evens loud sounds out
    /// by itself, so Reduce Loud Sounds is said last, and off only with both off.
    func applyAudioSettings(to engine: any PlaybackEngine) {
        engine.setNightAudio(prefs.nightAudio)
        engine.setVolumeBoost(prefs.volumeBoost)
        engine.setReduceLoudSounds(reduceLoudSounds || prefs.nightAudio)
    }

    private func setAudioOffset(_ offset: Double) {
        guard offset != audioOffset else { return }
        audioOffset = offset
        engine?.setDelays(audio: offset, subtitle: subtitleOffset)
        memory.remember(offset, at: \.audioOffset, for: syncKey)
    }

    private var syncKey: String { SubtitleSync.key(serverID: copy.serverID, seriesID: item?.seriesID, itemID: copy.itemID) }
    private var memory: PlayerMemory { PlayerMemory(preferences: prefs) }
    /// An episode's show, whose tracks a pick here sets; nil for a film, whose picks become the defaults.
    private var showKey: String? { item?.seriesID == nil ? nil : syncKey }
    /// What decides the tracks: the show's picks over the defaults.
    var trackPrefs: TrackPrefs { prefs.tracks(forShow: syncKey) }

    /// The subtitles a step (100 ms) later for each of `steps`, earlier when negative.
    func moveSubtitles(by steps: Int) { setSubtitleOffset(SubtitleSync.stepped(subtitleOffset, by: steps)) }

    /// The Delay slider's value: the delay, resting at the slider's end past it; set, the nearest step.
    var subtitleSlider: Double {
        get { min(max(subtitleOffset, SubtitleSync.sliderRange.lowerBound), SubtitleSync.sliderRange.upperBound) }
        set { setSubtitleOffset(SubtitleSync.stepped(newValue, by: 0)) }
    }

    func resetSubtitleOffset() { setSubtitleOffset(0) }

    private func setSubtitleOffset(_ offset: Double) {
        guard offset != subtitleOffset else { return }
        subtitleOffset = offset
        subtitles.offset = offset
        engine?.setDelays(audio: audioOffset, subtitle: offset)
        memory.remember(offset, at: \.subtitleOffset, for: syncKey)
    }
    /// Skips, Up Next, Still Watching and the sleep timer.
    let session: PlaybackSession
    /// A panel is open, or the timeline held: the countdown waits.
    @ObservationIgnored var panelOpen = false
    @ObservationIgnored var scrubbing = false
    /// The show's episodes, for Up Next and the Episodes panel; empty for a movie.
    private(set) var episodes: [BaseItem] = []
    /// The episode after this one, once known; shuffling, the queue's next title.
    private(set) var next: BaseItem?
    /// Playing through a queue (Shuffle, a playlist): Up Next follows it, not the show's order.
    let shuffling: Bool
    /// Plays an episode in this player's place; the library owns that.
    @ObservationIgnored var onPlayNext: ((_ episode: BaseItem, _ fromStart: Bool, _ unattended: Int) -> Void)?
    /// The Up Next card went up for this episode: the time to fetch what playing it will ask for.
    @ObservationIgnored var onUpNext: ((BaseItem) -> Void)?
    var volume: Float = 1 {
        didSet {
            engine?.volume = session.effectiveVolume(volume)
            if volume != oldValue { reportNow() }
        }
    }
    var muted = false {
        didSet {
            engine?.muted = muted
            if muted != oldValue { reportNow() }
        }
    }
    /// What the volume bar shows: empty while muted. Moving it sets the volume and unmutes, unless it's at nothing.
    var shownVolume: Float {
        get { muted ? 0 : volume }
        set {
            volume = newValue
            muted = newValue == 0
        }
    }
    /// Why playback stopped; the player closes and a corner card says it.
    var error: String?
    private(set) var isBuffering = true
    /// Also while the next title is looked for: this one's last frame may stand still until it is found.
    var showsSpinner: Bool { session.findsNext || isBuffering && error == nil }
    /// Played to the end; the player closes.
    private(set) var ended = false

    @ObservationIgnored private(set) var client: JellyfinClient
    @ObservationIgnored private let startPosition: PlaybackStart
    /// Tracks another device picked along with this copy (its indexes belong to it); -1 is subtitles off.
    @ObservationIgnored private let remoteTracks: (audio: Int?, subtitle: Int?)
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let makePlayer: @MainActor (URL) -> AVPlayer
    private let reporter: PlaybackReporter
    @ObservationIgnored private var position: Int64 = 0
    @ObservationIgnored private var startTicks: Int64 = 0
    @ObservationIgnored private var progress: Task<Void, Never>?
    @ObservationIgnored private var awake: NSObjectProtocol?
    @ObservationIgnored private var stall: Task<Void, Never>?
    /// Trakt, told of a start or resume, a pause and the stop, with how far through (percent). Never waited for.
    @ObservationIgnored private let scrobble: @MainActor (TraktScrobble.Action, Double) -> Void
    /// Once the Stopped report has gone: whether the title was watched through, for Remove Watched Downloads.
    @ObservationIgnored private let sessionEnded: @MainActor (Bool) -> Void
    @ObservationIgnored let prefs: Preferences
    @ObservationIgnored let alternatives: [PlayableCopy]
    /// Those that gave way to this copy already: two that would both lose their HDR took turns for good.
    @ObservationIgnored let tried: Set<PlayableCopy.ID>
    /// The download playing, in place of its server's stream.
    @ObservationIgnored let saved: SavedFile?
    /// Where it stopped, before its server is told: a download's own details keep it.
    @ObservationIgnored private let closed: @MainActor (_ ticks: Int64, _ runtime: Int64, _ credits: Int64?) -> Void
    /// What waits on the question: the first opening, or a track change and the subtitle it replaced.
    @ObservationIgnored private var pending: (opened: Opened, reload: Bool)?

    /// `sleep` times the progress reports and `makePlayer` opens the URL; tests replace both.
    init(
        copy: PlayableCopy, client: JellyfinClient, start: PlaybackStart, title: String = "", item: BaseItem? = nil,
        alternatives: [PlayableCopy] = [], saved: SavedFile? = nil, prefs: Preferences = .shared,
        tried: Set<PlayableCopy.ID> = [], unattended: Int = 0, sleepTimer: SleepTimer? = nil,
        quality picked: Quality? = nil, queue: [BaseItem]? = nil,
        tracks remoteTracks: (audio: Int?, subtitle: Int?) = (nil, nil),
        scrobble: @escaping @MainActor (TraktScrobble.Action, Double) -> Void = { _, _ in },
        reported: @escaping @MainActor (StateChange.Kind?) async -> Void = { _ in },
        ended: @escaping @MainActor (Bool) -> Void = { _ in },
        closed: @escaping @MainActor (_ ticks: Int64, _ runtime: Int64, _ credits: Int64?) -> Void = { _, _, _ in },
        now: @escaping () -> Date = { .now },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        makePlayer: @escaping @MainActor (URL) -> AVPlayer = { AVPlayer.opening($0) },
        mpv: (@MainActor (MPVMedia) -> any PlaybackEngine)? = Engines.mpv
    ) {
        var live: LivePlayback?
        if let item, item.type == .channel {
            live = LivePlayback(channel: item, serverID: copy.serverID, client: client, now: now, sleep: sleep)
        }
        self.live = live
        self.copy = copy
        self.client = client
        self.remoteTracks = live == nil ? remoteTracks : (nil, nil)
        // A channel has no end for a film's timer to wait for.
        let timer = live != nil && sleepTimer?.choice == .endOfTitle ? nil : sleepTimer
        session = PlaybackSession(prefs: prefs, unattended: unattended, sleepTimer: timer, now: now, sleep: sleep)
        extras = PlayerExtras(client: client, copy: copy, subtitles: subtitles)
        reporter = PlaybackReporter(client: client, copy: copy, item: item, session: session, defaults: prefs.defaults)
        // A limit carried in from another title never costs this one its HDR: no row here said SDR.
        if copy.isHDR, case .limit = picked { self.picked = nil } else { self.picked = picked }
        (shuffling, next) = (queue != nil, queue?.first)
        self.startPosition = live == nil ? start : .exact(0)
        self.title = title
        self.item = item
        self.alternatives = alternatives
        self.tried = tried
        self.saved = saved
        self.closed = closed
        self.prefs = prefs
        streamRate = prefs.streamRate(for: copy.serverID)
        self.scrobble = scrobble
        self.sessionEnded = ended
        self.sleep = sleep
        noticeTimer = PlayerNoticeTimer(sleep: sleep)
        self.makePlayer = makePlayer
        self.mpv = mpv
        // Fill isn't the show's here: it stays one setting for every title.
        let changes = PlayerMemory(preferences: prefs).changes(
            for: SubtitleSync.key(serverID: copy.serverID, seriesID: item?.seriesID, itemID: copy.itemID))
        (audioOffset, subtitleOffset, speed) = (changes.audioOffset, changes.subtitleOffset, changes.speed)
        if live != nil { speed = 1 }
        subtitles.offset = subtitleOffset
        reduceLoudSounds = prefs.reduceLoudSounds
        // Where a channel stood is no news to anybody: it waits for no server, and marks nothing.
        if live == nil { reporter.reported = reported }
        reporter.state = { [weak self] in
            guard let self else { return nil }
            position = reportPosition
            // As the button says: Play and Pause on another device are one toggle, and that goes by the button.
            return .init(
                position: position, playing: showsPlaying, volume: volume, muted: muted,
                tracks: TrackChoice(audio: audioIndex, subtitle: subtitleIndex))
        }
        extras.pgsTrack = { [weak self] in
            // mpv draws PGS itself.
            guard let self, engineKind == .avPlayer, isPGS(subtitleIndex) else { return nil }
            return PlayerPolicy.track(subtitleIndex, type: .subtitle, in: streams)
        }
        extras.text = { [weak self] in
            guard let self, engineKind == .avPlayer, saved == nil, PlayerPolicy.usesSourceTracks(method) else {
                return nil
            }
            return extras.drawn(subtitleIndex, in: streams)
        }
        extras.pgsFailed = { [weak self] in self?.subtitleUnavailable() }
        // A channel's clock starts anew with each stream, and says nothing of whether one that stops again got further.
        session.position = { [weak self] in
            guard let self, !isLive else { return (0, 0) }
            return (time, duration)
        }
        session.next = { [weak self] in self?.next }
        session.isEpisode = item?.type == .episode
        session.seek = { [weak self] in self?.seekOnEngine(to: $0) }
        session.pause = { [weak self] in
            guard let self else { return }
            self.engine?.pause()
            self.isPlaying = false
            Self.log.notice("The sleep timer paused playback at \(PlaybackClock.text(self.time), privacy: .public)")
        }
        session.applyVolume = { [weak self] in
            guard let self else { return }
            self.engine?.volume = self.session.effectiveVolume(self.volume)
        }
        session.onRefused = { [weak self] in self?.streamRefused() }
        session.onPlayNext = { [weak self] in self?.onPlayNext?($0, $1, $2) }
        session.onUpNext = { [weak self] in self?.onUpNext?($0) }
        session.onSleepTimer = { [weak self] in self?.onSleepTimer?($0) }
        live?.tooLong = { [weak self] in
            guard let self, !stopped, error == nil else { return }
            callOff()
            channelFailed("no picture in time")
        }
    }

    #if DEBUG
    /// Snapshots only: the model held at one moment of a title.
    func freeze(
        time: Double, duration: Double, buffered: Double, chapters: [Double], playing: Bool, streams: [MediaStream] = [],
        audio: Int? = nil, subtitle: Int? = nil, next: BaseItem? = nil, episodes: [BaseItem] = [],
        pgs: [PGSDisplaySet] = []
    ) {
        extras.pgs = pgs
        extras.chapters = PlayerPolicy.chapters(chapters.map { Chapter(startPositionTicks: PlaybackClock.ticks($0)) })
        (self.next, self.episodes) = (next, episodes)
        (self.time, self.duration, self.buffered, isPlaying) = (time, duration, buffered, playing)
        (self.streams, audioIndex, subtitleIndex) = (streams, audio, subtitle)
        isBuffering = false
    }
    #endif

    /// The run of quick skips one way, shown beside the picture: "15s" after three of 5 (`SeekNudge`).
    private(set) var nudge: SeekRun?
    private var nudgeEnd: Task<Void, Never>?

    func seek(by seconds: Double) {
        guard !isLive else { return }
        nudge = SeekRun.adding(seconds, to: nudge)
        nudgeEnd?.cancel()
        nudgeEnd = Task { [weak self] in
            try? await Task.sleep(for: SeekRun.window)
            if !Task.isCancelled { self?.nudge = nil }
        }
        seek(to: time + seconds)
    }

    func seek(to seconds: Double, near: Bool = false) {
        guard engine != nil else { return }
        session.noteInput()
        seekOnEngine(to: seconds, near: near)
    }

    /// Clicked or let go of on the timeline.
    func seek(onTimeline place: Double) {
        seek(to: place, near: PlaybackClock.landsNear(place, from: time, duration: duration, chapters: chapters))
    }

    private func seekOnEngine(to seconds: Double, near: Bool = false) {
        guard let engine, !isLive else { return }
        let target = PlaybackClock.seekTarget(seconds, duration: duration)
        seekedAt = .now
        time = target
        seekingTo = target
        // AVPlayer ends a seek at once in a stream that hasn't loaded: what is left to say where the next one opens.
        if !seekLanded { startTicks = PlaybackClock.ticks(target) }
        steady = false
        updateBuffering()
        subtitles.flush()
        if near { engine.seek(near: target) } else { engine.seek(to: target) }
    }

    /// Where the last seek is headed until it lands (`.jumped`): AVPlayer's clock says where it was while it seeks and
    /// loads, and the timeline, the countdowns and Now Playing went back there in between (owner: the timeline didn't
    /// move until it loaded, 2026-12-06).
    @ObservationIgnored private var seekingTo: Double?

    private func endSeek() {
        seekingTo = nil
        updateBuffering()
    }

    /// Where playback is, for the server and a new stream: a seek under way is where it is headed; an engine that
    /// hasn't landed, the last tick. A stream that stopped has no say: `time` holds where it did, or was sought.
    private var clock: Double {
        if session.broken { return time }
        return seekingTo ?? engine?.currentTime ?? Double(position) / Double(PlaybackClock.tick)
    }

    /// Where the title opens again, on another copy or for Try Again. Before it first opens the clock still says 0, so
    /// that is where it was asked to start.
    var place: PlaybackStart { engine == nil ? startPosition : .exact(reportPosition) }

    private var reportPosition: Int64 {
        guard !isLive else { return 0 }
        return PlaybackClock.reportTicks(
            current: PlaybackClock.ticks(clock), start: startTicks,
            seekLanded: seekLanded || session.broken, seekingTo: seekingTo)
    }

    /// Seconds loaded past the playhead at the last tick.
    @ObservationIgnored private var ahead: Double = 0

    /// Playback stalled (or resumed): a stall that lasts `stallLimit` ends playback with the reason. A wait while
    /// playing that lasts `longStall`, or the second starved one inside `stallWindow`, first lowers quality.
    func noteStall(_ waiting: Bool, _ wait: AutomaticKeepUp.Wait = .starved) {
        // A new stream is loading beside this one and replaces it either way. A download has no link to be slow.
        guard saved == nil, !swapping, !openingStream else { return }
        stall?.cancel()
        stall = nil
        slow?.cancel()
        slow = nil
        guard waiting else { return }
        armStall()
        guard AutomaticKeepUp.record(wait, at: .now, afterSeek: &seekedAt, stalls: &stalls) else { return }
        if stalls.count >= 2 {
            fellBehind()
        } else {
            slow = Task { [weak self, sleep] in
                do { try await sleep(KeepUpOffer.longStall) } catch { return }
                guard !Task.isCancelled else { return }
                self?.fellBehind(longWait: true)
            }
        }
    }

    /// The stall's deadline, from now. Set again each time the engine sees bytes arrive (`.loading`): a link slower
    /// than the stream still fills toward playing, and a restart would throw away what it loaded.
    private func armStall() {
        stall?.cancel()
        stall = Task { [weak self, sleep] in
            repeat {
                do { try await sleep(KeepUpOffer.stallLimit) } catch { return }
            } while await self?.waitsToBegin() == true
            guard let self, !Task.isCancelled else { return }
            // Spent: bytes arriving during the recovery it starts don't set it again.
            self.stall = nil
            self.streamFailed(.interruptedPlayback)
        }
    }

    private func waitsToBegin() async -> Bool { await engine?.waitsToBegin(on: client) == true }

    // MARK: Keeping up

    @ObservationIgnored private var slow: Task<Void, Never>?
    @ObservationIgnored private var stalls: [ContinuousClock.Instant] = []
    @ObservationIgnored private var seekedAt: ContinuousClock.Instant?
    /// What the file weighs as the server sends it, when the server says.
    @ObservationIgnored private var streamBitrate: Int?
    /// Quality picked in the Playback menu, for this title and what Up Next plays after it; nil follows Settings.
    private(set) var picked: Quality?
    /// Told of a pick, so the next title Up Next plays keeps it.
    @ObservationIgnored var onQuality: ((Quality?) -> Void)?
    /// What the Playback menu acts on, for the command bar: the view's own (Picture in Picture is its window's), which
    /// the Playback menu loses while the bar is open. Each player its own, so Up Next's swap never mixes two.
    @ObservationIgnored var focus: (() -> PlayerFocus)?

    private var adaptedQuality: Quality?
    /// The quality of the stream playing, while another is asked for.
    @ObservationIgnored private var previousQuality: (picked: Quality?, adapted: Quality?)?
    /// What the file itself played under until a conversion was asked for in its place: that one hasn't played yet.
    @ObservationIgnored private var fileQuality: (picked: Quality?, adapted: Quality?)?
    @ObservationIgnored private var stepDown: Task<Void, Never>?
    private var automaticDropInFlight: Bool { stepDown != nil }
    @ObservationIgnored private var openingStream = false

    var quality: Quality { PlayerPolicy.quality(configured: prefs.quality, picked: picked ?? adaptedQuality, automatic: nil) }
    /// A limit picked in the Playback menu. Unlike Settings' it holds whether or not the server would convert.
    private var pickedLimit: Int? {
        PlayerPolicy.forcedLimit(quality: quality, picked: picked ?? adaptedQuality, automatic: nil)
    }
    /// A lighter stream on offer, or the original back: shared with the phone's player.
    private(set) var keepUp: KeepUpOffer?

    /// What this copy's server is remembered to stream at, for ⌘I; nil until a title has played from it a while.
    private(set) var streamRate: Int?
    /// Playback ran without a break since the last tick: no opening, resume, seek, wait or new stream in it.
    @ObservationIgnored private var steady = false
    /// What the engine had moved at the last tick, where it counts.
    @ObservationIgnored private var movedAt: (bytes: Int64, seconds: Double)?
    /// The last minute's steady ticks: what a stall's step down fits to.
    @ObservationIgnored private var gauge = LinkGauge()
    @ObservationIgnored private var roomy = RoomyLink()

    /// Each 10 s tick: what the link carried is remembered for the server, when playback ran the whole tick before
    /// it. Loading after an opening, a seek or a resume runs ahead of the link's pace, or behind it.
    func noteRate() {
        // A channel comes in at the pace it is broadcast, which says nothing of the line.
        guard !isLive else { return }
        let playing = state == .playing && seekingTo == nil && !swapping
        let moved = engine?.transferred
        defer { (steady, movedAt) = (playing, moved) }
        // The engine's own figure averages the whole stream, opening and seeks and all, where it counts transfers.
        let seen = if let moved { AutomaticKeepUp.rate(from: movedAt, to: moved) } else { engine?.observedBitrate }
        // A disk's speed isn't its server's.
        guard saved == nil, steady, playing, let seen else { return }
        // mpv doesn't count: its figure is the stream's fastest fill, the same burst every tick until a wait.
        if moved != nil { gauge.add(seen) }
        // It can be several times what the link carries, and the next titles are picked by this: half of it, as on the
        // iPhone, or Automatic took a copy too heavy for the line.
        prefs.rememberStreamRate(moved == nil ? seen / 2 : seen, for: copy.serverID)
        streamRate = prefs.streamRate(for: copy.serverID)
        let offer = roomy.offer(
            seen: seen, original: streamBitrate ?? copy.source.bitrate, lighter: pickedLimit != nil,
            allowed: prefs.quality)
        if let offer { keepUp = offer }
    }

    /// `opening`: the pace of a stream that hasn't played yet. One that comes in slower than it plays is too heavy.
    private func fellBehind(longWait: Bool = false, opening pace: Int? = nil) {
        guard !isLive else { return }
        let current = AutomaticKeepUp.current(limit: limit, quality: quality, bitrate: streamBitrate ?? copy.source.bitrate)
        if let pace, pace >= current { return }
        let waits = stalls.count
        stalls = []
        // A server that may not convert has nothing lighter to send.
        guard !automaticDropInFlight, !openingStream, !stopped, error == nil, question == nil, let engine,
            copy.source.supportsTranscoding, session.brokenConverter != copy.serverID
        else { return }
        guard
            let fit = gauge.stepDown(
                starvedWaits: waits, longWait: longWait || pace != nil, manual: picked != nil, downloaded: saved != nil,
                current: current, engine: pace ?? engine.observedBitrate, remembered: prefs.streamRate(for: copy.serverID))
        else { return }
        stepDown = Task { [weak self] in
            guard let self else { return }
            defer { stepDown = nil }
            guard !Task.isCancelled, picked == nil, !openingStream, !stopped else { return }
            keepUp = nil
            previousQuality = previousQuality ?? (picked, adaptedQuality)
            adaptedQuality = .limit(fit)
            await reload()
        }
    }

    /// The card's button: that limit from where playback is, for this title and what Up Next plays after it.
    func take(_ offer: KeepUpOffer) async {
        await choose(offer.limit.map(Quality.limit) ?? .original)
    }

    /// The card closed, or left to time out. The start's isn't offered again for the show (or film).
    func closeOffer() {
        guard let keepUp else { return }
        self.keepUp = nil
        if keepUp.why == .start { prefs.declineStartOffer(syncKey) }
    }

    /// The title's first opening: a lighter stream on offer before playback has to stop to load, when the server is
    /// remembered to stream at well under what this one weighs.
    private func offerAtStart() {
        guard saved == nil, !isLive, copy.source.supportsTranscoding, let rate = prefs.streamRate(for: copy.serverID),
            !prefs.declinedStartOffer(syncKey),
            let bitrate = limit ?? streamBitrate ?? copy.source.bitrate,
            let fit = LinkSpeed.startOffer(bitrate: bitrate, rate: rate)
        else { return }
        keepUp = KeepUpOffer(limit: fit, sdr: copy.isHDR && method != .transcode, why: .start)
    }

    // MARK: Quality menu

    /// The row the menu checks: Settings' limit caps only a conversion, so with none to cap, the file plays as it is.
    var checkedQuality: Quality {
        guard copy.source.supportsTranscoding else { return .original }
        if picked == nil, adaptedQuality == nil, case .limit = prefs.quality, limit == nil { return .original }
        return quality
    }

    var qualityRows: [QualityRow] {
        // A download has the one it was saved in.
        guard saved == nil else { return [] }
        return QualityRow.rows(
            bitrate: streamBitrate ?? copy.source.bitrate, hdr: copy.isHDR, converts: copy.source.supportsTranscoding,
            current: checkedQuality)
    }

    /// What plays now, as its menu row says it.
    var qualityTitle: String { qualityRows.first { $0.quality == checkedQuality }?.title ?? "Original" }

    /// The Playback menu's Quality: the stream again from where it is under the new choice, the tracks, speed and
    /// pause as they were. It holds until the player closes; Settings keeps its own.
    func choose(_ quality: Quality) async {
        guard engine != nil, !stopped, error == nil, question == nil else { return }
        guard saved == nil else { return say("Playing the downloaded copy.") }
        if quality == checkedQuality {
            // The row already checked, chosen: the stream is right, and it now holds as any other pick does.
            (picked, adaptedQuality) = (quality, nil)
            onQuality?(quality)
            return
        }
        // A wait on the stream being left would offer again while the server answers for the new one.
        slow?.cancel()
        stepDown?.cancel()
        previousQuality = previousQuality ?? (picked, adaptedQuality)
        (picked, adaptedQuality, keepUp, stalls) = (quality, nil, nil, [])
        onQuality?(quality)
        await reload()
    }

    enum StreamFailure { case engineFailure, interruptedPlayback }

    /// The stream broke off (the server went away, or stopped serving its segments): said in Kinofin's words, never
    /// the system's. A stall or early end already means playback began; an engine failure can happen before that.
    func streamFailed(_ failure: StreamFailure = .engineFailure) {
        guard !stopped, error == nil else { return }
        session.broken = true
        // A stream asked for, or loading beside this one, takes over either way.
        guard !session.recovering, !openingStream else { return }
        let why = engine?.failure
        Self.log.error("The stream failed: \(why ?? "no error given", privacy: .public)")
        if let live { return channelStopped(live, why) }
        // A file on this Mac has no connection to lose: mpv gets one turn, whatever is in it.
        if saved != nil {
            guard liveKind == .avPlayer, mpv != nil else {
                reporter.noteFailed(why, limit: limit)
                return error = PlaybackFailure.download
            }
            (engineKind, mpvReason) = (.mpv, "AVPlayer couldn’t open this title.")
            Task { await reload() }
            return
        }
        if goesBack() { return }
        // mpv has no other player to turn to: once the title has played, a next stream that doesn't open counts too. So
        // does one refused in AVPlayer without mpv behind it: a conversion before it may have held the only converter
        // there is.
        let refused = current?.decision.url == session.refused
        let midway =
            failure == .interruptedPlayback || seekLanded
            || session.played && (refused ? !mpvIsNext : session.stoppedBefore || liveKind == .mpv)
        // Whatever it was, from here on the film plays as it would without another name.
        if current?.renamed != nil {
            session.renames = false
            if !midway {
                Task { await reload() }
                return
            }
        }
        // Once it was playing, a break is first asked for again from where it is: the server's converter died, or
        // the connection dropped, and a new session usually plays.
        if midway, engine != nil, session.reconnect({ [weak self] in await self?.recover() }) {
            Self.log.notice("The stream broke off; asking for it again")
            return
        }
        if !midway, mpvIsNext {
            (engineKind, mpvReason) = (.mpv, "AVPlayer couldn’t open this title.")
            Task { await reload() }
            return
        }
        // AV1 as the server copied it, never opened: it is asked again as for a chip without AV1, and converts it.
        if !midway || !session.played, liveKind == .avPlayer, takesAV1, method == .directStream, copy.isAV1 {
            takesAV1 = false
            Task { await reload() }
            return
        }
        if goesBack(last: true) { return }
        reporter.noteFailed(why, limit: limit)
        error = PlaybackFailure.macStream(server: copy.serverName, landed: midway)
    }

    /// What never opened in AVPlayer goes to mpv, for one turn, as on the iPhone. Not with AVPlayer picked in Settings.
    /// A pick for this show doesn't hold it: no Play would open it any more. Nor HDR, which mpv isn't known to show
    /// here, unless it is what Settings picked.
    private var mpvIsNext: Bool {
        guard mpv != nil, liveKind == .avPlayer else { return false }
        return prefs.engineSetting == .mpv || prefs.engineSetting == .automatic && !copy.isHDR
    }

    /// There is a picture, and nothing to go back to any more.
    private func plays() {
        session.plays(current?.decision.url)
        fileQuality = nil
    }

    /// The time a stream has once the server said that it can't make it is over (`refusalWait`).
    private func streamRefused() {
        guard !swapping, !openingStream, current?.decision.url == session.refused else { return }
        // mpv doesn't tell its bytes, but lands only once the film is there.
        if engine?.transferred.map({ $0.bytes > 0 }) ?? seekLanded { session.refused = nil } else { streamFailed() }
    }

    /// The server can't make the stream asked for in place of the file itself: the file plays on, under the quality it
    /// had. So it does when the stream won't open for the second time, as mpv doesn't say why, or when nothing else is
    /// left to try for it (`last`).
    private func goesBack(last: Bool = false) -> Bool {
        let refused = current?.decision.url == session.refused
        guard method == .transcode, let fileQuality, refused || last || session.stoppedBefore else { return false }
        if picked != fileQuality.picked { noticeTimer.show(PlaybackFailure.change, for: .seconds(5)) }
        session.drop(current?.decision.url, of: copy.serverID)
        previousQuality = fileQuality
        restoreChoices()
        // Nothing plays now: from another conversion, where the server has no more than that, there is no way back.
        method = nil
        Task { await reload() }
        return true
    }

    /// Whether the stream loading beside the one playing is still to take over. Not one that the server says it can't
    /// make, nor a lighter one that mpv couldn't open (`failed`) and gives no reason for: the film was gone 45 s after
    /// a lower quality was picked on a server whose converter breaks. A conversion makes way as before, as it may hold
    /// the only converter there is.
    private func comes(_ opened: Opened, failed: Bool = false) -> Bool {
        let refused = session.refused == opened.decision.url || failed && opened.decision.method == .transcode
        return !refused || method == .transcode || session.broken
    }

    /// A channel's one place for a stream that failed, ended or had no picture in time.
    private func channelStopped(_ live: LivePlayback, _ why: String?) {
        stall?.cancel()
        if !session.played {
            guard liveKind == .mpv, engineKind == .mpv else { return channelFailed(why) }
            // AVPlayer gets a turn in the same wait for a picture, and asks about the channel that is held. A picture mpv
            // still found would end that wait.
            engine?.onEvent = nil
            engineKind = .avPlayer
            Task { await reload() }
            return
        }
        // It dropped. The picture stands still, and the channel is opened afresh: a new stream of the old opening would
        // break off where this one did.
        engine?.pause()
        isPlaying = false
        live.letGo(after: reporter.leave(at: 0))
        if session.reconnect({ [weak self] in await self?.recover() }) {
            Self.log.notice("The channel broke off; asking for it again")
        } else {
            channelFailed(why)
        }
    }

    private func channelFailed(_ why: String?) {
        reporter.noteFailed(why, limit: limit)
        // The card names the channel.
        error = PlaybackFailure.channel(nil, server: copy.serverName)
    }

    /// What is on its way for a channel counts for nothing: an answer that still comes, a wait to ask again, a swap.
    private func callOff() {
        asks += 1
        swaps += 1
        (openingStream, swapping, session.broken) = (false, false, false)
        stall?.cancel()
    }

    /// Go to Live, and Play once the channel was let go: a new stream, which starts at the broadcast. While the channel is
    /// held it is the same opening.
    func goLive() {
        guard let live, !stopped, error == nil else { return }
        session.noteInput()
        session.wake()
        wantsPlaying = true
        // The pause is over with the press, whenever the stream comes. The old one plays on until then, unless it has
        // been let go.
        isPlaying = !live.isLetGo
        if !live.isLetGo { engine?.play() }
        // One that is on its way already opens at the broadcast too.
        guard !openingStream, !session.recovering else { return }
        if live.isLetGo { isBuffering = true }
        Task { if engine == nil { await start() } else { await reload() } }
    }

    /// Paused for long, or the Mac goes to sleep: the channel is somebody else's to watch. The last picture stays, and
    /// Play opens it again. The task ends when the server knows; nil for a film.
    @discardableResult func leaveChannel() -> Task<Void, Never>? {
        guard let live else { return nil }
        callOff()
        engine?.pause()
        wantsPlaying = false
        // While `opening` still says no, so that it counts as a pause.
        isPlaying = false
        // The next Play opens it as if for the first time: one that shows nothing isn't a drop to reconnect from.
        (seekLanded, isBuffering, session.played) = (false, false, false)
        keepAwake(false)
        return live.letGo(after: reporter.leave(at: 0))
    }

    /// With each regular report of a channel.
    private func beat() {
        guard let live else { return }
        // Its clock isn't counted (`session.position`), so this says that it has really played.
        if pictureRuns, let onPlayed = session.onPlayed {
            session.onPlayed = nil
            onPlayed()
        }
        if live.beat() { leaveChannel() }
    }

    /// The same stream again from where it is. What it is was settled when it first opened, so nothing is asked.
    private func recover() async {
        guard engine != nil, !stopped else { return }
        asks += 1
        let ask = asks
        openingStream = true
        defer { if asks == ask { openingStream = false } }
        guard let opened = await reopen(ask) else { return }
        if let reason = opened.mpvReason { (engineKind, mpvReason) = (.mpv, reason) }
        await swap(to: opened, overlapping: false)
    }

    /// The server's answer for ask `ask`, asked again while the stream playing has stopped (`PlaybackSession.ask`). Nil
    /// when a later ask took over, or none came: then the stream playing goes on under the choices it had, or, stopped,
    /// ends with the reason.
    private func reopen(_ ask: Int) async -> Opened? {
        // A channel that never played isn't asked for again and again: every tuner is busy, or it has no signal.
        let refused = { @MainActor in
            ServerAccess.refusesHeaders(at: self.client.baseURL) || self.isLive && !self.session.played
        }
        let answer: Result<Opened, any Error> = await session.ask(refused: refused) {
            guard ask == asks, !stopped else { return .failure(CancellationError()) }
            // Stopped while a lower quality was asked for: the connection went, it wasn't slow. It comes back as it was.
            if session.broken, let stepDown, !stepDown.isCancelled, let before = previousQuality {
                (picked, adaptedQuality, previousQuality) = (before.picked, before.adapted, nil)
            }
            if saved == nil {
                let found = await session.client(after: client)
                // Left while its server was looked for: `tune` would take a tuner that nobody waits for.
                guard !isLive || ask == asks else { return .failure(CancellationError()) }
                guard let now = found else { return .failure(JellyfinError.unreachable) }
                (client, extras.client, reporter.client) = (now, now, now)
            }
            return await open(at: reportPosition)
        }
        guard ask == asks, !stopped, !Task.isCancelled else { return nil }
        switch answer {
        case .success(let opened): return opened
        case .failure(let failure):
            stays(failure)
            return nil
        }
    }

    /// The stream that loaded beside the one playing doesn't take over (`comes`). `latest` false: something else has
    /// been picked since, and the choices are that one's.
    private func turnedAway(_ opened: Opened, latest: Bool) {
        session.drop(opened.decision.url, of: copy.serverID)
        client.endConversion(of: opened.decision, session: opened.info.playSessionID)
        if latest { stays(JellyfinError.server(status: 500)) }
    }

    /// The stream asked for won't come: the one playing goes on under the choices it had.
    private func stays(_ failure: any Error) {
        let changed = restoreChoices()
        // Let go, a channel has no stream to go on with either.
        if session.broken || live?.isLetGo == true { return showOpenError(failure) }
        if changed || isLive, !automaticDropInFlight { noticeTimer.show(PlaybackFailure.change, for: .seconds(5)) }
        // A wait that began meanwhile went unnoted (`noteStall`).
        if seekLanded, state.waits, stall?.isCancelled != false { armStall() }
    }

    /// The player says the item played to its end. Short of the file's length it is asked for again; a second time
    /// soon after, the file is shorter than the server believes, and that is the end.
    private func reachedEnd() {
        // A broadcast doesn't end.
        if isLive { return streamFailed(.interruptedPlayback) }
        if saved == nil, PlayerSessionRules.endsEarly(at: time, runtime: duration), !session.stoppedBefore {
            streamFailed(.interruptedPlayback)
            return
        }
        endSeek()
        if session.holdsAtEnd() { return }
        ended = true
    }

    func start() async {
        guard engine == nil, error == nil, !stopped, !openingStream, question == nil else { return }
        openingStream = true
        let ask = asks
        defer { if engine == nil, ask == asks { openingStream = false } }
        pressed = .now
        if let timer = session.sleepTimer { session.setSleepTimer(timer.choice, until: timer.until) }
        if isOpenAhead, let ready = openedAhead {
            openedAhead = nil
            return await play(ready.opened, ready)
        }
        closeAhead()
        prepare()
        // Its server was away when last asked, so its sign-in is held back: it is looked for before it counts as away.
        if saved == nil, client.token == nil {
            let now = await session.currentClient?(true)
            guard !stopped, !Task.isCancelled, !isLive || ask == asks else { return }
            if let now, now.userID == client.userID { (client, extras.client, reporter.client) = (now, now, now) }
        }
        let answer = await open(at: startTicks)
        // A channel that was let go meanwhile, or took too long: that has been dealt with.
        guard !isLive || ask == asks else { return }
        if case .failure(let failure) = answer, !stopped, !Task.isCancelled { showOpenError(failure) }
        guard case .success(let first) = answer, let (opened, reason) = await route(first, at: startTicks)
        else { return }
        if let reason { (engineKind, mpvReason) = (.mpv, reason) }
        guard engineKind == .mpv && saved == nil || clearsHDRGuard(opened, reload: false) else { return }
        await play(opened)
    }

    /// What it opens with, as things are now.
    private func prepare() {
        let choice = choice
        streams = copy.source.mediaStreams
        (audioIndex, subtitleIndex, startTicks) = (choice.audio, choice.subtitle, choice.ticks)
        // A channel is mpv's, whatever Settings says of films.
        engineKind = isLive ? (mpv == nil ? .avPlayer : .mpv) : choice.engine == .mpv ? .mpv : .avPlayer
    }

    // MARK: Opened ahead

    /// What an opening goes by, beside the copy and its server: with any of it changed, something else would be opened.
    private struct Choice: Equatable {
        let audio: Int?, subtitle: Int?, ticks: Int64, quality: Quality, engine: Engine?, changes: PlayerChanges
        let nightAudio: Bool, volumeBoost: VolumeBoost, reducesLoudSounds: Bool, surround: Bool
    }
    private var choice: Choice {
        let tracks = PlayerPolicy.tracks(
            copy.source.mediaStreams, prefs: trackPrefs, audioDescription: prefs.preferAudioDescription,
            requested: remoteTracks)
        return Choice(
            audio: tracks.audio, subtitle: tracks.subtitle,
            ticks: PlaybackClock.startTicks(startPosition, rewind: prefs.resumeRewind), quality: quality, engine: asked,
            changes: memory.changes(for: syncKey), nightAudio: prefs.nightAudio, volumeBoost: prefs.volumeBoost,
            reducesLoudSounds: prefs.reduceLoudSounds, surround: AudioOutput.channels() > 2)
    }

    /// The title open and paused in an engine nobody sees, and what it was opened for.
    private struct Ready {
        let opened: Opened, engine: any PlaybackEngine, choice: Choice
        var landed = false, failed = false
    }
    @ObservationIgnored private var openedAhead: Ready?
    /// Whether `start()` takes over what `openAhead` opened: it is there, and what would be opened now.
    var isOpenAhead: Bool {
        openedAhead.map { !$0.failed && session.refused == nil && $0.choice == choice } ?? false
    }
    var leavesLineFree: Bool {
        PlayerPolicy.leavesLineFree(at: time, duration: duration, buffered: buffered, waits: isBuffering)
    }

    /// Opens the title out of sight while `last` shows its credits, for `start()` to take over: opened only then, the
    /// picture was up to ten seconds away. No server hears that it plays, and neither the system's Now Playing nor the
    /// sound is touched. Nothing opens that the person would be asked about first, and nothing is said when it can't.
    func openAhead(beside last: PlayerModel, while wanted: () -> Bool) async {
        guard engine == nil, openedAhead == nil, saved == nil, !isLive, client.token != nil else { return }
        let choice = choice
        prepare()
        guard case .success(let first) = await open(at: startTicks),
            let (opened, reason) = await route(first, at: startTicks), wanted(), !stopped,
            !(copy.isHDR && opened.decision.method == .transcode)
        else { return }
        if let reason { (engineKind, mpvReason) = (.mpv, reason) }
        beginStream(opened, at: startTicks)
        let engine = makeEngine(opened, opensAhead: true)
        // mpv's first picture is drawn at the size its layer has by then.
        if let shown = last.engine?.layer {
            (engine.layer.contentsScale, engine.layer.frame) = (shown.contentsScale, shown.frame)
        }
        engine.onEvent = { [weak self] in
            switch $0 {
            case .landed: self?.openedAhead?.landed = true
            case .failed: self?.openedAhead?.failed = true
            default: break
            }
        }
        openedAhead = Ready(opened: opened, engine: engine, choice: choice)
        engine.start(at: Double(startTicks) / Double(PlaybackClock.tick))
        // As little as mpv loads, until it plays.
        (engine as? AVPlayerEngine)?.player.currentItem?.preferredForwardBufferDuration = 6
    }

    /// Nobody saw it, so nothing is reported; what the server converts for it ends.
    @discardableResult private func closeAhead() -> Task<Void, Never>? {
        guard let ready = openedAhead else { return nil }
        openedAhead = nil
        ready.engine.close()
        return client.endConversion(of: ready.opened.decision, session: ready.opened.info.playSessionID)
    }

    /// `last` made way for this one, and tells its server where it stopped before anything of this one.
    func follow(_ last: PlayerModel) { reporter.follow(last.reporter) }

    /// The copy's first opening, once the server has said how and nothing needs asking. `ready`: it is open already.
    private func play(_ opened: Opened, _ ready: Ready? = nil) async {
        if ready == nil { beginStream(opened, at: startTicks) }
        let engine = ready?.engine ?? makeEngine(opened)
        self.engine = engine
        openingStream = false
        position = startTicks
        time = Double(startTicks) / Double(PlaybackClock.tick)
        let ticks = isLive ? 0 : item?.runTimeTicks ?? copy.source.runTimeTicks ?? 0
        duration = Double(ticks) / Double(PlaybackClock.tick)
        if let saved {
            extras.chapters = PlayerPolicy.chapters(item?.chapters ?? [])
            if let segments = saved.segments { session.use(segments) }
        }
        if !isLive {
            let segments: Task<Void, Never> = Task { [weak session, client, itemID = copy.itemID] in
                await session?.loadSegments(from: client, itemID: itemID)
            }
            // For a download too: its server, when it is there, has the scene thumbnails, which aren't saved.
            extras.load(for: session, of: item, after: segments)
            loadEpisodes()
        }
        begin(opened)
        offerAtStart()
        loadPGS()
        watchChannel()
        if let ready {
            applySettings(to: engine)
            player?.currentItem?.preferredForwardBufferDuration = AVPlayerEngine.Rules.mac.forwardBuffer
            engine.onEvent = { [weak self] in self?.handle($0) }
            if ready.landed { handle(.landed) }
        } else {
            engine.start(at: Double(startTicks) / Double(PlaybackClock.tick))
        }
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

    /// mpv waits for a channel without a signal for as long as the server does, which is minutes: it has `stallLimit` to
    /// show a picture. AVPlayer has what is left of the channel's own deadline.
    private func watchChannel() {
        if isLive, engineKind == .mpv { armStall() }
    }

    private func beginStream(_ opened: Opened, at ticks: Int64) {
        guard engineKind == .avPlayer else { return }
        let seconds = Double(ticks) / Double(PlaybackClock.tick)
        session.begin(opened.decision.url, at: seconds, of: opened.source, from: client)
    }

    /// `engineKind`'s engine for the stream, set as playback is: speed, volume, delays.
    private func makeEngine(_ opened: Opened, warmsUp: Bool = false, opensAhead: Bool = false) -> any PlaybackEngine {
        let engine: any PlaybackEngine, url = opened.decision.url
        // One that takes over from another goes on at its frame.
        let opensOnKeyframe =
            self.engine == nil
            && PlaybackClock.opensOnKeyframe(startPosition, at: startTicks, rewind: prefs.resumeRewind)
        if engineKind == .mpv, let mpv {
            let tracks = opened.source.mediaStreams.isEmpty ? streams : opened.source.mediaStreams
            let sidecars = saved?.sidecars
                ?? PlaybackDecision.sidecars(
                    tracks, picked: subtitleIndex, method: opened.decision.method, baseURL: opened.route)
            var media = MPVMedia(url: url, sidecars: sidecars, isMP4: opened.source.isMP4)
            media.isLive = isLive
            // A channel's tracks have no number at the server: mpv picks its own.
            if !isLive, PlayerPolicy.usesSourceTracks(opened.decision.method) {
                media.picked = (audioIndex, subtitleIndex, tracks)
            }
            media.takeSegments(from: client, of: opened.source) { [weak session] in session?.refuse($0) }
            // Warming up beside another, it seeks to that one's frame once it has opened, so everything from the
            // keyframe to the place it opens at was loaded for a landing nobody sees.
            media.onKeyframe = warmsUp || opensOnKeyframe
            if opensAhead { media.opensAhead(of: opened.source) }
            engine = mpv(media)
        } else {
            let player = AVPlayerEngine(player: makePlayer(url), subtitles: subtitles, make: makePlayer)
            player.opensOnKeyframe = opensOnKeyframe
            engine = player
        }
        applySettings(to: engine)
        engine.onEvent = { [weak self] in self?.handle($0) }
        return engine
    }

    /// Speed, sound and delays: on a new engine, and again as one loaded beside another takes over, since what was
    /// changed meanwhile went only to the one playing.
    private func applySettings(to engine: any PlaybackEngine) {
        if engineKind == .mpv { engine.setDelays(audio: audioOffset, subtitle: subtitleOffset) }
        (engine.rate, engine.volume, engine.muted) = (speed, session.effectiveVolume(volume), muted)
        applyAudioSettings(to: engine)
    }

    private struct Opened {
        let info: PlaybackInfo
        var source: MediaSource
        let decision: PlaybackDecision
        let limit: Int?
        /// What the player fetches it all from (`PlaybackSession.route`).
        let route: URL
        /// Why it is mpv's, when AVPlayer was to play it and the server had nothing for that (`open`).
        var mpvReason: String?
        /// The film comes under another name, through this Mac (`RenamedFilm`).
        var renamed: RenamedFilm?
    }

    private enum OpeningError: Error { case unplayable }

    /// Whether the server may send AV1 as it is: this chip decodes it, and AVPlayer hasn't failed on it in this title.
    @ObservationIgnored private lazy var takesAV1 = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)

    private func showOpenError(_ failure: any Error) {
        reporter.noteFailed(failure is OpeningError ? PlaybackFailure.noStream : PlaybackFailure.facts(failure), limit: pickedLimit)
        if isLive, case JellyfinError.server = failure {
            error = PlaybackFailure.channel(nil, server: copy.serverName)
            return
        }
        error = failure is OpeningError ? "This title can’t be played on this Mac."
            : PlaybackFailure.opening(failure, server: copy.serverName, at: client.baseURL)
    }

    /// Asks the server how to serve the copy from `ticks` with the chosen tracks. One that may not convert has only the
    /// file, which mpv plays where AVPlayer can't, as on the iPhone. Not HDR, which mpv isn't known to show here.
    private func open(at ticks: Int64) async -> Result<Opened, any Error> {
        let answer = await negotiateStream(at: ticks, using: engineKind)
        guard case .failure(let failure) = answer, failure is OpeningError, engineKind == .avPlayer, asked == nil,
            !copy.isHDR
        else { return answer }
        return await negotiateStream(at: ticks, using: .mpv).map {
            var opened = $0
            opened.mpvReason = "AVPlayer couldn’t open this title."
            return opened
        }
    }

    private func negotiateStream(at ticks: Int64, using kind: Engine) async -> Result<Opened, any Error> {
        if let live { return await tune(live, for: kind) }
        if let saved {
            return Result {
                Opened(info: PlaybackInfo(mediaSources: [copy.source], playSessionID: UUID().uuidString), source: copy.source,
                    decision: .localFile(try saved.url), limit: nil, route: client.baseURL)
            }
        }
        guard let token = client.token else { return .failure(JellyfinError.unreachable) }
        let route = await session.route(to: client)
        let (audio, subtitle, quality, askID) = (audioIndex, subtitleIndex, quality, asks)
        func ask(_ cap: Int? = nil, converting: Bool = false) async throws -> Opened {
            let profile: DeviceProfile =
                kind == .mpv
                ? .mpv(maxBitrate: cap)
                : .standard(av1: takesAV1, rangeType: copy.videoRangeType, maxBitrate: cap)
            let look = kind == .avPlayer ? session.look(into: copy, on: client) : nil
            let info = try await client.playbackInfo(itemID: copy.itemID, mediaSourceID: PlayerPolicy.sourceID(copy),
                audioIndex: audio, subtitleIndex: subtitle, startTicks: ticks, profile: profile, converting: converting)
            let answer = await session.stream(
                info, copy: copy, baseURL: route, token: token, engine: kind, audio: audio,
                original: quality == .original, look: look)
            guard !stopped, !Task.isCancelled, askID == asks else { throw CancellationError() }
            guard let (source, decision, renamed) = answer else { throw OpeningError.unplayable }
            let line = Self.summary(decision, source: source, server: copy.serverID, engine: kind)
            Self.log.notice("\(line, privacy: .public)\(renamed == nil ? "" : ", renamed", privacy: .public)")
            return Opened(info: info, source: source, decision: decision, limit: cap, route: route, renamed: renamed)
        }
        do {
            if let pickedLimit {
                let converting = PlayerPolicy.convertsToKeepUp(automatic: picked == nil, cap: pickedLimit,
                    bitrate: streamBitrate ?? copy.source.bitrate)
                return .success(try await ask(pickedLimit, converting: converting))
            }
            let first = try await ask()
            let cap = PlayerPolicy.conversionLimit(quality: quality, method: first.decision.method)
            return .success(cap == nil ? first : try await ask(cap))
        } catch {
            return .failure(error)
        }
    }

    /// A channel's opening: it takes a tuner at the server, or asks about the one it holds.
    private func tune(_ live: LivePlayback, for kind: Engine) async -> Result<Opened, any Error> {
        guard client.token != nil else { return .failure(JellyfinError.unreachable) }
        let (limit, ask) = (pickedLimit, asks)
        let route = await session.route(to: client)
        // Closed or left meanwhile, it has been let go already, and nobody would close what this opens.
        guard !stopped, ask == asks else { return .failure(CancellationError()) }
        do {
            let stream = try await live.tune(for: kind, airPlay: false, limit: limit, client: client, baseURL: route)
            guard !stopped, ask == asks else { return .failure(CancellationError()) }
            let line = Self.summary(stream.decision, source: stream.source, server: copy.serverID, engine: kind)
            Self.log.notice("\(line, privacy: .public)")
            return .success(
                Opened(info: stream.info, source: stream.source, decision: stream.decision, limit: limit, route: route))
        } catch {
            return .failure(error)
        }
    }

    /// AVPlayer's opening, or mpv's with why when AVPlayer would lose something mpv keeps and nobody asked for
    /// AVPlayer. An mpv ask that fails leaves AVPlayer's. nil when the player closed meanwhile. It moves nothing: a
    /// pick replaced while mpv was asked must leave the engine playing as it is.
    private func route(
        _ opened: Opened, at ticks: Int64
    ) async -> (Opened, mpv: String?)? {
        if isLive { return (opened, nil) }
        // Whatever Settings says: no server is there to turn the file into one AVPlayer opens.
        if engineKind == .avPlayer, needsMPV { return (opened, "Only mpv can play this file.") }
        if let reason = opened.mpvReason { return (opened, reason) }
        guard engineKind == .avPlayer, asked == nil else { return (opened, nil) }
        let limited = opened.limit != nil || PlayerPolicy.bitrateLimited(opened.decision)
        // Night Audio and Volume Boost are mpv's.
        let forAudio = !limited && TouchEngineChoice.prefersMPVForAudio(nightAudio: prefs.nightAudio, volumeBoost: prefs.volumeBoost,
            isHDR: copy.isHDR, method: opened.decision.method)
        guard
            let reason = EngineChoice.mpvReason(
                decision: opened.decision, copy: copy,
                subtitle: PlayerPolicy.track(subtitleIndex, type: .subtitle, in: opened.source.mediaStreams + streams),
                audio: PlayerPolicy.track(audioIndex, type: .audio, in: opened.source.mediaStreams + streams),
                audioOffset: audioOffset, limited: limited, showsHDR: false,
                multichannel: AudioOutput.channels() > 2) ?? (forAudio ? "Uses your audio settings." : nil)
        else { return (opened, nil) }
        let askID = asks
        if case .success(let mpvOpened) = await negotiateStream(at: ticks, using: .mpv) { return (mpvOpened, reason) }
        guard !stopped, !Task.isCancelled, askID == asks else { return nil }
        return (opened, nil)
    }

    struct Fallback: Equatable {
        let copy: PlayableCopy
        let reason: String
        /// Where this copy was, so the other starts there.
        let start: PlaybackStart
        /// The tracks this copy plays, as the other's file numbers them (-1 is Off), as on the iPhone.
        let tracks: TrackChoice
    }

    /// 4K HDR the server would re-encode loses HDR: another copy plays instead if one won't, or the
    /// question waits for an answer. True when playback can go ahead.
    private func clearsHDRGuard(
        _ opened: Opened, reload: Bool
    ) -> Bool {
        // A file loses nothing in AVPlayer. In mpv its HDR may, which picking mpv or Play Anyway has answered already.
        if saved != nil {
            guard copy.isHDR, engineKind == .mpv, asked != .mpv, memory.changes(for: syncKey).playsHDRInMPV != true else { return true }
            (pending, question) = ((opened, reload), PlayerPolicy.hdrInMPV(on: .mac))
            return false
        }
        // A limit picked in the menu is the choice of a conversion, SDR and all: its row said so.
        if pickedLimit != nil || isLive { return true }
        let others = alternatives.filter { !tried.contains($0.id) }
        let plan = PlayerPolicy.hdrPlan(copy: copy, alternatives: others, decision: opened.decision,
            losesHDR: opened.decision.method == .transcode, device: .mac)
        switch plan {
        case .fallBack(let other, let reason):
            fallback = Fallback(copy: other, reason: reason, start: place, tracks: TrackChoice(
                audio: PlayerPolicy.carried(audioIndex, type: .audio, from: streams, to: other.source.mediaStreams),
                subtitle: PlayerPolicy.carried(subtitleIndex, type: .subtitle, from: streams, to: other.source.mediaStreams)))
            return false
        case .ask(let text, _):
            pending = (opened, reload)
            question = text
            return false
        default:
            return true
        }
    }

    /// The question's button: a server's stream loses its HDR, a download's file may look wrong.
    var acceptTitle: String { saved == nil ? "Play in SDR" : PlayerPolicy.playAnyway }

    /// Play in SDR, or Play Anyway.
    func acceptSDR() async {
        guard let pending else { return }
        (self.pending, question) = (nil, nil)
        if saved != nil { memory.remember(true, at: \.playsHDRInMPV, for: syncKey) }
        if pending.reload { return await swap(to: pending.opened) }
        // The button is a press of Play, whatever was pressed while the server was asked.
        setPlaying(true)
        await play(pending.opened)
    }

    /// The SDR question's alert is up. Closing it answers nothing: SwiftUI closes an alert before running the button
    /// pressed, so declining here took the question away before Play in SDR could accept it. Its buttons answer
    /// (Esc presses Cancel).
    var asking: Bool {
        get { question != nil }
        set {}
    }

    /// Cancel: a track change goes back to the subtitle before it; a first opening closes the player.
    func declineSDR() {
        guard let pending else { return }
        (self.pending, question) = (nil, nil)
        // With the old stream stopped there is nothing to go back to.
        if pending.reload, !session.broken {
            if saved != nil { (engineKind, mpvReason) = (liveKind, nil) }
            restoreChoices()
        } else {
            error = nil
            ended = true
        }
    }

    /// The tracks, quality and player of the stream playing, when the one asked for them didn't come. False with none
    /// to put back.
    @discardableResult private func restoreChoices() -> Bool {
        let changed = trackChanges.previous != nil || previousQuality != nil || unswitch != nil
        if let unswitch, engineKind != liveKind {
            (engineKind, mpvReason) = (unswitch.kind, unswitch.reason)
            prefs.setEngine(unswitch.saved, for: syncKey)
        }
        if let previousQuality {
            if picked != previousQuality.picked { onQuality?(previousQuality.picked) }
            (picked, adaptedQuality) = previousQuality
        }
        (unswitch, previousQuality) = (nil, nil)
        restoreTracks()
        return changed
    }

    /// What a stream was asked for under.
    private typealias Choices = (picked: Quality?, adapted: Quality?, tracks: TrackChoice)
    private var choices: Choices { (picked, adaptedQuality, .init(audio: audioIndex, subtitle: subtitleIndex)) }

    /// The stream asked for `under` these choices takes over. `latest` false: something else was picked while it
    /// loaded. That goes back to them, should it not come either, or has failed by now, and they are what plays.
    private func settleChoices(_ under: Choices, latest: Bool) {
        if latest {
            (previousQuality, unswitch) = (nil, nil)
        } else if previousQuality != nil {
            previousQuality = (under.picked, under.adapted)
        } else {
            if picked != under.picked { onQuality?(under.picked) }
            (picked, adaptedQuality) = (under.picked, under.adapted)
        }
        let picks = choices.tracks
        var tracks = under.tracks
        // Drawn here, a picture subtitle isn't asked for (`select(subtitle:)`): it counts from its pick on.
        if liveKind == .avPlayer, [picks.subtitle, tracks.subtitle].allSatisfy({ $0 == nil || isPGS($0) }) {
            tracks.subtitle = picks.subtitle
        }
        let waits = trackChanges.previous != nil && picks != tracks
        (audioIndex, subtitleIndex) = (tracks.audio, tracks.subtitle)
        rememberTrackPreferences()
        guard waits else { return }
        trackChanges.stage(tracks)
        (audioIndex, subtitleIndex) = (picks.audio, picks.subtitle)
    }

    /// A new play session.
    private func begin(_ opened: Opened, latest: Bool = true, under: Choices? = nil) {
        let (info, source, decision) = (opened.info, opened.source, opened.decision)
        session.tookOver(decision.url, in: engineKind)
        if method != .transcode {
            // A limit carried over from the last title has the file to go back to as well.
            let before = latest ? previousQuality ?? (method == nil && pickedLimit != nil ? (nil, nil) : nil) : nil
            fileQuality = decision.method == .transcode && !seekLanded ? before : nil
            if fileQuality != nil { session.forgetStop() }
        }
        session.broken = false
        (limit, liveRoute) = (opened.limit, opened.route)
        session.servedSubtitle = nil
        streamBitrate = source.bitrate ?? copy.source.bitrate
        stalls = []
        steady = false
        roomy.begin()
        method = decision.method
        reasons = decision.reasons
        listedSubtitle = decision.listedSubtitle
        if let live {
            live.opened()
            time = 0
        } else if !source.mediaStreams.isEmpty {
            streams = source.mediaStreams
        }
        if let under { settleChoices(under, latest: latest) } else { (previousQuality, unswitch) = (nil, nil) }
        current = opened
        mpvReason = EngineChoice.kept(mpvReason, method: decision.method)
        reporter.begin(
            session: info.playSessionID, decision: decision, engine: engineKind, streams: streams, position: startTicks,
            playing: wantsPlaying && session.canResume(), bitrate: streamBitrate, limit: limit, choice: mpvReason,
            liveStreamID: isLive ? source.liveStreamID : nil)
        if !isLive { subtitles.readServerShift(of: decision, from: client) }
    }

    /// Track presses this close together settle into one change.
    nonisolated static let trackSettle: Duration = .milliseconds(300)
    @ObservationIgnored private var trackChange: Task<Void, Never>?
    @ObservationIgnored private var changedTypes: Set<StreamKind> = []
    @ObservationIgnored private var requestedAudio: Int?
    @ObservationIgnored private var trackChanges = PlayerPolicy.TrackChange()

    /// S S S: each press restarts a short wait, and only the last choice reaches the stream; a change still on its
    /// way is dropped before it swaps the stream.
    private func scheduleTracks(changed type: StreamKind, refreshSubtitles: Bool = false) {
        changedTypes.insert(type)
        trackChange?.cancel()
        trackChange = Task { [weak self, sleep] in
            do { try await sleep(Self.trackSettle) } catch { return }
            guard let self, !Task.isCancelled else { return }
            var types = self.changedTypes
            if self.requestedAudio != nil { types.insert(.audio) }
            self.changedTypes = []
            await self.applyTracks(changed: types, refreshSubtitles: refreshSubtitles)
        }
    }

    /// Picks an audio track; its language becomes the show's, or for a film the default for everything played after.
    func select(audio index: Int) {
        guard index != (requestedAudio ?? audioIndex), PlayerPolicy.track(index, type: .audio, in: streams) != nil else { return }
        requestedAudio = index
        scheduleTracks(changed: .audio)
    }

    func searchSubtitles(language: String) async throws -> [RemoteSubtitle] {
        try await client.searchSubtitles(itemID: copy.itemID, language: language)
    }

    func downloadSubtitle(_ subtitle: RemoteSubtitle) async throws {
        let added = try await SubtitleSearch.addedTrack(
            subtitle, client: client, copy: copy, streams: streams, sleep: sleep, while: { !stopped })
        guard !stopped else { return }
        audioIndex = SubtitleSearch.moved(audioIndex, from: streams, by: added)
        subtitleIndex = SubtitleSearch.moved(subtitleIndex, from: streams, by: added)
        listedSubtitle = SubtitleSearch.moved(listedSubtitle, from: streams, by: added)
        streams = added.streams
        stageSubtitle(added.index)
        scheduleTracks(changed: .subtitle, refreshSubtitles: true)
    }

    /// Picks a subtitle track, or Off with nil; as audio, it becomes the show's or the default.
    func select(subtitle index: Int?) {
        // A channel's are only in its stream. One that a remote named was kept as Off, for every film to come.
        guard index != subtitleIndex, !isLive else { return }
        // PGS is drawn here under AVPlayer: between none and PGS the server serves the video the same, so nothing
        // reloads. mpv draws it, so mpv is told.
        let servedSame = engineKind == .avPlayer && (subtitleIndex == nil || isPGS(subtitleIndex)) && (index == nil || isPGS(index))
        stageSubtitle(index)
        if servedSame {
            if trackChanges.commitSubtitle(.init(audio: audioIndex, subtitle: subtitleIndex)) { rememberSubtitle() }
            Task { await reporter.progress() }
            return
        }
        scheduleTracks(changed: .subtitle)
    }

    private func stageSubtitle(_ index: Int?) {
        trackChanges.stage(.init(audio: audioIndex, subtitle: subtitleIndex))
        subtitleIndex = index
        loadPGS()
    }

    /// The subtitle the app draws over AVPlayer: a picture track, or a text file saved beside a download.
    private func loadPGS() {
        guard let saved else { return extras.loadPGS() }
        (subtitles.file, extras.pgs) = engineKind == .avPlayer ? saved.subtitle(subtitleIndex, in: streams) : (nil, [])
    }

    /// A download with something in it AVPlayer can't open, the audio track picked among it.
    private var needsMPV: Bool { mpv != nil && saved?.needsMPV(streams, audio: requestedAudio ?? audioIndex) == true }

    /// The track for the engine to show; none when it is a file only the app has, or that the app draws.
    private var engineSubtitle: Int? {
        saved != nil && engineKind == .avPlayer && SavedFile.isFile(subtitleIndex, in: streams) || extras.text() != nil
            ? nil : subtitleIndex
    }

    private func isPGS(_ index: Int?) -> Bool {
        PlayerPolicy.isPGS(index, in: streams)
    }

    /// A file played as it is switches tracks in place when the engine can; anything else asks the server again from
    /// where playback is.
    private func applyTracks(changed types: Set<StreamKind>, refreshSubtitles: Bool) async {
        let audio = requestedAudio ?? audioIndex
        // Another stream is asked for, or was and a further pick called it off: the next is asked for with that quality and
        // these tracks. Changed in this one, they were ticked and gone again as the answer came.
        let asking = openingStream || previousQuality != nil
        // For another sound, or a subtitle that is a picture, mpv throws away all it has loaded and reads it again: the
        // picture stood still for 2 s with a server 60 ms away. A second player opens the film with it instead, as one
        // does for another quality.
        if !refreshSubtitles, !asking, types.contains(.audio) || PlayerPolicy.isPicture(subtitleIndex, in: streams),
            await openBeside(audio: audio)
        {
            return
        }
        // With another stream loading beside this one, or this one stopped, the next is asked for with the new track.
        if !refreshSubtitles, !asking, !swapping, !session.broken, PlayerPolicy.usesSourceTracks(method),
            engineKind == .mpv || !needsMPV, let engine
        {
            for type in types.sorted(by: { $0.rawValue < $1.rawValue }) {
                // A download's are in the file, or beside it and given to mpv as it opened.
                if type == .subtitle, engineKind == .mpv, saved == nil {
                    // Still to do should an audio pick cancel this wait: that pick's task takes it over.
                    changedTypes.insert(type)
                    let index = subtitleIndex
                    // One inside the film isn't waited for alone: from `servedSubtitleWait` on a second player opens the
                    // film with it, and the first of the two to have it shows it.
                    let inFilm = PlayerPolicy.isTextInFilm(index, in: streams)
                    let late = Task {
                        repeat {
                            try? await sleep(PlayerPolicy.servedSubtitleWait)
                            guard inFilm, !Task.isCancelled, self.engine === engine else { return }
                        } while !overlaps || swapping
                        _ = await openBeside(audio: audio)
                    }
                    let added = await withTaskCancellationHandler {
                        await loadSubtitle(index, in: engine)
                    } onCancel: {
                        late.cancel()
                    }
                    guard !Task.isCancelled, self.engine === engine, !stopped else { return }
                    changedTypes.remove(type)
                    late.cancel()
                    await late.value
                    if !added, inFilm, await openBeside(audio: audio) { return }
                }
                var selected = await engine.selectInPlace(audio: audio, subtitle: engineSubtitle, streams: streams, changed: [type])
                // Nothing for AVPlayer to show, in a file with no subtitles of its own.
                if type == .subtitle, engineKind == .avPlayer, engineSubtitle == nil || isPGS(engineSubtitle) {
                    selected = true
                }
                guard !Task.isCancelled, self.engine === engine, !stopped else { return }
                if type == .audio {
                    requestedAudio = nil
                    if selected {
                        audioIndex = audio
                        rememberAudio()
                    } else {
                        say(AudioTrackMatch.unavailable)
                    }
                } else if !selected, engineKind == .mpv || saved != nil {
                    rememberTrackPreferences()
                    subtitleUnavailable()
                } else if !selected, let index = subtitleIndex, PlayerPolicy.isPlainText(index, in: streams) {
                    // AVPlayer doesn't list this track as the server does.
                    extras.draw(unlisted: index)
                } else if !selected {
                    await reload()
                    return
                }
            }
            rememberTrackPreferences()
            await reporter.progress()
        } else if !refreshSubtitles, !asking, !swapping, !session.broken, engineKind == .avPlayer,
            types == [.subtitle], let engine,
            PlayerPolicy.switchesInStream(
                to: subtitleIndex, asked: listedSubtitle, names: engine.servedSubtitles, in: streams)
        {
            await showServedSubtitle(in: engine)
            rememberTrackPreferences()
            await reporter.progress()
        } else {
            trackChanges.stage(.init(audio: audioIndex, subtitle: subtitleIndex))
            audioIndex = audio
            await reload(refreshSubtitles: refreshSubtitles)
            if !Task.isCancelled { requestedAudio = nil }
        }
    }

    /// A second player opens the film with the tracks picked and takes over. False where none can: also when its
    /// connection finds no way, though the film plays here, and this player changes them itself.
    private func openBeside(audio: Int?) async -> Bool {
        guard saved == nil, overlaps, !swapping, PlayerPolicy.usesSourceTracks(method), var again = current
        else { return false }
        let before = audioIndex
        trackChanges.stage(.init(audio: before, subtitle: subtitleIndex))
        audioIndex = audio
        again.source.mediaStreams = streams
        if await swapEngine(to: again, again: true) {
            if !Task.isCancelled { requestedAudio = nil }
            return true
        }
        audioIndex = before
        return false
    }

    /// A text track as its own file from the server, for mpv; false when there is none to have.
    private func loadSubtitle(_ index: Int?, in engine: any PlaybackEngine) async -> Bool {
        await engine.addServedSubtitle(
            index, in: streams, of: copy, from: client, for: session,
            converted: !PlayerPolicy.usesSourceTracks(method))
    }

    private func rememberAudio() {
        if let stream = PlayerPolicy.track(audioIndex, type: .audio, in: streams) {
            TrackDefaults.remember(audio: stream, forShow: showKey, in: prefs)
        }
    }

    private func rememberTrackPreferences() {
        let changed = trackChanges.commit(.init(audio: audioIndex, subtitle: subtitleIndex))
        if changed.audio { rememberAudio() }
        if changed.subtitle { rememberSubtitle() }
    }

    private func rememberSubtitle() {
        TrackDefaults.remember(
            subtitle: PlayerPolicy.track(subtitleIndex, type: .subtitle, in: streams), among: streams, forShow: showKey,
            film: syncKey, in: prefs)
    }

    private func restoreTracks() {
        guard let previous = trackChanges.takePrevious() else { return }
        (audioIndex, subtitleIndex) = (previous.audio, previous.subtitle)
        loadPGS()
    }

    /// The same title from where it is, served for the new tracks (or under a new limit): the old session ends, a
    /// new one starts.
    private func reload(refreshSubtitles: Bool = false) async {
        guard engine != nil, !stopped else { return }
        // Another quality picked for a channel that was let go counts once Play opens it again.
        guard live?.isLetGo != true || wantsPlaying || openingStream || session.broken else { return }
        asks += 1
        let ask = asks
        openingStream = true
        defer { if asks == ask { openingStream = false } }
        // A track only mpv keeps (ASS) moves the title to mpv here, in place of the SDR question.
        guard let first = await reopen(ask), let (opened, reason) = await route(first, at: reportPosition), ask == asks,
            !Task.isCancelled else { return }
        if let reason { (engineKind, mpvReason) = (.mpv, reason) }
        guard engineKind == .mpv && saved == nil || clearsHDRGuard(opened, reload: true) else { return }
        // mpv's external subtitle files are set when the engine is made.
        if refreshSubtitles, engineKind == .mpv {
            var source = opened.source
            if let track = PlayerPolicy.track(subtitleIndex, type: .subtitle, in: streams),
                !source.mediaStreams.contains(where: { $0.type == .subtitle && $0.index == track.index })
            {
                source.mediaStreams.append(track)
            }
            await swapEngine(to: Opened(
                info: opened.info, source: source, decision: opened.decision, limit: opened.limit, route: opened.route))
        } else {
            await swap(to: opened)
        }
    }

    /// Counts the streams asked for while playing: an answer that comes after a later ask (a second pick made
    /// while the first was asked for) is dropped, so what plays is what was last asked for.
    @ObservationIgnored private var asks = 0
    /// Counts swaps: a later one (a second pick, a recovery) wins over one still loading.
    @ObservationIgnored private var swaps = 0
    /// A new stream is loading beside the one playing.
    @ObservationIgnored private var swapping = false
    /// The stream playing.
    @ObservationIgnored private var current: Opened?

    /// The new session's stream in place of the old one, from where playback is: the engine keeps the picture up
    /// until the new one has a frame (`AVPlayerEngine.replace`).
    /// `overlapping` false: the stream playing is broken, so there is nothing to keep up.
    private func swap(to opened: Opened, overlapping: Bool = true) async {
        guard let engine, !stopped else { return }
        // mpv loads one file at a time, so its next stream gets an engine of its own. So does one from another address:
        // mpv would ask for the subtitle files it was made with at the old one. Made for a conversion, it has none.
        // A channel's does too: its old stream ends before the next begins.
        let fromConversion = current?.decision.method == .transcode && opened.decision.method != .transcode
        if isLive || engineKind != liveKind || (overlapping && overlaps)
            || (engineKind == .mpv && (opened.route != liveRoute || fromConversion))
        {
            await swapEngine(to: opened)
            return
        }
        let decision = opened.decision
        swaps += 1
        let (turn, ask, under) = (swaps, asks, choices)
        stall?.cancel()
        slow?.cancel()
        swapping = true
        let target = reportPosition
        beginStream(opened, at: target)
        await engine.replace(with: decision.url, at: Double(target) / Double(PlaybackClock.tick)) { [self] in
            comes(opened)
        }
        guard turn == swaps, !stopped, !Task.isCancelled, engine === self.engine else {
            if turn == swaps { swapping = false }
            client.endConversion(of: decision, session: opened.info.playSessionID)
            return
        }
        swapping = false
        guard comes(opened) else { return turnedAway(opened, latest: ask == asks) }
        let ready = engine.currentTime != nil
        let ticks = reportPosition
        wantsPlaying = playsOn
        startTicks = ticks
        seekLanded = ready
        // One that takes over ready tells of no landing (`.landed`).
        if ready { plays() }
        lastStatus = nil
        openingStream = false
        endSeek()
        begin(opened, latest: ask == asks, under: under)
        loadPGS()
        // Still loading, it starts itself once ready (`.landed`), as a first opening does.
        if wantsPlaying, session.canResume() {
            // Before the player says so, as there.
            if ready { isPlaying = true }
            engine.play()
            // It has had `stallLimit` beside the old one, and AVPlayer can wait for good on a server that hangs: with
            // nobody watching until it lands, the picture stood still and nothing was said.
            if !ready, engineKind == .avPlayer { armStall() }
        }
        if ready { Task { await applyOpeningTracks(to: engine) } }
        await reporter.announce(leftAt: ticks, waits: !automaticDropInFlight)
    }

    /// mpv to mpv, with a picture worth keeping up while the next stream loads. A waiting one holds the link it needs.
    private var overlaps: Bool {
        !isLive && engineKind == .mpv && liveKind == .mpv && seekLanded && !state.waits && !session.broken
    }

    /// A new engine in place of this one, from where playback is. mpv's next stream loads beside the old one and takes
    /// over ready; between mpv and AVPlayer the old one goes first. Its session ends there; a new one starts. Paused
    /// stays paused.
    /// `again`: for another track in the stream that plays; false when it can't be opened a second time (in time).
    @discardableResult private func swapEngine(to opened: Opened, again: Bool = false) async -> Bool {
        guard let old = engine else { return true }
        // A stream still loading in the old engine is dropped with it.
        swaps += 1
        let (turn, ask, under) = (swaps, asks, choices)
        stall?.cancel()
        slow?.cancel()
        if isLive {
            // A provider may allow one line at a time.
            await old.closeAndWait()
            await reporter.freeLine(of: current?.source)
            guard turn == swaps, !stopped, !Task.isCancelled else { return true }
        }
        beginStream(opened, at: reportPosition)
        let engine = makeEngine(opened, warmsUp: overlaps)
        var warm: WarmUp?
        if overlaps {
            swapping = true
            // mpv's first picture is drawn at the size its layer has by then.
            (engine.layer.contentsScale, engine.layer.frame) = (old.layer.contentsScale, old.layer.frame)
            warm = await engine.warmUp(at: { Double(reportPosition) / Double(PlaybackClock.tick) },
                while: { turn == swaps && !stopped && !Task.isCancelled && comes(opened) }, sleep: sleep)
            // The picture doesn't stand still for words that aren't ready in time: the server sends them too.
            let words = requestedAudio == nil && PlayerPolicy.isTextInFilm(subtitleIndex, in: streams)
            let fails = again && (warm == .failed || warm == .loading && words) && !session.broken && !Task.isCancelled
            guard turn == swaps, !stopped, !Task.isCancelled, old === self.engine, !fails else {
                engine.close()
                if turn == swaps { swapping = false }
                client.endConversion(of: opened.decision, session: opened.info.playSessionID)
                return !fails
            }
            guard comes(opened, failed: warm == .failed) else {
                engine.close()
                swapping = false
                turnedAway(opened, latest: ask == asks)
                return true
            }
            applySettings(to: engine)
            engine.onEvent = { [weak self] in self?.handle($0) }
        }
        swapping = false
        let ticks = reportPosition
        if warm == .ready, !engine.isNear(Double(ticks) / Double(PlaybackClock.tick)) { warm = .loading }
        wantsPlaying = playsOn
        old.close()
        self.engine = engine
        (startTicks, seekLanded, lastStatus, state) = (ticks, false, nil, .paused)
        openingStream = false
        endSeek()
        begin(opened, latest: ask == asks, under: under)
        loadPGS()
        watchChannel()
        switch warm {
        case .ready: handle(.landed)
        case .loading:
            engine.catchUp { [weak self] in self?.time ?? Double(ticks) / Double(PlaybackClock.tick) }
            // Refused meanwhile, it isn't asked for again, and nobody would say so: its time begins now.
            if session.refused == opened.decision.url { session.refuse(opened.decision.url) }
        // Asked for again in the open, where its failure is handled.
        case .failed, nil: engine.start(at: Double(ticks) / Double(PlaybackClock.tick))
        }
        await reporter.announce(leftAt: ticks, waits: !automaticDropInFlight, again: again)
        return true
    }

    /// What was last asked for: whether the next stream to land plays, as on the iPhone (`resumesAfterSwap`). A stream
    /// that stops pauses its player: what follows it plays unless a person paused.
    private var wantsPlaying = true
    /// Whether the next stream plays: as this one does, or as was last asked for where this one broke or isn't there yet.
    /// A channel's plays if Play was pressed last: the old engine has gone by then, whatever it said on its way out.
    private var playsOn: Bool { opening || isLive ? wantsPlaying : isPlaying }

    private func applyOpeningTracks(to engine: any PlaybackEngine) async {
        guard self.engine === engine, !stopped else { return }
        guard PlayerPolicy.usesSourceTracks(method) else { await showServedSubtitle(in: engine); return }
        if let audioIndex, requestedAudio == nil || requestedAudio == audioIndex {
            let selected = await engine.selectInPlace(audio: audioIndex, subtitle: subtitleIndex, streams: streams, changed: [.audio])
            guard self.engine === engine, !stopped else { return }
            if !selected, engineKind == .mpv { say(AudioTrackMatch.unavailable) }
        }
        guard self.engine === engine, !stopped else { return }
        let index = engineSubtitle
        let shown = await engine.selectInPlace(
            audio: audioIndex, subtitle: index, streams: streams, changed: [.subtitle])
        if !shown, engineKind == .avPlayer, saved == nil, let index, index == subtitleIndex, self.engine === engine,
            PlayerPolicy.isPlainText(index, in: streams)
        {
            extras.draw(unlisted: index)
        }
    }

    /// Served as HLS, the stream's one subtitle rendition is the pick: shown, or none. mpv's stream has none: its text
    /// track is a file of its own, and any other is in the picture.
    private func showServedSubtitle(in engine: any PlaybackEngine) async {
        let index = subtitleIndex
        guard engineKind == .mpv else {
            return engine.showServedSubtitle(
                isPGS(index) ? nil : index, asked: listedSubtitle, in: streams, of: copy, from: client
            ) { [weak self] in
                if let self, subtitleIndex == index { subtitleUnavailable() }
            }
        }
        func pick() async -> Bool {
            await engine.selectInPlace(audio: nil, subtitle: index, streams: streams, changed: [.subtitle])
        }
        let track = PlayerPolicy.track(index, type: .subtitle, in: streams)
        guard await !pick(), track.flatMap(PlaybackDecision.textFormat) != nil else { return }
        // Playback doesn't wait for it: taking a track out of a large file is slow the first time.
        session.servedSubtitle = Task {
            let loaded = await loadSubtitle(index, in: engine)
            guard !Task.isCancelled, self.engine === engine, !stopped, subtitleIndex == index else { return }
            if loaded, await pick() { return }
            subtitleUnavailable()
        }
    }

    /// Unticked, so nothing claims subtitles that aren't there.
    private func subtitleUnavailable() {
        trackChanges.dropSubtitle()
        subtitleIndex = nil
        say(SubtitleTrackMatch.unavailable)
    }

    /// How far through the title playback is, 0 to 100, for Trakt.
    private var percent: Double {
        PlayerPolicy.percent(time: time, duration: duration)
    }

    /// Ends the session: the last position to the server, the player let go. Safe to call twice.
    func stop() async {
        stopped = true
        reporter.noteClosed()
        trackChange?.cancel()
        stall?.cancel()
        slow?.cancel()
        stepDown?.cancel()
        session.stop()
        noticeTimer.cancel()
        extras.stop()
        subtitles.stop()
        progress?.cancel()
        progress = nil
        if let engine {
            position = reportPosition
            // The picture goes first: the report can wait on a server that went away.
            engine.close()
        }
        (engine, current) = (nil, nil)
        if let ending = closeAhead() { lastReport = ending }
        keepAwake(false)
        if let live {
            // Called again, it is the same Close that is waited for.
            if lastReport == nil { lastReport = live.letGo(after: reporter.end(at: 0)) }
            await lastReport?.value
            return
        }
        if let sending = reporter.end(at: position) {
            closed(position, PlaybackClock.ticks(duration), session.creditsTicks)
            // Resumed at 85% and never opened, a stop would have Trakt count it as watched.
            if session.played { scrobble(.stop, percent) }
            lastReport = Task {
                await sending.value
                sessionEnded(DownloadRules.finishedPlaying(reporter.watched(at: position)))
            }
        }
        // Every caller waits for the one report: the view that closed, and Home before it asks the servers again.
        await lastReport?.value
    }

    @ObservationIgnored private var lastReport: Task<Void, Never>?

    /// The actions the model owns; full screen, panels and closing belong to the view.
    func perform(_ action: PlayerAction) {
        guard !isLive || !action.needsLength else { return }
        switch action {
        case .toggle: togglePlayback()
        case .seek(let seconds): seek(by: seconds)
        case .volume(let change):
            volume = min(max(volume + change, 0), 1)
            if change > 0 { muted = false }
        case .mute: muted.toggle()
        case .speed(let steps):
            stepSpeed(by: steps)
            say(PlaybackClock.speedLabel(speed))
        case .normalSpeed:
            setSpeed(1)
            say(PlaybackClock.speedLabel(speed))
        case .subtitleDelay(let steps):
            guard subtitleIndex != nil else { return }
            moveSubtitles(by: steps)
            let now = SubtitleSync.label(subtitleOffset)
            say(subtitleOffset == 0 ? "Subtitles on time" : "Subtitles \(now)")
        case .audioDelay(let steps):
            guard engineKind == .mpv else { return }
            moveAudio(by: steps)
            say(audioOffset == 0 ? "Audio on time" : "Audio \(SubtitleSync.label(audioOffset))")
        case .switchEngine: Task { await switchEngine() }
        case .reduceLoudSounds: toggleReduceLoudSounds()
        case .sleep(let choice): setSleepTimer(choice)
        case .quality(let quality): Task { await choose(quality) }
        case .chapter(let direction):
            if let target = PlaybackClock.chapterTarget(from: time, chapters: chapters, direction: direction) { seek(to: target) }
        case .to(let seconds): seek(to: seconds)
        default: break
        }
    }

    /// What a key just changed (the speed, the subtitle delay), said for a moment: the controls needn't be up. Or that
    /// the stream stopped and is being asked for again.
    var notice: String? {
        session.recovering && error == nil ? NowPlayingPresentation.reconnecting : noticeTimer.text
    }
    private let noticeTimer: PlayerNoticeTimer

    func say(_ text: String) {
        noticeTimer.show(text, for: .milliseconds(1500))
    }

    // MARK: Speed and chapters

    /// How fast it plays. Remembered for the show (a film: the title) on this server, as the subtitle delay is: a
    /// season watched at 1.25× stays there, and the next film starts at normal.
    private(set) var speed: Float = 1

    func stepSpeed(by steps: Int) {
        let speeds = PlayerSessionRules.speeds
        let at = speeds.firstIndex(of: speed) ?? speeds.firstIndex(of: 1) ?? 0
        setSpeed(speeds[min(max(at + steps, 0), speeds.count - 1)])
    }

    /// The Speed slider's value: let go between two speeds, it takes the nearer.
    var speedSlider: Double {
        get { Double(speed) }
        set { setSpeed(PlayerSessionRules.speeds.min { abs(Double($0) - newValue) < abs(Double($1) - newValue) } ?? 1) }
    }
    nonisolated static let speedRange: ClosedRange<Double> = {
        let speeds = PlayerSessionRules.speeds
        return Double(speeds[0])...Double(speeds[speeds.count - 1])
    }()

    func setSpeed(_ value: Float) {
        guard value != speed, !isLive else { return }
        speed = value
        memory.remember(value, at: \.speed, for: syncKey)
        engine?.rate = value
    }

    func setPlaying(_ on: Bool) {
        session.noteInput()
        if on { session.wake() }
        wantsPlaying = on
        // Let go, the old engine has nothing to play on from. What is on its way opens as was last pressed.
        if live?.isLetGo == true {
            if on { goLive() }
            return
        }
        // Before the server has answered there is no player yet: the title opens as was asked.
        guard let engine else { return }
        // The button answers the press at once; the engine's state confirms it a moment later. A stream that broke
        // plays nothing, whatever is pressed.
        isPlaying = on && !session.broken
        on ? engine.play() : engine.pause()
        // Paused as it took over, a stream that hasn't landed was left alone (`swap`). From here on it is waited for.
        if on, !seekLanded, swaps > 0, error == nil, engineKind == .avPlayer, !swapping, !openingStream {
            armStall()
        }
        // The server hears of a press as the state changes, which it doesn't while a stream is on its way.
        if opening { reportNow() }
    }

    func togglePlayback() {
        setPlaying(!showsPlaying)
    }

    nonisolated static let log = KinofinLog(category: "player")

    /// What playback chose, for the log: how it plays, the server's reasons, the file's picture and the stream's
    /// limits. Never the token.
    nonisolated static func summary(
        _ decision: PlaybackDecision, source: MediaSource, server: String, engine: Engine = .avPlayer
    ) -> String {
        let video = source.mediaStreams.first { $0.type == .video }
        let picture = "\(video?.width ?? 0)x\(video?.height ?? 0) \(video?.codec ?? "?") \(source.container ?? "?")"
        let wanted = ["VideoCodec", "VideoBitrate", "MaxWidth", "MaxHeight", "MaxStreamingBitrate", "AudioCodec", "AudioBitrate"]
        let limits = (URLComponents(url: decision.url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .filter { item in wanted.contains { $0.caseInsensitiveCompare(item.name) == .orderedSame } }
            .map { "\($0.name)=\($0.value ?? "")" }
        let with = engine == .mpv ? " with mpv" : ""
        return "Play on \(server)\(with): \(decision.method) \(decision.reasons) file \(picture) stream \(limits.joined(separator: " "))"
    }

    /// A report now, for a change a remote waits to see: a remote's controls follow the server's pushes, and the
    /// server pushes on each report.
    func reportNow() {
        Task { await reporter.progress() }
    }

    // MARK: Remote control

    func remote(_ command: RemoteCommand, from serverID: String) {
        TargetCommandRouter.control(command, from: serverID, player: .init(
            server: copy.serverID, isOpen: engine != nil, isPlaying: showsPlaying, isMuted: muted, seekStep: Double(prefs.seekStep),
            previous: shuffling ? nil : PlayerPolicy.previous(at: time, item: item, episodes: episodes),
            setPlaying: { self.setPlaying($0) }, seekTo: { self.seek(to: $0) }, seekBy: { self.seek(by: $0) },
            setVolume: { self.shownVolume = $0 }, changeVolume: { self.perform(.volume($0)) }, setMuted: { self.muted = $0 },
            selectAudio: { [self] index in
                guard index != (requestedAudio ?? audioIndex), PlayerPolicy.track(index, type: .audio, in: streams) != nil
                else { return false }
                select(audio: index)
                return true
            },
            selectSubtitle: { [self] index in
                guard index != subtitleIndex else { return false }
                select(subtitle: index)
                return true
            },
            playNext: { [self] in
                guard let next, onPlayNext != nil else { return false }
                session.play(next)
                return true
            },
            play: { [self] episode in
                guard let onPlayNext else { return false }
                onPlayNext(episode, false, 0)
                return true
            },
            noteInput: { self.session.noteInput() }, reportNow: { self.reportNow() }))
    }

    /// The engine's clock moved on: everything that reads it, from the seek's target while one is under way.
    func tick(_ clock: Double, duration: Double? = nil, buffered: Double? = nil) {
        guard clock.isFinite, !stopped, session.follows(clock) else { return }
        position = PlaybackClock.ticks(seekingTo ?? clock)
        time = seekingTo ?? clock
        // A channel's is only how much of it has come in.
        if let duration, duration.isFinite, duration > 0, !isLive {
            self.duration = duration
            session.updateDuration(duration)
        }
        session.tick(held: panelOpen || scrubbing, speed: Double(speed))
        if let buffered { (self.buffered, ahead) = (buffered, buffered - clock) }
    }

    private func handle(_ event: EngineEvent) {
        // The rest of a stream that was given back, running out. AVPlayer saying that it plays is news: Play was pressed
        // outside the model (`statusChanged`), and it has nothing to play on from.
        guard live?.isLetGo != true else {
            if case .state(let state) = event, state != .paused, liveKind == .avPlayer {
                engine?.pause()
                goLive()
            }
            return
        }
        switch event {
        case .time(let clock, let duration, let buffered): tick(clock, duration: duration, buffered: buffered)
        case .state(let state): statusChanged(state)
        case .landed:
            seekLanded = true
            plays()
            live?.landed()
            // The deadline `swap` gave it starts over, or is done with: landed paused, it waits for nothing.
            if stall?.isCancelled == false { if state.waits { armStall() } else { stall?.cancel() } }
            // mpv lands where a seek made meanwhile was headed.
            if engineKind == .mpv { seekingTo = nil }
            updateBuffering()
            // Not when the sleep timer ran out as this title opened: it stays paused at its start. Nor when a person
            // paused while it did.
            let plays = session.canResume() && wantsPlaying
            // Before the player says so, a moment from now: Play showed in between.
            isPlaying = plays
            if plays, engineKind == .avPlayer { engine?.play() }
            if let engine {
                Task {
                    guard engine === self.engine, !stopped else { return }
                    await applyOpeningTracks(to: engine)
                    guard engine === self.engine, !stopped else { return }
                    if plays, wantsPlaying, session.canResume(), engineKind == .mpv, state != .playing { engine.play() }
                }
            }
        case .jumped:
            jumps += 1
            if seekingTo != nil { endSeek() }
            Task { await reporter.progress() }
        case .ended: reachedEnd()
        case .failed: streamFailed()
        // A swap or stop cancels the deadline and leaves the task: only a live one is set again.
        // Nor a channel's before its picture: bytes that mpv makes nothing of would keep AVPlayer from its turn.
        case .loading: if stall?.isCancelled == false, !swapping, !isLive || seekLanded { armStall() }
        case .arriving(let pace): if wantsPlaying { fellBehind(opening: pace) }
        // The Mac never drops it.
        case .picture: break
        }
    }

    private var seekLanded = false
    /// Set by `stop()`; a `start()` still waiting on the server opens nothing.
    @ObservationIgnored private var stopped = false
    /// What the engine last said it is doing.
    @ObservationIgnored private var state = EngineState.paused
    @ObservationIgnored private var wasPlaying = false
    /// The last state that wasn't a wait; nil until the stream playing now has had one.
    @ObservationIgnored var lastStatus: EngineState?
    /// When Play was pressed, and when the current stall began: both logged, to compare with other players.
    @ObservationIgnored private var pressed: ContinuousClock.Instant?
    @ObservationIgnored private var stalledAt: ContinuousClock.Instant?
    @ObservationIgnored private var stallNote = ""

    /// "Started in 1.8 s"; "Waited 2.4 s at 1:23:45, 0.0 s loaded ahead, AVPlayerWaitingToMinimizeStallsReason".
    private func logTiming(_ state: EngineState) {
        guard seekLanded, engine != nil else { return }
        if state == .playing, let pressed {
            self.pressed = nil
            let wait = (ContinuousClock.now - pressed).formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 1)))
            Self.log.notice("Started in \(wait, privacy: .public)")
        } else if case .waiting(let reason) = state, stalledAt == nil, pressed == nil {
            stalledAt = .now
            let ahead = String(format: "%.1f", self.ahead)
            stallNote = "at \(PlaybackClock.text(time)), \(ahead) s loaded ahead, \(reason ?? "no reason")"
        } else if state == .playing, let stalledAt {
            self.stalledAt = nil
            let wait = (ContinuousClock.now - stalledAt).formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 1)))
            // A seek waits too: these read the same, the time says which.
            Self.log.notice("Waited \(wait, privacy: .public) \(self.stallNote, privacy: .public)")
        }
    }

    private func statusChanged(_ state: EngineState) {
        let wasWaiting = self.state.waits
        self.state = state
        if state != .playing { steady = false }
        updateBuffering()
        // Resumed from outside the model (Picture in Picture's own button, an AirPlay remote): awake again.
        if state == .playing, seekLanded {
            session.wake()
            wantsPlaying = true
        }
        isPlaying = state != .paused && !session.asleep
        // Only a stall after playback began counts: the first load has its own errors.
        if seekLanded, state.waits != wasWaiting || (state.waits && stall?.isCancelled != false) {
            noteStall(state.waits, AutomaticKeepUp.wait(afterPlaying: lastStatus == .playing, ahead: ahead))
        }
        logTiming(state)
        keepAwake(state == .playing)
        // Paused and resumed: the server's dashboard shows it, and its resume point is fresh.
        if !stopped, let action = PlayerPolicy.scrobble(playing: state == .playing, wasPlaying: wasPlaying,
            landed: seekLanded, waiting: state.waits) {
            wasPlaying = state == .playing
            // Trakt knows films and shows.
            if !isLive { scrobble(action, percent) }
            Task { await reporter.progress() }
        }
        if !state.waits { lastStatus = state }
    }

    /// The spinner: loading, waiting to play, or seeking.
    private func updateBuffering() {
        guard engine != nil else { return }
        isBuffering = !seekLanded || state.waits || seekingTo != nil
    }

    /// The display stays on while a title plays.
    private func keepAwake(_ on: Bool) {
        if on, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(
                options: [.idleDisplaySleepDisabled, .userInitiated], reason: "Playing \(title)")
        } else if !on, let awake {
            ProcessInfo.processInfo.endActivity(awake)
            self.awake = nil
        }
    }

    func checkSegments() { session.checkSegments(held: panelOpen || scrubbing, speed: Double(speed)) }

    /// The show's episodes, for what comes next; a movie has none.
    private func loadEpisodes() {
        guard let item, item.type == .episode, let seriesID = item.seriesID else { return }
        // The downloads until the whole show comes: a gap among them may be an episode that isn't here.
        if let saved {
            episodes = saved.episodes
            if !shuffling { next = PlayerPolicy.episode(item, in: episodes, directly: true) }
        }
        Task { [weak self, client] in
            guard let episodes = try? await client.episodes(seriesID: seriesID), let self else { return }
            self.episodes = episodes
            if !self.shuffling { self.next = PlayerPolicy.episode(item, in: episodes) }
        }
    }

    /// Told of every change, so the next title Up Next plays keeps the timer.
    @ObservationIgnored var onSleepTimer: ((SleepTimer?) -> Void)?

    var sleepLabel: String? { session.sleepLabel(movie: item?.type == .movie) }

    func setSleepTimer(_ choice: SleepTimer.Choice?, now: Date = .now) {
        session.setSleepTimer(choice, now: now)
        say(choice.map { "Sleep Timer: \($0.title(movie: item?.type == .movie))" } ?? "Sleep Timer Off")
    }


}

/// The default output's channels: TrueHD or DTS is only worth mpv where more than two can be heard.
enum AudioOutput {
    static func channels() -> Int {
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr
        else { return 2 }
        address.mSelector = kAudioDevicePropertyStreamConfiguration
        address.mScope = kAudioObjectPropertyScopeOutput
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return 2 }
        let list = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { list.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, list) == noErr else { return 2 }
        let buffers = UnsafeMutableAudioBufferListPointer(list.assumingMemoryBound(to: AudioBufferList.self))
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}
