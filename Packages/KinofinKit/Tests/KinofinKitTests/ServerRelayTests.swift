import Foundation
import KinofinTestSupport
import Network
import Testing

@testable import KinofinKit

private let header = ServerHeader(name: "X-Proxy", value: "a-long-secret")

/// What a player reads with: nothing kept from one request to the next.
private let player = URLSession(configuration: .ephemeral)

private func read(
    _ url: URL, _ range: String? = nil, method: String = "GET", with headers: [String: String] = [:]
) async throws -> (Data, HTTPURLResponse) {
    var request = URLRequest(url: url)
    request.httpMethod = method
    request.timeoutInterval = 10
    for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
    if let range { request.setValue("bytes=\(range)", forHTTPHeaderField: "Range") }
    let (data, response) = try await player.data(for: request)
    return (data, try #require(response as? HTTPURLResponse))
}

/// A player that does what a test says, byte by byte.
private final class RawPlayer: Sendable {
    let connection: NWConnection

    init(host: String = "127.0.0.1", port: Int) {
        // This device answers itself at once, or its firewall lets the question drop without a word.
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 2
        connection = NWConnection(
            host: .init(host), port: .init(integerLiteral: UInt16(port)), using: NWParameters(tls: nil, tcp: tcp))
    }

    /// Whether it got in.
    func connect() async -> Bool {
        let (states, report) = AsyncStream<Bool>.makeStream()
        connection.stateUpdateHandler = {
            switch $0 {
            case .ready: report.yield(true)
            case .waiting, .failed: report.yield(false)
            default: break
            }
        }
        connection.start(queue: .global())
        return await states.first { _ in true } ?? false
    }

    func send(_ text: String) { connection.send(content: Data(text.utf8), completion: .idempotent) }

    /// The next piece; nil once the other side is gone, or the test's time is up.
    func receive(upTo most: Int = 65536) async -> Data? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                connection.receive(minimumIncompleteLength: 1, maximumLength: most) { data, _, _, _ in
                    done.resume(returning: data)
                }
            }
        } onCancel: {
            connection.cancel()
        }
    }
}

private func eventually(_ condition: @Sendable () async -> Bool) async -> Bool {
    for _ in 0..<1000 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}

@Suite struct RelayRequestTests {
    private let base = URL(string: "https://bristol.example.com:8920/jellyfin")!

    private func rewritten(_ head: [String], base: URL? = nil, headers: [ServerHeader] = [header]) -> [String]? {
        ServerRelay.rewritten(head.joined(separator: "\r\n"), key: "k3y", base: base ?? self.base, headers: headers)
            .map { $0.components(separatedBy: "\r\n") }
    }

    /// Its own path and Host, the header, and the player's own lines as they were.
    @Test func theServerIsAskedForItsOwnAddress() {
        let asked = [
            "GET /k3y/Videos/1/stream?a=b&ApiKey=c HTTP/1.1", "Host: 127.0.0.1:50000", "Range: bytes=0-1",
            "Accept: */*",
        ]
        #expect(
            rewritten(asked) == [
                "GET /jellyfin/Videos/1/stream?a=b&ApiKey=c HTTP/1.1", "Host: bristol.example.com:8920",
                "X-Proxy: a-long-secret", "Range: bytes=0-1", "Accept: */*", "", "",
            ])
        #expect(
            rewritten(["HEAD /k3y/a HTTP/1.1"], base: URL(string: "https://[fd00::1]"), headers: [])
                == ["HEAD /a HTTP/1.1", "Host: [fd00::1]", "", ""])
    }

    /// What a player says of its own never stands beside what the server needs, and one server's cookie, which the device
    /// keeps for 127.0.0.1, never reaches another.
    @Test func aPlayersOwnHeadersDontReachTheServer() {
        let asked = [
            "GET /k3y/a HTTP/1.1", "host: elsewhere", "x-proxy: guessed", "Cookie: other=server", "Content-Length: 5",
            "Transfer-Encoding: chunked", "User-Agent: AppleCoreMedia",
        ]
        #expect(
            rewritten(asked) == [
                "GET /jellyfin/a HTTP/1.1", "Host: bristol.example.com:8920", "X-Proxy: a-long-secret",
                "User-Agent: AppleCoreMedia", "", "",
            ])
    }

    @Test(arguments: [
        "GET /other/a HTTP/1.1", "GET /k3ya HTTP/1.1", "GET /k3y HTTP/1.1", "GET / HTTP/1.1", "POST /k3y/a HTTP/1.1",
        "DELETE /k3y/a HTTP/1.1", "CONNECT 127.0.0.1:1 HTTP/1.1", "GET http://127.0.0.1/k3y/a HTTP/1.1",
        "GET /k3y/a b HTTP/1.1",
        "", "\u{1}\u{2}",
    ]) func anythingElseIsRefused(line: String) {
        #expect(rewritten([line]) == nil)
    }
}

