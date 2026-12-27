import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit

/// Jellyfin with a Base URL set sends every other path on to its own page, `<base>/web/`. So the address typed without the
/// path is enough, over a real connection: what follows a redirect there is the system, by Kinofin's rule.
@Suite struct ServerBasePathTests {
    typealias Answer = SecureStubServer.Answer
    private static let page = Answer.status("200 OK", headers: ["Content-Type": "text/html"], body: "<html>")

    private static func sentOn(to place: String) -> Answer { .status("302 Found", headers: ["Location": place]) }

    private static func says(_ fixture: String) -> Answer {
        .status(
            "200 OK", headers: ["Content-Type": "application/json"],
            body: String(decoding: Fixture.data(fixture), as: UTF8.self))
    }

    /// Jellyfin under `base`, as its `BaseUrlRedirectionMiddleware` answers. `info`: what it says to the first question.
    private func jellyfin(
        under base: String, page: String = "/web/", info: Answer = says("public-info.json")
    ) async throws -> SecureStubServer {
        try await .guarded { request in
            switch request.path {
            case base + "/System/Info/Public": info
            case base + page: Self.page
            case let path where path.hasPrefix(base + "/"): .status("404 Not Found")
            default: Self.sentOn(to: base + page)
            }
        }
    }

    private func find(
        _ address: String, token: String? = nil, transport: any HTTPTransport = URLSessionTransport()
    ) async throws -> URL {
        let client = JellyfinClient(
            baseURL: try ServerAddress(userInput: address).baseURL,
            identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"), token: token, transport: transport)
        return try await client.identified().url
    }

    private func refusal(at address: URL, token: String? = nil) async throws -> JellyfinClient.Refusal {
        try await #require(throws: JellyfinClient.Refusal.self) {
            try await find(address.absoluteString, token: token)
        }
    }

    @Test(arguments: [
        ("", "/web/"), ("", "/web/index.html"), ("/jelyfin", "/web/"), ("/web/index.html#/home", "/web/"),
        ("", "/api-docs/swagger/index.html"),
    ])
    func theBaseIsFoundByItself(typed: String, page: String) async throws {
        let server = try await jellyfin(under: "/jellyfin", page: page)
        #expect(try await find("\(server.url)" + typed).absoluteString == "\(server.url)/jellyfin")
        #expect(server.requests.count == 3)
        #expect(server.requests.map(\.path).suffix(2) == ["/jellyfin" + page, "/jellyfin/System/Info/Public"])
    }

    /// A proxy may send every path on and keep the rest of it, some with one slash too many. Then Jellyfin has answered,
    /// and from its own path. Somebody signed in stays at the address they have here too.
    @Test(arguments: ["/a/b", "/a/b/"]) func whereTheQuestionWasSentOnToIsThePath(place: String) async throws {
        let server = try await SecureStubServer.guarded { request in
            request.path == place + "/System/Info/Public"
                ? Self.says("public-info.json") : Self.sentOn(to: place + request.path)
        }
        #expect(try await find("\(server.url)").absoluteString == "\(server.url)/a/b")
        #expect(server.requests.map(\.path) == ["/System/Info/Public", place + "/System/Info/Public"])
        #expect(try await find("\(server.url)", token: "T1") == server.url)
    }

    /// Typed right it is asked once, as before, and so is a server without a Base URL.
    @Test(arguments: ["", "/jellyfin", "/a/b"]) func aRightAddressIsAskedOnce(base: String) async throws {
        let server = try await jellyfin(under: base)
        #expect(try await find("\(server.url)" + base).absoluteString == "\(server.url)" + base)
        #expect(server.requests.map(\.path) == [base + "/System/Info/Public"])
    }

