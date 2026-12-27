import AppKit
import KinofinKit
import KinofinTestSupport
import SwiftUI
import Testing

@testable import KinofinUI

/// Dragging the last of four rows (36 pt apart) up: it stays in its group, giving a little past the ends, takes a
/// neighbour's place past half of it, and the rows it passed move down one; dragging down moves them up.
@MainActor @Test func aDraggedRowStaysInItsGroupAndPushesItsNeighbours() {
    let (h, origin) = (CGFloat(36), 3)
    let offset = { (dy: CGFloat) in Motion.reorderOffset(dy, min: -3 * h, max: 0, height: h) }
    #expect(offset(-50) == -50)
    #expect(offset(30) == 5 && offset(1_000) == h / 3)  // a sixth of the pull, at most a third of a row
    #expect(offset(-3 * h - 60) == -3 * h - 10)
    #expect(Motion.reorderTarget(origin: origin, offset: -17, height: h, count: 4) == 3)
    #expect(Motion.reorderTarget(origin: origin, offset: -19, height: h, count: 4) == 2)
    #expect(Motion.reorderTarget(origin: origin, offset: -500, height: h, count: 4) == 0)
    #expect((0..<4).map { Motion.reorderShift(place: $0, origin: origin, target: 1, height: h) } == [0, h, h, 0])
    #expect((0..<4).map { Motion.reorderShift(place: $0, origin: 0, target: 2, height: h) } == [0, -h, -h, 0])
}

/// The pointer on the real sidebar: rows of both groups move within them, Escape puts one back, the fixed rows are the
/// list's own, and a press on the row already chosen leads back to its page.
@MainActor @Test func theSidebarsRowsAreDraggedIntoOrder() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    library.remembers = Preferences(defaults: try #require(testDefaults(suiteName: "reorder-\(UUID().uuidString)")))
    let window = farWindow(LibraryView(app: app, library: library), size: CGSize(width: 1200, height: 700))
    defer { window.orderOut(nil) }
    func all<V: NSView>(_ view: NSView) -> [V] { ((view as? V).map { [$0] } ?? []) + view.subviews.flatMap { all($0) } }
    var found: (NSOutlineView, SidebarSelectionMotion)?
    await waitUntil {
        guard let root = window.contentView?.superview else { return false }
        root.layoutSubtreeIfNeeded()
        let lists: [NSOutlineView] = all(root)
        let motions: [SidebarSelectionMotion] = all(root)
        if let list = lists.first, let motion = motions.first { found = (list, motion) }
        return (found?.0.numberOfRows ?? 0) > 8
    }
    let (outline, motion) = try #require(found)
    try await Task.sleep(for: .milliseconds(100))
    let drag = motion.reorder
    func point(_ row: Int, _ dy: CGFloat = 0) -> NSPoint {
        let rect = outline.rect(ofRow: row)
        return outline.convert(NSPoint(x: rect.midX, y: rect.midY + dy), to: nil)
    }
    func send(_ type: NSEvent.EventType, _ at: NSPoint) throws -> Bool { drag.passes(try mouse(type, at: at, in: window)) }
    func rowsAreInPlace() -> Bool {
        (0..<outline.numberOfRows).allSatisfy {
            guard let view = outline.rowView(atRow: $0, makeIfNecessary: false) else { return true }
            return abs(view.frame.minY - outline.rect(ofRow: $0).minY) < 0.5
        }
    }

    // Home, Explore, a blank header, then Movies, TV Shows, Collections, Genres; a header; Favorites, Playlists.
    #expect(try send(.leftMouseDown, point(0)) && send(.leftMouseUp, point(0)), "Home belongs to the list")

    // A click: the row is chosen and nothing moves.
    #expect(try !send(.leftMouseDown, point(4)) && !send(.leftMouseUp, point(4)))
    await waitUntil { library.sidebar == .shows }
    #expect(library.sidebar == .shows && library.sidebarRows == [.home, .explore, .movies, .shows, .collections, .genres, .favorites, .playlists, .downloads])

    // On a title's page the lit row leads back out.
    library.open(try #require(library.home?.recentShows.first))
    await waitUntil { library.path.count == 1 }
    #expect(try !send(.leftMouseDown, point(4)) && !send(.leftMouseUp, point(4)))
    await waitUntil { library.path.isEmpty }
    #expect(library.path.isEmpty)

    // Movies to the end of its group, and no further however far the pointer goes.
    let step = outline.rect(ofRow: 4).minY - outline.rect(ofRow: 3).minY
    var (from, to) = (point(3), point(3, step * 9))
    #expect(try !send(.leftMouseDown, from) && !send(.leftMouseDragged, point(3, step)) && !send(.leftMouseDragged, to))
    let held = try #require(outline.rowView(atRow: 3, makeIfNecessary: false))
    #expect(held.frame.minY > outline.rect(ofRow: 5).minY && held.frame.minY < outline.rect(ofRow: 7).maxY)
    if let folder = ProcessInfo.processInfo.environment["KINOFIN_REORDER_SHOTS"] {
        try await Task.sleep(for: .milliseconds(400))
        let view = window.contentView!.superview!
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: "held.png"))
    }
    #expect(try !send(.leftMouseUp, to))
    let moved: [SidebarItem] = [.home, .explore, .shows, .collections, .genres, .movies, .favorites, .playlists, .downloads]
    await waitUntil { library.sidebarRows == moved }
    #expect(library.sidebarRows == moved)
    await waitUntil { rowsAreInPlace() }
    #expect(rowsAreInPlace(), "a row was left where the drag put it")
    await waitUntil { library.sidebar == .movies && outline.selectedRow == 6 }
    #expect(library.sidebar == .movies && outline.selectedRow == 6)

    // The second group moves by itself.
    (from, to) = (point(9), point(8))
    #expect(try !send(.leftMouseDown, from) && !send(.leftMouseDragged, to) && !send(.leftMouseUp, to))
    await waitUntil { library.sidebarRows.suffix(3) == [.playlists, .favorites, .downloads] }
    #expect(library.sidebarRows.suffix(3) == [.playlists, .favorites, .downloads])
    await waitUntil { rowsAreInPlace() }

    // Escape puts it back.
    let before = library.sidebarRows
    #expect(try !send(.leftMouseDown, point(3)) && !send(.leftMouseDragged, point(5)))
    let escape = try #require(
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
    #expect(!drag.passes(escape))
    #expect(try send(.leftMouseUp, point(5)))
    await waitUntil { rowsAreInPlace() }
    #expect(rowsAreInPlace() && library.sidebarRows == before)
}
