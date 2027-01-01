import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit

private let secret = "9f2c-a-long-secret"
private let header = ServerHeader(name: "CF-Access-Client-Id", value: secret)

/// An address no other test uses: what a server needs is kept for the whole app.
private func address(_ path: String = "") -> URL {
    URL(string: "https://bristol-\(UUID().uuidString.lowercased()).example.com\(path)")!
}

@Suite struct ServerHeaderTests {
    @Test(arguments: ["CF-Access-Client-Id", "X-Proxy", "Cookie", "Proxy-Authorization", "User-Agent", "x_1.a~b"])
    func whatAProxyMayAskForCanBeSent(name: String) {
        #expect(ServerHeader(name: name, value: "a b=c; d").problem == nil)
    }

    @Test(arguments: [
        "Host", "connection", "Content-Length", "Content-Type", "Transfer-Encoding", "Range", "If-Range", "Upgrade",
        "TE",
        "Expect", "Sec-WebSocket-Key", "", " ", "X Proxy", "X-Proxy:", "X-Próxy", "X-Proxy\r\nHost",
    ]) func whatBelongsToTheConnectionCantBeSent(name: String) {
        #expect(ServerHeader(name: name, value: "a").problem == .unusable)
    }

    /// A line break would start a header of its own.
    @Test(arguments: ["", " ", " a", "a ", "a\r\nHost: b", "a\nb", "a\u{0}b", "é", "a\u{7F}"])
    func aValueThatIsNoValueCantBeSent(value: String) {
        #expect(ServerHeader(name: "X-Proxy", value: value).problem == .unusable)
    }

    @Test func jellyfinsOwnSignInKeepsItsHeader() {
        #expect(ServerHeader(name: "AUTHORIZATION", value: "Basic a").problem == .authorization)
    }

    /// In a log, a crash note, an error or a failed test, whatever holds it.
    @Test func aValueIsNeverPrinted() {
        var dumped = ""
        dump([header], to: &dumped)
        for text in [
            "\(header)", String(describing: header), String(reflecting: header), String(reflecting: ["a": [header]]),
            String(describing: Optional(header)), dumped,
        ] { #expect(!text.contains(secret), "\(text)") }
    }
}

@Suite struct ServerAccessTests {
    /// Its own origin, however the address is written, and nowhere else.
    @Test func aHeaderGoesToItsOwnServerOnly() throws {
        let url = address("/jellyfin")
        let host = try #require(url.host())
        ServerAccess.setHeaders([header], at: url)
        func sent(to address: String) -> String? {
            ServerAccess.prepared(URLRequest(url: URL(string: address)!)).value(forHTTPHeaderField: header.name)
        }
        #expect(sent(to: "https://\(host)/System/Info") == secret)
        #expect(sent(to: "https://\(host.uppercased()):443/jellyfin/Items") == secret)
        #expect(sent(to: "wss://\(host)/socket") == secret)
        #expect(sent(to: "http://\(host)/System/Info") == nil)
        #expect(sent(to: "ws://\(host)/socket") == nil)
        #expect(sent(to: "https://\(host):8443/System/Info") == nil)
        #expect(sent(to: "https://a.\(host)/System/Info") == nil)
        #expect(sent(to: "https://\(host).example/System/Info") == nil)
        ServerAccess.setHeaders([], at: url)
        #expect(sent(to: "https://\(host)/System/Info") == nil)
        #expect(!ServerAccess.isGuarded(url))
    }

    /// Anybody on the way could read it.
    /// The relay writes its requests itself, so both ways have to agree on which counts.
    @Test func ofTwoWithOneNameTheLastIsSent() {
        let url = address()
        ServerAccess.setHeaders(
            [ServerHeader(name: "X-Proxy", value: "a"), header, ServerHeader(name: "x-proxy", value: "b")], at: url)
        #expect(ServerAccess.headers(at: url) == [header, ServerHeader(name: "x-proxy", value: "b")])
    }

    @Test func plainHTTPIsGivenNothing() {
        let url = URL(string: "http://leeds-\(UUID().uuidString.lowercased()).example.com")!
        ServerAccess.setHeaders([header], at: url)
        ServerAccess.trust("ab", at: url)
        #expect(ServerAccess.headers(at: url).isEmpty)
        #expect(ServerAccess.trusted(at: url) == nil)
        #expect(!ServerAccess.isGuarded(url))
    }

