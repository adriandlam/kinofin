import Foundation
import KinofinKit
import Observation

@MainActor @Observable public final class RemoteModel {
    public enum Destination: Equatable, Sendable {
        case phone
        case target(deviceID: String)
    }

    public enum Issue: Equatable, Sendable {
        case reconnecting(serverID: String, name: String)
        case noServerReachable
        case targetDidNotRespond(deviceID: String, name: String)
        case queuedPlayExpired(deviceID: String, name: String)
        /// No session on that device is signed in to a reachable server holding the title: nothing was sent.
        case cannotPlay(deviceID: String, name: String)
        /// A playlist or a collection with no title to show: nothing was sent.
        case nothingToPlay(deviceID: String, name: String, list: String)
    }

    /// The device whose Now Playing is on screen. A Play that went nowhere is said there, so not again as it closes.
    public var onScreen: String? {
        didSet { if let oldValue, oldValue != onScreen, playIssue?.deviceID == oldValue { commandIssue = nil } }
    }

    /// A Play sent to another device that went nowhere, for an alert unless that device is `onScreen`: its device,
    /// title and words.
    public var playIssue: (deviceID: String, title: String, message: String)? {
        switch commandIssue {
        case .cannotPlay(let id, let name) where targets.first(where: { $0.id == id })?.target.takesTitles == false:
            (id, "Can’t Play on \(name)", "\(name) can’t be sent titles to play. Choose another device in Play On.")
        case .cannotPlay(let id, let name):
            (
                id, "Can’t Play on \(name)",
                "\(name) isn’t signed in to a server that has this title, or that server can’t be reached."
            )
        case .nothingToPlay(let id, let name, let list):
            (id, "Can’t Play on \(name)", EmptyStateWords.nothingToPlay(in: list))
        case .queuedPlayExpired(let id, let name):
            (id, "Can’t Play on \(name)", "\(name) didn’t open in time. Open Kinofin there and try again.")
        // Only a Play: a Pause or a jump that got lost is Now Playing's to say.
        case .targetDidNotRespond(let id, let name) where retriesPlay:
            (id, "Can’t Play on \(name)", "\(name) didn’t respond.")
        default: nil
        }
    }

    public enum PlayDisposition: Equatable, Sendable {
        case phone, sent, queued, unavailable
    }

    private let playLocally: @MainActor (RemoteModel, MergedItem, PlayableCopy?, Int64?, TrackPicks?, String?) -> Void
    private let didSendPlay: @MainActor (String, MergedItem) -> Void
    private let moveToPhone: @MainActor (RemoteModel, RemoteTarget) -> Void

    /// Play with This iPhone chosen: the title, a copy and tracks picked by hand, where to start (nil, its resume point), and
    /// the server whose own library it was opened from.
    public func playHere(_ item: MergedItem, _ copy: PlayableCopy?, _ start: Int64?, _ picks: TrackPicks? = nil, _ playFrom: String? = nil) {
        playLocally(self, item, copy, start, picks, playFrom)
    }

    /// Whether a device reports this title. It plays the copy that suits it best: another server's, or the better file
    /// of an episode whose show one server holds twice. Known only by the copies here, what was moved there "didn't
    /// respond", and played in both places. So an episode counts by its show and numbers too, and a film by its name on
    /// a server whose copy isn't known here.
    // ponytail: by name. By the IDs the server sends along, should two that name a film differently ever matter.
    static func reports(_ playing: RemoteNowPlayingItem, on server: String, _ title: MergedItem) -> Bool {
        let copies = title.copies.filter { $0.serverID == server }
        let item = title.representative
        if copies.contains(where: { $0.item.id == playing.id }) { return true }
        guard playing.seriesName == item.seriesName else { return false }
        if item.seriesName != nil, let number = item.indexNumber {
            return playing.indexNumber == number && playing.parentIndexNumber == item.parentIndexNumber
        }
        return copies.isEmpty && playing.name == item.name
    }

    /// Only a fresh push for this device and this title confirms a move.
    public func confirmedPlayback(deviceID: String, item: MergedItem, since: Date, paused: Bool) -> RemoteSessionInfo? {
        guard let target = targets.first(where: { $0.id == deviceID })?.target else { return nil }
        for session in target.sessions {
            guard let playing = session.session.nowPlayingItem, Self.reports(playing, on: session.serverID, item),
                session.session.playState?.isPaused == paused,
                let checkIn = session.session.lastPlaybackCheckIn, let offset = offsets[session.serverID],
                checkIn.addingTimeInterval(-offset) >= since else { continue }
            return session.session
        }
        return nil
    }

    /// Whether some device has the title open, playing or paused.
    func hasOpen(_ item: MergedItem) -> Bool {
        item.copies.contains { copy in snapshots[copy.serverID]?.contains { $0.nowPlayingItem?.id == copy.item.id } == true }
    }

