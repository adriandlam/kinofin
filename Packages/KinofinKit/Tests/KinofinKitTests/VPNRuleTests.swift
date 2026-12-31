import Foundation
import KinofinTestSupport
import Network
import Testing

@testable import KinofinKit

/// Who carries what Wi-Fi Only holds back, and what there is to go by; and the Mac's downloads on a hotspot under a
/// VPN. What the iPhone's make of it is in `WiFiOnlyVPNTests`.
@Suite struct VPNRuleTests {
    private static func url(_ address: String) -> URL { URL(string: address)! }

    @Test(arguments: [
        ("http://100.64.0.1:8096", true), ("http://100.127.255.254", true), ("http://100.63.0.1", false),
        ("http://100.128.0.1", false), ("http://[fd7a:115c:a1e0::1]:8096", true), ("http://[fd7a:115c:a1e1::1]", false),
        ("http://[fd00::1]", false), ("https://bristol.tail1234.ts.net", true),
        ("https://Bristol.Tail1234.TS.net", true),
        ("https://ts.net.example.com", false), ("http://192.168.1.20:8096", false),
        ("https://jellyfin.example.com", false),
    ])
    func tailscalesOwnAddresses(address: String, isTailscales: Bool) {
        #expect(ServerAddress.isTailscale(Self.url(address)) == isTailscales)
    }

    /// nil: it has to be asked. Without a VPN nobody is, but for a server that was behind one before, and for a name of
    /// Tailscale's, which can lead to a server that is shared with everybody.
    @Test(
        arguments: [
            ("http://100.80.1.2:8096", false, nil, true), ("http://100.80.1.2:8096", true, false, true),
            ("http://192.168.1.20:8096", false, nil, false), ("https://jellyfin.example.com", false, false, false),
            ("https://jellyfin.example.com", false, true, nil), ("https://jellyfin.example.com", true, nil, nil),
            ("http://192.168.1.20:8096", true, true, nil), ("http://192.168.1.20:8096", true, false, nil),
            ("https://bristol.tail1234.ts.net", false, nil, nil), ("https://bristol.tail1234.ts.net", true, nil, nil),
            ("http://[fd7a:115c:a1e0::1]:8096", false, nil, true),
        ] as [(String, Bool, Bool?, Bool?)])
    func whatNobodyHasToBeAsked(address: String, hasVPN: Bool, remembered: Bool?, expected: Bool?) {
        #expect(VPNRule.carries(Self.url(address), hasVPN: hasVPN, remembered: remembered) == expected)
    }

    /// Asked: an answer counts, through the VPN or without. With none, what was found before; and of a server never
    /// seen, whether a VPN is on, or its name is Tailscale's: most of those only the tailnet knows. Off Wi-Fi with one on
    /// that is a yes, whatever was found: it may only be slow to wake.
    @Test(
        arguments: [
            (true, .wifi, true, false, true), (true, .wifi, false, nil, true), (false, .wifi, true, true, false),
            (false, .wifi, false, true, false), (false, .cellular, true, nil, false),
            (nil, .wifi, true, true, true), (nil, .wifi, true, false, false), (nil, .wifi, false, true, true),
            (nil, .wifi, false, false, false), (nil, .wifi, true, nil, true), (nil, .wifi, false, nil, false),
            (nil, .cellular, true, false, true), (nil, .cellular, false, true, true),
            (nil, .cellular, false, false, false),
        ] as [(Bool?, NWInterface.InterfaceType, Bool, Bool?, Bool)])
    func whatAnAnswerSays(
        answer: Bool?, type: NWInterface.InterfaceType, hasVPN: Bool, remembered: Bool?, expected: Bool
    ) {
        let network = NetworkUnderneath(type: type, hasVPN: hasVPN)
        func carries(_ address: String) -> Bool {
            VPNRule.carries(Self.url(address), answer: answer, on: network, remembered: remembered)
        }
        #expect(carries("https://jellyfin.example.com") == expected)
        #expect(carries("https://bristol.tail1234.ts.net") == (answer ?? remembered == nil ? answer ?? true : expected))
    }