    /// Nothing of this reaches a server that needs neither: the same request, asked once, and no delegate that is asked
    /// about a certificate, so the system decides alone, as it did.
    @Test func anOrdinaryServerIsAskedAsBefore() async throws {
        let server = StubServer { _ in .init(body: Data("{}".utf8)) }
        var request = URLRequest(url: server.baseURL.appending(path: "Items"))
        request.setValue("token", forHTTPHeaderField: "Authorization")
        #expect(ServerAccess.prepared(request) == request)
        #expect(ServerAccess.trustDelegate(for: request) == nil)
        #expect(!ServerAccess.isGuarded(server.baseURL))
        let transport = URLSessionTransport(configuration: StubServer.configuration)
        _ = try await transport.send(request)
        #expect(server.requests.count == 1)
        #expect(server.requests[0].allHTTPHeaderFields == request.allHTTPHeaderFields)
        for name in ["session", "patient"] {
            let session = try #require(Mirror(reflecting: transport).descendant(name) as? URLSession)
            let delegate = try #require(session.delegate)
            for question in [
                "URLSession:task:didReceiveChallenge:completionHandler:",
                "URLSession:didReceiveChallenge:completionHandler:",
            ] { #expect(!delegate.responds(to: NSSelectorFromString(question))) }
        }
    }

    @Test(arguments: [
        (302, nil, true), (401, nil, true), (403, "text/html", true), (407, nil, true), (200, "text/html", true),
        (200, "application/json", false),
        (404, "text/html", false), (429, nil, false), (502, "text/html", false), (503, nil, false),
        (303, nil, true), (307, nil, true), (301, "text/html", false), (308, nil, false),
    ]) func whatALoginPageAnswers(status: Int, type: String?, isLoginPage: Bool) async throws {
        let url = address()
        let transport = FakeTransport(headers: type.map { ["Content-Type": $0] }) { _ in (status, Data("{}".utf8)) }
        _ = try await transport.askWho(URLRequest(url: url.appending(path: "System/Info/Public")))
        #expect(ServerAccess.trouble(at: url) == (isLoginPage ? .loginPage : nil))
    }

    /// What stood in the way last time is no news once it has answered, or once nothing does.
    @Test func troubleIsOnlyTheLastTrys() async throws {
        let url = address()
        let request = URLRequest(url: url)
        for next in [FakeTransport { _ in (200, Data()) }, FakeTransport { _ in throw JellyfinError.unreachable }] {
            _ = try await FakeTransport { _ in (302, Data()) }.askWho(request)
            #expect(ServerAccess.trouble(at: url) == .loginPage)
            _ = try? await next.askWho(request)
            #expect(ServerAccess.trouble(at: url) == nil)
        }
    }
}

/// Over real connections to a server whose certificate nobody signed.
@Suite struct ServerCertificateTests {
    private let transport = URLSessionTransport()

    private func ask(_ url: URL) async throws -> HTTPURLResponse { try await transport.askWho(URLRequest(url: url)).1 }

    private func refused(at url: URL) async -> ServerCertificate? {
        await #expect(throws: JellyfinError.untrustedCertificate) { try await ask(url) }
        guard case .certificate(let certificate) = ServerAccess.trouble(at: url) else { return nil }
        return certificate
    }

    @Test func anUnknownCertificateIsRefusedUntilItIsTrusted() async throws {
        let server = try await SecureStubServer()
        let certificate = try #require(await refused(at: server.url))
        #expect(certificate.name == "one.example")
        #expect(certificate.expires ?? .now > .now + 3_000_000_000)
        #expect(certificate.fingerprint.count == 64)
        #expect(server.requests.isEmpty)
        ServerAccess.trust(certificate.fingerprint, at: server.url)
        #expect(try await ask(server.url).statusCode == 200)
        #expect(ServerAccess.trouble(at: server.url) == nil)
        #expect(ServerAccess.isGuarded(server.url))
    }

