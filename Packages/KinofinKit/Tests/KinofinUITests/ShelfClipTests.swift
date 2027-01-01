import AppKit
import KinofinKit
import KinofinTestSupport
import SwiftUI
import Testing

@testable import KinofinUI

/// A row scrolled along must not show its tiles under the sidebar: here a red strip stands where the sidebar is, and
/// a Home shelf scrolled to its end sits beside it (2026-12-01).
@MainActor @Test func rowsStopAtTheirEdge() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    let items = try #require(library.home?.continueWatching)
    // The sidebar floats over the detail column: to the page it's a safe area, which a scroll view reaches under.
    let view = ZStack(alignment: .leading) {
        // Pure red: the system red is lighter in dark mode.
        Color(red: 1, green: 0, blue: 0).frame(width: 120)
        Shelf(title: "Continue Watching", items: items + items + items) { StillTile(item: $0) }
            .defaultScrollAnchor(.trailing)
            .safeAreaPadding(.leading, 120)
    }
    .environment(library)
    .environment(\.images, library.images)
    .frame(width: 820, height: 320)
    let rep = try await renderWindow(view, size: CGSize(width: 820, height: 320), name: "row-edge", appearance: .darkAqua)
    let scale = CGFloat(rep.pixelsWide) / 820
    var covered = 0
    for y in stride(from: Int(60 * scale), to: Int(260 * scale), by: 6) {
        for x in stride(from: Int(10 * scale), to: Int(115 * scale), by: 6) {
            if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), !(c.redComponent > 0.9 && c.greenComponent < 0.1) { covered += 1 }
        }
    }
    #expect(covered == 0, "\(covered) samples of the strip covered")
}

/// At the end of a row there's nothing further: no Next arrow (2026-12-01). It showed because the row's end was
/// counted 200 pt past where scrolling stops.
@MainActor @Test func lastPageHasNoNextArrow() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    let items = try #require(library.home?.continueWatching)
    let view = ZStack(alignment: .leading) {
        Color(red: 1, green: 0, blue: 0).frame(width: 120)
        Shelf(title: "Continue Watching", items: items + items + items) { StillTile(item: $0) }
            .defaultScrollAnchor(.trailing)
            .safeAreaPadding(.leading, 120)
    }
    .environment(library)
    .environment(\.images, library.images)
    .frame(width: 820, height: 320)
    let rep = try await renderWindow(view, size: CGSize(width: 820, height: 320), name: "row-end", appearance: .darkAqua)
    let scale = CGFloat(rep.pixelsWide) / 820
    var white = 0
    for y in stride(from: Int(40 * scale), to: Int(280 * scale), by: 2) {
        for x in stride(from: Int(778 * scale), to: Int(816 * scale), by: 2) {
            if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.redComponent > 0.9, c.greenComponent > 0.9,
                c.blueComponent > 0.9
            {
                white += 1
            }
        }
    }
    #expect(white == 0, "\(white) white samples where the Next arrow sits")
}

@MainActor @Observable final class RowTitles {
    var items = (0..<20).map { title("Title \($0)") }

    static func title(_ name: String) -> MergedItem {
        let item = BaseItem(id: name, name: name, serverID: "s1", type: .movie)
        return MergedItem(id: name, copies: [ItemCopy(serverID: "s1", item: item)])
    }
}

private struct TitlesRow: View {
    let titles: RowTitles
    var body: some View { Shelf(title: "Recently Added Movies", items: titles.items) { PosterTile(item: $0) } }
}

/// A row stays where it was scrolled to, and what was added since came in out of sight, to its left: a new first title
/// brings it back. Any other change leaves it.
@MainActor @Test func aNewFirstTitleBringsTheRowBack() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    let titles = RowTitles()
    let size = CGSize(width: 820, height: 320)
    // Without motion: a window on no screen has nothing to drive an animation, and the row stood still.
    let window = farWindow(
        TitlesRow(titles: titles).environment(library).environment(\.images, library.images)
            .environment(\._accessibilityReduceMotion, true).frame(width: size.width, height: size.height), size: size)
    defer { window.orderOut(nil) }
    let root = try #require(window.contentView)
    func row() -> NSScrollView? { descendants(of: root).lazy.compactMap { $0 as? NSScrollView }.first }
    await waitUntil { row()?.documentView.map { $0.frame.width > 2_000 } == true }
    let scroll = try #require(row()).contentView
    let start = scroll.bounds.origin.x
    scroll.scroll(to: NSPoint(x: start + 656, y: scroll.bounds.origin.y))
    titles.items.removeLast()
    try await Task.sleep(for: .milliseconds(500))
    #expect(scroll.bounds.origin.x == start + 656)
    titles.items.insert(RowTitles.title("New"), at: 0)
    await waitUntil { scroll.bounds.origin.x == start }
    #expect(scroll.bounds.origin.x == start)
}
