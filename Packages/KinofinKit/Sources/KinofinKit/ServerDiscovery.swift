import Foundation
import Network

public struct DiscoveredServer: Hashable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let address: URL
    /// Asked only when `address` doesn't answer: a reply names one address and comes from one, and they can differ.
    public let fallback: URL?

    public init(id: String, name: String, address: URL, fallback: URL? = nil) {
        self.id = id
        self.name = name
        self.address = address
        self.fallback = fallback
    }
}

/// Jellyfin answers whoever asks it on UDP port 7359 with its ID, name and address.
public enum ServerDiscovery {
    /// `discover`, as both apps hand it to `FirstRunModel`.
    public typealias Search =
        @Sendable (Duration, @escaping @MainActor (DiscoveredServer) -> Void) async -> [DiscoveredServer]?

    public static func parse(_ data: Data, from sender: String? = nil) -> DiscoveredServer? {
        struct Reply: Decodable {
            let Address: String
            let Id: String
            let Name: String
        }
        // An address its owner published comes as it was typed, often with no "http://" in front.
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data), !reply.Id.isEmpty,
            let typed = try? ServerAddress.toTry(reply.Address),
            let url = typed.first(where: { $0.scheme == "http" }) ?? typed.first, let host = url.host()
        else { return nil }
        func server(_ address: URL, fallback: URL? = nil) -> DiscoveredServer {
            DiscoveredServer(id: reply.Id, name: reply.Name, address: address, fallback: fallback)
        }
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        parts?.host = sender
        guard let sender, sender != host, let other = parts?.url else {
            // Published without "http://", it can also mean https: some servers speak nothing else. Asking them tells.
            return server(url, fallback: typed.first == url ? nil : typed.first)
        }
        // In Docker a server names its container's address, where nobody outside gets an answer, only ten seconds of
        // silence: the one it has just answered from goes first.
        if IPv4Address(host) != nil || IPv6Address(host) != nil { return server(other, fallback: url) }
        // A name is meant, and over https no other address has its certificate.
        return server(url, fallback: url.scheme == "http" ? other : nil)
    }

    /// One entry per server ID; the first reply wins.
    public static func unique(_ servers: [DiscoveredServer]) -> [DiscoveredServer] {
        var seen = Set<String>()
        return servers.filter { seen.insert($0.id).inserted }
    }

    /// Asks every address of the networks this device is on, and collects replies for `timeout`, or until its task is
    /// cancelled; `heard` has each as it comes. Blocking socket calls run off the caller's actor. nil when the system
    /// wouldn't let Kinofin ask, as while its Local Network alert waits for an answer: that says nothing about which
    /// servers are here.
    public static func discover(
        timeout: Duration = .seconds(2), heard: @escaping @MainActor (DiscoveredServer) -> Void
    ) async -> [DiscoveredServer]? {
        #if os(macOS)
            // And everybody at once, which reaches the whole of a large network. iOS wants an entitlement for that, and a
            // server in Docker never hears it.
            let addresses = neighbors(on: networks()) + [INADDR_BROADCAST]
        #else
            let addresses = neighbors(on: networks())
        #endif
        let asking = Task.detached(priority: .userInitiated) {
            ask(addresses, for: timeout) { server in Task { @MainActor in heard(server) } }
        }
        let found = await withTaskCancellationHandler {
            await asking.value
        } onCancel: {
            asking.cancel()
        }
        // A Mac with no network at all can fail in the same way, and then there is nothing to wait for.
        if found == nil, await networkStates(settle: 0).first(where: { _ in true })?.up == false { return [] }
        return found.map(unique)
    }

    /// The networks this device is on: Wi-Fi, a cable, its own hotspot. A VPN and the mobile network are no local ones
    /// (TN3179): each leads to one machine, which passes everything on.
    private static func networks() -> [(own: UInt32, mask: UInt32)] {
        ipv4Interfaces { interface in
            let flags = Int32(bitPattern: interface.ifa_flags)
            guard flags & (IFF_UP | IFF_BROADCAST | IFF_LOOPBACK | IFF_POINTOPOINT) == IFF_UP | IFF_BROADCAST,
                let address = interface.ifa_addr, let mask = interface.ifa_netmask
            else { return nil }
            return (ipv4Number(address), ipv4Number(mask))
        }
    }

    /// Whom to ask there: everybody but the device itself. A network's first address and its last belong to nobody, and
    /// what is sent to the last goes to all, which iOS doesn't allow. A network larger than 254 counts as the 254 around
    /// the device: nobody waits while thousands are asked.
    static func neighbors(on networks: [(own: UInt32, mask: UInt32)]) -> [UInt32] {
        var seen = Set(networks.map(\.own))
        return networks.flatMap { network in
            let mask = network.mask | 0xFFFF_FF00
            let first = network.own & mask
            return stride(from: first &+ 1, to: first | ~mask, by: 1).filter { seen.insert($0).inserted }
        }
    }

    /// Whether the system let none of it through, from what each send came to (0: sent). iOS and macOS refuse the local
    /// network with "No route to host". Most is enough: the device's DNS server is exempt (TN3179), and at home that is
    /// the router. Once in a while an address nobody has says the same, when the system gives up on it, so one refusal
    /// alone means little (`FirstRunModel.runDiscovery`).
    static func wasRefused(_ errors: [Int32]) -> Bool { errors.count { $0 == EHOSTUNREACH } * 2 > errors.count }

    /// The question to each of `addresses`, and what answers in `timeout`; nil when the system refused it. `heard` has
    /// every reply as it comes, two from a server that heard both questions.
    static func ask(
        _ addresses: [UInt32], port: UInt16 = 7359, for timeout: Duration, heard: (DiscoveredServer) -> Void = { _ in }
    ) -> [DiscoveredServer]? {
        guard !addresses.isEmpty else { return [] }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout<Int32>.size))
        // Short reads, so the loop notices the deadline, and that nobody waits for it any more.
        var wait = timeval(tv_sec: 0, tv_usec: 200_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))

        let message = Array("Who is JellyfinServer?".utf8)
        var found: [DiscoveredServer] = []
        var buffer = [UInt8](repeating: 0, count: 4096)
        let start = ContinuousClock.now
        // Twice: the system looks once for who has an address, for each question to it, and Wi-Fi loses some of those.
        for time in 1...2 where !Task.isCancelled {
            let errors = addresses.map { address in
                var target = sockaddr_in()
                target.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                target.sin_family = sa_family_t(AF_INET)
                target.sin_port = port.bigEndian
                target.sin_addr.s_addr = address.bigEndian
                let sent = withUnsafePointer(to: &target) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(fd, message, message.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
                return sent == message.count ? 0 : errno
            }
            if wasRefused(errors) { return found.isEmpty ? nil : found }
            while !Task.isCancelled, ContinuousClock.now < start + timeout * time / 2 {
                var sender = sockaddr_in()
                var size = socklen_t(MemoryLayout<sockaddr_in>.size)
                let n = withUnsafeMutablePointer(to: &sender) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        recvfrom(fd, &buffer, buffer.count, 0, $0, &size)
                    }
                }
                guard n > 0 else { continue }
                let from = String(cString: inet_ntoa(sender.sin_addr))
                if let server = parse(Data(buffer[0..<n]), from: from) {
                    found.append(server)
                    heard(server)
                }
            }
        }
        return found
    }
}

/// These four bytes alone: a mask isn't a whole sockaddr_in.
func ipv4Number(_ address: UnsafeMutablePointer<sockaddr>) -> UInt32 {
    UnsafeRawPointer(address).loadUnaligned(fromByteOffset: 4, as: UInt32.self).bigEndian
}

/// What `read` makes of each of this device's interfaces that has an IPv4 address.
func ipv4Interfaces<Found>(_ read: (ifaddrs) -> Found?) -> [Found] {
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0, let first = list else { return [] }
    defer { freeifaddrs(first) }
    return sequence(first: first, next: { $0.pointee.ifa_next }).compactMap { entry in
        entry.pointee.ifa_addr?.pointee.sa_family == sa_family_t(AF_INET) ? read(entry.pointee) : nil
    }
}
