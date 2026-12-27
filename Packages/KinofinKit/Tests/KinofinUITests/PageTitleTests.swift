import AppKit
import KinofinKit
import KinofinTestSupport
import SwiftUI
import Testing

@testable import KinofinUI

/// A page's tabs and sort are on its title line, not in the toolbar (owner, 2026-12-05: "think the tabs for each
/// section should be aligned on the same line as the title of the section"): Movies and Explore’s Library keep
/// their controls on the title line. Discover offers Requests in the toolbar (owner, 2026-12-14).
@MainActor @Test func theToolbarCarriesNoPageControls() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    await library.useSeerr(SeerrClient(
        baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("K"), transport: FakeTransport { _ in (404, Data()) }))
    let window = farWindow(RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900))
    defer { window.orderOut(nil) }
    func items() -> [String] { window.toolbar?.items.map(\.itemIdentifier.rawValue) ?? [] }
    await waitUntil { items().contains("com.apple.SwiftUI.search") }
    let home = items()
    for page in [SidebarItem.movies, .explore] {
        library.sidebar = page
        try await Task.sleep(for: .milliseconds(800))
        #expect(items() == home && window.toolbar?.centeredItemIdentifiers.isEmpty == true, "\(page): \(items())")
    }
    library.explore.mode = .discover
    await waitUntil { window.toolbar?.items.contains { $0.label == "Requests" } == true }
    #expect(window.toolbar?.items.contains { $0.label == "Requests" } == true)

}

/// Each page's title line, in both appearances: the title leading, its controls trailing at the page's 40 pt edge and
/// centred on the title.
@MainActor @Test func pageTitleLinesRender() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    await library.useSeerr(SeerrClient(
        baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("K"), transport: FakeTransport { _ in (404, Data()) }))
    let pages: [(String, AnyView)] = [
        ("movies", AnyView(LibraryGridView(model: library.grid(.movies)))),
        ("explore", AnyView(ExploreView(model: library.explore))),
        ("requests", AnyView(RequestsView(model: library.seerr))),
    ]
    let size = CGSize(width: 1000, height: 160)
    for (name, page) in pages {
        let view = page.environment(library).environment(\.images, library.images).frame(width: size.width, height: size.height)
        _ = try await renderWindow(view, size: size, name: "title-\(name)-light", appearance: .aqua)
        let dark = try await renderWindow(view, size: size, name: "title-\(name)-dark", appearance: .darkAqua)
        // The title bar and the title line: below them, a page's first row or message.
        let controls = litBox(dark, in: CGRect(x: size.width / 2, y: 0, width: size.width / 2, height: 90))
        let title = litBox(dark, in: CGRect(x: 30, y: controls.minY - 24, width: 300, height: controls.height + 48))
        #expect(
            abs(controls.midY - title.midY) < 8 && (0..<30).contains(size.width - 40 - controls.maxX),
            "\(name): title \(title), controls \(controls)")
    }
}

/// Movies, TV Shows, Collections and Favorites share one grid view: the chosen tab is the page's own, as its title is,
/// and never glides from Movies' Unwatched to TV Shows' All on the way to the next page.
@MainActor @Test func theChosenTabDoesNotGlideBetweenPages() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    // Kept in a defaults of its own: a grid's filter is remembered now, and the shared one outlives the test.
    let suite = "tabs-\(UUID().uuidString)"
    library.remembers = Preferences(defaults: try #require(testDefaults(suiteName: suite)))
    library.grid(.movies).choice.filter = .unwatched
    library.sidebar = .movies
    let window = farWindow(RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900))
    defer { window.orderOut(nil) }
    // Along the chosen capsule's top, above its label: the toolbar, 4 pt of page, then 8 pt down the title line, and 2 more.
    func capsuleLeft() -> CGFloat? {
        guard let view = window.contentView?.superview, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { return nil }
        view.layoutSubtreeIfNeeded()
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        for x in Int(900 * scale)..<Int(1440 * scale) {
            if let c = rep.colorAt(x: x, y: Int(74 * scale))?.usingColorSpace(.sRGB), c.brightnessComponent > 0.1 {
                return CGFloat(x) / scale
            }
        }
        return nil
    }
    await waitUntil { library.grid(.movies).loaded }
    // Still: the same twice running.
    var rest: CGFloat?
    while true {
        try await Task.sleep(for: .milliseconds(300))
        let now = capsuleLeft()
        if now == rest { break }
        rest = now
    }
    let unwatched = try #require(rest)
    library.sidebar = .shows
    // The first frame that moved it.
    var during = unwatched
    for _ in 0..<40 where during == unwatched {
        try await Task.sleep(for: .milliseconds(5))
        during = capsuleLeft() ?? unwatched
    }
    try await Task.sleep(for: .milliseconds(800))
    let all = try #require(capsuleLeft())
    #expect(all < unwatched - 20)
    #expect(!(all + 3..<unwatched - 3).contains(during), "between pages the capsule was at \(during), from \(unwatched) to \(all)")
}
