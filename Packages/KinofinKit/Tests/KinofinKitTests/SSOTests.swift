import KinofinKit
import Testing

private let disclaimer = #"<form action="https://jellyfin.example.com/sso/OID/start/pocketid"><button class="raised block emby-button">Sign in with Pocket ID</button></form>"#

/// The login page's link to the SSO plugin names the button; only its path is kept, never its host.
@Test func findsProvider() {
    let link = #"<a href="https://other.example.com/sso/OID/start/pocketid" class="raised">Sign in with Pocket ID</a>"#
    let found = SSO.provider(fromDisclaimer: link)
    #expect(found?.label == "Pocket ID" && found?.path == "/sso/OID/start/pocketid")
    #expect(SSO.provider(fromDisclaimer: disclaimer)?.label == "Pocket ID")
    #expect(SSO.provider(fromDisclaimer: #"<a href="/sso/OID/start/authentik">Authentik</a>"#)?.label == "Authentik")
    #expect(SSO.provider(fromDisclaimer: #"<a href="/sso/OID/p/kc">Log in</a>"#)?.path == "/sso/OID/p/kc")
}

/// No plugin link, no button; nor a link to anywhere else.
@Test func noLinkNoButton() {
    #expect(SSO.provider(fromDisclaimer: "Welcome to the family server.") == nil)
    #expect(SSO.provider(fromDisclaimer: #"<a href="https://example.com/login">Sign in with Pocket ID</a>"#) == nil)
    #expect(SSO.provider(fromDisclaimer: #"<a href="/sso/OID/start/x%22onclick">Bad</a>"#) == nil)
}

/// The newer plugin (aussierk/jellyfin-plugin-oidc) writes its own button, in its own capitals. The Quick Connect link
/// it adds after that is not a provider.
@Test func findsTheOIDCPluginsButton() {
    let page = #"""
        <a class="raised button-submit block emby-button oidc-sso-btn" target="_self" data-provider="pocketid" href="/sso/OIDC/Start/pocketid"><span>Pocket ID</span></a>
        <a class="fieldDescription oidc-sso-qc-link" target="_self" href="/sso/OIDC/QuickConnect/pocketid">Sign in a device with Pocket ID (Quick Connect)</a>
        """#
    let found = SSO.provider(fromDisclaimer: page)
    #expect(found?.label == "Pocket ID" && found?.path == "/sso/OIDC/Start/pocketid")
}

/// Only jellyfin-plugin-sso, with OpenID, hands an app a session of its own.
@Test(arguments: [
    ("/sso/OID/start/pocketid", true), ("/sso/OID/p/kc", true), ("/sso/SAML/start/corp", false),
    ("/sso/OIDC/Start/pocketid", false),
])
func knowsWhichPluginSignsInApps(path: String, direct: Bool) {
    #expect(SSO.signsInApps(path: path) == direct)
}
