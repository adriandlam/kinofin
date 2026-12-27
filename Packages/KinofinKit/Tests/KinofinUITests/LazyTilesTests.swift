import AppKit
import KinofinKit
import KinofinTestSupport
import SwiftUI
import Testing

@testable import KinofinUI

/// A lazy grid makes the tiles on screen alone, as long as it knows that each is one view. An if/else round one takes that
/// away without a word: far down a library, each change made every tile above the window to count them.
@MainActor @Suite struct LazyTilesTests {
    struct Row: Identifiable {
        let id: Int
        var changes = 0
    }

    @Observable final class Rows {
        var all = (0..<600).map { Row(id: $0) }
        var place = ScrollPosition()
        @ObservationIgnored var made = 0

        func make() { made += 1 }
    }

    private struct Page<Tile: View>: View {
        @Bindable var rows: Rows
        let tile: (Int) -> Tile

        var body: some View {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 148))]) {
                    ForEach(rows.all) { row in
                        let _ = rows.make()
                        tile(row.id)
                    }
                }
            }
            .scrollPosition($rows.place)
            .frame(width: 640, height: 480)
        }
    }

    /// How many of 600 tiles are made when one near the end changes, the grid standing there.
    private func madeAtTheEnd(_ library: LibraryModel, of tile: @escaping (Int) -> some View) async throws -> Int {
        let rows = Rows()
        let page = Page(rows: rows, tile: tile).environment(library).environment(\.images, library.images)
        let (_, window) = offscreen(page, size: CGSize(width: 640, height: 480))
        defer { window.contentView = nil }
        func settle() async throws {
            for _ in 0..<15 {
                window.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        try await settle()
        rows.place.scrollTo(edge: .bottom)
        try await settle()
        rows.made = 0
        rows.all[598].changes += 1
        try await settle()
        return rows.made
    }

    @Test func aTileWithoutAMenuOrOfAnotherKindIsStillOneView() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (_, library) = try await signedIn(folder)
        let film = MergedItem(
            serverID: "s1", item: BaseItem(id: "film", name: "Low Tide", serverID: "s1", type: .movie))
        let inLibrary = try await madeAtTheEnd(library) { _ in
            Button {
            } label: {
                PosterTile(item: film, width: nil)
            }
            .buttonStyle(.plain).fetchedWhenPointedAt(film).modifier(ItemMenuUnlessFolder(item: film))
        }
        #expect(inLibrary > 0 && inLibrary < 100, "made \(inLibrary)")
        let onWatchlist = try await madeAtTheEnd(library) { n in
            WatchlistTile(
                entry: WatchlistEntry(
                    title: TraktTitle(kind: .movie, title: "\(n)", year: nil, ids: TraktIDs(trakt: n))))
        }
        #expect(onWatchlist > 0 && onWatchlist < 100, "made \(onWatchlist)")
    }
}