    /// A name with these numbers here, in the order the system takes them, and with these through a VPN that carries
    /// one home. That VPN may have no DNS for it, and an IPv6 number may hide the one it carries. With all traffic in
    /// the VPN the way there says so by itself.
    @Test(
        arguments: [
            (["192.168.1.20"], ["192.168.1.20"], .wifi, true), (["192.168.1.20"], [], .wifi, true),
            (["2001:db8::20", "192.168.1.20"], [], .wifi, true), ([], ["192.168.1.20"], .wifi, true),
            (["203.0.113.7"], [], .wifi, false), (["203.0.113.7"], [], .other, true), ([], [], .wifi, nil),
        ] as [([String], [String], NWInterface.InterfaceType, Bool?)])
    func aNameIsAskedAboutByItsNumbersToo(
        here: [String], inVPN: [String], over: NWInterface.InterfaceType, expected: Bool?
    ) async {
        let name = "jellyfin.example.com"
        let said = await NetworkUnderneath.answers(NWEndpoint.Host(name), vpns: ["VPN"]) { host, onlyIPv4, vpn in
            let numbers = "\(host)" != name ? ["\(host)"] : vpn == nil ? here : inVPN
            let reached = numbers.first {
                !(onlyIPv4 && $0.contains(":")) && (vpn == nil || $0 == "192.168.1.20")
            }
            return reached.map { (over, NWEndpoint.Host($0)) }
        }
        #expect(said == expected)
    }

    /// The question itself, over real connections and on this Mac alone: its own server answers without a VPN, whether
    /// or not one is on, by name too, and at a closed port nobody does.
    @Test func whoAnswersOnThisMac() async throws {
        let server = try await SecureStubServer.guarded { _ in .file(SecureStubServer.File(patternOf: 1)) }
        let named = Self.url("https://localhost:\(server.url.port ?? 0)")
        async let own = NetworkUnderneath.answers(server.url, patiently: false)
        async let name = NetworkUnderneath.answers(named, patiently: false)
        async let nobody = NetworkUnderneath.answers(Self.url("http://127.0.0.1:1"), patiently: false)
        let said = await (own, name, nobody)
        #expect(said.0 == false && said.1 == false && said.2 == nil)
    }

    /// The lists as the system gives them: a VPN for everything first, one for some addresses last, and cellular first
    /// on Wi-Fi without internet.
    @Test(
        arguments: [
            ([.other, .wifi, .cellular], .wifi), ([.wifi, .wifi, .other], .wifi), ([.cellular, .other], .cellular),
            ([.other, .cellular], .cellular), ([.cellular, .wifi], .cellular),
            ([.wiredEthernet, .wifi], .wiredEthernet),
            ([.other], nil), ([], nil),
        ] as [([NWInterface.InterfaceType], NWInterface.InterfaceType?)])
    func theNetworkUnderAVPN(listed: [NWInterface.InterfaceType], real: NWInterface.InterfaceType?) {
        #expect(NetworkUnderneath.real(listed) == real)
    }

    /// What an iPhone has with no VPN on: itself, Wi-Fi, the mobile network, its Apple Watch (".6"), and calls, at the
    /// mobile network's address. An Apple Watch alone made a VPN of this, and iOS no longer got a download. Then with
    /// VPNs: over Wi-Fi, over the mobile network, and with one that is off.
    @Test(
        arguments: [
            (["pdp_ip0 100.70.1.2", "pdp_ip1 10.9.8.7", "ipsec6 10.9.8.7", "ipsec4 192.0.0.6", "utun0 192.0.0.6"], []),
            (["utun0 192.0.0.6"], []), (["pdp_ip0 192.0.0.2", "ipsec0 192.0.0.6"], []),
            (["utun16 100.80.1.2", "ipsec4 192.0.0.6"], ["utun16"]),
            (["pdp_ip0 100.70.1.2", "utun4 100.80.1.2", "ipsec0 10.0.8.2"], ["utun4", "ipsec0"]),
            (["ipsec0 192.0.0.8", "utun3 10.7.1.1 off"], ["ipsec0"]),
        ] as [([String], Set<String>)])
    func whichTunnelsAreAVPN(tunnels: [String], expected: Set<String>) throws {
        let ends = try tunnels.map { tunnel in
            let parts = tunnel.split(separator: " ").map(String.init)
            let address = try #require(IPv4Address(parts[1])).rawValue.reduce(0) { $0 << 8 | UInt32($1) }
            let isUp = parts.count == 2 ? IFF_UP | IFF_RUNNING : 0
            return (name: parts[0], flags: IFF_POINTOPOINT | isUp, address: address)
        }
        let device = [
            (name: "lo0", flags: IFF_UP | IFF_LOOPBACK | IFF_RUNNING, address: UInt32(0x7F00_0001)),
            (name: "en0", flags: IFF_UP | IFF_BROADCAST | IFF_RUNNING, address: 0xC0A8_0114),
        ]
        #expect(NetworkUnderneath.tunnels(device + ends) == expected)
    }