    /// A proxy that sends http on to https, and nothing more.
    private struct SentOn: HTTPTransport {
        let url: URL

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            guard let asked = request.url, asked.scheme == "http" else {
                return try await URLSessionTransport().send(request)
            }
            let answer = HTTPURLResponse(
                url: asked, statusCode: 301, httpVersion: nil, headerFields: ["Location": url.absoluteString])!
            return (Data(), answer)
        }
    }

    /// http sent on to https, and from there to the path: both on the host that was typed.
    @Test func itIsFoundBehindARedirectToHTTPSToo() async throws {
        let server = try await jellyfin(under: "/jellyfin")
        let found = try await find("http://127.0.0.1:8096", transport: SentOn(url: server.url))
        #expect(found.absoluteString == "\(server.url)/jellyfin")
    }

    /// Not another port, name or scheme, even when it ends in Jellyfin's own page: nothing is asked there.
    @Test func onlyOnTheSameHostAndNeverOverHTTP() async throws {
        let other = try await jellyfin(under: "/jellyfin")
        let elsewhere = Locked("")
        let server = try await SecureStubServer.guarded { _ in Self.sentOn(to: elsewhere.value + "/jellyfin/web/") }
        let port = try #require(server.url.port)
        for place in ["\(other.url)", "https://localhost:\(port)", "http://127.0.0.1:\(port)"] {
            elsewhere.value = place
            let asked = server.requests.count
            let no = try await refusal(at: server.url)
            #expect(no.error == .server(status: 302) && no.status == 302 && no.url == server.url, "\(place)")
            #expect(server.requests.count == asked + 1, "\(place)")
        }
        #expect(other.requests.isEmpty)
    }

    /// The rule stands by itself, whatever a session has followed.
    @Test(arguments: [
        ("https://bath.example.com/jellyfin/web/", "https://bath.example.com/jellyfin"),
        ("https://bath.example.com/a/b/web/index.html?x=1#/home", "https://bath.example.com/a/b"),
        ("https://BATH.example.com:443/a//web/", "https://bath.example.com/a"),
        ("https://BATH.example.com/web/", nil), ("https://bath.example.com/cobweb/", nil),
        ("https://bath.example.com/jellyfin/", nil), ("http://bath.example.com/jellyfin/web/", nil),
        ("https://bath.example.com:8920/jellyfin/web/", nil), ("https://york.example.com/jellyfin/web/", nil),
    ])
    func thePageThatAnsweredNamesThePath(page: String, base: String?) throws {
        let asked = try #require(URL(string: "https://bath.example.com"))
        let answer = try #require(
            HTTPURLResponse(url: URL(string: page)!, statusCode: 200, httpVersion: nil, headerFields: nil))
        #expect(RedirectPolicy.base(asked, answer: answer)?.absoluteString == base)
    }

    /// Where the path leads there is no Jellyfin either: it is asked once and sent nowhere else, and what was found at the
    /// address typed stands.
    @Test func onePathIsAskedAndNoMore() async throws {
        let server = try await SecureStubServer.guarded { request in
            switch request.path {
            case "/one/web/", "/two/web/": Self.page
            case "/one/System/Info/Public": Self.sentOn(to: "/two/web/")
            case "/two/System/Info/Public": Self.says("public-info.json")
            default: Self.sentOn(to: "/one/web/")
            }
        }
        let no = try await refusal(at: server.url)
        #expect(no.error == .notJellyfin && no.status == 200 && no.url == server.url)
        #expect(
            server.requests.map(\.path)
                == ["/System/Info/Public", "/one/web/", "/one/System/Info/Public", "/two/web/"])
    }

    /// Jellyfin is there and says more than the page before it did: too old, behind a login page, or busy.
    @Test func whatJellyfinSaysThereCounts() async throws {
        let answers: [(Answer, JellyfinError)] = [
            (Self.says("public-info-old.json"), .unsupportedVersion(ServerVersion(10, 9, 11))),
            (.status("403 Forbidden"), .server(status: 403)),
            (.status("503 Service Unavailable"), .server(status: 503)),
        ]
        for (answer, error) in answers {
            let server = try await jellyfin(under: "/jellyfin", info: answer)
            let no = try await refusal(at: server.url)
            #expect(no.error == error && no.url.absoluteString == "\(server.url)/jellyfin")
        }
    }

    /// Somebody signed in stays at the address they have: nothing sends their sign-in elsewhere.
    @Test func aSignInIsNotMoved() async throws {
        let server = try await jellyfin(under: "/jellyfin")
        #expect(try await refusal(at: server.url, token: "T1").error == .notJellyfin)
        #expect(server.requests.map(\.path) == ["/System/Info/Public", "/jellyfin/web/"])
    }
}
