import AppKit
import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import SwiftUI
import Testing

@testable import KinofinUI

private let bristol = DiscoveredServer(id: "s1", name: "Bristol", address: URL(string: "https://listed.example.org")!)
private let size = CGSize(width: 960, height: 600)

/// Choose a Server on the Mac, in first run's window and in the Add Server sheet.
@MainActor @Suite struct FirstRunServerListMacTests {
    /// The search asks once and then waits for as long as it may.
    private func chooseServer(
        _ transport: any HTTPTransport = server(standardRoutes), asked: Locked<Int> = Locked(0),
        ended: Locked<Int> = Locked(0)
    ) throws -> FirstRunModel {
        FirstRunModel(
            start: .chooseServer, identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"), transport: transport,
            prefs: Preferences(defaults: try #require(testDefaults(suiteName: "server-list-mac-\(UUID().uuidString)"))),
            discover: { _, _ in
                asked.value += 1
                try? await Task.sleep(for: .seconds(600))
                ended.value += 1
                return []
            }, sleep: { _ in await Task.yield() }, signedIn: { _, _ in }, finish: {},
            openSignInPage: { SystemSignInPage($0) })
    }

    /// With another app in front, nobody on the network is asked anything: the question under way ends, and the next
    /// waits until Kinofin is back. The tests' own process is never the one in front.
    @Test(arguments: [false, true]) func theSearchStopsWhileAnotherAppIsInFront(inASheet: Bool) async throws {
        let (asked, ended) = (Locked(0), Locked(0))
        let model = try chooseServer(asked: asked, ended: ended)
        let notices = NotificationCenter()
        let (host, window) = offscreen(
            FirstRunView(model: model, cancel: inASheet ? {} : nil, notices: notices), size: size)
        _ = window
        host.layoutSubtreeIfNeeded()
        for round in 1...2 {
            notices.post(name: NSApplication.didBecomeActiveNotification, object: nil)
            await waitUntil { asked.value == round }
            notices.post(name: NSApplication.didResignActiveNotification, object: nil)
            await waitUntil { ended.value == round }
        }
        #expect(asked.value == 2 && model.step == .chooseServer)
    }

    /// A server behind a login page opens the address page with the form for headers under it. The cursor stays out of
    /// the address then: the lines copied for the form would take its place, and the form would go.
    @Test(arguments: [false, true]) func theCursorStaysOutOfTheAddressAboveTheHeadersForm(inASheet: Bool) async throws {
        let model = try chooseServer(FakeTransport { _ in (302, Data()) })
        let window = farWindow(
            FirstRunView(model: model, cancel: inASheet ? {} : nil).frame(width: size.width, height: size.height),
            size: size)
        defer { window.orderOut(nil) }
        func address() -> NSTextField? {
            descendants(of: window.contentView!).lazy.compactMap { $0 as? NSTextField }.first(where: \.isEditable)
        }
        // Each time a field gets the keys: in a window that isn't really in front it can lose them again at once.
        var typing = 0
        let watch = window.observe(\.firstResponder) { window, _ in
            MainActor.assumeIsolated { if window.firstResponder is NSText { typing += 1 } }
        }
        defer { watch.invalidate() }
        // By itself, that page has the cursor in its one field.
        model.go(to: .enterAddress)
        await waitUntil { typing > 0 }
        model.back()
        await waitUntil { address() == nil }

        typing = 0
        model.selectedServer = bristol
        await model.next()
        try #require(model.step == .enterAddress && model.needsHeaders)
        await waitUntil { address()?.stringValue == bristol.address.absoluteString }
        // Longer than the page takes to come in.
        try await Task.sleep(for: .milliseconds(600))
        #expect(typing == 0)
    }
}