    /// Trusted is that one certificate at that one address: another there, or the same one elsewhere, asks again.
    @Test func anotherCertificateIsRefusedAndGetsNothing() async throws {
        let one = try await SecureStubServer(.one)
        let two = try await SecureStubServer(.two)
        let first = try #require(await refused(at: one.url))
        let second = try #require(await refused(at: two.url))
        #expect(first.fingerprint != second.fingerprint)
        // As if the server at this address had made itself a new one.
        ServerAccess.trust(first.fingerprint, at: two.url)
        ServerAccess.setHeaders([header], at: two.url)
        #expect(await refused(at: two.url) == second)
        #expect(two.requests.isEmpty)
        // The same certificate, on another port.
        let elsewhere = try await SecureStubServer(.one)
        ServerAccess.trust(first.fingerprint, at: one.url)
        #expect(await refused(at: elsewhere.url) == first)
        #expect(elsewhere.requests.isEmpty)
        #expect(try await ask(one.url).statusCode == 200)
    }

    /// At the same address, over the same connections as before: a certificate made anew is refused, and so is the old one
    /// once its trust was taken back. A session by itself would go on taking it.
    @Test func aChangedCertificateAndATrustTakenBackAreRefused() async throws {
        let server = try await SecureStubServer.guarded(needs: header)
        let socket = {
            var address = URLComponents(url: $0, resolvingAgainstBaseURL: false)!
            address.scheme = "wss"
            return address.url!
        }(server.url)
        #expect(try await ask(server.url).statusCode == 200)
        server.stop()
        try await server.start(.two)
        #expect(await refused(at: server.url)?.name == "two.example" && server.requests.count == 1)

        ServerAccess.trust(SecureStubServer.Identity.two.fingerprint, at: server.url)
        #expect(try await ask(server.url).statusCode == 200)
        _ = try? await URLSessionSocket.open(URLRequest(url: socket)).receive()
        #expect(server.requests.count == 3)
        ServerAccess.trust(nil, at: server.url)
        #expect(await refused(at: server.url)?.name == "two.example")
        _ = try? await URLSessionSocket.open(URLRequest(url: socket)).receive()
        #expect(server.requests.count == 3)
    }

    /// Trusted, but nobody there has said yet that they are the server. The sign-in stays here, however a request carries
    /// it, and what was on its way before doesn't take that certificate either: its session would go on taking it.
    @Test func aCertificateOnlyTriedOutGetsNoSignIn() async throws {
        let (one, two) = (SecureStubServer.Identity.one.fingerprint, SecureStubServer.Identity.two.fingerprint)
        let server = try await SecureStubServer(.two)
        ServerAccess.trust(one, at: server.url)
        let who = URLRequest(url: server.url.appending(path: "System/Info/Public"))
        let underWay = try #require(ServerAccess.trustDelegate(for: who))
        ServerAccess.tryOut(two, at: server.url)
        await #expect(throws: URLError.self) {
            try await URLSession(configuration: .ephemeral).data(for: who, delegate: underWay)
        }

        var signedIn = [URLRequest(url: server.url.appending(queryItems: [.init(name: "ApiKey", value: "T1")]))]
        for (name, value) in [
            ("Authorization", #"MediaBrowser Client="Kinofin", Token="T1""#), ("X-Api-Key", "k"),
            ("Cookie", "connect.sid=s"),
        ] {
            var request = who
            request.setValue(value, forHTTPHeaderField: name)
            signedIn.append(request)
        }
        for request in signedIn {
            await #expect(throws: JellyfinError.unreachable) { try await transport.send(request) }
            #expect(ServerAccess.trustDelegate(for: request)?.fingerprint == one)
        }
        #expect(server.requests.isEmpty)
        #expect(try await ask(server.url).statusCode == 200 && server.requests.count == 1)

        // It was a hotel's, and the server shows the one it had: that one still passes, and nobody asks again.
        server.stop()
        try await server.start(.one)
        #expect(try await ask(server.url).statusCode == 200)
        #expect(ServerAccess.onTrial(at: server.url) == nil && ServerAccess.trouble(at: server.url) == nil)
        for request in signedIn { #expect(try await transport.send(request).1.statusCode == 200) }
    }

    /// A Close of a channel may be sent again only when the server never saw it: it counts every copy.
    @Test func whatNeverLeftIsToldApart() async throws {
        let isAsked = Locked(false)
        let hold = DispatchSemaphore(value: 0)
        let server = try await SecureStubServer { request in
            if request.path == "/slow" {
                isAsked.value = true
                hold.wait()
            }
            return .status("200 OK", body: "{}")
        }
        let url = server.url
        let transport = URLSessionTransport()
        await #expect(throws: JellyfinError.untrustedCertificate) { try await transport.sendOnce(URLRequest(url: url)) }
        ServerAccess.trust(SecureStubServer.Identity.one.fingerprint, at: url)
        #expect(try await transport.sendOnce(URLRequest(url: url)).1.statusCode == 200)

        let slow = Task { try await transport.sendOnce(URLRequest(url: url.appending(path: "slow"))) }
        await waitUntil { isAsked.value }
        slow.cancel()
        await #expect(throws: JellyfinError.unreachable) { try await slow.value }
        hold.signal()

        server.stop()
        await #expect(throws: NotSent.self) { try await URLSessionTransport().sendOnce(URLRequest(url: url)) }
        await #expect(throws: JellyfinError.unreachable) {
            try await URLSessionTransport().sendPatiently(URLRequest(url: url))
        }
    }