    /// `server`: the one the command went to, which hears of it first.
    func waitForConfirmedPlayback(
        deviceID: String, server: String, item: MergedItem, since: Date, paused: Bool, until deadline: Date,
        while isCurrent: @MainActor () -> Bool = { true }
    ) async -> RemoteSessionInfo? {
        func confirmed() -> RemoteSessionInfo? {
            guard let session = confirmedPlayback(deviceID: deviceID, item: item, since: since, paused: paused),
                !paused || session.playState?.positionTicks != nil else { return nil }
            return session
        }
        // Read once, as the connection was made. That answer lost, or not here yet when the iPhone was locked, no report
        // could be told from one before the move.
        if offsets[server] == nil, let client = servers.first(where: { $0.id == server })?.client {
            offsets[server] = await Self.clockOffset(of: client, now: now)
        }
        while isCurrent(), !Task.isCancelled {
            if isActive, asked[server] == nil {
                let session = await PlaybackConfirmation.wait(
                    until: deadline, while: { isActive && isCurrent() && asked[server] == nil }, for: confirmed)
                if let session { return session }
                if isActive, Date.now >= deadline { return nil }
            } else {
                // Behind the lock screen or Control Center no device is heard, nor on a server that brings no lists: it
                // is asked. No other, as one that is asleep held each look up for ten seconds. Past the deadline too,
                // once, as iOS may have held the app still until then.
                let last = Date.now >= deadline
                await refreshSessions(of: server)
                if let session = confirmed() { return session }
                if last { return nil }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        return nil
    }

    /// The Live Activity needs the device's displayed title. A move requires a fresh playback report instead. The servers
    /// are asked meanwhile, not before: the device's own says at once that it plays, and with another one asleep the
    /// activity came 10.5 s after Play (measured; 0.07 now). Ten seconds after the last answer it is given up.
    public func waitForPlayback(
        deviceID: String, item: MergedItem, while isCurrent: @escaping @MainActor () -> Bool
    ) async -> Bool {
        // A minute never passes: a server has ten seconds, and the device ten more.
        let playing = Task {
            await PlaybackConfirmation.wait(until: .now.addingTimeInterval(60), while: isCurrent) {
                guard let session = targets.first(where: { $0.id == deviceID })?.target.servingSession,
                    let playing = session.session.nowPlayingItem, Self.reports(playing, on: session.serverID, item)
                else { return nil }
                return true
            } ?? false
        }
        Task {
            await refreshSessions()
            try? await sleep(.seconds(MovePlan.answerWait))
            playing.cancel()
        }
        return await playing.value
    }

    /// Jellyfin's web player tells of its volume and mute no sooner than three seconds after its last report (measured:
    /// 3.0). Given only three, it "didn't respond" at times.
    fileprivate nonisolated static let soundPatience: TimeInterval = 4

    public struct State: Equatable, Sendable {
        public fileprivate(set) var playing = OptimisticValue(false)
        public fileprivate(set) var paused = OptimisticValue<Bool?>(nil)
        public fileprivate(set) var position = OptimisticValue<Int64?>(nil)
        public fileprivate(set) var volume = OptimisticValue<Int?>(nil, patience: RemoteModel.soundPatience)
        public fileprivate(set) var muted = OptimisticValue<Bool?>(nil, patience: RemoteModel.soundPatience)
        public fileprivate(set) var audio = OptimisticValue<Int?>(nil)
        public fileprivate(set) var subtitle = OptimisticValue<Int?>(nil)

        fileprivate var deadlines: [Date] {
            [playing.pending?.expiresAt, paused.pending?.expiresAt, position.pending?.expiresAt, volume.pending?.expiresAt,
             muted.pending?.expiresAt, audio.pending?.expiresAt, subtitle.pending?.expiresAt].compactMap { $0 }
        }

        fileprivate var failures: Set<TargetControl> = []
        fileprivate var heldPosition: Int64?

        fileprivate static func positionsAgree(_ requested: Int64?, _ reported: Int64?) -> Bool {
            guard let requested, let reported else { return requested == reported }
            let difference = requested.subtractingReportingOverflow(reported)
            return !difference.overflow && (-50_000_000...50_000_000).contains(difference.partialValue)
        }

        fileprivate mutating func receive(
            _ push: RemotePlayState?, playing: Bool, reportedAt: Date?, now: Date, volumeWaits: Bool
        ) -> (reverted: Bool, confirmed: Bool) {
            var results: [(TargetControl, Bool?)] = [
                (.stop, self.playing.receive(playing, reportedAt: reportedAt, now: now).map { $0 == .confirmed }),
            ]
            if let value = push?.isPaused { results.append((.playPause, paused.receive(value, reportedAt: reportedAt, now: now).map { $0 == .confirmed })) }
            if let value = push?.positionTicks {
                heldPosition = nil
                results.append((.seek, position.receive(value, reportedAt: reportedAt, now: now, agrees: Self.positionsAgree).map { $0 == .confirmed }))
            }
            // Not sent yet, a volume can't be contradicted. Nor confirmed: turned up and back down at once, the level
            // the device still reports is the one from before both.
            if let value = push?.volumeLevel {
                let result = volume.receive(
                    value, reportedAt: volumeWaits ? nil : reportedAt, now: now, agrees: { !volumeWaits && $0 == $1 })
                results.append((.volume, result.map { $0 == .confirmed }))
            }
            if let value = push?.isMuted { results.append((.toggleMute, muted.receive(value, reportedAt: reportedAt, now: now).map { $0 == .confirmed })) }
            if let value = push?.audioStreamIndex { results.append((.audio, audio.receive(value, reportedAt: reportedAt, now: now).map { $0 == .confirmed })) }
            if let push { results.append((.subtitle, subtitle.receive(push.subtitleStreamIndex.flatMap { $0 < 0 ? nil : $0 }, reportedAt: reportedAt, now: now).map { $0 == .confirmed })) }
            var reverted = false, confirmed = false
            for (control, agreement) in results {
                guard let agreement else { continue }
                if agreement {
                    failures.remove(control)
                    confirmed = true
                } else {
                    failures.insert(control)
                    reverted = true
                }
            }
            return (reverted, confirmed && failures.isEmpty)
        }

        fileprivate mutating func advance(now: Date) -> Bool {
            let results: [(TargetControl, Bool)] = [
                (.stop, playing.advance(now: now) == .reverted), (.playPause, paused.advance(now: now) == .reverted),
                (.seek, position.advance(now: now) == .reverted), (.volume, volume.advance(now: now) == .reverted),
                (.toggleMute, muted.advance(now: now) == .reverted), (.audio, audio.advance(now: now) == .reverted),
                (.subtitle, subtitle.advance(now: now) == .reverted),
            ]
            for (control, reverted) in results where reverted { failures.insert(control) }
            return results.contains { $0.1 }
        }

        fileprivate mutating func settle(position: Int64?) {
            let holdPosition = paused.isPending || self.position.isPending
            playing.settle()
            paused.settle()
            self.position.settle()
            volume.settle()
            muted.settle()
            audio.settle()
            subtitle.settle()
            if holdPosition { heldPosition = position }
        }
    }

    public typealias TitleResolver = @Sendable (SignedInServer, String) async throws -> MergedItem

    public struct Move: Equatable, Sendable {
        public let id: UUID
        public let source: RemoteTarget
        public let destination: RemoteTarget
        public fileprivate(set) var positionTicks: Int64?
        public var item: MergedItem { plan.item }
        fileprivate var plan: MovePlan
        fileprivate let titleKey: PlayingKey
        fileprivate var performing = false
        fileprivate var pauseSucceeded = false
        fileprivate var sourcePosition: Int64?
        fileprivate var destinationConfirmed = false
        fileprivate var requestStarted: Date?
    }

    public struct MoveResult: Equatable, Sendable {
        public let id: UUID
        public let sourceID: String
        public let destinationID: String
        public let selectedID: String
    }

    fileprivate struct PlayingKey: Hashable, Sendable {
        let serverID: String
        let itemID: String
    }

    public private(set) var move: Move?
    public private(set) var moveResult: MoveResult?
    public private(set) var playingItems: [String: MergedItem] = [:]
    @ObservationIgnored private let resolveTitle: TitleResolver
    @ObservationIgnored private var playingKeys: [String: PlayingKey] = [:]
    @ObservationIgnored private var titleTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var titleTokens: [String: UUID] = [:]
    @ObservationIgnored private var moveTask: Task<Void, Never>?
    private var segmentsByTitle: [PlayingKey: [MediaSegment]] = [:]
    @ObservationIgnored private var segmentTasks: [PlayingKey: Task<Void, Never>] = [:]

    public private(set) var servers: [SignedInServer]
    public private(set) var isActive = false
    public private(set) var targets: [RememberedTargetEntry] = []
    /// `targets` without what moves as they play, for pages that only list or name them. A push comes every second or two
    /// while a TV plays, and each made every page that read `targets` anew: Home, and a grid of all the films.
    public private(set) var devices: [RememberedTargetEntry] = []
    public private(set) var destination: Destination
    public private(set) var queuedPlay = QueuedPlay()
    /// What a device was sent, until it reports a title, another than it had on (`hadOn`).
    private var startingPlay: QueuedPlay.Request? { didSet { if startingPlay == nil { startingDeadline = nil } } }
    @ObservationIgnored private var hadOn: PlayingKey?
    /// Until then it stands in for what the device plays. After that the device "didn’t respond".
    private var startingDeadline: Date?
    static let startingWait: TimeInterval = 30
    private var states: [String: State] = [:]
    private var skipStates: [String: RemoteSkipState] = [:]
    private var skipKeys: [String: PlayingKey] = [:]
    public private(set) var previews = NowPlayingPreviewCache()
    private(set) var offsets: [String: TimeInterval] = [:]
    private(set) var unreachable: Set<String> = []
    private var reconnecting: Set<String> = []
    private struct SentControl {
        let id = UUID()
        let command: RemoteCommand
        let control: TargetControl
        let itemID: String?
    }
    private enum RetryAction {
        case control(SentControl)
        case play(QueuedPlay.Request, id: UUID = UUID())
    }
    private var commandIssue: Issue? { didSet { retryAction = nil } }
    private var retryAction: RetryAction?
    private var retriesPlay: Bool { if case .play = retryAction { true } else { false } }
    @ObservationIgnored private var lastControl: [String: SentControl] = [:]
    /// The volume on its way to each device and the newest that waits behind it, each with the end of its wait.
    @ObservationIgnored private var volumes:
        [String: (id: UUID, until: Date, next: (SentControl, until: Date)?)] = [:]
    @ObservationIgnored private var playAttempts: [String: (id: UUID, play: QueuedPlay.Request)] = [:]
    /// The Plays that `startingPlay` was sent after, before a device had reported a title: the report of any may still come.
    @ObservationIgnored private var overtakenPlays: [QueuedPlay.Request] = []
    /// The Play last pressed for each device, until its Stop (`playFromLibrary`).
    @ObservationIgnored var playTickets: [String: UUID] = [:]
    public private(set) var directResponseFailures = 0
    private var lastCommanded: String? { didSet { commanded = now() } }
    @ObservationIgnored private var commanded = Date.distantPast

    @ObservationIgnored private let open: SocketOpener
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let remembered: RememberedTargets
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var snapshots: [String: [RemoteSessionInfo]] = [:]
    @ObservationIgnored private var revisions: [String: Int] = [:]
    /// Counts the questions for devices, and by server the latest one that was answered.
    @ObservationIgnored private var questions = 0
    @ObservationIgnored private var answered: [String: Int] = [:]
    @ObservationIgnored private var stateSources: [String: String] = [:]
    /// Where each device was in the first list with its last report, and when that list came.
    @ObservationIgnored private var places: [String: (ticks: Int64?, arrival: Date, report: Date?)] = [:]
    @ObservationIgnored private var targetNames: [String: String] = [:]
    @ObservationIgnored private var failedPlays: [String: (copies: [ItemCopy], position: Int64?)] = [:]
    @ObservationIgnored private var sockets: [String: RemoteSession] = [:]
    /// The servers that bring no lists (`RemoteSession.longestList`): when each was last asked for one, and who asks.
    private var asked: [String: (last: Date, by: Task<Void, Never>)] = [:]
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var connections: [String: UUID] = [:]
    @ObservationIgnored private var clocks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var introductions: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var refresh: Task<Void, Never>?
    @ObservationIgnored private var deadlineTask: Task<Void, Never>?
    @ObservationIgnored private var scheduledDeadline: Date?
    @ObservationIgnored private let events: AsyncStream<Event>.Continuation
    @ObservationIgnored private var eventTask: Task<Void, Never>?

    private enum Event: Sendable {
        case sessions(String, UUID, [RemoteSessionInfo])
        case connection(String, UUID, RemoteSession.Connection)
        case command(String, UUID, RemoteCommand)
    }
    /// What a server says besides its sessions: something was watched or marked, or a command for this device.
    @ObservationIgnored public var command: @MainActor (RemoteCommand, String) -> Void = { _, _ in }
    /// What others may do on this device, said on each connection as it opens: each is a new session on its server. nil
    /// says nothing (an iPhone). On an iPad others may control, this one connection does for both: with a second one the
    /// two closed together as the app was left, which can end Jellyfin itself (10.10 to 12.4, jellyfin#18053).
    @ObservationIgnored public var capabilities: @MainActor () -> SessionCapabilities? = { nil }
    /// The servers a TV channel is held on, also while it closes (`TouchPlayback.channelServers`). Such a server closes
    /// it when this device's last connection ends, so there a new one comes before the old one goes.
    @ObservationIgnored public var channelServers: @MainActor () -> Set<String> = { [] }
    /// How many Sign Outs are under way. No connection may end beside one (`SignedInAccounts.signOut`).
    public internal(set) var signingOut = 0
    /// A playlist's or a collection's titles as its page shows them (`PageBuilder.titles`).
    @ObservationIgnored public var shown: @MainActor ([MergedItem]) -> [MergedItem] = { $0 }
    /// What was watched or marked here and the servers don't know yet (`TitleStateLog.pending`).
    @ObservationIgnored public var pendingChanges: @MainActor () -> [StateChange] = { [] }

    public init(
        servers: [SignedInServer], open: @escaping SocketOpener,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping @Sendable () -> Date = { Date() }, defaults: UserDefaults,
        playHere: @escaping @MainActor (RemoteModel, MergedItem, PlayableCopy?, Int64?, TrackPicks?, String?) -> Void = { _, _, _, _, _, _ in },
        didSendPlay: @escaping @MainActor (String, MergedItem) -> Void = { _, _ in },
        moveToPhone: @escaping @MainActor (RemoteModel, RemoteTarget) -> Void = { remote, _ in remote.select(.phone) },
        resolveTitle: @escaping TitleResolver = { server, id in
            let item = try await server.client.item(id: id)
            return MergedItem(id: LibraryMerger.key(for: item) ?? "\(server.id)/\(id)", copies: [ItemCopy(serverID: server.id, item: item)])
        }
    ) {
        self.servers = Self.unique(servers)
        self.open = open
        self.sleep = sleep
        self.now = now
        self.defaults = defaults
        playLocally = playHere
        self.didSendPlay = didSendPlay
        self.moveToPhone = moveToPhone
        self.resolveTitle = resolveTitle
        remembered = RememberedTargets(defaults: defaults)
        destination = remembered.lastDestinationDeviceID.map { .target(deviceID: $0) } ?? .phone
        targets = RememberedTargets.join(remembered.targets, live: [])
        let (stream, events) = AsyncStream.makeStream(of: Event.self)
        self.events = events
        eventTask = Task { [weak self] in
            for await event in stream { self?.handle(event) }
        }
        devices = targets
    }

    isolated deinit {
        events.finish()
        eventTask?.cancel()
        refresh?.cancel()
        deadlineTask?.cancel()
        moveTask?.cancel()
        for task in titleTasks.values { task.cancel() }
        for task in segmentTasks.values { task.cancel() }
        for task in Array(clocks.values) + introductions.values + asked.values.map({ $0.by }) { task.cancel() }
        for socket in sockets.values { Task { await socket.stop() } }
    }

    public var destinationTarget: RemoteTarget? {
        guard case .target(let id) = destination else { return nil }
        return targets.first { $0.id == id }?.target
    }

    /// What plays on the device chosen in Play On, which the bar offers to play here. Not while another title is on its
    /// way there: the bar has that one.
    public var handoff: (device: RemoteTarget, item: MergedItem)? {
        guard let device = movable(destinationTarget), let item = playingItems[device.id] else { return nil }
        return (device, item)
    }

    /// The device, if what it plays can go on elsewhere: not while another title is on its way to it.
    private func movable(_ device: RemoteTarget?) -> RemoteTarget? {
        guard let device, isPlaying(device), startingDeadline == nil || startingPlay?.deviceID != device.id else {
            return nil
        }
        return device
    }

    /// The same out of `devices`, for a page that only says which it is.
    public var destinationDevice: RemoteTarget? { devices.first { destination == .target(deviceID: $0.id) }?.target }

    public var state: State? { destinationTarget.flatMap { states[$0.deviceID] } }
    public func state(for target: RemoteTarget) -> State? { states[target.deviceID] }

    /// The device the bar at the foot names. `handoff` goes before the mini player there, which may have a title on its
    /// way to another device.
    public var barDeviceID: RemoteTarget.ID? { handoff?.device.id ?? miniPlayerDeviceID }
    public var hasMiniPlayer: Bool { miniPlayerDeviceID != nil }
    /// The device the mini player names: one that plays, or one a Play is on its way to.
    public var miniPlayerDeviceID: RemoteTarget.ID? { miniPlayerPresentation(at: now())?.deviceID }

    public func miniPlayerPresentation(at date: Date) -> NowPlayingPresentation? {
        NowPlayingPresentation.miniPlayer(playing: miniPlayerTarget.map { presentation(for: $0, at: date) },
            queued: queuedPlay, starting: startingDeadline == nil ? nil : startingPlay, targets: targets, at: date)
    }

    /// What `target` was sent and hasn't reported yet, for the sheet the bar opens.
    func startingPresentation(on target: RemoteTarget, at date: Date) -> NowPlayingPresentation? {
        guard startingDeadline != nil, let startingPlay, startingPlay.deviceID == target.deviceID else { return nil }
        let picture = startingPlay.item.copies.lazy.compactMap { self.picture(for: $0.item, on: $0.serverID) }.first
        return .miniPlayer(
            playing: nil, queued: QueuedPlay(), starting: startingPlay, picture: picture,
            issue: presentationIssue(for: target), targets: targets, at: date)
    }

    public var miniPlayerTarget: RemoteTarget? {
        if let move { return move.source }
        let playing = targets.map(\.target).filter {
            $0.nowPlayingItem != nil && (states[$0.deviceID]?.playing.value ?? true)
        }
        return playing.first { $0.deviceID == lastCommanded } ?? playing.first
    }

    public var disconnectedServerIDs: Set<String> { unreachable.union(reconnecting) }

    public var issues: [Issue] {
        var issues: [Issue] = []
        if isActive, !servers.isEmpty {
            if servers.allSatisfy({ unreachable.contains($0.id) }) {
                issues.append(.noServerReachable)
            } else {
                issues += servers.filter { unreachable.contains($0.id) || reconnecting.contains($0.id) }.map {
                    .reconnecting(serverID: $0.id, name: $0.name)
                }
            }
        }
        if let commandIssue { issues.append(commandIssue) }
        return issues
    }

    public func select(_ destination: Destination) {
        if case .target(let id) = destination {
            guard let target = targets.first(where: { $0.id == id })?.target else { return }
            remembered.select(target)
        } else {
            remembered.select(nil)
        }
        self.destination = destination
        if move == nil { moveResult = nil }
    }

    /// The alert's OK: only the play issue goes, and nothing a retry still needs.
    public func dismissPlayIssue() { if playIssue != nil { commandIssue = nil } }

    public func dismissIssue() {
        commandIssue = nil
        failedPlays = [:]
    }

    public func setActive(_ active: Bool) async {
        guard isActive != active else { return }
        isActive = active
        if !active {
            abandonMove()
            cancelTitleTasks()
            deadlineTask?.cancel()
            deadlineTask = nil
            scheduledDeadline = nil
            for id in Array(states.keys) {
                let position = targets.first { $0.id == id }.flatMap { self.position(for: $0.target, at: now()) }
                states[id]?.settle(position: position)
            }
            scheduleDeadline()
        }
        let old = resetConnections()
        let generation = self.generation
        await stop(old)
        guard active, self.generation == generation else { return }
        await start(generation: generation)
    }

    /// The network changed, or what others may do on this iPad: new connections at once. The old ones may hang for half
    /// a minute before they end. One that keeps a TV channel open is left to its keepalive, which finds out when it is
    /// dead, and its server told anew what this device takes.
    public func reconnect() {
        let held = channelServers()
        for (server, socket) in sockets {
            if held.contains(server) { introduce(to: server) } else { Task { await socket.reconnect() } }
        }
    }

    public func replaceServers(_ servers: [SignedInServer]) async {
        abandonMove()
        cancelTitleTasks()
        playingKeys = [:]
        skipStates = [:]
        skipKeys = [:]
        previews = NowPlayingPreviewCache()
        playingItems = [:]
        segmentsByTitle = [:]
        // Somebody else: a Play of the last person's that still asks what to start went out with this one's sign-in.
        if GridRules.accountIDs(self.servers) != GridRules.accountIDs(servers) { playTickets = [:] }
        self.servers = Self.unique(servers)
        let held = channelServers()
        let old = resetConnections()
        let generation = self.generation
        snapshots = [:]
        revisions = [:]
        offsets = [:]
        states = [:]
        stateSources = [:]
        places = [:]
        targetNames = [:]
        failedPlays = [:]
        lastControl = [:]
        volumes = [:]
        playAttempts = [:]
        queuedPlay.cancel()
        startingPlay = nil
        commandIssue = nil
        unreachable = []
        reconnecting = []
        rebuild()
        // Where a TV channel is held the server closes it with this device's last connection: the old one goes once the
        // new one stands, or the channel is given back. Until then there may be no new one: its server is away for now,
        // or the person here isn't on it.
        for socket in old where held.contains(socket.serverID) {
            Task { [weak self, sleep] in
                while let self, self.channelServers().contains(socket.serverID),
                    await self.sockets[socket.serverID]?.replaces(socket) != true
                {
                    try? await sleep(.seconds(1))
                }
                // Signing out waits for the Close, which frees this one in the same moment.
                while let self, self.signingOut > 0 { try? await sleep(.seconds(1)) }
                await socket.stop()
            }
        }
        await stop(old.filter { !held.contains($0.serverID) })
        guard isActive, self.generation == generation else { return }
        await start(generation: generation)
    }

    private static func unique(_ servers: [SignedInServer]) -> [SignedInServer] {
        var seen = Set<String>()
        return servers.filter { seen.insert($0.id).inserted }
    }

    private func resetConnections() -> [RemoteSession] {
        generation = UUID()
        refresh?.cancel()
        refresh = nil
        for task in Array(clocks.values) + introductions.values + asked.values.map({ $0.by }) { task.cancel() }
        (clocks, introductions, asked) = ([:], [:], [:])
        connections = [:]
        let old = Array(sockets.values)
        sockets = [:]
        return old
    }

    private func stop(_ sockets: [RemoteSession]) async {
        await withTaskGroup(of: Void.self) { group in
            for socket in sockets { group.addTask { await socket.stop() } }
        }
    }

    private func start(generation: UUID) async {
        let servers = self.servers
        for server in servers {
            guard isActive, self.generation == generation else { return }
            let socket = RemoteSession(
                serverID: server.id, client: server.client, open: open, sleep: sleep,
                role: .controller(
                    sessions: { [events] in events.yield(.sessions(server.id, generation, $0)) },
                    connection: { [events] in events.yield(.connection(server.id, generation, $0)) },
                    command: { [events] in events.yield(.command(server.id, generation, $0)) }))
            sockets[server.id] = socket
            await socket.start()
            guard isActive, self.generation == generation else { await socket.stop(); return }
        }
        let task = Task { [weak self] in
            _ = await self?.askSessions(generation: generation, clearUnreachableWhileReconnecting: false)
        }
        refresh = task
        await task.value
    }

    /// A one-shot refresh for an out-of-app command or a newly sent Play. `server`: of that one alone.
    public func refreshSessions(of server: String? = nil) async {
        await askSessions(of: server, generation: generation, clearUnreachableWhileReconnecting: true)
    }

    /// While Play On is open. A player can be controlled once its connection is open, and Jellyfin tells nobody when that
    /// happens: a TV whose app was opened after Kinofin was in no list until something else changed on the server (its web
    /// client, measured: not in 40 seconds). Each server by itself: one that is asleep held up the others' by ten seconds.
    public func followDevices() async {
        await withTaskGroup(of: Void.self) { group in
            for server in servers { group.addTask { await self.followDevices(of: server.id) } }
        }
    }

    private func followDevices(of server: String) async {
        while !Task.isCancelled {
            // Not while the remote rests: Picture in Picture keeps the app running with the sheet still open.
            if isActive { await refreshSessions(of: server) }
            do { try await sleep(.seconds(5)) } catch { return }
        }
    }

    /// Every server for its devices, beside each other: asked in turn, one that is asleep held up those after it for ten
    /// seconds. Each answer is applied as it lands, unless its server has sent a newer list since, or answered a later
    /// question.
    private func askSessions(
        of only: String? = nil, generation: UUID, clearUnreachableWhileReconnecting: Bool
    ) async {
        let revisions = self.revisions
        questions += 1
        let question = questions
        await withTaskGroup(of: (String, Result<[RemoteSessionInfo], any Error>).self) { group in
            for server in servers where only == nil || server.id == only {
                group.addTask {
                    // The answer first, then the pair: in one, the released app loses it (`ReleaseBuildTests`).
                    let result: Result<[RemoteSessionInfo], any Error>
                    do { result = .success(try await server.client.sessions()) } catch { result = .failure(error) }
                    return (server.id, result)
                }
            }
            for await (id, result) in group {
                // Called off with its sheet, a question comes back as from a server out of reach: the TV just chosen
                // "can't play" the next title then.
                guard !Task.isCancelled, self.generation == generation, answered[id, default: 0] < question,
                    self.revisions[id, default: 0] == revisions[id, default: 0]
                else { continue }
                if case .success = result { answered[id] = question }
                applySessionRefresh(
                    result, from: id, clearUnreachableWhileReconnecting: clearUnreachableWhileReconnecting)
            }
        }
    }

    private func applySessionRefresh(
        _ result: Result<[RemoteSessionInfo], any Error>, from server: String, clearUnreachableWhileReconnecting: Bool
    ) {
        switch result {
        case .success(let sessions):
            snapshots[server] = sessions
            if clearUnreachableWhileReconnecting || !reconnecting.contains(server) { unreachable.remove(server) }
            rebuild(from: server)
            receiveMovePush(server: server, sessions: sessions)
        case .failure(let error):
            if Self.isTransportFailure(error) { unreachable.insert(server) }
        }
    }

    private func handle(_ event: Event) {
        switch event {
        case .sessions(let server, let generation, let sessions):
            guard isActive, self.generation == generation else { return }
            // Asked for, it has its turn among the questions already.
            if asked[server] == nil { revisions[server, default: 0] += 1 }
            snapshots[server] = sessions
            // Asked first: taking nothing out of an observed set still makes the pages that read it anew.
            if unreachable.contains(server) { unreachable.remove(server) }
            rebuild(from: server)
            receiveMovePush(server: server, sessions: sessions)
        case .connection(let server, let generation, let connection):
            guard isActive, self.generation == generation else { return }
            if connection != .crowded {
                asked.removeValue(forKey: server)?.by.cancel()
                clocks[server]?.cancel()
                connections[server] = nil
            }
            switch connection {
            case .disconnected:
                unreachable.insert(server)
                reconnecting.insert(server)
            case .connected:
                unreachable.remove(server)
                reconnecting.remove(server)
                measureClock(server: server, generation: generation)
                introduce(to: server)
            case .crowded: ask(server)
            }
        case .command(let server, let generation, let command):
            guard isActive, self.generation == generation else { return }
            // Also said as a title of this person's starts or stops somewhere: a list would have come then.
            if case .titlesChanged = command { asked[server]?.last = .distantPast }
            self.command(command, server)
        }
    }

    /// Asks a server that brings no lists: every three seconds while a device of its own is on screen, at each step
    /// while a press on one waits for its answer or a title moves, and twice a minute otherwise.
    private func ask(_ id: String) {
        guard let client = servers.first(where: { $0.id == id })?.client else { return }
        let generation = generation
        let by = Task { [weak self, sleep, now] in
            while (try? await sleep(.milliseconds(500))) != nil {
                guard let self, self.generation == generation, let last = self.asked[id]?.last else { return }
                let time = now()
                let since = time.timeIntervalSince(last)
                let moving = [self.move?.source.id, self.move?.destination.id]
                // Longer for a volume or a mute without an answer.
                let press =
                    time < self.commanded.addingTimeInterval(3)
                    || self.lastCommanded.flatMap { self.states[$0] }?.deadlines.isEmpty == false
                let waits =
                    moving.contains { self.mayHave($0, id) } || press && self.mayHave(self.lastCommanded, id)
                // The bar last: what it shows takes most of a millisecond to put together.
                guard waits || since >= 30 || since >= 3 && self.mayHave(self.onScreen ?? self.barDeviceID, id)
                else { continue }
                self.asked[id]?.last = time
                self.questions += 1
                let question = self.questions
                guard let list = try? await client.sessions(), !Task.isCancelled,
                    self.answered[id, default: 0] < question
                else { continue }
                self.answered[id] = question
                self.handle(.sessions(id, generation, list))
            }
        }
        asked[id] = (now(), by)
    }

    /// A device that is on no server now may come back on any.
    private func mayHave(_ device: String?, _ server: String) -> Bool {
        guard let device else { return false }
        let sessions = targets.first { $0.id == device }?.target.sessions ?? []
        return sessions.isEmpty || sessions.contains { $0.serverID == server }
    }

    private func measureClock(server id: String, generation: UUID) {
        guard let server = servers.first(where: { $0.id == id }) else { return }
        let connection = UUID()
        connections[id] = connection
        clocks[id] = Task { [weak self, now] in
            guard let offset = await Self.clockOffset(of: server.client, now: now), let self, self.isActive,
                self.generation == generation, self.connections[id] == connection
            else { return }
            self.offsets[id] = offset
        }
    }

    private func introduce(to id: String) {
        introductions[id]?.cancel()
        guard let capabilities = capabilities(), let connection = connections[id],
            let client = servers.first(where: { $0.id == id })?.client
        else { return }
        introductions[id] = Task { [weak self, sleep] in
            while self?.connections[id] == connection {
                if (try? await client.postCapabilities(capabilities)) != nil {
                    // From here its session shows what plays, once told.
                    if capabilities.supportsMediaControl, let self, self.connections[id] == connection {
                        self.command(.connected, id)
                    }
                    return
                }
                guard (try? await sleep(RemoteSession.keepAliveEvery)) != nil else { return }
            }
        }
    }

    private static func clockOffset(of client: JellyfinClient, now: () -> Date) async -> TimeInterval? {
        let sent = now()
        guard let time = try? await client.utcTime() else { return nil }
        return SessionClient.clockOffset(time, sent: sent, received: now())
    }

    private func rebuild(from updatedServer: String? = nil) {
        let lists = servers.compactMap { server -> ServerSessions? in
            guard let user = server.client.userID else { return nil }
            return ServerSessions(serverID: server.id, userID: user, sessions: snapshots[server.id] ?? [])
        }
        let live = SessionClient.merge(lists, deviceID: servers.first?.client.identity.deviceID ?? "")
        targets = remembered.remember(live, now: now())
        let steady = RememberedTargets.join([], live: targets.map(\.target.steady))
        // Whatever their order: a server lists the last to report first, so two that play change places at each push.
        if steady.count != devices.count || !steady.allSatisfy(devices.contains) { devices = steady }
        for target in live { targetNames[target.deviceID] = target.name }
        // Whatever the device reports next, if not the title it had on, is that Play's doing. Only the title of a Play
        // sent before it isn't.
        if let starting = startingPlay,
            let serving = live.first(where: { $0.id == starting.deviceID })?.servingSession,
            let playing = serving.session.nowPlayingItem,
            starting.holds(playing, on: serving.serverID)
                || serving.playingKey != hadOn
                    && !overtakenPlays.contains(where: { $0.holds(playing, on: serving.serverID) })
        {
            startingPlay = nil
            // It arrived: should its answer still get lost, nothing failed.
            playAttempts[starting.deviceID] = nil
            clearResponseIssue(starting.deviceID)
        }
        receiveStates(from: updatedServer)
        resolvePlayingItems()
        advanceQueue()
        scheduleDeadline()
    }

    private func receiveStates(from updatedServer: String?) {
        let time = now()
        for target in targets.map(\.target) {
            guard let source = target.servingSession ?? target.sessions.first else { continue }
            guard states[target.deviceID] == nil || source.serverID == updatedServer
                || stateSources[target.deviceID] != source.serverID
            else { continue }
            stateSources[target.deviceID] = source.serverID
            let reportedAt = offsets[source.serverID].flatMap { offset in
                source.session.lastPlaybackCheckIn?.addingTimeInterval(-offset)
            }
            let key = source.playingKey
            if skipKeys[target.id] != key {
                skipStates[target.id] = RemoteSkipState()
                skipKeys[target.id] = key
                // Sent while another title played, it has arrived too: its answer getting lost now is no failure.
                if let playing = source.session.nowPlayingItem,
                    playAttempts[target.id]?.play.holds(playing, on: source.serverID) == true
                {
                    playAttempts[target.id] = nil
                }
            }
            // Its place, once for each report. Between two the server moves it on by itself, a second at a time, and
            // another device's report brings a list with this one's up to a second old.
            let place = places[target.id]
            let report = source.session.lastPlaybackCheckIn
            if place?.ticks == nil || report == nil || report != place?.report {
                let position = source.session.playState?.positionTicks
                // Asked for, a list comes any time after the report, with the place moved on by whole seconds. What had
                // gone of the next one isn't in it.
                let since = reportedAt.map { max(0, time.timeIntervalSince($0)) } ?? 0
                let part = asked[source.serverID] == nil ? 0 : since.truncatingRemainder(dividingBy: 1)
                places[target.id] = (position, time - part, report)
                if let position {
                    skipStates[target.id, default: RemoteSkipState()].receive(
                        position: position, segments: segments(for: target), now: time, reportedAt: reportedAt)
                }
            }
            var state = states[target.deviceID] ?? State()
            let result = state.receive(
                source.session.playState, playing: source.session.nowPlayingItem != nil, reportedAt: reportedAt,
                now: time, volumeWaits: volumes[target.id]?.next != nil)
            if result.reverted {
                didNotRespond(target.deviceID, direct: true, retry: controlRetry(for: target.deviceID, failures: state.failures))
            } else if let play = failedPlays[target.deviceID], let item = source.session.nowPlayingItem,
                play.copies.contains(where: { $0.serverID == source.serverID && $0.item.id == item.id }),
                State.positionsAgree(play.position, source.session.playState?.positionTicks)
            {
                failedPlays[target.deviceID] = nil
                clearResponseIssue(target.deviceID)
            } else if result.confirmed, failedPlays[target.deviceID] == nil {
                clearResponseIssue(target.deviceID)
            }
            states[target.deviceID] = state
        }
    }

    /// Counted from when its last report came, or from a tap on play or pause that still waits for its answer.
    public func position(at date: Date) -> Int64? {
        guard let target = destinationTarget else { return nil }
        return position(for: target, at: date)
    }

    public func position(for target: RemoteTarget, at date: Date) -> Int64? {
        guard let state = states[target.deviceID] else { return nil }
        if let pending = state.position.pending { return pending.value }
        if let held = state.heldPosition { return held }
        guard var session = target.servingSession?.session, let place = places[target.id]
        else { return state.position.value }
        session.playState?.positionTicks = place.ticks
        if let pending = state.paused.pending {
            let position = SessionClient.positionTicks(for: session, since: place.arrival, at: pending.requestedAt)
            session.playState?.positionTicks = position
            session.playState?.isPaused = pending.value
            return SessionClient.positionTicks(for: session, since: pending.requestedAt, at: date)
        }
        return SessionClient.positionTicks(for: session, since: place.arrival, at: date)
    }

    public var seekStep: Int { Preferences(defaults: defaults).seekStep }

    public func command(_ command: RemoteCommand) {
        guard let target = destinationTarget else { return }
        self.command(command, for: target)
    }

    /// The mini player can control playback without changing where the next Play goes.
    public func command(_ command: RemoteCommand, for target: RemoteTarget) {
        guard isActive, let target = targets.first(where: { $0.id == target.id })?.target,
            move.map({ $0.source.id != target.id && $0.destination.id != target.id }) ?? true
        else { return }
        var command = command
        if command == .rewind || command == .fastForward {
            guard let position = position(for: target, at: now()) else { return }
            let step = Double(seekStep) * 10_000_000
            let ticks = max(0, Double(position) + (command == .rewind ? -step : step))
            command = .seek(ticks: ticks >= Double(Int64.max) ? .max : Int64(ticks))
        }
        let control: TargetControl
        switch command {
        case .playPause: control = .playPause
        case .seek: control = .seek
        case .nextTrack: control = .nextTrack
        case .previousTrack: control = .previousTrack
        case .stop: control = .stop
        case .setVolume: control = .volume
        case .toggleMute: control = .toggleMute
        case .audio: control = .audio
        case .subtitle: control = .subtitle
        case .displayContent: control = .displayContent
        default: return
        }
        guard target.controls.contains(control),
            let route = SessionClient.commandRoute(to: target, control: control, unreachable: unreachable)
        else { return }
        let time = now()
        var state = states[target.deviceID] ?? State()
        state.failures.remove(control)
        switch command {
        case .playPause: state.paused.set(!(state.paused.value ?? false), now: time)
        case .seek(let ticks):
            let ticks = min(max(0, ticks), target.nowPlayingItem?.length ?? .max)
            command = .seek(ticks: ticks)
            state.position.set(ticks, now: time)
            skipStates[target.id, default: RemoteSkipState()].sentSeek(now: time)
        case .setVolume(let volume):
            let volume = min(max(volume, 0), 100)
            // The slider says where it stands with every touch, and again as the finger leaves. A player has nothing to
            // report about the level it has already, and "didn't respond". Muted, it is heard again.
            guard volume != state.volume.value || state.muted.value == true else { return }
            command = .setVolume(volume)
            state.volume.set(volume, now: time)
        case .toggleMute: state.muted.set(!(state.muted.value ?? false), now: time)
        case .audio(let index): state.audio.set(index, now: time)
        case .subtitle(let index): state.subtitle.set(index.flatMap { $0 < 0 ? nil : $0 }, now: time)
        case .stop:
            state.playing.set(false, now: time)
            if startingPlay?.deviceID == target.id { startingPlay = nil }
            playTickets[target.id] = nil
        default: break
        }
        states[target.deviceID] = state
        failedPlays[target.deviceID] = nil
        commandIssue = nil
        moveResult = nil
        lastCommanded = target.deviceID
        let sent = SentControl(command: command, control: control, itemID: target.nowPlayingItem?.id)
        lastControl[target.id] = sent
        playAttempts[target.id] = nil
        scheduleDeadline()
        send(sent, route: route, deviceID: target.deviceID)
    }

    private func send(_ sent: SentControl, route: TargetSession, deviceID: String) {
        // A finger on the volume brings a step with every move, sixty a second. Sent side by side they overtook each other,
        // and on a slow line the last arrived seconds after the finger had left. So one at a time, and then the newest. One
        // that hangs holds up the next for as long as a press waits for its answer. What waited longer is dropped: by then
        // the app has said that the device didn't respond, and its volume would jump by itself.
        if sent.control == .volume {
            let until = now().addingTimeInterval(Self.soundPatience)
            if let ahead = volumes[deviceID], now() < ahead.until {
                volumes[deviceID]?.next = (sent, until)
                return
            }
            volumes[deviceID] = (sent.id, until, nil)
        }
        let generation = self.generation
        let waitsForState = ![.nextTrack, .previousTrack, .displayContent].contains(sent.control)
        Task { [weak self] in
            defer {
                if let self, self.volumes[deviceID]?.id == sent.id,
                    let (newest, until) = self.volumes.removeValue(forKey: deviceID)?.next, self.now() < until,
                    let target = self.targets.first(where: { $0.id == deviceID })?.target,
                    let route = SessionClient.commandRoute(to: target, control: .volume, unreachable: self.unreachable)
                {
                    // The device's time to answer starts here.
                    if let volume = self.states[deviceID]?.volume.pending?.value {
                        self.states[deviceID]?.volume.set(volume, now: self.now())
                    }
                    self.send(newest, route: route, deviceID: deviceID)
                }
            }
            var route: TargetSession? = route
            while let destination = route {
                // The volume that waited goes out though the app was left meanwhile: the finger had set it before.
                guard let self, self.isActive || sent.control == .volume, self.generation == generation,
                    let server = self.servers.first(where: { $0.id == destination.serverID })
                else { return }
                do {
                    try await Self.perform(sent.command, client: server.client, sessionID: destination.session.id)
                    return
                } catch {
                    guard self.isActive, self.generation == generation, self.lastControl[deviceID]?.id == sent.id else { return }
                    guard Self.isTransportFailure(error) else {
                        if !waitsForState { self.didNotRespond(deviceID, direct: true, retry: .control(sent)) }
                        return
                    }
                    self.unreachable.insert(server.id)
                    route = self.targets.first(where: { $0.id == deviceID }).flatMap {
                        SessionClient.commandRoute(to: $0.target, control: sent.control, unreachable: self.unreachable)
                    }
                    guard route == nil else { continue }
                    // Only this press got lost: while the connection stands, the next one may go. The next list, which would
                    // say so too, comes with a player's report, up to ten seconds later.
                    self.unreachable.subtract(self.connections.keys)
                    if !waitsForState { self.didNotRespond(deviceID, direct: true, retry: .control(sent)) }
                }
            }
        }
    }

    private static func perform(_ command: RemoteCommand, client: JellyfinClient, sessionID: String) async throws {
        switch command {
        case .playPause: try await client.playPause(sessionID: sessionID)
        case .seek(let ticks): try await client.seek(sessionID: sessionID, ticks: ticks)
        case .nextTrack: try await client.nextTrack(sessionID: sessionID)
        case .previousTrack: try await client.previousTrack(sessionID: sessionID)
        case .stop: try await client.stop(sessionID: sessionID)
        case .setVolume(let volume): try await client.setVolume(sessionID: sessionID, volume: volume)
        case .toggleMute: try await client.toggleMute(sessionID: sessionID)
        case .audio(let index): try await client.setAudioStream(sessionID: sessionID, index: index)
        case .subtitle(let index): try await client.setSubtitleStream(sessionID: sessionID, index: index)
        case .displayContent(let id):
            let item = try await client.item(id: id)
            try await client.view(sessionID: sessionID, itemType: item.type, itemID: id, itemName: item.name)
        default: break
        }
    }

    public func previewSource(for target: RemoteTarget) -> NowPlayingPreviewSource? {
        guard let serving = target.servingSession, let item = serving.session.nowPlayingItem,
            let sourceID = serving.session.playState?.mediaSourceID,
            let server = servers.first(where: { $0.id == serving.serverID })
        else { return nil }
        return NowPlayingPreviewSource(serverID: server.id, itemID: item.id, sourceID: sourceID, client: server.client)
    }

    public func contextualPill(for target: RemoteTarget, item: BaseItem?, position: Int64?, at date: Date) -> NowPlayingPill? {
        guard move == nil, item != nil else { return nil }
        let skip = skipStates[target.id]
        if target.controls.contains(.seek), let notice = skip?.pill(position: position, now: date) { return notice }
        let pill = NowPlayingExtras.pill(item: item, position: position, segments: segments(for: target), controls: target.controls)
        return skip?.suppresses(pill) == true ? nil : pill
    }

    public func watchSkipped(for target: RemoteTarget) {
        guard isActive, move == nil, target.controls.contains(.seek),
            SessionClient.commandRoute(to: target, control: .seek, unreachable: unreachable) != nil,
            let command = skipStates[target.id]?.watch(position: position(for: target, at: now()), now: now())
        else { return }
        self.command(command, for: target)
    }

    public var preferredTrackLanguages: [String] {
        let prefs = Preferences(defaults: defaults)
        return [prefs.subtitleLanguage, prefs.audioLanguage].compactMap { $0 }
    }

    public func setPlayed(_ played: Bool, for target: RemoteTarget) {
        guard isActive, move == nil, let serving = target.servingSession,
            let item = serving.session.nowPlayingItem,
            let server = servers.first(where: { $0.id == serving.serverID })
        else { return }
        let generation = generation
        Task { [weak self] in
            do { try await server.client.setPlayed(played, itemID: item.id) }
            catch {
                guard let self, self.isActive, self.generation == generation else { return }
                self.commandIssue = .targetDidNotRespond(deviceID: target.id, name: self.name(of: target.id))
            }
        }
    }

    @discardableResult public func play(
        _ item: MergedItem, explicit: PlayableCopy? = nil, anyCopy: Bool = false, audioStreamIndex: Int? = nil,
        subtitleStreamIndex: Int? = nil, startPositionTicks: Int64? = nil, queue: [MergedItem] = [],
        on target: RemoteTarget? = nil
    ) -> PlayDisposition {
        guard isActive, move == nil else { return .unavailable }
        moveResult = nil
        queuedPlay.cancel()
        failedPlays = [:]
        overtakenPlays = startingPlay.map { overtakenPlays + [$0] } ?? []
        startingPlay = nil
        commandIssue = nil
        defer { scheduleDeadline() }
        guard let target = target ?? destinationTarget else { return destination == .phone ? .phone : .unavailable }
        lastControl[target.id] = nil
        playAttempts[target.id] = nil
        playTickets[target.id] = UUID()
        let request = QueuedPlay.Request(
            deviceID: target.deviceID, item: item, explicit: explicit, anyCopy: anyCopy, audioStreamIndex: audioStreamIndex,
            subtitleStreamIndex: subtitleStreamIndex, startPositionTicks: startPositionTicks, queue: queue)
        if target.sessions.isEmpty {
            queuedPlay.enqueue(request, now: now())
            return .queued
        }
        guard let route = SessionClient.playRoute(
            to: target, item: item, unreachable: unreachable, explicit: explicit, audioStreamIndex: audioStreamIndex,
            subtitleStreamIndex: subtitleStreamIndex, startPositionTicks: startPositionTicks)
        else {
            // A closed device shows only as it opens which servers it is on: its list starts at the first title it has.
            let has = { (title: MergedItem) in
                SessionClient.playRoute(to: target, item: title, unreachable: self.unreachable) != nil
            }
            guard let at = queue.firstIndex(where: { !$0.isPlayed && has($0) }) ?? queue.firstIndex(where: has)
            else { return cannotPlay(on: target) }
            return play(
                queue[at], anyCopy: anyCopy, startPositionTicks: startPositionTicks, queue: Array(queue[(at + 1)...]), on: target)
        }
        sendPlay(route, request: request, direct: true)
        return .sent
    }

    /// `list`: a playlist or a collection with no title to show.
    func cannotPlay(on target: RemoteTarget, nothingIn list: String? = nil) -> PlayDisposition {
        let name = name(of: target.id)
        commandIssue = list.map { .nothingToPlay(deviceID: target.id, name: name, list: $0) }
            ?? .cannotPlay(deviceID: target.id, name: name)
        directResponseFailures += 1
        return .unavailable
    }

    /// `fromStart`: Play from Beginning, which the one playing now takes too.
    public func playEpisode(_ episode: BaseItem, on target: RemoteTarget, fromStart: Bool = false) {
        guard let target = targets.first(where: { $0.id == target.id })?.target,
            let item = EpisodesPresentation.itemToPlay(episode, playingID: fromStart ? nil : target.nowPlayingItem?.id) else { return }
        play(item, startPositionTicks: fromStart ? 0 : nil, on: target)
    }

    public func cancelQueuedPlay() {
        queuedPlay.cancel()
        startingPlay = nil
        scheduleDeadline()
    }

    private func advanceQueue() {
        guard let pending = queuedPlay.pending else { return }
        switch queuedPlay.advance(targets: isActive ? targets.map(\.target) : [], unreachable: unreachable, now: now()) {
        case .fire(let route): sendPlay(route, request: pending, direct: false)
        case .elsewhere(let target): resend(pending, to: target)
        case .expired(let id):
            commandIssue = .queuedPlayExpired(deviceID: id, name: name(of: id))
            retryAction = .play(pending)
        case nil: break
        }
    }

    /// Whether a report will tell what was sent from what the device has on: not a show or a list, whose first title
    /// may be that one, nor the same title over again.
    private static func tells(_ sent: QueuedPlay.Request, from had: TargetSession?) -> Bool {
        guard let had, let on = had.session.nowPlayingItem else { return true }
        let type = sent.item.representative.type
        return (ItemKind.playable.contains(type) || type == .channel) && !sent.holds(on, on: had.serverID)
    }

    private func sendPlay(_ route: RemotePlayRoute, request: QueuedPlay.Request, direct: Bool) {
        let (deviceID, item) = (request.deviceID, request.item)
        lastCommanded = deviceID
        let generation = self.generation
        guard let server = servers.first(where: { $0.id == route.destination.serverID }) else { return }
        // A device shows what it was sent until it reports a title. It may never: a server takes a Play for a TV that
        // was just switched off, or for a browser that waits for a click. One that has a title on goes on reporting
        // that meanwhile, and with nothing said of the new one the tap seemed lost.
        let had = targets.first { $0.id == deviceID }?.target.servingSession
        if Self.tells(request, from: had) {
            (startingPlay, hadOn) = (request, had?.playingKey)
            startingDeadline = now().addingTimeInterval(Self.startingWait)
        }
        let attempt = UUID()
        playAttempts[deviceID] = (attempt, request)
        Task { [weak self] in
            guard self?.isActive == true, self?.generation == generation else { return }
            do {
                var play = route.play
                play.itemIDs += request.queue.compactMap { title in
                    title.copies.first { $0.serverID == server.id }?.item.id
                }
                try await server.client.play(sessionID: route.destination.session.id, play: play)
                guard let self, self.generation == generation else { return }
                self.didSendPlay(deviceID, item)
            }
            catch {
                guard let self, self.isActive, self.generation == generation, self.playAttempts[deviceID]?.id == attempt
                else { return }
                self.playAttempts[deviceID] = nil
                if Self.isTransportFailure(error) {
                    self.unreachable.insert(server.id)
                    // As in `send`: only this Play got lost, unless another server can take the next one.
                    let target = self.targets.first { $0.id == deviceID }?.target
                    let picked = request.anyCopy ? nil : request.explicit
                    let other = target.flatMap {
                        SessionClient.playRoute(to: $0, item: item, unreachable: self.unreachable, explicit: picked)
                    }
                    if other == nil { self.unreachable.subtract(self.connections.keys) }
                }
                if self.startingPlay?.deviceID == deviceID { self.startingPlay = nil }
                self.failedPlays[deviceID] = (item.copies, route.play.startPositionTicks)
                self.didNotRespond(deviceID, direct: direct, retry: .play(request))
            }
        }
    }

    public func isPlaying(_ target: RemoteTarget) -> Bool {
        target.nowPlayingItem != nil && (states[target.id]?.playing.value ?? true)
    }

    public func deviceRows(source: RemoteTarget?, idiom: DeviceIdiom) -> [DeviceSheetRow] {
        DeviceSheetPresentation.rows(
            targets: devices, destination: destination, idiom: idiom,
            source: movable(source), item: source.flatMap { playingItems[$0.id] },
            servingServerName: source?.servingServerID.flatMap { id in servers.first { $0.id == id }?.name },
            unreachable: unreachable)
    }

    /// Both sheets use their own source; selecting a device does not infer one from unrelated playback.
    public func choose(_ choice: Destination, from source: RemoteTarget?) {
        guard move == nil else { return }
        let source = movable(source)
        if choice == .phone, let source {
            moveToPhone(self, source)
            return
        }
        guard isActive, let source = source.flatMap({ candidate in targets.first { $0.id == candidate.id }?.target }),
            isPlaying(source), case .target(let id) = choice
        else {
            select(choice)
            return
        }
        guard source.id != id else { return }
        guard let destination = targets.first(where: { $0.id == id })?.target,
            !destination.sessions.isEmpty, destination.controls.contains(.play),
            let session = source.servingSession, let item = session.session.nowPlayingItem
        else { select(choice); return }
        if titleTasks[source.id] == nil && playingItems[source.id] == nil {
            select(.target(deviceID: source.id))
            didNotRespond(id, direct: true)
            return
        }
        if let resolved = playingItems[source.id],
            SessionClient.playRoute(to: destination, item: resolved, unreachable: unreachable) == nil
        { select(choice); return }
        let key = PlayingKey(serverID: session.serverID, itemID: item.id)
        let provisional = MergedItem(id: item.id, copies: [ItemCopy(
            serverID: session.serverID, item: BaseItem(id: item.id, name: item.name, serverID: session.serverID,
                type: item.seriesName == nil ? .movie : .episode))])
        guard let plan = MovePlan(source: .target(deviceID: source.id), destination: .target(deviceID: id), item: provisional) else { return }
        for target in [source, destination] {
            let position = position(for: target, at: now())
            states[target.id]?.settle(position: position)
        }
        commandIssue = nil
        moveResult = nil
        move = Move(id: UUID(), source: source, destination: destination,
            positionTicks: position(for: source, at: now()), plan: plan, titleKey: key)
        select(choice)
        driveMove()
    }

    private func resolvePlayingItems() {
        guard isActive else { return }
        let live = targets.map(\.target)
        let ids = Set(live.filter { $0.nowPlayingItem != nil }.map(\.id))
        for id in Array(playingKeys.keys) where !ids.contains(id) {
            titleTasks.removeValue(forKey: id)?.cancel()
            titleTokens[id] = nil
            playingKeys[id] = nil
            playingItems[id] = nil
        }
        for target in live {
            guard let session = target.servingSession, let item = session.session.nowPlayingItem,
                let server = servers.first(where: { $0.id == session.serverID })
            else { continue }
            let key = PlayingKey(serverID: server.id, itemID: item.id)
            loadSegments(key, server: server)
            guard playingKeys[target.id] != key else { continue }
            titleTasks[target.id]?.cancel()
            playingKeys[target.id] = key
            playingItems[target.id] = nil
            let token = UUID()
            titleTokens[target.id] = token
            titleTasks[target.id] = Task { [weak self, resolveTitle] in
                var item: MergedItem?, unreached = false
                do { item = try await resolveTitle(server, key.itemID) } catch { unreached = Self.isTransportFailure(error) }
                guard !Task.isCancelled, let self, self.isActive, self.titleTokens[target.id] == token else { return }
                self.titleTasks[target.id] = nil
                if let item, !item.copies.isEmpty { self.playingItems[target.id] = item }
                // A request that didn't get through is asked again at the next push; a title that can't be resolved isn't.
                else if unreached { self.playingKeys[target.id] = nil }
                self.driveMove()
            }
        }
    }

    public var hideSpoilers: Bool { Preferences(defaults: defaults).hideSpoilers }

    public func segments(for target: RemoteTarget) -> [MediaSegment] {
        guard let session = target.servingSession, let item = session.session.nowPlayingItem else { return [] }
        return segmentsByTitle[PlayingKey(serverID: session.serverID, itemID: item.id)] ?? []
    }

    private func loadSegments(_ key: PlayingKey, server: SignedInServer) {
        guard segmentsByTitle[key] == nil, segmentTasks[key] == nil else { return }
        let generation = generation
        segmentTasks[key] = Task { [weak self] in
            guard !Task.isCancelled, self?.isActive == true else { return }
            // ponytail: Cache failures too; retrying on every push would hammer a failing server.
            let segments = (try? await server.client.segments(itemID: key.itemID)) ?? []
            guard !Task.isCancelled, let self, self.isActive, self.generation == generation else { return }
            self.segmentTasks[key] = nil
            self.segmentsByTitle[key] = segments
        }
    }

    private func cancelTitleTasks() {
        for task in segmentTasks.values { task.cancel() }
        segmentTasks = [:]
        for (id, task) in titleTasks {
            task.cancel()
            playingKeys[id] = nil
            titleTokens[id] = nil
        }
        titleTasks = [:]
    }

    private func receiveMovePush(server id: String, sessions: [RemoteSessionInfo]) {
        guard var move, let user = servers.first(where: { $0.id == id })?.client.userID else { return }
        for session in sessions where session.userID == user {
            // The title that moves, whatever the source has on by now.
            guard let item = session.nowPlayingItem, Self.reports(item, on: id, move.plan.item) else { continue }
            if let started = move.requestStarted, let offset = offsets[id], let checkIn = session.lastPlaybackCheckIn,
                checkIn.addingTimeInterval(-offset) < started
            { continue }
            // Noted later too: `finishMove` asks whether the source has said that it paused.
            if session.deviceID == move.source.id, session.playState?.isPaused == true,
                let position = session.playState?.positionTicks
            {
                move.sourcePosition = position
            }
            guard session.deviceID == move.destination.id, session.playState?.isPaused == false else { continue }
            switch move.plan.step {
            case .playDestination, .waitForDestination: move.destinationConfirmed = true
            default: break
            }
        }
        self.move = move
        driveMove()
    }

    private func driveMove() {
        guard isActive, var move, !move.performing else { return }
        switch move.plan.step {
        case .pauseSource, .waitForSource, .playDestination:
            if move.pauseSucceeded && (playingKeys[move.source.id] != move.titleKey
                || (titleTasks[move.source.id] == nil && playingItems[move.source.id] == nil))
            { finishMove(failure: .destinationPlayFailed); return }
        default: break
        }
        let position = position(for: targets.first(where: { $0.id == move.source.id })?.target ?? move.source, at: now())
            ?? move.positionTicks ?? 0
        let event: MovePlan.Event?
        switch move.plan.step {
        case .waitForSource: event = move.sourcePosition.map { .sourcePaused(positionTicks: $0) }
        case .waitForDestination: event = move.destinationConfirmed ? .destinationPlaying : nil
        default: event = nil
        }
        let before = move.plan.step
        move.plan.update(event, now: now(), extrapolatedPositionTicks: position)
        if case .waitForSource = before, case .playDestination = move.plan.step {
            move.positionTicks = move.sourcePosition ?? position
        }
        if case .playDestination = move.plan.step {
            guard titleTasks[move.source.id] == nil else { self.move = move; scheduleDeadline(); return }
            guard let item = playingItems[move.source.id] else { finishMove(failure: .destinationPlayFailed); return }
            move.plan.item = item
        }
        self.move = move
        // Once it plays over there: closed on the source, or somebody has put another title on, which plays on.
        let isGone = playingKeys[move.source.id] != move.titleKey
        switch move.plan.step {
        case .waitForSource, .waitForDestination: scheduleDeadline()
        case .finished,
            .messageSource where isGone,
            .stopSource where isGone:
            finishMove()
        case .failed(let reason): finishMove(failure: reason)
        default:
            self.move?.performing = true
            self.move?.requestStarted = now()
            let step = move.plan.step
            moveTask = Task { [weak self] in
                guard let self else { return }
                let succeeded = await self.performMoveStep(step, move: move)
                guard !Task.isCancelled, self.isActive, self.move?.id == move.id else { return }
                if step == .pauseSource, succeeded { self.move?.pauseSucceeded = true }
                self.move?.performing = false
                self.move?.plan.performed(now: self.now(), succeeded: succeeded)
                self.moveTask = nil
                self.driveMove()
            }
        }
    }

    private func performMoveStep(_ step: MovePlan.Step, move: Move) async -> Bool {
        guard isActive, self.move?.id == move.id, !Task.isCancelled else { return false }
        if case .playDestination(let ticks) = step {
            guard let target = targets.first(where: { $0.id == move.destination.id })?.target,
                var route = SessionClient.playRoute(to: target, item: move.plan.item, unreachable: unreachable, startPositionTicks: ticks),
                let server = servers.first(where: { $0.id == route.destination.serverID })
            else { return false }
            route.play.mediaSourceID = nil
            route.play.audioStreamIndex = nil
            route.play.subtitleStreamIndex = nil
            do { try await server.client.play(sessionID: route.destination.session.id, play: route.play); return true }
            catch {
                if isActive, self.move?.id == move.id, Self.isTransportFailure(error) { unreachable.insert(server.id) }
                return false
            }
        }
        let control: TargetControl = step == .messageSource ? .displayMessage : step == .stopSource ? .stop : .playPause
        while isActive, self.move?.id == move.id, !Task.isCancelled {
            let target = targets.first(where: { $0.id == move.source.id && !$0.target.sessions.isEmpty })?.target ?? move.source
            guard let route = SessionClient.commandRoute(to: target, control: control, unreachable: unreachable),
                let server = servers.first(where: { $0.id == route.serverID })
            else { return false }
            do {
                switch step {
                case .pauseSource: try await server.client.pause(target, sessionID: route.session.id)
                case .messageSource:
                    let name = DeviceSheetPresentation.name(for: move.destination, among: targets)
                    try await server.client.message(
                        sessionID: route.session.id, header: KinofinInfo.clientName, text: "Now playing on \(name)")
                case .stopSource: try await server.client.stop(sessionID: route.session.id)
                default: return false
                }
                return true
            } catch {
                guard isActive, self.move?.id == move.id, !Task.isCancelled,
                    Self.isTransportFailure(error)
                else { return false }
                unreachable.insert(server.id)
            }
        }
        return false
    }

    private func finishMove(failure: MovePlan.Failure? = nil, quietly: Bool = false) {
        guard let move else { return }
        moveTask?.cancel()
        moveTask = nil
        let destinationPlaying = failure == nil || failure == .sourceStopFailed
        let selected = destinationPlaying ? move.destination.id : move.source.id
        let source = targets.first(where: { $0.id == move.source.id })?.target
        let isSame = (playingKeys[move.source.id] ?? move.titleKey) == move.titleKey
        // Still paused by the move. Once the source has said that it paused, its word counts: somebody may have pressed
        // Play there since, or put another title on. One that shows no title may only be back with a new connection.
        let isPaused = source?.playState?.isPaused ?? true
        let isHeld = move.pauseSucceeded && (isPaused || move.sourcePosition == nil && isSame)
        if !destinationPlaying, isHeld, isSame {
            states[move.source.id]?.paused = OptimisticValue(true)
            states[move.source.id]?.position = OptimisticValue(move.positionTicks)
            states[move.source.id]?.heldPosition = move.positionTicks
        }
        self.move = nil
        destination = .target(deviceID: selected)
        remembered.select(destinationPlaying ? move.destination : move.source)
        lastCommanded = selected
        moveResult = MoveResult(id: move.id, sourceID: move.source.id, destinationID: move.destination.id, selectedID: selected)
        if let failure, !quietly {
            didNotRespond(failure == .sourcePauseFailed || failure == .sourceStopFailed ? move.source.id : move.destination.id, direct: true)
            // The move didn't happen: what the source was playing plays on there, as before it paused. Sent as a
            // control, not through `command`, which would clear the move's result and the issue it shows. One that was
            // paused before the move stays so.
            if !destinationPlaying, isHeld, move.source.playState?.isPaused != true, let source,
                let route = SessionClient.commandRoute(to: source, control: .playPause, unreachable: unreachable) {
                states[source.id]?.paused.set(false, now: now())
                let sent = SentControl(command: .playPause, control: .playPause, itemID: source.nowPlayingItem?.id)
                lastControl[source.id] = sent
                send(sent, route: route, deviceID: source.deviceID)
            }
        }
        scheduleDeadline()
    }

    private func abandonMove() {
        if move != nil { finishMove(failure: .destinationPlayFailed, quietly: true) }
    }

    func presentationIssue(for target: RemoteTarget) -> Issue? {
        issues.first {
            switch $0 {
            case .targetDidNotRespond(let id, _), .queuedPlayExpired(let id, _), .cannotPlay(let id, _),
                .nothingToPlay(let id, _, _):
                id == target.id || (moveResult?.sourceID == target.id && moveResult?.selectedID == target.id && moveResult?.destinationID == id)
            default: false
            }
        } ?? issues.first {
            switch $0 {
            case .reconnecting, .noServerReachable: true
            default: false
            }
        }
    }

    /// As Play On and the mini player name it.
    private func name(of id: String) -> String {
        targets.first { $0.id == id }.map { DeviceSheetPresentation.name(for: $0.target, among: targets) } ?? targetNames[id] ?? id
    }
    private func didNotRespond(_ id: String, direct: Bool, retry: RetryAction? = nil) {
        commandIssue = .targetDidNotRespond(deviceID: id, name: name(of: id))
        retryAction = retry
        if direct { directResponseFailures += 1 }
    }

    private func controlRetry(for id: String, failures: Set<TargetControl>) -> RetryAction? {
        if let sent = lastControl[id], failures.contains(sent.control) { return .control(sent) }
        return nil
    }

    public func canRetryCommand(for target: RemoteTarget) -> Bool {
        guard isActive, move == nil else { return false }
        switch commandIssue {
        case .targetDidNotRespond(let id, _), .queuedPlayExpired(let id, _):
            guard id == target.id else { return false }
            switch retryAction {
            case .control(let sent):
                return sent.itemID == target.nowPlayingItem?.id && target.controls.contains(sent.control)
            case .play(let request, _): return request.deviceID == target.id
            case nil: return false
            }
        default: return false
        }
    }

    public func retryCommand(for target: RemoteTarget) async {
        guard let current = targets.first(where: { $0.id == target.id })?.target, canRetryCommand(for: current) else { return }
        switch retryAction {
        case .control(let sent):
            if SessionClient.commandRoute(to: current, control: sent.control, unreachable: unreachable) == nil {
                await refreshSessions()
                guard case .control(let stillFailed) = retryAction, sent.id == stillFailed.id,
                    let live = targets.first(where: { $0.id == target.id })?.target, canRetryCommand(for: live)
                else { return }
                command(sent.command, for: live)
            } else {
                command(sent.command, for: current)
            }
        case .play(let request, let id):
            let route = SessionClient.playRoute(to: current, item: request.item, unreachable: unreachable,
                explicit: request.explicit, audioStreamIndex: request.audioStreamIndex,
                subtitleStreamIndex: request.subtitleStreamIndex, startPositionTicks: request.startPositionTicks)
            if route == nil {
                await refreshSessions()
                guard case .play(_, let stillFailed) = retryAction, id == stillFailed,
                    let live = targets.first(where: { $0.id == target.id })?.target, canRetryCommand(for: live)
                else { return }
                resend(request, to: live)
            } else {
                resend(request, to: current)
            }
        case nil: break
        }
    }

    /// An expired Play can be retried even when the destination is idle and has no Now Playing sheet.
    public var queuedPlayRetry: (@MainActor () -> Void)? {
        guard case .play(let request, _) = retryAction,
            let target = targets.first(where: { $0.id == request.deviceID })?.target, canRetryCommand(for: target)
        else { return nil }
        return { [weak self] in self?.resend(request, to: target) }
    }

    private func resend(_ request: QueuedPlay.Request, to target: RemoteTarget) {
        if request.anyCopy, let copy = request.explicit {
            // The tracks again, on the best copy it has: it may be signed in elsewhere than where they were picked.
            let picks = TrackPicks(copy: copy, audio: request.audioStreamIndex, subtitle: request.subtitleStreamIndex)
            Task { await playFromLibrary(request.item, on: target, startPositionTicks: request.startPositionTicks, picks: picks) }
            return
        }
        play(request.item, explicit: request.explicit, anyCopy: request.anyCopy, audioStreamIndex: request.audioStreamIndex,
            subtitleStreamIndex: request.subtitleStreamIndex, startPositionTicks: request.startPositionTicks,
            queue: request.queue, on: target)
    }

    private func clearResponseIssue(_ deviceID: String) {
        if case .targetDidNotRespond(let id, _) = commandIssue, id == deviceID { commandIssue = nil }
    }

    private static func isTransportFailure(_ error: any Error) -> Bool {
        let error = error as? JellyfinError
        return error == .unreachable || error == .untrustedCertificate
    }

    private func scheduleDeadline() {
        let moveDeadline: Date?
        switch move?.plan.step {
        case .waitForSource(let deadline), .waitForDestination(let deadline): moveDeadline = deadline
        default: moveDeadline = nil
        }
        let next = ((isActive ? states.values.flatMap(\.deadlines) : []) + [queuedPlay.settlesAt, queuedPlay.expiresAt, moveDeadline, startingDeadline].compactMap { $0 }).min()
        guard next != scheduledDeadline else { return }
        deadlineTask?.cancel()
        scheduledDeadline = next
        guard let next else { deadlineTask = nil; return }
        let delay = max(0, next.timeIntervalSince(now()))
        deadlineTask = Task { [weak self, sleep] in
            do { try await sleep(.seconds(delay)) } catch { return }
            guard !Task.isCancelled, let self, self.scheduledDeadline == next else { return }
            self.scheduledDeadline = nil
            let time = self.now()
            for id in Array(self.states.keys) {
                if self.states[id]?.advance(now: time) == true {
                    self.didNotRespond(id, direct: true, retry: self.controlRetry(for: id, failures: self.states[id]?.failures ?? []))
                }
            }
            if let deadline = self.startingDeadline, time >= deadline, let request = self.startingPlay {
                self.startingDeadline = nil
                // Put away right after Play, or woken by Siri only to send it, the app hears nothing: hours later it would
                // say that the TV never answered.
                if self.isActive, time < deadline.addingTimeInterval(Self.startingWait) {
                    Task { await self.missed(request) }
                } else {
                    self.startingPlay = nil
                }
            }
            self.advanceQueue()
            self.driveMove()
            self.scheduleDeadline()
        }
    }

    /// The servers are asked first: where a proxy lets no live connection through, nothing has said that the device plays.
    private func missed(_ request: QueuedPlay.Request) async {
        await refreshSessions()
        guard startingPlay == request, startingDeadline == nil else { return }
        let on = targets.first { $0.id == request.deviceID }?.target.sessions.map(\.serverID) ?? []
        if !on.isEmpty, unreachable.isSuperset(of: on) { return }
        didNotRespond(request.deviceID, direct: false, retry: .play(request))
    }
}

extension TargetSession {
    fileprivate var playingKey: RemoteModel.PlayingKey? {
        session.nowPlayingItem.map { .init(serverID: serverID, itemID: $0.id) }
    }
}

extension RemoteTarget {
    /// Without where its title stands and when that was said. Those dates say which of two servers has it playing, so
    /// only that one keeps the title.
    fileprivate var steady: RemoteTarget {
        var target = self
        for at in target.sessions.indices {
            if sessions[at].serverID != servingServerID { target.sessions[at].session.nowPlayingItem = nil }
            target.sessions[at].session.playState = nil
            target.sessions[at].session.lastPlaybackCheckIn = nil
        }
        return target
    }
}
