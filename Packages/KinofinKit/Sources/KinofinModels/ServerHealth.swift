import Foundation
import KinofinKit
import Observation

@MainActor @Observable public final class ServerHealth {
    public typealias Fetch = @Sendable (URLRequest) async -> Bool
    public typealias Sleep = @Sendable (Duration) async throws -> Void

    public var down: Set<String> { homeFailures.union(probeFailures).union(unverified) }
    var unverified: Set<String> { accounts?.unverified ?? [] }
    /// The down servers whose first check since launch isn't back. Pages leave them out like the others, but nothing
    /// says they are away.
    package var pending: Set<String> { accounts?.pending ?? [] }
    /// What only the person can put right, by server.
    public var trouble: [String: ServerTrouble] { accounts?.trouble.mapValues(\.what) ?? [:] }
    public private(set) var checking: Set<String> = []
    /// The whole list is being asked (launch, coming back, the network changing) or a person asks again, not the quiet
    /// checks of those that are away: what says a server is away says "Connecting…" meanwhile.
    public var connecting: Bool { fullChecks > 0 && !checking.isEmpty || !pending.isEmpty }
    private var fullChecks = 0
    /// When each server last answered, kept across launches: opened offline, Home can still say it.
    public private(set) var lastReached: [String: Date] {
        didSet { defaults?.set(lastReached, forKey: Self.lastReachedKey) }
    }
    private static let lastReachedKey = Preferences.Key.serversLastReached.rawValue
    @ObservationIgnored private let defaults: UserDefaults?
    /// Answered a check at its present address since launch.
    @ObservationIgnored private var proven: Set<String> = []

    /// Didn't answer Home but answered its check: Home asks each once more, and once only.
    @ObservationIgnored private var missedByHome: Set<String> = []
    @ObservationIgnored private var recovering: Set<String> = []
    /// They answer their check and let the account have nothing just now: Home asks them again after each check, as its
    /// hours can begin, or its home network come into reach, with Kinofin open.
    @ObservationIgnored var refusing: Set<String> = [] { didSet { if refusing != oldValue { scheduleRetry() } } }

    private var homeFailures: Set<String> = []
    private var probeFailures: Set<String> = []
    @ObservationIgnored private var addresses: [String: URL] = [:]
    /// Kinofin is in front. No check is made while it isn't.
    @ObservationIgnored public private(set) var foreground = false
    @ObservationIgnored private var checks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var soon: Task<Void, Never>?
    /// From when on another server that goes away is asked again soon (`askSoon`).
    @ObservationIgnored private var soonFrom = ContinuousClock.now
    @ObservationIgnored private let fetch: @Sendable (URLRequest, String) async -> Bool
    @ObservationIgnored private weak var accounts: SignedInAccounts?
    @ObservationIgnored private let sleep: Sleep
    /// A server that was down answered: Home asks it again.
    @ObservationIgnored public var recovered: (String) async -> Void = { _ in }

    public init(
        accounts: SignedInAccounts? = nil, defaults: UserDefaults? = nil,
        sleep: @escaping Sleep = { try await Task.sleep(for: $0) }
    ) {
        self.defaults = defaults
        lastReached = defaults?.dictionary(forKey: Self.lastReachedKey) as? [String: Date] ?? [:]
        let transport = URLSessionTransport(timeout: 3)
        fetch = { request, id in await Self.serverID(request, transport: transport) == id }
        self.sleep = sleep
        self.accounts = accounts
    }

    nonisolated static func request(_ address: URL) -> URLRequest {
        var request = URLRequest(url: address.appending(path: "System/Info/Public"), timeoutInterval: 3)
        request.httpMethod = "GET"
        return request
    }

    nonisolated static func serverID(_ request: URLRequest, transport: any HTTPTransport) async -> String? {
        guard let (data, response) = try? await transport.askWho(request), (200..<300).contains(response.statusCode) else { return nil }
        return try? JSONDecoder().decode(PublicSystemInfo.self, from: data).id
    }

