import Foundation
import KinofinKit

/// Display data only. No credentials or authenticated artwork URLs cross into the extension.
public struct AwayPlayback: Codable, Hashable, Sendable {
    public var deviceID: String
    public var title: String
    public var detail: String
    public var position: Double
    public var duration: Double
    public var paused: Bool
    public var sampledAt: Date
    public var artwork: Data?
    public var step: Int
    public var canSeek: Bool
    public var canPause: Bool
    /// The device's own name, for the Pause intent's entity. Optional so states stored before it still decode.
    public var deviceName: String?
    /// A TV channel, or anything else whose length the device doesn't say: a bar and times would show a film of one second.
    /// Optional for the same reason.
    public var isEndless: Bool?
    public var hasLength: Bool { isEndless != true }
    /// A TV channel has nothing to skip in. A movie whose length its server doesn't know has.
    public var skips: Bool { hasLength || canSeek }

    public init(deviceID: String, title: String, detail: String, position: Double, duration: Double,
                paused: Bool, sampledAt: Date, artwork: Data? = nil, step: Int = Preferences.Default.touchSeekStep, canSeek: Bool = true, canPause: Bool = true,
        deviceName: String? = nil, isEndless: Bool? = nil
    ) {
        self.deviceID = deviceID; self.title = title; self.detail = detail; self.deviceName = deviceName
        self.duration = duration.isFinite ? max(1, duration) : 1
        self.position = position.isFinite ? min(max(0, position), self.duration) : 0
        self.paused = paused; self.sampledAt = sampledAt; self.artwork = artwork
        self.step = SettingsChoices.seekSteps.contains(step) ? step : Preferences.Default.touchSeekStep
        self.canSeek = canSeek; self.canPause = canPause
        self.isEndless = isEndless
    }
    public var interval: ClosedRange<Date> {
        let start = sampledAt.addingTimeInterval(-position)
        return start...start.addingTimeInterval(duration)
    }
    public var expectedEnd: Date? { hasLength ? interval.upperBound : nil }
    public var fraction: Double { position / duration }
    public static func permitsActivity(kind: RemoteTarget.Kind) -> Bool {
        // iOS cannot tell us whether a TV already has a system tile. Avoid duplicating it conservatively.
        kind == .mac || kind == .iPad
    }
    /// `position`: where it is by now (`RemoteModel.position`). Without one its server has just been asked, and that
    /// moves a playing device's place on by itself.
    public init?(_ target: RemoteTarget, at date: Date, position: Int64? = nil) {
        guard let item = target.nowPlayingItem else { return nil }
        let episode = NowPlayingPresentation.episodeNumber(for: item)
        self.init(deviceID: target.id, title: item.seriesName ?? item.name,
            detail: episode.map { "\($0) on \(target.name)" } ?? "On \(target.name)",
            position: Double(position ?? target.playState?.positionTicks ?? 0) / 10_000_000,
            duration: Double(item.runTimeTicks ?? 0) / 10_000_000,
            paused: target.playState?.isPaused ?? false, sampledAt: date,
            canSeek: target.controls.contains(.seek), canPause: target.controls.contains(.playPause),
            deviceName: target.name, isEndless: item.length == nil ? true : nil)
    }
}

/// Kept separate from item links, so the Mac's established item/play parsing stays unchanged.
public enum NowPlayingLink {
    public static func url(deviceID: String? = nil) -> URL {
        var parts = URLComponents(); parts.scheme = KinofinInfo.urlScheme; parts.host = "now-playing"
        if let deviceID { parts.queryItems = [URLQueryItem(name: "device", value: deviceID)] }
        return parts.url!
    }
    public static func matches(_ url: URL) -> Bool {
        KinofinInfo.acceptsURLScheme(url.scheme) && url.host == "now-playing" && (url.path.isEmpty || url.path == "/")
    }
    public static func deviceID(_ url: URL) -> String? {
        guard matches(url) else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "device" }?.value
    }
}

public enum AwayCommand: String, Codable, Sendable { case back, play, pause, forward }

