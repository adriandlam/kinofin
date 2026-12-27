import Foundation

/// The Jellyfin SSO plugins, as a server's login page offers them: its `LoginDisclaimer` links the plugin's start page.
public enum SSO {
    /// Whether the plugin at this path can hand an app a session of its own: jellyfin-plugin-sso, with OpenID.
    public static func signsInApps(path: String) -> Bool { path.lowercased().hasPrefix("/sso/oid/") }

    /// The provider a login page links to: the button's label ("Pocket ID" from "Sign in with Pocket ID") and the
    /// start page's path on the server. The link's host is dropped: the page always opens on the chosen server.
    public static func provider(fromDisclaimer html: String) -> (label: String, path: String)? {
        let pattern = #/(?:href|action)\s*=\s*["'][^"']*?(?<path>/sso/(?:OID|OIDC|SAML)/(?:start|p)/(?<name>[A-Za-z0-9._~-]+))["']/#
            .ignoresCase()
        guard let match = html.firstMatch(of: pattern) else { return nil }
        // The link's text: everything up to the end of its link or form, tags stripped.
        var rest = String(html[match.range.upperBound...])
        if let close = rest.firstIndex(of: ">") { rest = String(rest[rest.index(after: close)...]) }
        if let end = rest.range(of: #"</a>|</form>"#, options: [.regularExpression, .caseInsensitive]) {
            rest = String(rest[..<end.lowerBound])
        }
        var text = rest.replacing(#/<[^>]*>/#, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["sign in with ", "log in with ", "login with "] where text.lowercased().hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
        }
        return (text.isEmpty ? String(match.output.name) : text, String(match.output.path))
    }
}

extension JellyfinClient {
    /// The login page's disclaimer, where the SSO plugin's link lives.
    public func loginDisclaimer() async throws -> String? {
        struct Branding: Decodable {
            let loginDisclaimer: String?
            enum CodingKeys: String, CodingKey { case loginDisclaimer = "LoginDisclaimer" }
        }
        let branding: Branding = try await send("GET", "/Branding/Configuration")
        return branding.loginDisclaimer
    }
}