/// What a login proxy sends back with an answer: its cookie lets in whoever has it, and AVPlayer would keep it in a file.
@Suite struct RelayCookieTests {
    /// Everything else goes on byte for byte, in whatever pieces it comes, and a film is never looked into.
    @Test(arguments: [1, 5, 64, 4096]) func cookiesStayOutOfAnAnswer(size: Int) {
        let name = Data("X-Name: Z".utf8) + [0xFC] + Data("rich".utf8)
        let film = Data("\r\n\r\nSet-Cookie: is=film\r\n".utf8)
        let first = Data("HTTP/1.1 206 Partial Content\r\n".utf8)
        let end = Data("\r\n\r\n".utf8)
        let one = Data("Set-Cookie: CF_Authorization=a; Secure\r\n".utf8)
        let other = Data("\r\nset-cookie: b=c".utf8)
        let came = first + one + name + other + end + film
        var filter = ServerRelay.CookieFilter()
        // The next one on the same connection too.
        for _ in 0..<2 {
            filter.begin()
            var passed = Data()
            for start in stride(from: 0, to: came.count, by: size) {
                passed += filter.pass(came[start..<min(came.count, start + size)]) ?? Data()
            }
            #expect(passed == first + name + end + film)
        }
    }

    @Test func whatIsNoHeadIsNotHeldBack() {
        var filter = ServerRelay.CookieFilter()
        for piece in [Data([0x47, 0x40, 0x11]), Data("HTTP/1.1 200 OK\r\nX-Long: ".utf8) + Data(count: 70_000)] {
            filter.begin()
            #expect(filter.pass(piece) == piece)
        }
    }
}

