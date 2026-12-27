import Foundation
import Testing

@testable import KinofinKit

@Test func addressAddsHTTPS() throws {
    #expect(try ServerAddress(userInput: "jellyfin.example.com").baseURL.absoluteString == "https://jellyfin.example.com")
}

@Test func addressKeepsPortAndPath() throws {
    #expect(try ServerAddress(userInput: "http://media.local:8096/jf/").baseURL.absoluteString == "http://media.local:8096/jf")
}

/// Copied from the browser, the address ends in the web app's own page; a base path before it is the server's.
@Test(arguments: [
    ("http://192.168.1.20:8096/web/#/home", "http://192.168.1.20:8096"),
    ("https://jellyfin.example.com/web/index.html#/home.html", "https://jellyfin.example.com"),
    ("https://media.example.com/jellyfin/web/", "https://media.example.com/jellyfin"),
    ("https://media.example.com/web/jellyfin", "https://media.example.com/web/jellyfin"),
])
func addressDropsTheWebAppsPage(typed: String, kept: String) throws {
    #expect(try ServerAddress(userInput: typed).baseURL.absoluteString == kept)
}

/// What to ask, in order, for what was typed: a scheme or a port typed is meant, and only what was left out is guessed.
@Test(arguments: [
    ("192.168.1.20", ["https://192.168.1.20", "http://192.168.1.20:8096", "http://192.168.1.20"]),
    ("192.168.1.20:8096", ["https://192.168.1.20:8096", "http://192.168.1.20:8096"]),
    (
        "media.local/jellyfin",
        ["https://media.local/jellyfin", "http://media.local:8096/jellyfin", "http://media.local/jellyfin"]
    ),
    ("http://192.168.1.20", ["http://192.168.1.20", "http://192.168.1.20:8096"]),
    ("http://192.168.1.20:8080", ["http://192.168.1.20:8080"]),
    ("https://192.168.1.20", ["https://192.168.1.20"]),
    // Never plain http by itself where it would cross the internet.
    ("jellyfin.example.com", ["https://jellyfin.example.com"]),
    ("nas", ["https://nas"]),
])
func addressesToTry(typed: String, expected: [String]) throws {
    #expect(try ServerAddress.toTry(typed).map(\.absoluteString) == expected)
}

@Test func addressRejectsNonsense() {
    #expect(throws: JellyfinError.invalidAddress) { try ServerAddress(userInput: "ftp://x") }
}

@Test func versionParses() {
    #expect(ServerVersion(parsing: "12.4.0") == ServerVersion(12, 4, 0))
    #expect(ServerVersion(parsing: "10.10.0") == .floor)
    #expect(ServerVersion(parsing: "10.9.11")! < .floor)
    #expect(ServerVersion(parsing: "nonsense") == nil)
}

@Test func untrustedCertificateMaps() {
    #expect(URLSessionTransport.error(for: URLError(.serverCertificateUntrusted)) == .untrustedCertificate)
    #expect(URLSessionTransport.error(for: URLError(.cannotConnectToHost)) == .unreachable)
}

@Test func temporaryHTTPStatus() {
    #expect([408, 429, 500, 503, 600].allSatisfy(HTTPStatus.isTemporary))
    #expect([200, 404, 407, 409, 428, 430, 499].allSatisfy { !HTTPStatus.isTemporary($0) })
}