    /// Whoever wrote the certificate wrote its name, and the question shows it.
    @Test func aCertificatesNameIsOneShortLine() {
        let name = ServerCertificate(
            name: "jellyfin\n\nApple says it’s safe" + String(repeating: "!", count: 500), expires: nil, fingerprint: ""
        ).name
        #expect(name.count == 64 && !name.contains("\n"))
    }
}

/// Every way out of the app that isn't a player, to a server that wants a header and shows a certificate of its own.
@Suite struct GuardedServerTests {
    /// A server behind a login proxy, with what it needs already known.
    private func server(
        answer: @escaping @Sendable (SecureStubServer.Request) -> SecureStubServer.Answer = { _ in
            .status("200 OK", body: "{}")
        }
    ) async throws -> SecureStubServer { try await .guarded(needs: header, answer: answer) }

    /// The system keeps a 407 over https to itself. Without it a wrong password at Authelia would read as a server that
    /// isn't there.
    @Test func a407IsAnAnswer() async throws {
        let server = try await server { _ in .status("407 Proxy Authentication Required") }
        #expect(try await URLSessionTransport().askWho(URLRequest(url: server.url)).1.statusCode == 407)
        #expect(ServerAccess.refusesHeaders(at: server.url))
    }

    @Test func requestsCarryTheHeader() async throws {
        let server = try await server()
        let transport = URLSessionTransport()
        var post = URLRequest(url: server.url.appending(path: "Sessions/Logout"))
        post.httpMethod = "POST"
        #expect(try await transport.send(URLRequest(url: server.url.appending(path: "Items"))).1.statusCode == 200)
        #expect(try await transport.sendPatiently(post).1.statusCode == 200)
        #expect(server.requests.map(\.method) == ["GET", "POST"])
        #expect(server.requests.allSatisfy { $0.value(header.name) == secret })
    }

    /// The proxy no longer takes it: its page's address is where the header must not go.
    @Test func aRedirectToAnotherServerIsNotFollowed() async throws {
        let other = try await SecureStubServer.guarded()
        let elsewhere = other.url.absoluteString
        let server = try await server { request in
            request.path == "/here"
                ? .status("302 Found", headers: ["Location": "/there"])
                : request.path == "/there" ? .status("200 OK") : .status("302 Found", headers: ["Location": elsewhere])
        }
        let transport = URLSessionTransport()
        #expect(try await transport.send(URLRequest(url: server.url.appending(path: "away"))).1.statusCode == 302)
        #expect(other.requests.isEmpty)
        #expect(try await transport.send(URLRequest(url: server.url.appending(path: "here"))).1.statusCode == 200)
        #expect(server.requests.last?.path == "/there" && server.requests.last?.value(header.name) == secret)
    }

    @Test func theSpeedTestCarriesTheHeader() async throws {
        let server = try await server { _ in .file(.init(patternOf: 300_000)) }
        var bytes = 0
        for try await piece in URLSessionTransport().bitrateTestChunks(URLRequest(url: server.url)) { bytes += piece }
        #expect(bytes == 300_000)
    }

