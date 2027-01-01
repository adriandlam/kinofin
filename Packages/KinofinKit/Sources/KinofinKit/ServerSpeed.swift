import CryptoKit
import Foundation
import Observation

extension JellyfinClient {
    static let bitrateTestSize = 1_572_864

    func measureBitrate(timeout: Duration = .seconds(5)) async -> Int? {
        guard await isThere(), let transport = transport as? any BitrateTestTransport,
            var request = try? request("GET", "/Playback/BitrateTest",
                query: [URLQueryItem(name: "size", value: String(Self.bitrateTestSize))])
        else { return nil }
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let start = ContinuousClock.now
        return await withTaskGroup(of: Int?.self) { group in
            group.addTask { [request] in
                guard !Task.isCancelled else { return nil }
                var received = 0
                // Timed from halfway: the first half is a connection still finding its pace, for longer the further away
                // the server. Timed whole, a line across the country that carried 10 to 15 Mbps read 6 to 10, and 11 Mbps
                // episodes came converted (2026-12-23). From halfway it read 12 to 16.
                var (counted, since) = (0, start)
                do {
                    for try await count in transport.bitrateTestChunks(request) {
                        received += min(count, Self.bitrateTestSize - received)
                        if counted == 0, received >= Self.bitrateTestSize / 2 { (counted, since) = (received, .now) }
                        if received == Self.bitrateTestSize { break }
                    }
                } catch { return nil }
                // Too little came after that to time: a stall, or the tail of one large piece.
                if received - counted < Self.bitrateTestSize / 4 { (counted, since) = (0, start) }
                let elapsed = min(since.duration(to: .now), timeout).components
                let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                guard received > counted, seconds > 0 else { return nil }
                return Int(Double(received - counted) * 8 / seconds)
            }
            group.addTask {
                try? await ContinuousClock().sleep(until: start + timeout)
                return nil
            }
            let first = await group.next()
            group.cancelAll()
            // Cancelling the stream stops the transfer and returns its partial byte count.
            if let rate = first ?? nil { return rate }
            return await group.next() ?? nil
        }
    }
}

/// One sample per server, address and network for ten minutes. Callers only supply servers that answered.
@MainActor @Observable public final class ServerSpeed {
    public var path: String? {
        didSet {
            guard path != oldValue else { return }
            for task in pending.values { task.cancel() }
            pending.removeAll()
        }
    }

    private struct Key: Hashable {
        let server: String
        let address: URL
        let path: String
    }

    private struct Sample {
        let rate: Int?
        let expires: ContinuousClock.Instant
    }

    private var samples: [Key: Sample] = [:]
    @ObservationIgnored private var pending: [Key: Task<Void, Never>] = [:]
    @ObservationIgnored private let prefs: Preferences?
    @ObservationIgnored private let now: @Sendable () -> ContinuousClock.Instant

    /// `prefs`: where the last reading of each network is kept (`carries`).
    public init(prefs: Preferences? = nil, now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        (self.prefs, self.now) = (prefs, now)
    }

    public func start(_ servers: [String: JellyfinClient]) {
        guard let path, !servers.isEmpty else { return }
        let current = now()
        samples = samples.filter { $0.value.expires > current }
        for (server, client) in servers {
            let key = Key(server: server, address: client.baseURL, path: path)
            guard samples[key] == nil, pending[key] == nil else { continue }
            pending[key] = Task(priority: .utility) {
                let rate = await client.measureBitrate()
                guard !Task.isCancelled else { return }
                self.pending[key] = nil
                // It takes five seconds at most. The app slept meanwhile, and what came says nothing of the line.
                guard self.now() < current + .seconds(6) else { return }
                self.samples[key] = Sample(rate: rate, expires: self.now() + .seconds(600))
                if let rate { self.prefs?.noteTestedRate(rate, for: Self.name(key)) }
            }
        }
    }

    /// Whether a film of this bitrate starts as it is without a test: an MKV waited 1.9 s for one at 10 Mbit/s and
    /// 200 ms (2026-12-31). Up to the floor it does whatever a test reads. Above it, where it needs at most half of
    /// what the server's last test read on this network, however long ago. Not on a mobile one: each street is another.
    public func carries(_ bitrate: Int?, from server: String, _ client: JellyfinClient) -> Bool {
        guard let path, let bitrate, bitrate > 0 else { return false }
        if bitrate <= LinkSpeed.floor { return true }
        let read = prefs?.testedRates[Self.name(Key(server: server, address: client.baseURL, path: path))]
        return !path.hasPrefix("cellular") && bitrate <= LinkSpeed.budget((read ?? 0) / 2)
    }

    /// A film had to step down: the line isn't what it was, and the next one is tested.
    public func forget(_ server: String, _ client: JellyfinClient) {
        guard let path else { return }
        let key = Key(server: server, address: client.baseURL, path: path)
        // A test under way read the line in that very spell, and would note it down.
        _ = callOff(server, client)
        samples[key] = nil
        prefs?.noteTestedRate(nil, for: Self.name(key))
    }

    /// Hashed: an address can hold a secret in its path, and this stays when its server is signed out.
    private static func name(_ key: Key) -> String {
        SHA256.hash(data: Data("\(key.server) \(key.address.absoluteString) \(key.path)".utf8)).description
    }

    /// Stops the server's test, if one runs: true then, and the next `start` makes it anew.
    public func callOff(_ server: String, _ client: JellyfinClient) -> Bool {
        guard let path, let test = pending.removeValue(forKey: Key(server: server, address: client.baseURL, path: path))
        else { return false }
        test.cancel()
        return true
    }

    public func rates(for servers: [String: JellyfinClient]) -> [String: Int] {
        guard let path else { return [:] }
        let current = now()
        return Dictionary(uniqueKeysWithValues: servers.compactMap { server, client in
            guard let sample = samples[Key(server: server, address: client.baseURL, path: path)],
                sample.expires > current, let rate = sample.rate else { return nil }
            return (server, rate)
        })
    }

    /// A stream carried more than the test read: the line is fast again after a slow spell, or the test read low, and
    /// the next film would come lighter for what is left of the ten minutes. Never less: a light film asks for little.
    /// Twice as much is a slow spell gone, and with it go the other servers' readings on this network that are lower:
    /// the next film from one of them is tested as its first was.
    public func carried(_ rate: Int, from server: String, _ client: JellyfinClient) {
        guard let path else { return }
        let key = Key(server: server, address: client.baseURL, path: path)
        guard let sample = samples[key], let read = sample.rate, read < rate else { return }
        samples[key] = Sample(rate: rate, expires: sample.expires)
        guard rate / 2 >= read else { return }
        samples = samples.filter { $0.key.path != path || ($0.value.rate ?? rate) >= rate }
    }

    /// Give Play the first sample if it arrives by its deadline. The tests keep running in the background.
    public func rates(for servers: [String: JellyfinClient], waitingUntil deadline: ContinuousClock.Instant) async -> [String: Int] {
        guard let path else { return [:] }
        let keys = servers.map { Key(server: $0.key, address: $0.value.baseURL, path: path) }
        while self.path == path, !Task.isCancelled {
            let current = rates(for: servers)
            if !current.isEmpty || !keys.contains(where: { pending[$0] != nil }) || ContinuousClock.now >= deadline { return current }
            do { try await ContinuousClock().sleep(until: min(deadline, .now + .milliseconds(50))) } catch { break }
        }
        return [:]
    }
}