    public init(fetch: @escaping Fetch, sleep: @escaping Sleep = { try await Task.sleep(for: $0) }, defaults: UserDefaults? = nil) {
        self.defaults = defaults
        lastReached = defaults?.dictionary(forKey: Self.lastReachedKey) as? [String: Date] ?? [:]
        self.fetch = { request, _ in await fetch(request) }
        self.sleep = sleep
    }

    func replaceServers(_ servers: [SignedInServer]) {
        let next = Dictionary(servers.map { ($0.id, $0.client.baseURL) }, uniquingKeysWith: { first, _ in first })
        for (id, address) in addresses where next[id] != address {
            cancelCheck(id)
            probeFailures.remove(id)
            proven.remove(id)
            // Signed out of; not one that is only somebody else's here.
            if next[id] == nil, accounts?.others(on: id) == nil { lastReached[id] = nil }
        }
        let changed = next.keys.filter { next[$0] != addresses[$0] }
        addresses = next
        homeFailures = []
        if foreground { for id in changed { _ = startCheck(id) } }
        scheduleRetry()
    }

    public func setForeground(_ foreground: Bool) {
        self.foreground = foreground
        if !foreground {
            soon?.cancel()
            for id in checking { cancelCheck(id) }
        }
        scheduleRetry()
    }

    /// `only`: those a person asks again, when the others have answered.
    public func check(only: Set<String>? = nil) async {
        guard foreground else { return }
        if only == nil { soonFrom = .now }
        fullChecks += 1
        defer { fullChecks -= 1 }
        let work = (only ?? Set(addresses.keys)).compactMap(startCheck)
        for check in work { await check.value }
        if only == nil { askSoon() }
    }

    /// A Home refresh asked `checked`, and `failed` didn't answer it.
    public func recordHome(checked: Set<String>, failed: Set<String>) {
        // Assigned, here and in `startCheck`: a set changed in place tells its readers of a change though there was none, and
        // every check of a server that is there had an open grid drawn again.
        homeFailures = homeFailures.subtracting(checked)
        let answered = checked.subtracting(failed)
        // It is there, and a check still on its way has nothing to bring back: it asked Home for it, and waited for the
        // very refresh that was waiting for that check. Neither ever ended.
        probeFailures = probeFailures.subtracting(answered)
        missedByHome.subtract(answered)
        for id in answered { lastReached[id] = .now }
        for id in failed {
            if !proven.contains(id) { homeFailures.insert(id) }
            if !recovering.contains(id) { missedByHome.insert(id) }
            if foreground, accounts != nil || proven.contains(id) { _ = startCheck(id) }
        }
        scheduleRetry()
    }

    /// The down servers, for Home to leave out: each is asked now whether it is back, as every 30 seconds, and
    /// `recovered` brings it in. In the background nothing asks, so none are left out.
    func recheckDown() -> Set<String> {
        guard foreground else { return [] }
        for id in down { _ = startCheck(id) }
        return down
    }

    private func startCheck(_ id: String) -> Task<Void, Never>? {
        if let pending = checks[id] { return pending }
        guard let address = addresses[id] else { return nil }
        checking.insert(id)
        let work = Task { [weak self, weak accounts, fetch] in
            guard !Task.isCancelled else { return }
            let revision = accounts?.serversRevision
            let answered: Bool
            if let accounts { answered = await accounts.checkAddress(server: id) }
            else { answered = await fetch(Self.request(address), id) }
            guard !Task.isCancelled, let self else { return }
            self.checks[id] = nil
            self.checking.remove(id)
            let wasDown = self.down.contains(id)
            let missed = self.missedByHome.remove(id) != nil || self.refusing.contains(id)
            if answered {
                self.proven.insert(id)
                self.lastReached[id] = .now
                self.homeFailures = self.homeFailures.subtracting([id])
                self.probeFailures = self.probeFailures.subtracting([id])
            } else if !self.unverified.contains(id) {
                // An unverified one is down already, and back as soon as any check verifies it.
                if self.probeFailures.insert(id).inserted { self.askSoon() }
            }
            self.scheduleRetry()
            // A new client already triggers a refresh. Don't ask the old one for the recovered server.
            if answered && (wasDown || missed) && accounts?.serversRevision == revision {
                self.recovering.insert(id)
                await self.recovered(id)
                self.recovering.remove(id)
            }
        }
        checks[id] = work
        return work
    }