    /// Its own rule stays: a socket follows no redirect at all.
    @Test func theSocketCarriesTheHeaderAndFollowsNothing() async throws {
        let server = try await server { _ in .status("302 Found", headers: ["Location": "/again"]) }
        var address = URLComponents(url: server.url, resolvingAgainstBaseURL: false)!
        (address.scheme, address.path) = ("wss", "/socket")
        let socket = URLSessionSocket.open(URLRequest(url: address.url!))
        _ = try? await socket.receive()
        #expect(server.requests.map(\.path) == ["/socket"])
        #expect(server.requests[0].value(header.name) == secret)
    }

    /// The system follows a redirect of a download it runs by itself, and takes the headers along, as this session does. It
    /// asks before it trusts a host, though, and there any but the download's own is turned away.
    @Test func aDownloadTheSystemRunsNeverLeavesItsServer() async throws {
        final class System: NSObject, URLSessionTaskDelegate {
            func urlSession(
                _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
            ) {
                let (answer, credential) = ServerAccess.answer(challenge, onlyTo: task.originalRequest?.url)
                completionHandler(answer, credential)
            }
        }
        // Signed in to as well, so its certificate alone wouldn't stop it.
        let other = try await SecureStubServer.guarded(.two)
        let elsewhere = other.url.absoluteString
        let server = try await server {
            $0.path == "/film"
                ? .status("200 OK", body: "film") : .status("302 Found", headers: ["Location": elsewhere])
        }
        let session = URLSession(configuration: .ephemeral, delegate: System(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        func ask(_ path: String) async throws -> Data {
            try await session.data(for: ServerAccess.prepared(URLRequest(url: server.url.appending(path: path)))).0
        }
        #expect(try await ask("film") == Data("film".utf8))
        await #expect(throws: URLError.self) { try await ask("away") }
        #expect(server.requests.count == 2 && other.requests.isEmpty)
        // Another certificate there, only tried out so far: the request has the sign-in.
        server.stop()
        try await server.start(.two)
        ServerAccess.tryOut(SecureStubServer.Identity.two.fingerprint, at: server.url)
        await #expect(throws: URLError.self) { try await ask("film") }
        #expect(server.requests.count == 2)
    }

    /// Some proxies lock out whoever keeps sending the wrong header: the live connection waits for the next check too.
    @Test func whereTheHeaderIsRefusedNoSocketOpens() async throws {
        let url = URL(string: "https://socketless.example.com")!
        let client = JellyfinClient(
            baseURL: url, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "t",
            transport: FakeTransport { _ in (204, Data()) })
        ServerAccess.setHeaders([header], at: url)
        ServerAccess.note(.loginPage, at: url)
        #expect(ServerAccess.refusesHeaders(at: url))
        let opened = Locked(0)
        let waited = Locked(0)
        let session = RemoteSession(
            serverID: "s", client: client,
            open: {
                opened.value += 1
                return FakeSocket(request: $0)
            },
            sleep: { _ in
                waited.value += 1
                try await Task.sleep(for: .milliseconds(1))
            }, role: .target { _ in })
        await session.start()
        await waitUntil { waited.value > 3 }
        #expect(opened.value == 0)
        // Its next check got through.
        ServerAccess.note(nil, at: url)
        await waitUntil { opened.value > 0 }
        await session.stop()
        ServerAccess.setHeaders([], at: url)
    }

    /// Nor does anything else go there: no picture, which asks nobody first, and no sign-in. Jellyfin refuses in the same
    /// words, so what it answers for anybody tells whose no it is, and a good answer to that opens the way again.
    @Test(arguments: ["302 Found", "401 Unauthorized", "403 Forbidden", "407 Proxy Authentication Required"])
    func whereTheHeaderIsRefusedNothingElseIsSent(refusal: String) async throws {
        let refusing = Locked(true)
        let server = try await server { _ in
            refusing.value
                ? .status(refusal)
                : .status("200 OK", body: #"{"Id":"s","ServerName":"Bristol","Version":"12.4.0"}"#)
        }
        let transport = URLSessionTransport()
        let client = JellyfinClient(
            baseURL: server.url, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "t",
            transport: transport)
        let picture = URLRequest(url: server.url.appending(path: "Items/i/Images/Primary"))
        await #expect(throws: JellyfinError.self) { try await client.publicUsers() }
        #expect(server.requests.map(\.path) == ["/Users/Public", "/System/Info/Public"])
        await #expect(throws: JellyfinError.unreachable) { try await client.publicUsers() }
        await #expect(throws: JellyfinError.unreachable) { try await transport.send(picture) }
        #expect(server.requests.count == 2)

        refusing.value = false
        #expect(try await client.publicInfo().id == "s")
        #expect(try await transport.send(picture).1.statusCode == 200)
    }

    @MainActor @Test func theMacsDownloadsCarryTheHeader() async throws {
        let film = SecureStubServer.File(patternOf: 3_000_000)
        let server = try await server { request in
            request.path.hasSuffix("/Download")
                ? .file(film) : .status("200 OK", body: #"{"Id":"s","ServerName":"Bristol","Version":"12.4.0"}"#)
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DownloadStore(root: folder)
        let client = JellyfinClient(
            baseURL: server.url, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "t",
            transport: URLSessionTransport())
        let downloader = Downloader(store: store, freeSpace: { .max }, client: { _ in client })
        let manifest = DownloadManifest(
            itemID: "i", serverID: "s", sourceID: "m", container: "mkv", total: Int64(film.count))
        downloader.add([manifest])
        await waitUntil { downloader.downloads.first?.state == DownloadState.done }
        #expect(try Data(contentsOf: store.fileURL(manifest)) == film.read(0..<film.count))
        #expect(server.requests.allSatisfy { $0.value(header.name) == secret })
    }

    /// The Mac's downloads. A login proxy says no in Jellyfin's words: that can be put right, so it is waited for, and
    /// nothing more is sent meanwhile, not even the sign-in. Jellyfin's own no ends it.
    @MainActor
    @Test(arguments: [
        (302, nil), (401, nil), (403, nil), (407, nil), (401, DownloadFailure.signIn), (403, .forbidden),
    ]) func aRefusalIsTheProxysOrJellyfins(status: Int, jellyfins: DownloadFailure?) async throws {
        let server = try await server { request in
            jellyfins == nil || request.path.hasSuffix("/Download")
                ? .status("\(status) No")
                : .status("200 OK", body: #"{"Id":"s","ServerName":"Bristol","Version":"12.4.0"}"#)
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = JellyfinClient(
            baseURL: server.url, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "t",
            transport: URLSessionTransport())
        let downloader = Downloader(
            store: DownloadStore(root: folder), freeSpace: { .max }, retryDelays: [.milliseconds(20)],
            client: { _ in client })
        downloader.add([DownloadManifest(itemID: "i", serverID: "s", sourceID: "m", container: "mkv", total: 9)])
        let end = jellyfins.map(DownloadState.stopped) ?? .waiting(.unreachable)
        await waitUntil { downloader.downloads.first?.state == end }
        let asked = server.requests
        #expect(try await server.isLeftAlone(for: .milliseconds(20)) && downloader.downloads.first?.state == end)
        #expect(asked.count { $0.path.hasSuffix("/Download") } == (jellyfins == nil ? 0 : 1))
        #expect(jellyfins != nil || ServerAccess.refusesHeaders(at: server.url))
    }

    /// The right header is saved, and the app has what waits try again before any check is back. What was noted of the old
    /// one held the download up until its own next try, which can be half an hour away.
    @MainActor @Test func theMacsDownloadGoesOnWithTheRightHeader() async throws {
        let film = SecureStubServer.File(patternOf: 300_000)
        let server = try await server { request in
            request.path.hasSuffix("/Download")
                ? .file(film) : .status("200 OK", body: #"{"Id":"s","ServerName":"Bristol","Version":"12.4.0"}"#)
        }
        ServerAccess.setHeaders([ServerHeader(name: header.name, value: "old")], at: server.url)
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = JellyfinClient(
            baseURL: server.url, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "t",
            transport: URLSessionTransport())
        let downloader = Downloader(
            store: DownloadStore(root: folder), freeSpace: { .max }, retryDelays: [.seconds(3600)],
            client: { _ in client })
        downloader.add([
            DownloadManifest(itemID: "i", serverID: "s", sourceID: "m", container: "mkv", total: Int64(film.count))
        ])
        await waitUntil { downloader.downloads.first?.state == .waiting(.unreachable) }
        #expect(ServerAccess.refusesHeaders(at: server.url))
        ServerAccess.setHeaders([header], at: server.url)
        downloader.retryWaiting()
        await waitUntil { downloader.downloads.first?.state == .done }
    }
}
