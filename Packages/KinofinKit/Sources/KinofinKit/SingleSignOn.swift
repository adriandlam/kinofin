import Foundation

/// Signing in through the server's SSO plugin (jellyfin-plugin-sso, OpenID): the person signs in on their provider's
/// page; meanwhile the app keeps offering the server the sign-in's state, which the server trades once, after the
/// sign-in, for a token of the app's own. The plugin's own page claims it too, once it has loaded the web app, so the
/// app has to ask often enough to get there first.
public enum SingleSignOn {
    public struct Start: Sendable, Equatable {
        /// The provider's sign-in page.
        public let page: URL
        public let state: String
    }
}

extension JellyfinClient {
    /// Asks the server to begin a sign-in, at the address its login page gives: the answer is a redirect to the
    /// provider, carrying the state. Read, never followed (the transport stays on the server's own origin). nil when
    /// only a browser can go through with it: the server handed the request to the provider itself, so the redirect
    /// carries a ticket and no state (RFC 9126: Pocket ID, Keycloak, Authelia); or it ties the sign-in to the browser
    /// that starts it, with a cookie or a page of its own (newer forks of the plugin).
    public func startSingleSignOn(path: String) async throws -> SingleSignOn.Start? {
        let (_, response) = try await transport.send(try request("GET", path))
        guard response.statusCode < 400 else { throw JellyfinError.server(status: response.statusCode) }
        guard let location = response.value(forHTTPHeaderField: "Location"),
            let page = URL(string: location), page.scheme == "https" || page.scheme == "http",
            let state = URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "state" })?.value,
            // The forks' cookies are sso-state-… and jf_sso_…; one from a proxy in front says nothing about the
            // sign-in, whatever letters its value or domain has.
            response.value(forHTTPHeaderField: "Set-Cookie")?.contains(/(^|, ?)[^=;, ]*sso[^=;, ]*=/.ignoresCase()) != true
        else { return nil }
        return SingleSignOn.Start(page: page, state: state)
    }

    /// This Mac's session once the person has signed in; nil while the server still refuses the state, or a check is
    /// lost: they may be in an authenticator app, with this one paused.
    public func claimSingleSignOn(provider: String, state: String) async throws -> Session? {
        let body = [
            "DeviceID": identity.deviceID, "DeviceName": identity.deviceName, "AppName": KinofinInfo.clientName,
            "AppVersion": KinofinInfo.version, "Data": state,
        ]
        do {
            let result: AuthenticationResult = try await send("POST", "/sso/OID/Auth/\(segment(provider))", body: body)
            return result.session
        } catch is JellyfinError {
            return nil
        }
    }

    /// Whether the server has let go of a sign-in Kinofin never got to claim: the plugin's own page claimed it first,
    /// so the browser is signed in and Kinofin isn't, or it was over a minute old when somebody else started theirs.
    /// The plugin's return address, asked without the provider's answer, only says whether it still knows the state.
    public func singleSignOnIsSpent(provider: String, state: String) async -> Bool {
        let query = [URLQueryItem(name: "state", value: state)]
        guard let question = try? request("GET", "/sso/OID/redirect/\(segment(provider))", query: query),
            let (answer, _) = try? await transport.send(question)
        else { return false }
        return String(decoding: answer, as: UTF8.self).contains("Invalid or expired state")
    }
}
