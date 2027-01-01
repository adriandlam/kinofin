import Foundation
import Network

/// What a server being down does to a title. Which servers are down is `ServerHealth`'s to say.
public enum Reachability {
    /// A title dims only when every copy is on a server that's down, and never when it is downloaded: it plays
    /// without one.
    public static func dimmed(_ servers: [String], down: Set<String>, downloaded: Bool = false) -> Bool {
        !downloaded && !servers.isEmpty && servers.allSatisfy(down.contains)
    }

    /// `saved`: the finished downloads as `Download.savedIDs` has them, looked up only while a server is down: each poster
    /// of a page asked for hundreds of them to say nothing.
    public static func dimmed(_ item: MergedItem, down: Set<String>, saved: @autoclosure () -> Set<String>) -> Bool {
        guard !down.isEmpty else { return false }
        let saved = saved()
        return dimmed(
            item.copies.map(\.serverID), down: down,
            downloaded: item.copies.contains { saved.contains(Download.id(serverID: $0.serverID, itemID: $0.item.id)) })
    }
}

/// What a network path says that matters here: whether there is a network, and which one.
public struct NetworkState: Equatable, Sendable {
    public var up: Bool
    /// The interfaces it leads over and their routers: the same for as long as the Mac is on one network, whatever
    /// else the system reports.
    public var network: String
    /// A hotspot or Low Data Mode under a VPN, which the system lets downloads through then (`NetworkUnderneath`).
    public var isMeteredUnderVPN: Bool

    public init(up: Bool, network: String, isMeteredUnderVPN: Bool = false) {
        self.up = up
        self.network = network
        self.isMeteredUnderVPN = isMeteredUnderVPN
    }
}

/// What a report of the network asks for. The system reports far more often than the network changes (a roam between
/// two access points sends several, each with the network as it was), and every one used to reload Home.
public struct NetworkWatch: Sendable {
    public enum Step: Equatable, Sendable {
        case nothing
        /// The network is back, or another: every server is asked again, its addresses raced.
        case refresh
    }

    private var last: NetworkState?

    public init() {}

    public mutating func step(_ state: NetworkState) -> Step {
        defer { last = state }
        // The first report is the network as it is, not a change.
        guard let last, state != last, state.up else { return .nothing }
        return .refresh
    }
}

/// The network as the system reports it, once it has stood for `settle`: a change comes as a run of reports (down,
/// up without a router, up with one), and only where it ends up counts. The newest only: one that arrives while the
/// last is being acted on replaces any still waiting.
public func networkStates(settle: TimeInterval = 2) -> AsyncStream<NetworkState> {
    networkUpdates(settle: settle) { path in
        NetworkState(
            up: path.status == .satisfied, network: path.network,
            isMeteredUnderVPN: path.hasVPN && NetworkUnderneath(path).isMetered == true)
    }
}

#if os(iOS)
/// The active interface, any routers Network already knows about, and this device's own address there, as many a router
/// is 192.168.1.1. Not the one on the mobile network, which changes on the way. No Wi-Fi permissions are needed.
public func bitrateNetworkPaths() -> AsyncStream<String?> {
    networkUpdates(settle: 0) { path in
        guard path.status == .satisfied else { return nil }
        let type = [NWInterface.InterfaceType.wifi, .cellular, .wiredEthernet, .loopback, .other]
            .first { path.isOver($0) } ?? .other
        let names = Set(path.availableInterfaces.filter { $0.type == type && type != .cellular }.map(\.name))
        let own = ipv4Interfaces { names.contains(String(cString: $0.ifa_name)) ? $0.ifa_addr.map(ipv4Number) : nil }
        return ([String(describing: type)] + path.gateways.map { "\($0)" }.sorted() + own.map { "\($0)" })
            .joined(separator: ",")
    }
}

/// Read the current route without waiting for the reachability debounce.
public func isOnCellularNetwork() async -> Bool {
    var paths = networkUpdates(settle: 0, firstOnly: true) { $0.isOver(.cellular) }.makeAsyncIterator()
    return await paths.next() ?? false
}

extension NWPath {
    /// With a VPN on, `usesInterfaceType` tells the network that was made on (`NetworkUnderneath`).
    fileprivate func isOver(_ type: NWInterface.InterfaceType) -> Bool {
        hasVPN ? NetworkUnderneath.real(availableInterfaces.map(\.type)) == type : usesInterfaceType(type)
    }
}
#endif

private func networkUpdates<Value: Sendable>(
    settle: TimeInterval, firstOnly: Bool = false, value: @escaping @Sendable (NWPath) -> Value
) -> AsyncStream<Value> {
    AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
        let monitor = NWPathMonitor()
        let queue = DispatchQueue(label: "kinofin.network")
        let waiting = Waiting()
        monitor.pathUpdateHandler = { path in
            let update = value(path)
            waiting.item?.cancel()
            let item = DispatchWorkItem {
                continuation.yield(update)
                if firstOnly { continuation.finish() }
            }
            waiting.item = item
            queue.asyncAfter(deadline: .now() + settle, execute: item)
        }
        continuation.onTermination = { _ in monitor.cancel() }
        monitor.start(queue: queue)
    }
}

/// The report waiting out `settle`. Only the monitor's queue touches it.
private final class Waiting: @unchecked Sendable {
    var item: DispatchWorkItem?
}