/// Intents refresh from the account's server, POST once, then GET once. No foreground socket is required.
public enum AwayRemote {
    /// `everyone`: brings back the servers that were away and gives them all. That takes up to three seconds, so only when
    /// none of `servers`, those that are there, has the device playing.
    public static func perform(
        _ command: AwayCommand, deviceID: String, servers: [SignedInServer], step: Int,
        everyone: (@MainActor () async -> [SignedInServer])? = nil
    ) async throws -> RemoteTarget? {
        func target(_ snapshots: [ServerSessions]) -> RemoteTarget? {
            SessionClient.merge(snapshots, deviceID: "").first { $0.id == deviceID }
        }
        var servers = servers
        var snapshots = (try? await sessions(servers, playingOn: deviceID)) ?? []
        if let everyone, target(snapshots)?.nowPlayingItem == nil {
            let asked = Set(servers.map(\.id))
            servers = await everyone()
            snapshots += (try? await sessions(servers.filter { !asked.contains($0.id) }, playingOn: deviceID)) ?? []
            snapshots = servers.compactMap { server in snapshots.first { $0.serverID == server.id } }
        }
        guard let target = target(snapshots),
              let route = SessionClient.commandRoute(to: target, control: command == .back || command == .forward ? .seek : .playPause, unreachable: []),
              let server = servers.first(where: { $0.id == route.serverID }) else { throw AwayError.unavailable }
        switch command {
        case .pause: try await server.client.pause(target, sessionID: route.session.id)
        // The card may be old: a device that is playing already would pause.
        case .play: if target.playState?.isPaused != false { try await server.client.playPause(sessionID: route.session.id) }
        case .back, .forward:
            // The film has played on since its server answered: one that is asleep is waited for up to ten seconds.
            let now = Date()
            let serving = target.servingSession
            let arrival = snapshots.first { $0.serverID == serving?.serverID }?.arrival ?? now
            let current = serving.flatMap { SessionClient.positionTicks(for: $0.session, since: arrival, at: now) } ?? 0
            let delta = Int64(min(max(step, 1), 600)) * 10_000_000
            let shifted = current.addingReportingOverflow(command == .back ? -delta : delta)
            let ticks = shifted.overflow ? Int64.max : shifted.partialValue
            let end = target.nowPlayingItem?.length ?? .max
            try await server.client.seek(sessionID: route.session.id, ticks: min(max(0, ticks), end))
        }
        let fresh = try await server.client.sessions()
        return SessionClient.merge([ServerSessions(serverID: server.id, userID: server.client.userID ?? "", sessions: fresh)], deviceID: "").first { $0.id == deviceID }
    }
    /// Side by side: one that is asleep takes ten seconds to say nothing, and a press on the Lock Screen waited for each in
    /// turn. `playingOn`: the device a press is for. Once a server says that it plays there, the others get half a second.
    public static func sessions(_ servers: [SignedInServer], playingOn deviceID: String? = nil) async throws
        -> [ServerSessions]
    {
        let found = await answers(
            to: servers.map { server in
                { @Sendable in
                    (try? await server.client.sessions()).map {
                        ServerSessions(serverID: server.id, userID: server.client.userID ?? "", sessions: $0)
                    }
                }
            },
            patience: .milliseconds(500),
            enough: { found in
                found.map { SessionClient.merge([$0], deviceID: "") }?.contains {
                    $0.id == deviceID && $0.nowPlayingItem != nil
                } == true
            })
        let result = found.compactMap(\.answer)
        guard !result.isEmpty else { throw AwayError.unavailable }
        return result
    }
}
/// Where the device names Siri knows come from. iOS wants them several times in a row as the app opens, and each time every
/// server was asked: the question under way, then its answer for ten seconds, do for all of them.
@MainActor public final class AwaySessions {
    private var last: (accounts: [String], task: Task<[ServerSessions], Never>, answeredAt: Date?)?
    private let now: @Sendable () -> Date
    public init(now: @escaping @Sendable () -> Date = { Date() }) { self.now = now }

    public func sessions(_ servers: [SignedInServer]) async -> [ServerSessions] {
        let accounts = GridRules.accountIDs(servers)
        if let last, last.accounts == accounts, last.answeredAt.map({ now().timeIntervalSince($0) < 10 }) ?? true {
            return await last.task.value
        }
        let task = Task { (try? await AwayRemote.sessions(servers)) ?? [] }
        last = (accounts, task, nil)
        let found = await task.value
        // One that didn't answer isn't without devices: it is asked again.
        if last?.task == task { last = found.count == servers.count ? (accounts, task, now()) : nil }
        return found
    }

    /// Another person's devices, or nobody's.
    public func forget() { last = nil }
}
public enum AwayError: Error { case unavailable }
