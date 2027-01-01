import Foundation
import KinofinKit
import Observation

/// The timeline for one title. The player supplies the clock and carries out seeks, pauses, and episode changes.
@MainActor @Observable package final class PlaybackSession {
    /// The Skip button. Up Next stands in the same corner: while it is up, its Play does as much.
    package var offer: SegmentAction? { upNext == nil ? offered : nil }
    private var offered: SegmentAction?
    package private(set) var skipLeft: Double?
    package private(set) var skipped: MediaSegment.Kind?
    package private(set) var upNext: BaseItem?
    package private(set) var countingDown = false
    package private(set) var countdownDeadline: Date?
    /// The player is paused: the countdown to the next episode stops, and starts over with the first tick after Play.
    @ObservationIgnored package var paused = false {
        didSet {
            if paused { stopCountdown() }
        }
    }
    package private(set) var sleepTimer: SleepTimer?
    package private(set) var sleepMinutes: Int?
    package private(set) var sleepFade: Float = 1 {
        didSet { if sleepFade != oldValue { applyVolume() } }
    }
    package private(set) var attended = false
    package var unattended: Int
    package var asksStillWatching: Bool { unattended >= PlayerSessionRules.unattendedLimit && !attended }
    package var outroStart: Double? { skips.outroStart }
    /// Nil too for credits a server puts past any clock.
    package var creditsTicks: Int64? { outroStart.flatMap { Int64(exactly: ($0 * Double(PlaybackClock.tick)).rounded()) } }
    package private(set) var asleep = false

    @ObservationIgnored package var position: () -> (time: Double, duration: Double) = { (0, 0) }
    @ObservationIgnored package var next: () -> BaseItem? = { nil }
    /// Only an episode's credits skip by themselves, into the next one: not a film's, whatever a playlist plays after it.
    @ObservationIgnored package var isEpisode = false
    @ObservationIgnored package var seek: (Double) -> Void = { _ in }
    @ObservationIgnored package var pause: () -> Void = {}
    @ObservationIgnored package var applyVolume: () -> Void = {}
    @ObservationIgnored package var onSleepTimer: ((SleepTimer?) -> Void)?
    @ObservationIgnored package var onUpNext: ((BaseItem) -> Void)?
    @ObservationIgnored package var onPlayNext: ((_ episode: BaseItem, _ fromStart: Bool, _ unattended: Int) -> Void)?
    /// Another title is being looked for, and takes this one's place when it is found. Until then Up Next doesn't ask for
    /// it again, and neither the end of the file nor a stream that fails closes the player: that would call it off.
    package var findsNext = false { didSet { if findsNext { hideUpNext() } } }

    private let prefs: Preferences
    let now: () -> Date
    private let sleep: @Sendable (Duration) async throws -> Void
    /// mpv's picked subtitle, while the server takes it out of the film (`addServedSubtitle`): over with the next pick,
    /// a new stream or the title.
    @ObservationIgnored package var servedSubtitle: Task<Void, Never>? { didSet { oldValue?.cancel() } }
    @ObservationIgnored private var skips = SkipOffers()
    @ObservationIgnored private var serverSegments = false
    @ObservationIgnored private var skippedFrom: Double = 0
    @ObservationIgnored private var upNextDismissed = false
    @ObservationIgnored private var sleepsAtEnd = false
    @ObservationIgnored private var ticking = false
    @ObservationIgnored private var pill: Task<Void, Never>?
    @ObservationIgnored private var countdown: Task<Void, Never>?
    @ObservationIgnored private var sleepTask: Task<Void, Never>?

    /// The stream playing stopped: it failed, ended early, or waited too long with nothing coming in. False again once
    /// it plays on or another takes over.
    package var broken = false { didSet { if !broken { recovering = false } } }
    /// The title has played. Until it has, a stream that stops is one that won't open, with nothing to reconnect to.
    package var played = false
    /// The stream stopped and the server is being asked for it again.
    package private(set) var recovering = false
    @ObservationIgnored private var outage: StreamOutage?
    @ObservationIgnored private var recovery: Task<Void, Never>?
    /// The clock of a stream that stopped, as last heard.
    @ObservationIgnored private var heard: Double?

    /// Told once, when the title has really played: for 10 s, as a stream that opens and stops within them stopped
    /// where the one before did (`StreamOutage`).
    @ObservationIgnored package var onPlayed: (() -> Void)?
    @ObservationIgnored private var ran = (seconds: 0.0, at: Double.infinity)

    package init(
        prefs: Preferences, unattended: Int = 0, sleepTimer: SleepTimer? = nil,
        now: @escaping () -> Date = { .now }, sleep: @escaping @Sendable (Duration) async throws -> Void
    ) {
        self.prefs = prefs
        self.unattended = unattended
        self.sleepTimer = sleepTimer
        self.now = now
        self.sleep = sleep
    }

    package func stop() {
        pill?.cancel()
        countdown?.cancel()
        sleepTask?.cancel()
        recovery?.cancel()
        making?.cancel()
        servedSubtitle = nil
        closed = true
        for relay in relays.values { Task { await relay.stop() } }
        relays = [:]
    }

    // MARK: The way to the server

    @ObservationIgnored private var closed = false
    /// By address, for as long as the title: when the server is found at another, the old stream plays on meanwhile.
    @ObservationIgnored private(set) var relays: [URL: ServerRelay] = [:]

    /// Where a player fetches `client`'s streams: the server's own address, or this device's relay to a server no player
    /// can ask by itself. With nothing to listen on it is the server's too, which fails there as it does today.
    @discardableResult package func route(to client: JellyfinClient) async -> URL {
        guard !closed, let relay = relays[client.baseURL] ?? client.makeRelay() else { return client.baseURL }
        relays[client.baseURL] = relay
        return await relay.route() ?? client.baseURL
    }

    /// Whether Apple's player may be given a film under another name (`RenamedFilm`). Not once one has failed, or a TV is
    /// to have the picture: from there on the title plays as it would without.
    @ObservationIgnored package var renames = true

    @ObservationIgnored private var making: Task<Void, Never>?
    /// The stream the server said it can't make, until that is dealt with.
    @ObservationIgnored package var refused: URL?
    /// The server whose converter doesn't work, as a stream asked for in place of the file showed. From then on it
    /// makes none for this title but what a person picks.
    @ObservationIgnored package var brokenConverter: String?
    /// Told of that once `refusalWait` is over. AVPlayer itself gives up after half a minute.
    @ObservationIgnored package var onRefused: (() -> Void)?

    /// Has the server make a stream from where AVPlayer will play it (`JellyfinClient.begin`), beside the player opening it.
    package func begin(_ stream: URL, at seconds: Double, of source: MediaSource, from client: JellyfinClient) {
        guard !closed, stream.pathExtension.lowercased() == "m3u8", let ticks = source.runTimeTicks else { return }
        making?.cancel()
        making = Task {
            guard await !client.begin(stream, at: seconds, lasting: ticks), !Task.isCancelled else { return }
            refuse(stream)
        }
    }

    /// The server said that it can't make `stream`: to `begin`, or as mpv's first segments were asked for.
    package func refuse(_ stream: URL) {
        guard !closed else { return }
        refused = stream
        making?.cancel()
        making = Task { [sleep] in
            guard (try? await sleep(PlayerSessionRules.refusalWait)) != nil, !Task.isCancelled else { return }
            onRefused?()
        }
    }

    /// `stream` has the picture's place, in `engine`. Refused while it loaded beside the last one, its time begins now
    /// in AVPlayer. mpv asks for it again as it opens, and is told again; one that only loads on there is `refuse`d
    /// again.
    package func tookOver(_ stream: URL, in engine: Engine) {
        guard refused == stream else { return }
        if engine == .mpv { making?.cancel() } else { refuse(stream) }
    }

    /// There is a picture, `stream`'s: one loading beside it may have been refused.
    package func plays(_ stream: URL?) {
        played = true
        if refused == stream { refused = nil }
    }

    /// Another kind of stream has the title's place: where the last one stopped says nothing of this one.
    package func forgetStop() { outage = nil }

    /// The title goes on without `stream`, in the file it played from. That isn't the one that stopped, so it needs no
    /// wait before it is asked for, and has all its tries.
    package func drop(_ stream: URL?, of server: String) {
        if let stream, refused == stream { brokenConverter = server }
        (refused, outage) = (nil, nil)
    }

    // MARK: A stream that stops

    /// The title's server as the app knows it now; `true` looks for it at its other saved addresses first.
    @ObservationIgnored package var currentClient: ((_ finding: Bool) async -> JellyfinClient?)?

    /// Who to ask for a stream: with home Wi-Fi left behind, the server answers elsewhere than at Play. Nil when a
    /// stopped stream's server is found nowhere: whatever is at its last address by now gets no token.
    package func client(after client: JellyfinClient) async -> JellyfinClient? {
        guard let now = await currentClient?(broken), now.userID == client.userID else { return client }
        return now.token != nil ? now : broken ? nil : client
    }

    /// Whether another server's copy would play now, for a player that goes on from it by itself.
    @ObservationIgnored package var otherPlays: (() async -> Bool)?

    /// A stream stopped here before, and nothing has played on since.
    package var stoppedBefore: Bool { outage?.includes(position().time, now: .now) == true }

    /// The stream stopped: `reload` opens it again, asking through `ask`. False when it has been asked for long enough.
    package func reconnect(_ reload: @escaping @MainActor () async -> Void) -> Bool {
        guard !stoppedBefore || outage?.goesOn(now: .now) == true else { return false }
        recovering = true
        recovery = Task { await reload() }
        return true
    }

    /// Asks the server for a stream. For one that stopped, no answer isn't the end: the server is asked again every
    /// `retryInterval` for as long as `StreamOutage` allows, which is less with another server's copy to go on from. A
    /// refusal, or no answer while the old one plays, is final. So is a login proxy that refuses the headers, in
    /// whatever words (`refused`): no wait puts that right.
    package func ask<Stream>(
        refused: @MainActor () -> Bool = { false }, _ open: @MainActor () async -> Result<Stream, any Error>
    ) async -> Result<Stream, any Error> {
        // The conversion it makes way for may be ended now, and is then answered like one that broke.
        making?.cancel()
        let began = ContinuousClock.now
        while true {
            if broken, stoppedBefore {
                recovering = true
                do { try await sleep(PlayerSessionRules.retryInterval) } catch { return .failure(error) }
            }
            let result = await open()
            guard broken else { return result }
            if !stoppedBefore { outage = StreamOutage(at: position().time, now: .now) }
            var refusal: (any Error)?
            if case .failure(let error) = result { refusal = error }
            outage?.noteAsk(answered: refusal == nil, now: .now)
            guard let refusal, StateQueue.waits(refusal), !refused(), outage?.goesOn(now: .now) == true
            else { return result }
            if outage?.isLong(since: began, now: .now) == true, await otherPlays?() == true { return result }
        }
    }

    /// Whether the engine's clock says where playback is. Not once the stream stopped, until it plays on by itself, the
    /// link back before the server was asked: then it is kept, and asked for no more. A dead stream's clock stands
    /// still, though a seek back made since leaves it ahead.
    package func follows(_ clock: Double) -> Bool {
        if broken, let heard, clock > heard, (1..<3).contains(clock - position().time) {
            broken = false
            recovery?.cancel()
        }
        heard = broken ? clock : nil
        return !broken
    }

    package func tick(held: Bool, speed: Double) {
        // An engine can report a new position synchronously during a skip.
        guard !ticking else { return }
        ticking = true
        defer { ticking = false }
        countPlayed()
        checkSleep()
        checkSegments(held: held, speed: speed)
        updateUpNext(speed: speed)
    }

    /// The clock's own steps, up to half a second long at twice the speed. A seek's isn't one.
    private func countPlayed() {
        guard let onPlayed else { return }
        let time = position().time
        if (0..<2).contains(time - ran.at) { ran.seconds += time - ran.at }
        ran.at = time
        guard ran.seconds >= 10 else { return }
        self.onPlayed = nil
        onPlayed()
    }

    package func loadSegments(from client: JellyfinClient, itemID: String) async {
        guard let segments = try? await client.segments(itemID: itemID), !segments.isEmpty, !Task.isCancelled else {
            return
        }
        serverSegments = true
        use(segments)
    }

    package func useNamedSegments(for item: BaseItem) {
        let named = PlayerPolicy.namedSegments(item, duration: position().duration, hasServerSegments: serverSegments)
        if !named.isEmpty { use(named) }
    }

    package func use(_ segments: [MediaSegment]) {
        skips.use(segments, duration: position().duration, skipIntros: prefs.skipIntros, skipCredits: prefs.skipCredits)
    }

    package func updateDuration(_ duration: Double) {
        skips.updateDuration(duration, skipIntros: prefs.skipIntros, skipCredits: prefs.skipCredits)
    }

    package func checkSegments(held: Bool, speed: Double) {
        let (time, duration) = position()
        let step = skips.check(at: time, active: !asleep, held: held, speed: speed, skipRecaps: prefs.skipRecaps,
            followed: isEpisode && next() != nil)
        if offered != skips.offer { offered = skips.offer }
        if skipLeft != skips.left { skipLeft = skips.left }
        switch step {
        case .skipped(let end, let kind):
            // Into the next episode the credits play on under its card, which has the way to stay: nothing was skipped.
            if PlayerPolicy.rollsIntoNext(kind: kind, end: end, duration: duration), showUpNext(countDown: true) { break }
            skippedFrom = time
            skipped = kind
            pill?.cancel()
            pill = Task { [weak self, sleep] in
                do { try await sleep(PlayerPills.skippedPill) } catch { return }
                if !Task.isCancelled { self?.skipped = nil }
            }
            seek(end)
        case .countdownEnded: takeOffer(automatically: true)
        case .none: break
        }
    }

    package func takeOffer(automatically: Bool = false) {
        guard let end = skips.take() else { return }
        if !automatically { noteInput() }
        (offered, skipLeft) = (nil, nil)
        seek(end)
    }

    package func watchSkipped() {
        guard skipped != nil else { return }
        pill?.cancel()
        skipped = nil
        noteInput()
        if upNext != nil { dismissUpNext() }
        seek(skippedFrom)
    }

    package func updateUpNext(speed: Double = 1) {
        guard !asleep else { return }
        let (time, duration) = position()
        switch PlayerPolicy.upNext(
            at: time, duration: duration, credits: outroStart, countdown: prefs.countdown,
            isEpisode: isEpisode, showing: upNext != nil, hasNext: next() != nil,
            dismissed: upNextDismissed,
            sleepsAtEnd: sleepTimer?.choice == .endOfTitle, speed: speed)
        {
        case .none: break
        case .hide: hideUpNext()
        case .show(let countDown): _ = showUpNext(countDown: countDown)
        case .countDown: startCountdown()
        case .stopCounting: stopCountdown()
        }
    }

    private func showUpNext(countDown: Bool) -> Bool {
        guard !asleep, !findsNext, !upNextDismissed, sleepTimer?.choice != .endOfTitle, let episode = next() else {
            return false
        }
        if upNext == nil {
            upNext = episode
            onUpNext?(episode)
        }
        if countDown { startCountdown() }
        return true
    }

    private func startCountdown() {
        guard !paused,
            PlayerPolicy.canCountDown(
                autoplay: prefs.autoplayNext, hasNext: upNext != nil, countingDown: countingDown,
                asksStillWatching: asksStillWatching)
        else { return }
        let seconds = prefs.countdown
        countdownDeadline = now() + Double(seconds)
        countingDown = true
        countdown = Task { [weak self, sleep] in
            do { try await sleep(.seconds(seconds)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.playNextAutomatically()
        }
    }

    private func stopCountdown() {
        guard countingDown else { return }
        countdown?.cancel()
        (countingDown, countdownDeadline) = (false, nil)
    }

    private func hideUpNext() {
        countdown?.cancel()
        (upNext, countingDown, countdownDeadline) = (nil, false, nil)
    }

    private func dismissUpNext() {
        upNextDismissed = true
        hideUpNext()
    }

    package func cancelUpNext() {
        if upNext != nil { noteInput() }
        dismissUpNext()
    }

    package func noteInput() {
        if !attended { attended = true }
    }

    /// Play Now, an episode picked in the panel, or a remote episode change.
    package func play(_ episode: BaseItem? = nil, fromStart: Bool = false) {
        guard let episode = episode ?? upNext, let onPlayNext else { return }
        noteInput()
        hideUpNext()
        onPlayNext(episode, fromStart, 0)
    }

    private func playNextAutomatically() {
        // The wall-clock timer may be due even if its task hasn't been scheduled yet.
        checkSleep()
        guard !asleep, countingDown, let upNext else { return }
        hideUpNext()
        onPlayNext?(upNext, false, attended ? 0 : unattended + 1)
    }

    /// When the picture ends, keep it open for sleep, the Up Next card or the title being looked for.
    package func holdsAtEnd() -> Bool {
        checkSleep()
        if asleep || findsNext || sleepTimer?.choice == .endOfTitle { return true }
        guard upNext != nil else { return false }
        // The player pauses at the end of its file, which is nobody's pause.
        paused = false
        startCountdown()
        if countingDown { playNextAutomatically() }
        return true
    }

    package func setSleepTimer(_ choice: SleepTimer.Choice?, until: Date? = nil, now date: Date? = nil) {
        let date = date ?? now()
        let until = until ?? SleepTimer.deadline(choice, now: date)
        sleepTask?.cancel()
        (sleepTimer, sleepMinutes) = (choice.map { SleepTimer(choice: $0, until: until) }, nil)
        sleepsAtEnd = outroStart.map { position().time >= $0 } ?? false
        sleepFade = 1
        if choice == .endOfTitle { hideUpNext() }
        onSleepTimer?(sleepTimer)
        checkSleep(now: date)
        // A deadline runs while paused or opening a stream, when there may be no media ticks.
        guard let until = sleepTimer?.until else { return }
        sleepTask = Task { [weak self, sleep] in
            do { try await sleep(.seconds(until.timeIntervalSince(date))) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.checkSleep(now: max(self.now(), until))
        }
    }

    /// What a menu says of the running timer: "23 min", "End of Episode"; nil while off.
    package func sleepLabel(movie: Bool) -> String? {
        guard let sleepTimer else { return nil }
        guard let sleepMinutes else { return sleepTimer.choice.title(movie: movie) }
        return EpisodeLabels.runtime(ticks: Int64(sleepMinutes) * 600_000_000)
    }

    package func checkSleep(now date: Date? = nil) {
        guard let sleepTimer else { return }
        let (time, duration) = position()
        guard
            let left = sleepTimer.remaining(
                now: date ?? now(), time: time, duration: duration,
                credits: outroStart, sleepsAtEnd: sleepsAtEnd)
        else { return }
        guard left > 0 else {
            sleepTask?.cancel()
            asleep = true
            (self.sleepTimer, sleepMinutes) = (nil, nil)
            dismissUpNext()
            pause()
            sleepFade = 1
            onSleepTimer?(nil)
            return
        }
        if sleepTimer.until != nil {
            let minutes = max(Int((left / 60).rounded(.up)), 1)
            if minutes != sleepMinutes { sleepMinutes = minutes }
        }
        let fade = SleepTimer.fade(left: left)
        if fade != sleepFade { sleepFade = fade }
    }

    package func canResume() -> Bool {
        checkSleep()
        return !asleep
    }

    package func wake() { if asleep { asleep = false } }

    package func effectiveVolume(_ volume: Float) -> Float { volume * sleepFade }

    #if DEBUG
        func freezeOffers(offer: SegmentAction?, left: Double?, skipped: MediaSegment.Kind?) {
            (offered, skipLeft, self.skipped) = (offer, left, skipped)
        }

        func freezeUpNext(_ episode: BaseItem?, asks: Bool) {
            upNext = episode
            unattended = asks ? PlayerSessionRules.unattendedLimit : 0
            countingDown = episode != nil && !asks
            countdownDeadline = nil
        }
    #endif
}
