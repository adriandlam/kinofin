// Adapted from Loupe, the maintainer's own earlier app.
import Foundation

public struct ServerVersion: Sendable, Hashable, Comparable, Codable, CustomStringConvertible {
    public let major: Int, minor: Int, patch: Int
    public init(_ major: Int, _ minor: Int, _ patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    /// "12.4.0", or "12.4.0.0" as some builds report it. Anything else is not a version.
    public init?(parsing text: String) {
        let parts = text.split(separator: ".").map { Int($0) }
        guard parts.count >= 3, let a = parts[0], let b = parts[1], let c = parts[2] else { return nil }
        self.init(a, b, c)
    }

    // First release with MediaSegments. App endpoints checked against the OpenAPI specs for
    // 10.10.7, 10.11.0, 10.11.11 and 12.0.
    public static let floor = ServerVersion(10, 10, 0)
    public static func < (a: ServerVersion, b: ServerVersion) -> Bool {
        (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch)
    }
    public var description: String { "\(major).\(minor).\(patch)" }
}

public struct ServerAddress: Sendable, Hashable, Codable {
    static func host(_ url: URL) -> String? {
        url.host(percentEncoded: false)?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    }

    /// True for an address that answers only on the network it was found on: a private or link-local IP, a ".local"
    /// name, or a bare host name. A tailnet address (100.64.0.0/10) and a public name work away from home.
    public static func isLocalNetwork(_ url: URL) -> Bool {
        guard let host = host(url) else { return false }
        if host.hasSuffix(".local") || host == "localhost" { return true }
        if host.contains(":") { return host.hasPrefix("fe80:") || host.hasPrefix("fc") || host.hasPrefix("fd") }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4 {
            switch (parts[0], parts[1]) {
            case (10, _), (192, 168), (169, 254), (127, _): return true
            case (172, 16...31): return true
            default: return false
            }
        }
        return !host.contains(".")
    }

    /// An address of Tailscale's: 100.64.0.0/10, fd7a:115c:a1e0::/48, or a "*.ts.net" name.
    static func isTailscale(_ url: URL) -> Bool {
        guard let host = host(url) else { return false }
        if host.hasSuffix(".ts.net") || host.hasPrefix("fd7a:115c:a1e0:") { return true }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        return parts.count == 4 && parts[0] == 100 && (64...127).contains(parts[1])
    }

    /// An address where plain http doesn't cross the internet: a private IP or ".local" name on this network, or the
    /// tailnet, whose traffic WireGuard already encrypts. Not a dotless name: a network's search domain can send it
    /// anywhere. Only these get http tried when https doesn't connect.
    public static func allowsPlainHTTP(_ url: URL) -> Bool {
        guard let host = host(url), host.contains(".") || host.contains(":") else { return false }
        return isLocalNetwork(url) || isTailscale(url)
    }

    /// The addresses to ask, in order, for the one typed. A scheme or a port typed is meant; only what was left out is
    /// guessed: https first, then http where `allowsPlainHTTP` lets it, on Jellyfin's port before the web's, as a
    /// firewall that drops what it doesn't know holds each wrong port for the whole timeout. `usualPort`: another app's.
    public static func toTry(_ userInput: String, usualPort: Int = 8096) throws -> [URL] {
        let typed = try ServerAddress(userInput: userInput).baseURL
        func plain(_ port: Int?) -> URL? {
            var c = URLComponents(url: typed, resolvingAgainstBaseURL: false)
            c?.scheme = "http"
            c?.port = port
            return c?.url
        }
        var guesses: [URL?] = []
        if typed.scheme == "http" {
            if typed.port == nil { guesses = [plain(usualPort)] }
        } else if !userInput.contains("://"), allowsPlainHTTP(typed) {
            guesses = typed.port == nil ? [plain(usualPort), plain(nil)] : [plain(typed.port)]
        }
        return [typed] + guesses.compactMap { $0 }
    }

    /// How much longer one of `toTry` may take than those after it and still be the one: the sign-in goes there next. A
    /// firewall that drops https holds up a typed address for this long, once.
    public static let patience: Duration = .seconds(3)

    /// What gives a server away in a line of text: its host, and each part of its path, which can be a tunnel's secret.
    /// As a URL spells them, and as a person does: "zürich" is asked for as "xn--zrich-kva".
    public static func names(in url: URL) -> [String] {
        let address = URLComponents(url: url, resolvingAgainstBaseURL: false)
        return [address?.encodedHost, address?.host].compactMap {
            $0?.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        } + [url.path(), url.path(percentEncoded: false)].flatMap { $0.split(separator: "/").map(String.init) }
    }

    /// Scheme http or https, no trailing slash, path prefix kept.
    public let baseURL: URL

    public init(userInput: String) throws {
        var text = userInput.trimmingCharacters(in: .whitespacesAndNewlines)
        // "nas.local:8096" is a host and a port, so a scheme counts only when "://" is typed.
        if !text.contains("://") { text = "https://" + text }
        guard var c = URLComponents(string: text),
            let scheme = c.scheme?.lowercased(), scheme == "http" || scheme == "https",
            let host = c.host, !host.isEmpty
        else { throw JellyfinError.invalidAddress }
        c.scheme = scheme
        c.user = nil
        c.password = nil
        c.query = nil
        c.fragment = nil
        var path = c.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        // Copied from the browser, the address ends in the web app's own page: the server is what comes before it.
        for page in ["/web/index.html", "/web"] where path.hasSuffix(page) { path.removeLast(page.count) }
        c.percentEncodedPath = path
        guard let url = c.url else { throw JellyfinError.invalidAddress }
        baseURL = url
    }
}
