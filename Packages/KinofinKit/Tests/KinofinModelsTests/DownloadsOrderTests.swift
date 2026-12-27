import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

@MainActor @Suite struct DownloadsOrderTests {
    /// Each item, by id: its kind, and when it was last watched.
    private let items: [String: BaseItem] = {
        func item(_ id: String, _ name: String, type: String = "Movie", series: String? = nil, watched: TimeInterval? = nil) -> BaseItem {
            var item = BaseItem(id: id, name: name, serverID: "s", type: ItemKind(rawValue: type))
            item.seriesID = series; item.seriesName = series.map { _ in name }
            item.userData = UserData(lastPlayedDate: watched.map(Date.init(timeIntervalSince1970:)))
            return item
        }
        return Dictionary(uniqueKeysWithValues: [
            item("voyage", "The Long Voyage", watched: 300), item("signal", "Signal Hill"), item("low", "Low Tide", watched: 100),
            item("e1", "Harbour Lights", type: "Episode", series: "harbour", watched: 200), item("e2", "Harbour Lights", type: "Episode", series: "harbour"),
        ].map { ($0.id, $0) })
    }()

    private func download(_ id: String, total: Int64, added: TimeInterval, done: Bool = true) -> Download {
        let manifest = DownloadManifest(itemID: id, serverID: "s", sourceID: id, container: "mp4", total: total,
            seriesID: items[id]?.seriesID, addedAt: Date(timeIntervalSince1970: added))
        return Download(manifest: manifest, bytes: done ? total : total / 2, state: done ? .done : .downloading)
    }

    /// Low Tide is still coming in; the rest are here.
    private var groups: [DownloadGroup] {
        DownloadGroup.groups([download("voyage", total: 9_000, added: 10), download("signal", total: 4_000, added: 30),
            download("low", total: 1_000, added: 5, done: false), download("e1", total: 1_500, added: 20), download("e2", total: 1_500, added: 40)],
            item: { self.items[$0.manifest.itemID] }, coming: true)
    }

    private func titles(_ sort: DownloadsSort, filter: DownloadsFilter = .all) -> [String] {
        DownloadsOrder.arranged(groups, filter: filter, sort: sort, item: { self.items[$0.manifest.itemID] }).map(\.title)
    }

    @Test func whatsComingStaysOnTopWhateverTheSort() {
        for sort in DownloadsSort.allCases { #expect(titles(sort).first == "Low Tide") }
    }

    @Test func eachSortOrdersTheRest() {
        // A show sorts by its newest episode, its whole size, its last watched.
        #expect(titles(.downloaded) == ["Low Tide", "Harbour Lights", "Signal Hill", "The Long Voyage"])
        #expect(titles(.title) == ["Low Tide", "Harbour Lights", "The Long Voyage", "Signal Hill"])
        #expect(titles(.size) == ["Low Tide", "The Long Voyage", "Signal Hill", "Harbour Lights"])
        #expect(titles(.watched) == ["Low Tide", "The Long Voyage", "Harbour Lights", "Signal Hill"])
    }

    @Test func theFilterKeepsOneKind() {
        #expect(DownloadsOrder.offersFilter(groups))
        #expect(titles(.downloaded, filter: .movies) == ["Low Tide", "Signal Hill", "The Long Voyage"])
        #expect(titles(.downloaded, filter: .shows) == ["Harbour Lights"])
    }

    @Test func withOneKindThereIsNoFilterAndAKeptOneShowsEverything() {
        let movies = groups.filter { !$0.isShow }
        #expect(!DownloadsOrder.offersFilter(movies))
        #expect(DownloadsOrder.arranged(movies, filter: .shows, sort: .title, item: { self.items[$0.manifest.itemID] }).count == movies.count)
    }

    @Test func theChoicesAreKeptOnThisDevice() {
        let name = "downloads-order-\(UUID().uuidString)"
        let defaults = testDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let store = DownloadStore(root: FileManager.default.temporaryDirectory.appending(path: "kinofin-downloads-order-\(UUID())"), freeSpace: { 0 })
        let first = TouchDownloads(store: store, defaults: defaults, configuration: .ephemeral)
        #expect(first.listFilter == .all && first.listSort == .downloaded)
        first.listFilter = .shows; first.listSort = .size
        let again = TouchDownloads(store: store, defaults: defaults, configuration: .ephemeral)
        #expect(again.listFilter == .shows && again.listSort == .size)
    }
}
