import Foundation
import Network

/// The network under a VPN. The system judges what goes through one by the network it was made on, for as long as it is
/// up: made on Wi-Fi, it passes a ban on cellular in the street, and made there, it is refused at home (the owner's
/// iPhone, 2026-12-25). So with one on, Kinofin looks at what is under it. Without one the system is right.
public struct NetworkUnderneath: Equatable, Sendable {
    /// Wi-Fi, a cable or cellular; nil on none of them.
    public var type: NWInterface.InterfaceType?
    /// It costs money or is a hotspot, or Low Data Mode is on; nil when that can't be told.
    public var isMetered: Bool? = false
    public var hasVPN = false
    /// Its interfaces and routers, which tell one network from the next.
    var network = ""

    /// What Wi-Fi Only is for. Not known is no.
    public var isFree: Bool { (type == .wifi || type == .wiredEthernet) && isMetered == false }

    /// As it is at this moment; nil when that can't be told.
    public static func look() -> NetworkUnderneath? { NWPathMonitor().report().map(NetworkUnderneath.init) }

    /// Of the interfaces listed, the one the device is on: a VPN for everything comes before it, any other after it.
    static func real(_ types: [NWInterface.InterfaceType]) -> NWInterface.InterfaceType? {
        types.first { [.wifi, .wiredEthernet, .cellular].contains($0) }
    }

    /// The VPNs among the interfaces with an IPv4 address: each leads to one machine, which passes everything on. So does
    /// the mobile network (TN3179), and so do two that an iPhone keeps for itself: the link to its Apple Watch, at
    /// 192.0.0.6 (RFC 7335 leaves that block to what never goes on the wire), and those for calls, at the address the mobile
    /// network gave. Taken for a VPN, they took the downloads of people who have none from the system. Nobody here has
    /// seen them: lists from other people's iPhones show them (github.com/FrizzleM/SideInstaller, issues 186 and 229).
    static func tunnels(_ interfaces: [(name: String, flags: Int32, address: UInt32)]) -> Set<String> {
        let mobile = Set(interfaces.filter { $0.name.hasPrefix("pdp_ip") }.map(\.address))
        return Set(
            interfaces.filter {
                $0.flags & (IFF_UP | IFF_POINTOPOINT) == IFF_UP | IFF_POINTOPOINT
                    && $0.address & 0xFFFF_FFF8 != 0xC000_0000 && !mobile.contains($0.address)
            }.map(\.name))
    }

    /// Whether `address` answers through a VPN, or only without one; nil when nobody does. A TCP connection tells, and
    /// sends nothing. Over UDP a VPN's interface is ready for every address, and no connection can be kept out of a VPN
    /// (measured on a Mac). `patiently`: a VPN gets five seconds to answer, not two, unless it didn't carry this one
    /// before. It may only be slow to wake: with a no the system gets the downloads, and the VPN carries them as soon
    /// as it is up.
    public static func answers(_ address: URL, patiently: Bool) async -> Bool? {
        let usual = address.scheme == "https" ? 443 : 80
        guard let host = ServerAddress.host(address),
            let port = NWEndpoint.Port(rawValue: UInt16(clamping: address.port ?? usual))
        else { return nil }
        let vpns = NWPathMonitor().report()?.vpns ?? []
        return await answers(NWEndpoint.Host(host), vpns: vpns) { host, onlyIPv4, vpn in
            await connects(to: host, port, onlyIPv4: onlyIPv4, through: vpn, within: vpn != nil && patiently ? 5 : 2)
        }
    }

    /// The kind of interface a connection goes over, and the number of what it reached.
    typealias Reached = (type: NWInterface.InterfaceType, number: NWEndpoint.Host?)

    /// Through a VPN a name is looked up with that VPN's own DNS, as far as Apple's code says (not measured). One
    /// without any, or that doesn't know the name, may still carry its number: a tunnel to a home does. So the numbers
    /// the name has here are asked about too: the one the system goes by, and the IPv4 one, which an IPv6 one can hide.
    static func answers<VPN: Sendable>(
        _ host: NWEndpoint.Host, vpns: [VPN],
        connects: @escaping @Sendable (NWEndpoint.Host, _ onlyIPv4: Bool, VPN?) async -> Reached?
    ) async -> Bool? {
        @Sendable func isCarried(_ host: NWEndpoint.Host) async -> Bool {
            await withTaskGroup(of: Bool.self) { asked in
                for vpn in vpns { asked.addTask { await connects(host, false, vpn) != nil } }
                defer { asked.cancelAll() }
                return await asked.contains(true)
            }
        }
        return await withTaskGroup(of: Bool?.self) { ways in
            ways.addTask { await isCarried(host) ? true : nil }
            for onlyIPv4 in [false, true] {
                ways.addTask {
                    guard let there = await connects(host, onlyIPv4, nil) else { return nil }
                    if there.type == .other { return true }
                    guard let number = there.number, number != host else { return false }
                    return await isCarried(number)
                }
            }
            var said: Bool?
            for await way in ways where way != nil {
                said = way
                if way == true { break }
            }
            ways.cancelAll()
            return said
        }
    }

