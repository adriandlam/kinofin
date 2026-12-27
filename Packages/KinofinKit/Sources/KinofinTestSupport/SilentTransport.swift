import Foundation
import KinofinKit
import Synchronization

/// A server that is off, or whose disks are asleep: it takes a request and says nothing for the ten seconds
/// `URLSessionTransport` allows. A request called off ends at once, as URLSession's does, and is counted.
public final class SilentTransport: HTTPTransport {
    private let ended = Mutex(0)
    private let waited = Mutex(0)

    public init() {}

    /// How many requests were called off before their time was up.
    public var calledOff: Int { ended.withLock { $0 } }
    /// How many were waited for until their time was up.
    public var waitedOut: Int { waited.withLock { $0 } }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            // At the pace of the patience it is held against: beside a full ten seconds, one of twelve passed the test.
            try await Task.sleep(for: .seconds(10) * Waits.pace)
            waited.withLock { $0 += 1 }
        } catch { ended.withLock { $0 += 1 } }
        throw JellyfinError.unreachable
    }
}
