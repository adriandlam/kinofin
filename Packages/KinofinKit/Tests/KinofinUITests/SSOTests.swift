import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Synchronization
import SwiftUI
import Testing

@testable import KinofinUI

private let disclaimer = #"<form action="https://jellyfin.example.com/sso/OID/start/pocketid"><button class="raised block emby-button">Sign in with Pocket ID</button></form>"#

private func routes(disclaimer: String?) -> [String: (Int, Data)] {
    var routes = standardRoutes
    routes["/Branding/Configuration"] = (200, try! JSONSerialization.data(withJSONObject: ["LoginDisclaimer": disclaimer ?? ""]))
    routes["/QuickConnect/Initiate"] = (200, Fixture.data("quickconnect-initiate.json"))
    routes["/QuickConnect/Connect"] = (200, Fixture.data("quickconnect-state.json"))
    return routes
}

/// Stands in for the system's sign-in window, which the Quick Connect step opens as soon as it shows.
@MainActor private final class NoSignInPage: SignInPage {
    private(set) var isOpen = true
    func close() { isOpen = false }
}

/// The username step with its SSO line, and the Quick Connect step reached through it.
@MainActor @Test func ssoStepsRender() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    var routes = routes(disclaimer: disclaimer)
    // The plugin answers with a page of its own, so the sign-in goes on through Quick Connect; the code isn't approved
    // yet.
    routes["/sso/OID/start/pocketid"] = (200, Data())
    routes["/QuickConnect/Connect"] = (200, Fixture.data("quickconnect-initiate.json"))
    let app = makeApp(server(routes), folder: folder)
    await app.start()
    let model = try #require(app.firstRun)
    model.go(to: .enterAddress)
    model.address = "jellyfin.example.com"
    await model.next()
    let size = CGSize(width: 1440, height: 900)
    func view() -> some View {
        FirstRunView(model: model).frame(width: 1440, height: 900).environment(\.colorScheme, .dark).transaction { $0.animation = nil }
    }
    var rep = try await renderWindow(view(), size: size, name: "sso-username", appearance: .darkAqua)
    #expect(hasContent(rep))
    model.openSignInPage = { _ in NoSignInPage() }
    await model.signInWithSSO()
    rep = try await renderWindow(view(), size: size, name: "sso-quickconnect", appearance: .darkAqua)
    #expect(hasContent(rep))
}