    /// Not known is no.
    @Test(
        arguments: [
            (.wifi, false, true), (.wifi, true, false), (.wifi, nil, false), (.wiredEthernet, false, true),
            (.wiredEthernet, true, false), (.cellular, false, false), (.cellular, true, false), (nil, false, false),
        ] as [(NWInterface.InterfaceType?, Bool?, Bool)])
    func whatWiFiOnlyAllows(type: NWInterface.InterfaceType?, isMetered: Bool?, isFree: Bool) {
        #expect(NetworkUnderneath(type: type, isMetered: isMetered, hasVPN: true).isFree == isFree)
    }

    /// Said to whoever reads a report, without an address or a name.
    @Test func theLogSaysWhoCarriesIt() {
        #expect(
            DownloadLog.line(byApp: true, wifiOnly: true, on: NetworkUnderneath(type: .wifi, hasVPN: true))
                == "Started: by the app, Wi-Fi only, now on Wi-Fi, VPN on")
        #expect(
            DownloadLog.line(
                byApp: false, wifiOnly: false, on: NetworkUnderneath(type: .cellular, isMetered: true))
                == "Started: by the system, any network, now on cellular, metered, no VPN")
    }

    // MARK: The Mac

    /// The system lets them through there: the VPN counts as the network it was made on. Kinofin stops them, but for
    /// Download Now's, and they go on from where they were once that is over.
    @MainActor @Test func aHotspotUnderAVPNStopsTheMacsDownloads() async throws {
        let file = Data((0..<600_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let hold = Locked(true)
        let server = StubServer(
            handler: StubServer.file(file, lastModified: "Wed, 02 Dec 2026 10:00:00 GMT", chunk: 16 * 1024, hold: hold))
        let client = JellyfinClient(
            baseURL: server.baseURL, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T",
            transport: FakeTransport { _ in (404, Data()) })
        let folder = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let mac = Downloader(
            store: DownloadStore(root: folder), configuration: StubServer.configuration,
            freeSpace: { 1_000_000_000_000 }, client: { _ in client })
        func states() -> [DownloadState] { mac.downloads.map(\.state) }
        mac.add(
            ["a", "b"].map {
                DownloadManifest(itemID: $0, serverID: "s1", sourceID: $0, container: "mkv", total: Int64(file.count))
            })
        await waitUntil { mac.downloads[0].bytes > 0 }
        mac.isMeteredUnderVPN = true
        #expect(states() == [.waiting(.wifi), .waiting(.wifi)])
        mac.retryWaiting()
        #expect(states() == [.waiting(.wifi), .waiting(.wifi)] && server.requests.count == 1)
        hold.value = false
        mac.downloadNow("s1/b")
        await waitUntil { states() == [.waiting(.wifi), .done] }
        mac.isMeteredUnderVPN = false
        await waitUntil { states() == [.done, .done] }
        #expect(server.requests.map { $0.value(forHTTPHeaderField: "Range") != nil } == [false, false, true])
    }

    // MARK: Partial files

    /// A part as URLSession writes one, of `count` bytes of a film; what of it matters here.
    private func part(_ file: String, counts count: Int) throws -> Data {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        archiver.encode(
            ["NSURLSessionResumeInfoTempFileName": file, "NSURLSessionResumeBytesReceived": count] as NSDictionary,
            forKey: "NSKeyedArchiveRootObjectKey")
        return archiver.encodedData
    }

    @Test(
        arguments: [(1_000, true, 1_000), (1_300, true, 1_000), (900, false, 900), (nil, false, nil)]
            as [(Int?, Bool, Int?)])
    func aPartialFileIsCutBackToWhatItsPartCounts(has: Int?, goesOn: Bool, left: Int?) throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "CFNetworkDownload_a.tmp")
        if let has { try Data(repeating: 7, count: has).write(to: file) }
        #expect(try DownloadPart.cutBack(part("CFNetworkDownload_a.tmp", counts: 1_000), in: folder) == goesOn)
        #expect((try? Data(contentsOf: file))?.count == left)
        #expect(!DownloadPart.cutBack(Data("unreadable".utf8), in: folder))
    }

    /// Its mark is in `WiFiOnlyVPNTests.leftItIsPutDown`: only a real transfer sets one.
    @Test func aCutFileIsHeldByACloneInItsPlace() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let name = "CFNetworkDownload_a.tmp"
        try DownloadPart.hold(part(name, counts: 4), in: folder)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        try Data("film".utf8).write(to: folder.appending(path: name))
        func number() throws -> UInt64? {
            try FileManager.default.attributesOfItem(atPath: folder.appending(path: name).path)[.systemFileNumber]
                as? UInt64
        }
        let before = try number()
        try DownloadPart.hold(part(name, counts: 4), in: folder)
        #expect(try number() != before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [name])
        #expect(try Data(contentsOf: folder.appending(path: name)) == Data("film".utf8))
    }

    /// With little room left the system clears the file of a transfer that was cut. It was held only once the main
    /// actor came to it: seconds in a busy app, in which all that had arrived could go.
    @Test func aCutTransfersFileIsHeldBeforeAnybodyHearsOfIt() async throws {
        let film = StubServer.file(
            Data(count: 1_000_000), lastModified: "Wed, 02 Dec 2026 10:00:00 GMT", chunk: 16 * 1024,
            hold: Locked(true))
        let session = URLSession(configuration: StubServer.configuration)
        defer { session.invalidateAndCancel() }
        let transfer = session.downloadTask(with: StubServer(handler: film).baseURL.appending(path: "film.mp4"))
        transfer.resume()
        await waitUntil { transfer.countOfBytesReceived > 0 }
        let mayBeCleared: Bool? = await withCheckedContinuation { said in
            DownloadPart.cut(transfer) { part in
                let name = String(decoding: part ?? Data(), as: UTF8.self)
                    .firstMatch(of: /CFNetworkDownload_\w+\.tmp/)?.output
                let file = FileManager.default.temporaryDirectory.appending(path: String(name ?? "none"))
                said.resume(returning: try? file.resourceValues(forKeys: [.isPurgeableKey]).isPurgeable)
            }
        }
        #expect(mayBeCleared == false)
    }

    /// Only partial files, only from before the launch, and none that a part names. One that can't be read could name
    /// any of them. A smaller copy has none, also paused half done.
    @Test func whatAKilledAppLeftGoes() throws {
        let folder = try scratchFolder()
        let launch = Date.now
        defer { try? FileManager.default.removeItem(at: folder) }
        func files() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }
        for (name, written) in [
            ("CFNetworkDownload_left.tmp", launch - 60), ("CFNetworkDownload_paused.tmp", launch - 60),
            ("CFNetworkDownload_now.tmp", launch + 60), ("other.tmp", launch - 60),
        ] {
            let path = folder.appending(path: name).path
            #expect(
                FileManager.default.createFile(
                    atPath: path, contents: Data("film".utf8), attributes: [.modificationDate: written]))
        }
        var film = DownloadManifest(itemID: "a", serverID: "s1", sourceID: "a", container: "mkv", total: 8)
        let next = film
        film.receivedBytes = 4
        var smaller = film
        smaller.convertedBitrate = 4_000_000
        let paused = try (film, part("CFNetworkDownload_paused.tmp", counts: 4))
        for unreadable in [Data("unreadable".utf8), nil] {
            DownloadPart.removeLeftovers(of: [paused, (film, unreadable)], before: launch, in: folder)
            #expect(try files().count == 4)
        }
        DownloadPart.removeLeftovers(of: [paused, (next, nil), (smaller, nil)], before: launch, in: folder)
        #expect(try files() == ["CFNetworkDownload_now.tmp", "CFNetworkDownload_paused.tmp", "other.tmp"])
    }
}