    private func cancelCheck(_ id: String) {
        checks.removeValue(forKey: id)?.cancel()
        checking.remove(id)
    }

    /// The servers to ask again by themselves: not one whose login proxy refuses the headers it gets.
    private var retried: Set<String> {
        down.union(refusing).filter { accounts?.trouble[$0].map { ServerAccess.refusesHeaders(at: $0.url) } != true }
    }

    /// Most servers are away for a moment only (a restart, another network): asked every 30 seconds, one gone for 3 was
    /// noticed 32 seconds after it was back. So they are asked four times before that too. Once for each time all are
    /// asked, else once in five minutes: Home asks a server that is back again, and one that comes and goes would have it
    /// asked without end.
    private func askSoon() {
        // Not those that are there and refuse: Home asks them again after each check.
        guard foreground, .now >= soonFrom, !retried.subtracting(refusing).isEmpty else { return }
        soonFrom = .now + .seconds(300)
        soon?.cancel()
        soon = Task { [weak self, sleep] in
            for wait in [2, 4, 8, 16] {
                do { try await sleep(.seconds(wait)) } catch { return }
                guard !Task.isCancelled, let self else { return }
                for id in self.retried.subtracting(self.refusing) { _ = self.startCheck(id) }
            }
        }
    }

    private func scheduleRetry() {
        guard foreground, !retried.isEmpty else {
            retry?.cancel()
            retry = nil
            return
        }
        guard retry == nil else { return }
        retry = Task { [weak self, sleep] in
            do { try await sleep(.seconds(30)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.retry = nil
            for id in self.retried { _ = self.startCheck(id) }
        }
    }
}

public enum ServerAddressSelection {
    /// The address to use: an https one that answers with the account's server ID, else an http one that does. The
    /// public ID proves nothing over plain http (anything at a LAN address can echo it), while TLS proves the host,
    /// so the token goes to http only when no https address answers. Once http has answered, https gets a moment
    /// more, not a full timeout, and none when no https address is left to answer: with http at home and over a VPN,
    /// every launch and every return lost that moment.
    public static func firstAnswering(
        _ account: Account, sleep: @escaping ServerHealth.Sleep = { try await Task.sleep(for: $0) },
        probe: @escaping @Sendable (URL) async -> String?
    ) async -> URL? {
        enum Answer: Sendable { case address(URL, isServer: Bool), deadline }
        return await withTaskGroup(of: Answer.self) { group in
            for url in account.addresses {
                group.addTask { .address(url, isServer: await probe(url) == account.serverID) }
            }
            var plain: URL?
            var secure = account.addresses.count { $0.scheme == "https" }
            for await answer in group {
                switch answer {
                case .deadline:
                    group.cancelAll()
                    return plain
                case .address(let url, let isServer) where url.scheme == "https":
                    if isServer {
                        group.cancelAll()
                        return url
                    }
                    secure -= 1
                case .address(let url, let isServer):
                    guard isServer, plain == nil else { break }
                    plain = url
                    guard secure > 0 else { break }
                    group.addTask {
                        try? await sleep(.milliseconds(1500))
                        return .deadline
                    }
                }
                if plain != nil, secure == 0 {
                    group.cancelAll()
                    return plain
                }
            }
            return plain
        }
    }
}
