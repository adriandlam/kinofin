import AppKit
import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import SwiftUI
import Testing

@testable import KinofinUI

/// A first-run model on `step`, filled in as a person would have it there.
@MainActor func model(at step: FirstRunModel.Step, folder: URL) async throws -> FirstRunModel {
    var routes = standardRoutes
    routes["/QuickConnect/Initiate"] = (200, Fixture.data("quickconnect-initiate.json"))
    routes["/QuickConnect/Connect"] = (200, Fixture.data("quickconnect-initiate.json"))
    routes["/Users/AuthenticateByName"] = (step == .signedIn || step == .awayAddress ? 200 : 401, Fixture.data("auth.json"))
    let found = DiscoveredServer(id: "s1", name: "Example", address: URL(string: "http://192.168.1.20:8096")!)
    let app = makeApp(server(routes), discovered: [found], folder: folder)
    await app.start()
    let model = try #require(app.firstRun)
    switch step {
    case .welcome: break
    case .chooseServer:
        model.go(to: .chooseServer)
        await model.runDiscovery(rounds: 1)
        model.selectedServer = found
    case .enterAddress:
        model.go(to: .enterAddress)
        model.address = "router.example.com"
        routes["/System/Info/Public"] = nil
        let failing = makeApp(server(routes), folder: folder)
        await failing.start()
        let m = try #require(failing.firstRun)
        m.go(to: .enterAddress)
        m.address = "router.example.com"
        await m.next()
        return m
    case .username, .password:
        model.go(to: .enterAddress)
        model.address = "jellyfin.example.com"
        await model.next()
        guard step != .username else { break }
        model.username = "alex"
        await model.next()
        model.password = "wrong"
        await model.next()
        if step == .password { model.password = "" }
    case .signedIn, .awayAddress:
        // Signed in at a server found on this network, so Signed In offers an address for away from home.
        model.go(to: .chooseServer)
        await model.runDiscovery(rounds: 1)
        model.selectedServer = found
        await model.next()
        model.username = "alex"
        await model.next()
        model.password = "right"
        await model.next()
        #expect(model.needsAwayAddress)
        guard step == .awayAddress else { break }
        model.addAwayAddress()
        model.address = "jellyfin.example.com"
    case .quickConnect:
        model.go(to: .enterAddress)
        model.address = "jellyfin.example.com"
        await model.next()
        let polling = Task { await model.startQuickConnect() }
        await waitUntil { model.quickConnectCode != nil }
        polling.cancel()
    }
    #expect(model.step == step)
    return model
}

@MainActor @Test(arguments: [
    FirstRunModel.Step.welcome, .chooseServer, .enterAddress, .username, .password, .quickConnect, .signedIn, .awayAddress,
])
func firstRunStepRenders(_ step: FirstRunModel.Step) async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = try await model(at: step, folder: folder)
    // The settled step: an offscreen window can stop a fade part way.
    let view = FirstRunView(model: model).frame(width: 1440, height: 900).environment(\.colorScheme, .dark)
        .transaction { $0.animation = nil }
    try await settledCapture(view, size: CGSize(width: 1440, height: 900), name: "first-run-\(step)")
}

/// The Add Server sheet's pages, the native form the iPhone's sheet matches (2026-12-17).
@MainActor @Test(arguments: [
    FirstRunModel.Step.chooseServer, .enterAddress, .username, .quickConnect, .signedIn, .awayAddress,
])
func addServerSheetRenders(_ step: FirstRunModel.Step) async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = try await model(at: step, folder: folder)
    // A sheet draws on the window's background, which an offscreen host doesn't have.
    let view = FirstRunView(model: model, cancel: {}).background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, .dark).transaction { $0.animation = nil }
    try await settledCapture(view, size: nil, name: "add-server-\(step)")
}

/// Quick Connect's white card shows that its code is on the way, on first run's page and on the Add Server sheet: the
/// dark windows' own spinner was white on it, and the card only empty.
@MainActor @Test(arguments: [false, true]) func theWhiteCardShowsItsSpinner(sheet: Bool) async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let gate = GatedTransport(server(standardRoutes))
    gate.hold { $0.url?.path == "/QuickConnect/Initiate" }
    defer { gate.open() }
    let app = makeApp(gate, folder: folder)
    await app.start()
    let model = try #require(app.firstRun)
    model.go(to: .enterAddress)
    model.address = "jellyfin.example.com"
    await model.next()
    model.go(to: .quickConnect)
    let size = CGSize(width: 900, height: 800)
    let view = FirstRunView(model: model, cancel: sheet ? {} : nil).frame(width: size.width, height: size.height)
    let window = farWindow(view, size: size)
    defer { window.orderOut(nil) }
    // The other one stands beside "Waiting", on the page itself.
    func spinners() -> [NSAppearance.Name?] {
        descendants(of: window.contentView ?? NSView()).filter { $0 is NSProgressIndicator }
            .map { $0.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) }
    }
    await waitUntil { spinners().count == 2 }
    #expect(model.quickConnectCode == nil && spinners().count { $0 == .aqua } == 1)
}

/// A provider's sign-in that fails says why on the page its button is on: the sign-in window only closes.
@MainActor @Test func aFailedProviderSignInShowsOnItsPage() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    var routes = standardRoutes
    // No faces: the failure is the only red on the page.
    routes["/Users/Public"] = nil
    routes["/Branding/Configuration"] = (
        200,
        try JSONEncoder().encode([
            "LoginDisclaimer":
                #"<form action="https://jellyfin.example.com/sso/OID/start/pocketid"><button>Sign in with Pocket ID</button></form>"#
        ])
    )
    routes["/sso/OID/start/pocketid"] = (500, Data())
    let app = makeApp(server(routes), folder: folder)
    await app.start()
    let model = try #require(app.firstRun)
    model.go(to: .enterAddress)
    model.address = "jellyfin.example.com"
    await model.next()
    let size = CGSize(width: 520, height: 520)
    let view = FirstRunView(model: model).frame(width: size.width, height: size.height)
        .environment(\.colorScheme, .dark).transaction { $0.animation = nil }
    #expect(!hasRed(try await settledCapture(view, size: size, name: "first-run-provider")))
    await model.signInWithSSO()
    #expect(model.step == .username && model.error != nil)
    #expect(hasRed(try await settledCapture(view, size: size, name: "first-run-provider-failed")))
}

private func hasRed(_ rep: NSBitmapImageRep) -> Bool {
    // Every other pixel: a letter's stroke is wider than that.
    for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
        for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
            guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
            if c.redComponent > 0.7, c.greenComponent < 0.4, c.blueComponent < 0.4 { return true }
        }
    }
    return false
}

/// The first screen fades in, and a busy suite draws late: capture until it has content and has stopped changing.
@discardableResult
@MainActor private func settledCapture(
    _ view: some View, size: CGSize?, name: String
) async throws -> NSBitmapImageRep {
    let (host, window) = offscreen(view, size: size, appearance: .darkAqua)
    _ = window
    func capture() -> NSBitmapImageRep? {
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep
    }
    var last = capture()
    for _ in 0..<50 {
        try await Task.sleep(for: .milliseconds(100))
        let next = capture()
        defer { last = next }
        if let a = last, let b = next, a.bytesPerPlane == b.bytesPerPlane, let x = a.bitmapData, let y = b.bitmapData,
            memcmp(x, y, a.bytesPerPlane) == 0, hasContent(b)
        {
            break
        }
    }
    let rep = try #require(last)
    _ = try write(rep, name)
    #expect(hasContent(rep))
    return rep
}