    /// Whom a connection there reaches within `limit` seconds, if anybody.
    private static func connects(
        to host: NWEndpoint.Host, _ port: NWEndpoint.Port, onlyIPv4: Bool, through interface: NWInterface?,
        within limit: TimeInterval
    ) async -> Reached? {
        let parameters = NWParameters.tcp
        parameters.requiredInterface = interface
        if onlyIPv4 {
            (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        }
        let connection = NWConnection(host: host, port: port, using: parameters)
        defer { connection.cancel() }
        let states = AsyncStream<NWConnection.State> { states in
            connection.stateUpdateHandler = { states.yield($0) }
            let queue = DispatchQueue(label: "kinofin.network.ask")
            queue.asyncAfter(deadline: .now() + limit) { states.finish() }
            connection.start(queue: queue)
        }
        for await state in states where state == .ready {
            let path = connection.currentPath
            return (path?.availableInterfaces.first?.type ?? .other, path?.remoteEndpoint?.number)
        }
        return nil
    }
}

extension NWEndpoint {
    /// Without the interface it was reached over, to be asked for over another.
    fileprivate var number: Host? {
        guard case .hostPort(let host, _) = self else { return nil }
        return switch host {
        case .ipv4(let number): IPv4Address(number.rawValue).map(Host.ipv4)
        case .ipv6(let number): IPv6Address(number.rawValue).map(Host.ipv6)
        default: nil
        }
    }
}

extension NetworkUnderneath {
    init(_ path: NWPath) {
        type = Self.real(path.availableInterfaces.map(\.type))
        // The path's own price is the VPN's.
        let own = type.flatMap { NWPathMonitor(requiredInterfaceType: $0).report() }
        isMetered = own.flatMap { $0.status == .satisfied ? $0.isExpensive || $0.isConstrained : nil }
        hasVPN = path.hasVPN
        network = path.network
    }
}

extension NWPath {
    var hasVPN: Bool { !vpns.isEmpty }
    /// Those listed, and any other tunnel with an IPv4 address. A Mac lists a VPN for some addresses alone, such as
    /// Tailscale's. Whether an iPhone does, nobody here has seen, and what comes through one that is missed uses
    /// cellular data. The tunnels the system keeps for itself are neither: sixteen, on the Mac this was measured on.
    var vpns: [NWInterface] {
        let listed = Set(availableInterfaces.filter { $0.type == .other })
        let tunnels = NetworkUnderneath.tunnels(
            ipv4Interfaces { interface in
                interface.ifa_addr.map {
                    (String(cString: interface.ifa_name), Int32(bitPattern: interface.ifa_flags), ipv4Number($0))
                }
            })
        let missed = tunnels.subtracting(listed.map(\.name))
        // Only an address can name an interface that no path lists.
        return listed + missed.compactMap { IPv6Address("fe80::1%\($0)")?.interface }
    }
    var network: String {
        let names = Set(availableInterfaces.map { "\($0.name) \($0.type)" }).sorted()
        return (names + gateways.map { "\($0)" }.sorted()).joined(separator: ",")
    }
}

extension NWPathMonitor {
    /// What it says first. That takes a tenth of a millisecond (measured on a Mac), so it is waited for.
    fileprivate func report() -> NWPath? {
        let said = DispatchSemaphore(value: 0)
        pathUpdateHandler = { _ in said.signal() }
        start(queue: DispatchQueue(label: "kinofin.network.look", qos: .userInteractive))
        defer { cancel() }
        return said.wait(timeout: .now() + 0.5) == .success ? currentPath : nil
    }
}

/// Who carries a download that Wi-Fi Only holds back: the app itself where a VPN would carry it, as the system judges
/// that by the wrong network, and the system everywhere else.
public enum VPNRule {
    /// Whether a VPN would carry what comes from `address`; nil when that has to be asked
    /// (`NetworkUnderneath.answers`). `remembered`: what was found of its host before.
    public static func carries(_ address: URL, hasVPN: Bool, remembered: Bool?) -> Bool? {
        let isTailscale = ServerAddress.isTailscale(address)
        // Its numbers are the tailnet's alone. A name can lead to a server that is shared with everybody (Funnel).
        if isTailscale, ServerAddress.host(address)?.hasSuffix(".ts.net") != true { return true }
        return hasVPN || isTailscale || remembered == true ? nil : false
    }

    /// The same once it was asked on `network`: with no answer, as with a server that is off, what was found before
    /// counts. But off Wi-Fi with a VPN on a no doesn't: the VPN may only be slow to wake, and then carry what the
    /// system has. The app has it wait instead, as nothing may come in there anyway, and on Wi-Fi it is asked again.
    /// A name of Tailscale's that nobody answers to is one that only the tailnet knows.
    public static func carries(
        _ address: URL, answer: Bool?, on network: NetworkUnderneath, remembered: Bool?
    ) -> Bool {
        let isLikely = network.hasVPN || ServerAddress.isTailscale(address)
        return answer ?? (network.hasVPN && !network.isFree || remembered ?? isLikely)
    }
}

/// What downloads ask about the network. A test answers for it.
public struct DownloadNetwork: Sendable {
    public var look: @Sendable () -> NetworkUnderneath? = { .look() }
    public var answers: @Sendable (_ address: URL, _ patiently: Bool) async -> Bool? = {
        await NetworkUnderneath.answers($0, patiently: $1)
    }
    /// How long Wi-Fi can be gone before what the app carries stops: a change of access point takes a second or two.
    public var grace: Duration = .seconds(4)

    public init() {}
}
