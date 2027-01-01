import Foundation
import KinofinKit
import Observation

/// A TV channel in a player: what is on, how far behind the broadcast it is, and its place at the server. Both players
/// make one for a channel and nil for everything else, and never touch `ChannelTuner` themselves.
///
/// Whoever called `tune` calls `letGo`, also when `tune` threw: nothing else closes the channel.
@MainActor @Observable package final class LivePlayback {
    package let channel: BaseItem
    package let serverID: String
    /// What is on. nil without a guide, and until the server has said.
    package private(set) var program: LiveProgram?
    /// More than 10 seconds: LIVE becomes Go to Live.
    package private(set) var isBehind = false
    /// Until a stream takes over again (`opened`). Play is Go to Live meanwhile, and what the old engine says is no news.
    package private(set) var isLetGo = false
    /// The stream's picture has come, and it hasn't been let go. Before that, and while the last picture stands still, the
    /// player isn't LIVE.
    package private(set) var isShown = false
    /// From an opening's start until its closing has ended. The server closes a channel too when the app's last socket
    /// ends, and counts one viewer too many out: the socket stays for as long as this says so.
    package private(set) var holds = false { didSet { if holds != oldValue { onHolds() } } }

    /// The last letting go. Sign Out waits for it: the server takes no Close from a sign-in that has ended.
    @ObservationIgnored package private(set) var closing: Task<Void, Never>?
    /// Another program is on. For the Lock Screen: off screen no view may hear of it.
    @ObservationIgnored package var onProgram: () -> Void = {}
    /// `holds` changed. For what keeps the socket.
    @ObservationIgnored package var onHolds: () -> Void = {}
    /// Keeps the app awake until what it gives back is called (the iPhone's `TouchPlayback.staysAwake`). iOS suspends an
    /// app that makes no sound, and an answer it then misses has the only name the channel can be closed by.
    @ObservationIgnored package var staysAwake: @MainActor () -> @MainActor () -> Void = { {} }
    /// Whether the app is off screen, where iOS gives an opening half a minute.
    @ObservationIgnored package var hidden: () -> Bool = { false }
    /// No picture in time. The model gives up on its opening and says the channel's sentence (`PlaybackFailure.channel`).
    @ObservationIgnored package var tooLong: () -> Void = {}

    let tuner: ChannelTuner
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    /// How often `tune` was called. What waits finds out by it that the channel was opened again meanwhile.
    @ObservationIgnored private var openings = 0
    @ObservationIgnored private var deadline: Task<Void, Never>?
    @ObservationIgnored private var awake: (@MainActor () -> Void)?
    /// Seconds behind the broadcast by the pauses that are over, and since when the one under way is.
    @ObservationIgnored private var behind: TimeInterval = 0
    @ObservationIgnored private var pausedSince: Date?
    @ObservationIgnored private var programs: [LiveProgram] = []
    @ObservationIgnored private var asksAgain = Date.distantPast
    @ObservationIgnored private var isAsking = false

    package init(
        channel: BaseItem, serverID: String, client: JellyfinClient, now: @escaping () -> Date = { .now },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        (self.channel, self.serverID, self.now, self.sleep) = (channel, serverID, now, sleep)
        tuner = ChannelTuner(client: client, serverID: serverID, channelID: channel.id)
    }

    // MARK: What the player shows

    /// The heading: the program, or the channel where nothing says what is on.
    package var title: String { program?.name ?? channel.name }
    /// Under it, the channel. nil where the heading has it already.
    package var line: String? { program == nil ? nil : channel.name }

    /// The thin line, its times and LIVE as one element for VoiceOver.
    package func spoken(at now: Date) -> String {
        let said = program.map { LiveWords.program($0, at: now) }
        guard isShown || isBehind else { return said ?? channel.name }
        guard let said else { return isBehind ? String(localized: "Behind live") : String(localized: "Live") }
        return isBehind ? String(localized: "\(said), behind live") : String(localized: "\(said), live")
    }

    // MARK: What the player says

    /// The first thing an opening does, in place of a film's PlaybackInfo: the first one, another quality, another engine,
    /// Go to Live and a drop. While the channel is held this asks about that one, and nothing is opened a second time.
    /// `client` and `baseURL`: the server's now, and where the player fetches from it (`PlaybackSession.route`).
    /// A CancellationError says the channel was let go, or the caller called off: nothing to tell anybody.
    package func tune(
        for engine: Engine, airPlay: Bool, limit: Int?, client: JellyfinClient, baseURL: URL
    ) async throws -> ChannelTuner.Stream {
        openings += 1
        let opening = openings
        tuner.client = client
        holds = true
        stayAwake()
        // Beside the opening, which takes seconds: after it, the heading and the times came in over the picture.
        askForPrograms()
        // One for the change to AVPlayer too: it is part of the same wait for a picture.
        if deadline == nil { startDeadline() }
        do { return try await tuner.tune(for: engine, airPlay: airPlay, limit: limit, baseURL: baseURL) } catch {
            // Not of a newer call, which may still open it.
            if !(error is CancellationError), opening == openings { endDeadline() }
            throw error
        }
    }

    /// A new stream takes over (the model's `begin`). It starts at the broadcast, whatever the one before was behind.
    package func opened() {
        (isLetGo, isShown) = (false, false)
        behind = 0
        if pausedSince != nil { pausedSince = now() }
        noteBehind()
    }

    /// The engine shows the stream's picture (`EngineEvent.landed`, or where an engine took over with one).
    package func landed() {
        guard !isLetGo else { return }
        isShown = true
        endDeadline()
        sleepAgain()
    }

    /// Whether it plays or is about to (`isPlaying || opening`). Only from the `didSet` of the model's `isPlaying`: the
    /// sleep timer, a call and the engine pause without the button.
    package func playing(_ on: Bool) {
        if on {
            behind += pause
            pausedSince = nil
        } else if pausedSince == nil {
            pausedSince = now()
        }
        noteBehind()
    }

    /// With each regular report, every 10 seconds, also while paused. True once it has been paused for 30 minutes: the
    /// model lets the channel go (`leaveChannel`), so that it doesn't keep a tuner from everybody else.
    package func beat() -> Bool {
        noteProgram()
        noteBehind()
        guard !isLetGo else { return false }
        askForPrograms()
        return pause >= 30 * 60
    }

    /// The servers as they are now. Found at another address, this one gets the Close there: sent to where it was at Play, it
    /// never arrived, and the tuner stayed taken. Not with another person's sign-in, nor while its own is held back: a
    /// refused Close counts as one the server has.
    package func follow(_ servers: [SignedInServer]) {
        guard let now = servers.first(where: { $0.id == serverID })?.client, now.userID == tuner.client.userID,
            now.token != nil
        else { return }
        tuner.client = now
    }

    /// Gives the tuner back, also one still on its way. Returns at once. Always called for a channel that ends: closed,
    /// failed, dropped, or left by `leaveChannel`; a second time does no harm. The picture and `title` stay.
    /// `stopped`: the last report, which goes first (`PlaybackReporter.leave` or `end`).
    /// The task ends when the server has it, or after 30 seconds: behind somebody else's channel without a signal the
    /// server takes minutes, and gets it all the same. `holds` is false by then, unless the channel was opened again.
    @discardableResult package func letGo(after stopped: Task<Void, Never>?) -> Task<Void, Never> {
        (isLetGo, isShown) = (true, false)
        endDeadline()
        stayAwake()
        let closing = tuner.letGo(after: stopped)
        let limit = Task { [sleep] in _ = try? await sleep(.seconds(30)) }
        Task { [before = self.closing] in
            await closing.value
            // The server takes a converter apart for a second and a half before the channel is off this device's
            // session. A connection that ended in between counted one viewer too many out. `before`: called a second
            // time, it has no last report of its own.
            await stopped?.value
            await before?.value
            limit.cancel()
        }
        let ends = Task { [openings] in
            await limit.value
            guard openings == self.openings else { return }
            sleepAgain()
            holds = false
        }
        self.closing = ends
        return ends
    }

    #if DEBUG
    /// Galleries only.
    package func freeze(_ program: LiveProgram?, isBehind: Bool) {
        (self.program, self.isBehind, isShown) = (program, isBehind, true)
    }
    #endif

    // MARK: Its own

    /// The length of the pause under way.
    private var pause: TimeInterval { pausedSince.map { now().timeIntervalSince($0) } ?? 0 }

    private func noteBehind() {
        let isBehind = behind + pause > 10
        if isBehind != self.isBehind { self.isBehind = isBehind }
    }

    private func noteProgram() {
        let on = LiveProgram.onAndNext(programs, at: now()).on
        guard on != program else { return }
        program = on
        onProgram()
    }

    /// From now to 3 hours on, once an hour. None is an answer; no answer is asked for again after 5 minutes.
    private func askForPrograms() {
        let from = now()
        guard !isAsking, from >= asksAgain else { return }
        isAsking = true
        Task {
            let found = try? await tuner.client.programs(
                channelIDs: [channel.id], from: from, to: from.addingTimeInterval(3 * 3600))
            isAsking = false
            asksAgain = from.addingTimeInterval(found == nil ? 300 : 3600)
            guard let found else { return }
            programs = found[channel.id] ?? []
            noteProgram()
        }
    }

    /// At most 45 seconds from Play to a picture. Off screen 20: iOS suspends the app soon after, and the channel has to
    /// be closed before it does.
    private func startDeadline() {
        deadline = Task { [weak self, sleep] in
            for (wait, isLast) in [(20, false), (25, true)] {
                guard (try? await sleep(.seconds(wait))) != nil, !Task.isCancelled, let self else { return }
                guard isLast || hidden() else { continue }
                deadline = nil
                return tooLong()
            }
        }
    }

    private func endDeadline() {
        deadline?.cancel()
        deadline = nil
    }

    private func stayAwake() {
        if awake == nil { awake = staysAwake() }
    }

    private func sleepAgain() {
        awake?()
        awake = nil
    }
}

extension PlayableCopy {
    /// A channel for a player's `copy`. Its source is only a name for the reports: the real one comes with each opening.
    package static func channel(_ copy: ItemCopy, serverName: String) -> PlayableCopy {
        PlayableCopy(
            serverID: copy.serverID, serverName: serverName, itemID: copy.item.id,
            source: MediaSource(id: copy.item.id, container: nil))
    }
}

/// A program for VoiceOver, the player's and the list's.
package enum LiveWords {
    /// "News at Eight, 8:00 PM to 8:30 PM, 12 minutes left"
    package static func program(_ program: LiveProgram, at now: Date) -> String {
        // The minute under way counts: the last one said "0 minutes".
        let minutes = max((program.end.timeIntervalSince(now) / 60).rounded(.up), 1)
        let left = Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .wide))
        return String(localized: "\(program.name), \(time(program.start)) to \(time(program.end)), \(left) left")
    }

    /// "8:30 PM", also for the two times under the player's thin line.
    package static func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }
}