/// The relay to a server that wants a header and shows a certificate of its own, over real connections. One it should have
/// ended and didn't would keep a test waiting for ever.
@Suite(.timeLimit(.minutes(5))) struct ServerRelayTests {
    private func film(
        _ bytes: Int, _ identity: SecureStubServer.Identity = .one, header: ServerHeader = header
    ) async throws -> (server: SecureStubServer, file: SecureStubServer.File) {
        let file = SecureStubServer.File(patternOf: bytes)
        return (try await .guarded(identity, needs: header) { _ in .file(file) }, file)
    }

    private func relay(to server: SecureStubServer, path: String = "") -> ServerRelay {
        ServerRelay(to: server.url.appending(path: path))
    }

    private func client(_ url: URL) -> JellyfinClient {
        JellyfinClient(
            baseURL: url, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T",
            transport: URLSessionTransport())
    }

    /// Any player can ask it itself, so there is nothing between them.
    @Test func anOrdinaryServerHasNoRelay() async throws {
        #expect(client(URL(string: "https://leeds.example.com")!).makeRelay() == nil)
        #expect(client(URL(string: "http://192.168.1.20:8096")!).makeRelay() == nil)
        #expect(
            client(try await film(1).server.url).makeRelay() == nil, "Its server is gone, and what it needed with it")
        let server = try await film(1).server
        #expect(client(server.url).makeRelay() != nil)
    }

    /// Any part of a film called "hev1" is the same part of the film called "hvc1", wherever it begins and ends; nothing
    /// else in it is another. One that doesn't have the name where it should be doesn't come through at all.
    @Test func aFilmComesThroughUnderAnotherName() async throws {
        let film = try Hev1Film()
        let (wanted, tag) = (film.renamed, film.tag)
        let server = try await SecureStubServer(secure: false) { _ in .file(.init(film.data, type: "video/mp4")) }
        let relay = ServerRelay(to: server.url, renaming: Int64(tag))
        let url = try #require(await relay.route()).appending(path: "Videos/1/stream")
        #expect(url.scheme == "http" && wanted.count == film.data.count)
        #expect(zip(wanted, film.data).count { $0 != $1 } == 2)
        #expect(try await read(url).0 == wanted)
        for part in [
            0..<2, tag - 3..<tag + 1, tag + 2..<tag + 3, tag + 1..<90_000, tag + 4..<tag + 9, 150_000..<wanted.count,
        ] {
            let (data, answer) = try await read(url, "\(part.lowerBound)-\(part.upperBound - 1)")
            #expect(data == wanted[part] && answer.statusCode == 206)
        }
        let other = ServerRelay(to: server.url, renaming: Int64(tag) + 1)
        let wrong = try #require(await other.route()).appending(path: "Videos/1/stream")
        #expect(try await read(wrong, "0-99").0 == wanted[..<100])
        await #expect(throws: URLError.self) { try await read(wrong) }
        await relay.stop()
        await other.stop()
    }

    /// One slow answer says nothing of the way there; eight in a row do.
    @Test func aServerIsAsFarAsItsQuickestAnswer() async throws {
        let server = try await SecureStubServer(secure: false)
        #expect(ServerDistance.quickestAnswer(from: server.url) == nil)
        _ = try await URLSessionTransport(timeout: 5).send(URLRequest(url: server.url.appending(path: "Items")))
        let way = try #require(ServerDistance.quickestAnswer(from: server.url))
        for _ in 0..<7 { ServerDistance.note(.seconds(9), from: server.url) }
        #expect(way < .seconds(9) && ServerDistance.quickestAnswer(from: server.url) == way)
        ServerDistance.note(.seconds(9), from: server.url)
        #expect(ServerDistance.quickestAnswer(from: server.url) == .seconds(9))
    }

    @Test func aNameIsChangedInAnyPieces() throws {
        let film = Data("0123hev1hev1".utf8)
        func pass(_ head: String, _ body: Data = film, by size: Int = 100) -> Data? {
            var renaming = ServerRelay.Renaming(tag: 1_004)
            var (first, all) = (Data((head + "\r\n\r\n").utf8), Data())
            guard renaming.pass(&first, begins: true) else { return nil }
            var rest = body[...]
            while !rest.isEmpty {
                var piece = Data(rest.prefix(size))
                rest = rest.dropFirst(size)
                guard renaming.pass(&piece, begins: false) else { return nil }
                all += piece
            }
            return all
        }
        let part = "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 1000-1011/2000"
        for size in 1...12 { #expect(pass(part, by: size) == Data("0123hvc1hev1".utf8)) }
        #expect(pass("HTTP/1.1 200 OK") == film, "from the beginning, and too short to come to it")
        #expect(pass("HTTP/1.1 416 Range Not Satisfiable") == film)
        #expect(pass("HTTP/1.1 304 Not Modified", Data()) == Data(), "a player asks so for a small film it has kept")
        #expect(pass("HTTP/1.1 206 Partial Content") == nil, "a part of what?")
        #expect(pass("HTTP/1.1 302 Found\r\nLocation: http://leeds.example.com/film") == nil)
        #expect(pass(part, Data("0123hvc1hev1".utf8)) == nil)
        // In pieces that each say their length nothing is where it should be: the film opens as it did.
        let pieces = Data("c\r\n0123hev1hev1\r\n0\r\n\r\n".utf8)
        for size in 1...22 { #expect(pass(part + "\r\nTransfer-Encoding: chunked", pieces, by: size) == nil) }
    }

    /// A proxy that gives the whole film, and doesn't say how long it is, is left after the part that was asked for.
    @Test func aPartOfAFilmIsNoMoreThanThat() async throws {
        let film = Data(count: 100_000)
        for length in [nil, "100000", "8192"] {
            let body = length == "8192" ? film.prefix(8192) : film
            let server = StubServer { _ in
                var headers = ["Content-Range": "bytes 0-8191/100000"]
                headers["Content-Length"] = length
                return .init(status: 206, headers: headers, body: body, chunk: 8192)
            }
            let client = JellyfinClient(
                baseURL: server.baseURL, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T",
                transport: URLSessionTransport(configuration: StubServer.configuration))
            let copy = PlayableCopy(
                serverID: "s", serverName: "Bristol", itemID: "movie",
                source: try JSONDecoder().decode(MediaSource.self, from: Data(#"{"Id":"src","MediaStreams":[]}"#.utf8)))
            let part = await client.part(of: copy, from: 0)
            #expect(part?.data.count == 8192 && part?.size == 100_000, "\(length ?? "no length")")
        }
    }

    @Test func aFilmAndAnyPartOfItComeThrough() async throws {
        let (server, file) = try await film(6_000_000)
        let relay = relay(to: server)
        let url = try #require(await relay.route()).appending(path: "Videos/1/stream")
        let (whole, first) = try await read(url)
        #expect(whole == file.read(0..<file.count) && first.statusCode == 200)
        for (range, part) in [
            ("0-1", 0..<2), ("1000000-1999999", 1_000_000..<2_000_000), ("5999990-", 5_999_990..<6_000_000),
            ("-10", 5_999_990..<6_000_000),
        ] {
            let (data, answer) = try await read(url, range)
            #expect(data == file.read(part) && answer.statusCode == 206)
            #expect(answer.value(forHTTPHeaderField: "Set-Cookie") == nil)
            #expect(
                answer.value(forHTTPHeaderField: "Content-Range")
                    == "bytes \(part.lowerBound)-\(part.upperBound - 1)/6000000")
        }
        // The proxy did send one.
        let direct = try await URLSessionTransport().send(URLRequest(url: server.url))
        #expect(direct.1.value(forHTTPHeaderField: "Set-Cookie")?.contains(SecureStubServer.cookie) == true)
        let (nothing, about) = try await read(url, method: "HEAD")
        #expect(nothing.isEmpty && about.expectedContentLength == 6_000_000)
        #expect(server.requests.count == 7 && server.requests.allSatisfy { $0.value(header.name) == header.value })
        await relay.stop()
    }

    /// Its own address, whatever the player was given: nothing at the server says there is a relay, nor what its key is.
    @Test func theServerSeesNothingOfTheRelay() async throws {
        let server = try await film(10).server
        let relay = relay(to: server, path: "jellyfin")
        let route = try #require(await relay.route())
        _ = try await read(
            route.appending(path: "Videos/1/stream").appending(queryItems: [.init(name: "ApiKey", value: "T")]))
        let seen = try #require(server.requests.first)
        #expect(seen.path == "/jellyfin/Videos/1/stream?ApiKey=T")
        #expect(seen.value("Host") == "127.0.0.1:\(server.url.port!)")
        #expect(!seen.lines.contains { $0.contains(route.lastPathComponent) })
        await relay.stop()
    }

    @Test func withoutTheKeyNothingReachesTheServer() async throws {
        let server = try await film(10).server
        let relay = relay(to: server)
        let route = try #require(await relay.route())
        let port = try #require(route.port)
        #expect(route.host() == "127.0.0.1" && route.lastPathComponent.count == 32)
        let wrong = URL(string: "http://127.0.0.1:\(port)")!
        await #expect(throws: URLError.self) { try await read(wrong.appending(path: "Videos/1/stream")) }
        await #expect(throws: URLError.self) {
            try await read(wrong.appending(path: String(repeating: "0", count: 32) + "/a"))
        }
        await #expect(throws: URLError.self) {
            try await read(route.appending(path: "Users/AuthenticateByName"), method: "POST")
        }
        let nonsense = RawPlayer(port: port)
        #expect(await nonsense.connect())
        nonsense.send("\u{16}\u{3}\u{1}nonsense\r\n\r\n")
        #expect(await nonsense.receive() == nil)
        // And one that never ends its request is not kept for ever.
        let endless = RawPlayer(port: port)
        #expect(await endless.connect())
        endless.send(String(repeating: "a", count: 200_000))
        #expect(await endless.receive() == nil)
        #expect(server.requests.isEmpty && server.connected == 0)
        // A key is for one film.
        let next = self.relay(to: server)
        #expect(await next.route()?.lastPathComponent != route.lastPathComponent)
        await relay.stop()
        await next.stop()
    }

    /// No other machine gets in, whatever network this one is on.
    @Test func itListensOnThisDeviceOnly() async throws {
        let server = try await film(10).server
        let relay = relay(to: server)
        let port = try #require(await relay.route()?.port)
        #expect(await RawPlayer(port: port).connect())
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        #expect(getifaddrs(&interfaces) == 0)
        defer { freeifaddrs(interfaces) }
        var others: Set<String> = ["::1"]
        for interface in sequence(first: interfaces, next: { $0?.pointee.ifa_next }) {
            guard let address = interface?.pointee.ifa_addr, address.pointee.sa_family == AF_INET else { continue }
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(
                address, socklen_t(address.pointee.sa_len), &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST)
            others.insert(String(cString: name))
        }
        await withTaskGroup(of: Void.self) { group in
            for host in others.subtracting(["127.0.0.1"]) {
                group.addTask { #expect(await !RawPlayer(host: host, port: port).connect(), "\(host)") }
            }
        }
        await relay.stop()
    }

    /// The film closed: whatever was still coming breaks off, at the server too, and the address is dead for good.
    @Test func itEndsWithTheFilm() async throws {
        let server = try await film(1_000_000_000).server
        let relay = relay(to: server)
        let route = try #require(await relay.route())
        let port = try #require(route.port)
        let watching = RawPlayer(port: port)
        #expect(await watching.connect())
        watching.send("GET \(route.path())/a HTTP/1.1\r\n\r\n")
        #expect(await watching.receive() != nil)
        await relay.stop()
        #expect(await eventually { server.connected == 0 })
        let sent = server.sent
        #expect(await relay.route() == nil)
        #expect(await !RawPlayer(port: port).connect())
        #expect(server.sent == sent)
    }

    /// Paused, a player stops reading, and so must the server: what it went on sending would fill this device's memory.
    /// Then it seeks: the old read is over at the server at once.
    @Test func aPlayerThatStopsReadingStopsTheServer() async throws {
        let server = try await film(20_000_000_000).server
        let relay = relay(to: server)
        let route = try #require(await relay.route())
        let paused = RawPlayer(port: try #require(route.port))
        #expect(await paused.connect())
        paused.send("GET \(route.path())/a HTTP/1.1\r\n\r\n")
        for _ in 0..<20 { #expect(await paused.receive() != nil) }
        var sent = -1
        while sent != server.sent {
            sent = server.sent
            try await Task.sleep(for: .milliseconds(300))
        }
        #expect(sent < 32_000_000, "\(sent) bytes sent to a player that took 1.3 MB at most")
        paused.connection.cancel()
        #expect(await eventually { server.connected == 0 })
        #expect(server.sent < 32_000_000)
        await relay.stop()
    }

    /// Two films from two servers, each read in several places at once, as players do. Nothing gets into the other.
    @Test func twoPlayersAtOnceKeepApart() async throws {
        let other = ServerHeader(name: "X-Other", value: "another-secret")
        let one = try await film(8_000_000)
        let two = try await film(9_000_000, .two, header: other)
        let relays = [relay(to: one.server), relay(to: two.server)]
        try await withThrowingTaskGroup(of: Bool.self) { group in
            for (relay, file) in zip(relays, [one.file, two.file]) {
                let url = try #require(await relay.route()).appending(path: "a")
                for start in stride(from: 0, to: file.count, by: 1_000_000) {
                    group.addTask {
                        let part = start..<start + 1_000_000
                        return try await read(url, "\(part.lowerBound)-\(part.upperBound - 1)").0 == file.read(part)
                    }
                }
            }
            for try await right in group { #expect(right) }
        }
        #expect(one.server.requests.count == 8 && two.server.requests.count == 9)
        #expect(one.server.requests.allSatisfy { $0.value(other.name) == nil })
        #expect(two.server.requests.allSatisfy { $0.value(header.name) == nil })
        for relay in relays { await relay.stop() }
    }

    /// Mid-film the server goes away: the player learns that this isn't the end of it, and goes on from there once the
    /// server is back, at the address it has.
    @Test func aDroppedConnectionIsNotTheEndOfTheFilm() async throws {
        let (server, file) = try await film(500_000_000)
        let relay = relay(to: server)
        let url = try #require(await relay.route()).appending(path: "a")
        let (bytes, _) = try await player.bytes(from: url)
        var got = 0
        await #expect(throws: URLError.self) {
            for try await _ in bytes {
                got += 1
                if got == 100_000 { server.stop() }
            }
        }
        #expect(got >= 100_000 && got < file.count)
        // Nobody there: the player is told at once, and doesn't wait for a minute.
        await #expect(throws: URLError.self) { try await read(url, "0-9") }
        try await server.start()
        #expect(try await read(url, "100000-199999").0 == file.read(100_000..<200_000))
        await relay.stop()
    }

    /// Some proxies hang up after every answer. A player that reads slowly still gets all of it, and then an orderly end: a
    /// reset would cut off what it hadn't read, and doesn't always arrive.
    @Test func anAnswerIsWholeWhenTheServerHangsUp() async throws {
        var file = SecureStubServer.File(patternOf: 6_000_000)
        file.isLast = true
        let server = try await SecureStubServer.guarded(needs: header) { [file] _ in .file(file) }
        let relay = relay(to: server)
        let route = try #require(await relay.route())
        let slow = RawPlayer(port: try #require(route.port))
        #expect(await slow.connect())
        slow.send("GET \(route.path())/a HTTP/1.1\r\n\r\n")
        var all = Data()
        while let piece = await slow.receive() {
            all += piece
            try await Task.sleep(for: .milliseconds(1))
        }
        let head = try #require(all.range(of: Data("\r\n\r\n".utf8)))
        #expect(all[head.upperBound...] == file.read(0..<file.count))
        await relay.stop()
    }

    /// iOS took the socket while the phone was locked, and said nothing. Play asks for the route again: the same one, so
    /// the title goes on from the address it has. Several askers at once are one question.
    @Test func aSocketTakenAwayComesBackWhereItWas() async throws {
        let (server, file) = try await film(1000)
        let relay = relay(to: server)
        let route = try #require(await relay.route())
        #expect(try await read(route.appending(path: "a")).0.count == 1000)
        #expect(await relay.route() == route)
        await relay.listener?.cancel()
        #expect(await eventually { await !RawPlayer(port: route.port!).connect() })
        async let first = relay.route()
        async let second = relay.route()
        #expect(await [first, second] == [route, route])
        #expect(try await read(route.appending(path: "a"), "10-19").0 == file.read(10..<20))
        await relay.stop()
    }

    /// By then another app may have the port: it lets the knock in, and must never be taken for the relay.
    @Test func aPortSomebodyElseHasByNowIsGivenUp() async throws {
        let (server, file) = try await film(1000)
        let relay = relay(to: server)
        let route = try #require(await relay.route())
        await relay.listener?.cancel()
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(
            host: .ipv4(.loopback), port: .init(integerLiteral: UInt16(route.port!)))
        // The knocks below may still be winding down there.
        parameters.allowLocalEndpointReuse = true
        #expect(await eventually { await !RawPlayer(port: route.port!).connect() })
        let stranger = try NWListener(using: parameters)
        stranger.newConnectionHandler = { $0.start(queue: .global()) }
        stranger.start(queue: .global())
        #expect(await eventually { await RawPlayer(port: route.port!).connect() })
        let next = try #require(await relay.route())
        #expect(next.port != route.port)
        #expect(try await read(next.appending(path: "a")).0 == file.read(0..<1000))
        stranger.cancel()
        await relay.stop()
    }

    /// The certificate changed while the film was paused: no request, and so no header, reaches whoever shows another.
    @Test func anotherCertificateGetsNothing() async throws {
        let server = try await film(10).server
        let relay = relay(to: server)
        let url = try #require(await relay.route()).appending(path: "a")
        ServerAccess.trust(SecureStubServer.Identity.two.fingerprint, at: server.url)
        await #expect(throws: URLError.self) { try await read(url) }
        ServerAccess.trust(nil, at: server.url)
        await #expect(throws: URLError.self) { try await read(url) }
        #expect(server.requests.isEmpty)
        await relay.stop()
    }

    /// The player gets a redirect as it came, and goes there by itself, with nothing.
    @Test func aRedirectIsThePlayersToFollow() async throws {
        let server = try await SecureStubServer.guarded(needs: header) { _ in
            .status("302 Found", headers: ["Location": "https://storage.example/film"])
        }
        let relay = relay(to: server)
        let route = try #require(await relay.route())
        let raw = RawPlayer(port: try #require(route.port))
        #expect(await raw.connect())
        raw.send("GET \(route.path())/a HTTP/1.1\r\n\r\n")
        let answer = String(decoding: try #require(await raw.receive()), as: UTF8.self)
        #expect(answer.hasPrefix("HTTP/1.1 302 Found") && answer.contains("Location: https://storage.example/film"))
        #expect(!answer.contains(header.value))
        #expect(server.requests.count == 1)
        await relay.stop()
    }
}
