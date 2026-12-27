#if os(iOS) && DEBUG
import Foundation
import KinofinKit
import KinofinModels
import Observation
import SwiftUI

/// The Downloads tab's page with sample downloads, for other galleries' shells (`tab-bar`).
struct DownloadsGalleryPage: View {
    @State private var model = DownloadGalleryLibrary(empty: false)
    var body: some View { PhoneDownloadsView(model: model).environment(\.images, DownloadGalleryLibrary.images) }
}

struct DownloadsGalleryView: View {
    /// `downloads-show`: Harbour Lights' episodes pushed. `downloads-edit`: Edit, two rows picked. `downloads-sorted`: by Size.
    /// `downloads-confirm-stop`: Stop's question for Low Tide.
    static let names: Set<String> = ["downloads", "downloads-empty", "downloads-show", "downloads-edit", "downloads-sorted", "downloads-progress-states", "downloads-confirm-stop", "offline-home", "offline-home-no-network", "offline-home-connecting", "state-offline"]
    let name: String
    @State private var model: DownloadGalleryLibrary
    init(name: String) {
        self.name = name
        let model = DownloadGalleryLibrary(empty: name == "state-offline" || name == "downloads-empty", progressStates: name == "downloads-progress-states")
        if name == "downloads-sorted" { model.listSort = .size }
        _model = State(initialValue: model)
    }
    var body: some View {
        // Downloads is a tab of its own: `downloads` and `downloads-empty` open on it.
        TouchShell(hasMiniPlayer: false,
            person: FirstRunPerson(id: "alex", name: "Alex"), settingsPage: AnyView(SettingsGalleryView(name: "settings", embedded: true)),
            homePage: AnyView(OfflineHomeView(model: model, serverNames: ["Bristol", "Edinburgh"], online: name != "offline-home-no-network",
                lastReached: .now - 5 * 60, connecting: name == "offline-home-connecting")),
            downloadsPage: AnyView(PhoneDownloadsView(model: model, question: stopQuestion,
                editing: name == "downloads-edit",
                picked: name == "downloads-edit" ? ["bristol/harbour", "bristol/signal"] : [],
                openShow: name == "downloads-show" ? "bristol/harbour" : nil)),
            navigation: TouchShellNavigation(tab: name.hasPrefix("downloads") ? .downloads : .home)) { EmptyView() }
        .environment(\.images, DownloadGalleryLibrary.images)
        .preferredColorScheme(.dark)
    }

    private var stopQuestion: DestructiveQuestion? {
        guard name == "downloads-confirm-stop" else { return nil }
        let groups = DownloadGroup.groups(model.visible, item: model.item, coming: true)
        let rows = DownloadsOrder.arranged(groups, filter: model.listFilter, sort: model.listSort, item: model.item)
        guard let group = rows.first(where: { $0.downloads.allSatisfy { $0.state != .done } }) else { return nil }
        return DestructiveQuestion(.stop(group.title, episodes: group.isShow ? group.downloads.count : 0)) {
            for download in group.downloads { model.remove(download.id) }
        }
    }

    static var movie: BaseItem {
        var item = BaseItem(id: "voyage", name: "The Long Voyage", serverID: "bristol", type: "Movie")
        item.productionYear = 2026
        item.runTimeTicks = 180 * 60 * PlaybackClock.tick
        item.userData = UserData(playbackPositionTicks: 7 * 60 * PlaybackClock.tick)
        item.mediaSources = [MediaSource(id: "voyage", container: "mp4", supportsDirectPlay: true, mediaStreams: [MediaStream(type: "Video", index: 0, codec: "h264", width: 1920, height: 1080)], size: 9_400_000_000, bitrate: 9_800_000)]
        return item
    }
    static func episode(_ number: Int) -> BaseItem {
        var item = BaseItem(id: "s4e\(number)", name: number == 7 ? "Don’t Do Anything Rash" : "Night Crossing", serverID: "bristol", type: "Episode")
        item.seriesID = "harbour"; item.seriesName = "Harbour Lights"; item.parentIndexNumber = 4; item.indexNumber = number
        item.runTimeTicks = 3_180 * PlaybackClock.tick
        item.userData = UserData(playbackPositionTicks: number == 7 ? 1_940 * PlaybackClock.tick : 0, played: number < 7)
        item.mediaSources = [MediaSource(id: item.id, container: "mp4", supportsDirectPlay: true, mediaStreams: [MediaStream(type: "Video", index: 0, codec: "h264", width: 1920, height: 1080)], size: 2_100_000_000)]
        return item
    }
}

@MainActor @Observable final class DownloadGalleryLibrary: DownloadListReading {
    let store: DownloadStore
    var visible: [Download] = []
    var quiet: [Download] {
        visible.map { download in
            var quiet = download
            quiet.bytes = 0
            quiet.manifest.total = 0
            quiet.manifest.receivedBytes = nil
            return quiet
        }
    }
    var finished: [Download] { visible.filter { $0.state == .done } }
    let rates: [String: Double] = ["bristol/s4e8": 6_250_000, "bristol/TheCrossing": 8_000_000]
    let servers = TitlePageSamples.servers
    let artworkRevisions: [String: Int] = [:]
    let manualCompletion: TouchDownloads.Completion? = nil
    var issue: String?
    var listFilter = Preferences.Default.downloadsFilter
    var listSort = Preferences.Default.downloadsSort
    private var keepCounts: [String: Int] = [:]

    static var images: TouchImageSource {
        var source = GalleryImages().source
        source.downloadBackground = { title in
            switch title {
            case "The Long Voyage": Color(red: 0.17, green: 0.31, blue: 0.35)
            case "Field Notes": Color(red: 0.25, green: 0.30, blue: 0.21)
            case "Signal Hill": Color(red: 0.29, green: 0.23, blue: 0.18)
            default: nil
            }
        }
        return source
    }

    func item(_ download: Download) -> BaseItem? { store.item(for: download.manifest) }
    func merged(_ download: Download) -> MergedItem? {
        item(download).map { MergedItem(id: download.id, copies: [ItemCopy(serverID: download.manifest.serverID, item: $0)]) }
    }

    func remove(_ id: String) { visible.removeAll { $0.id == id } }
    func offersDownloadNow(_ download: Download) -> Bool { DownloadRules.offersDownloadNow(download.state) }
    func downloadNow(_ id: String) { resume(id) }
    func downloadNext(_ ids: [String]) { _ = visible.putNext(Set(ids), after: Set(visible.filter(\.state.isActive).map(\.id))) }
    func pause(_ id: String) { setState(.paused, id: id) }
    func resume(_ id: String) { setState(.downloading, id: id) }
    private func setState(_ state: DownloadState, id: String) {
        if let index = visible.firstIndex(where: { $0.id == id }) { visible[index].state = state }
    }
    func keepCount(show seriesID: String, serverID: String) -> Int { keepCounts[seriesID, default: 0] }
    func setKeep(_ count: Int, show: BaseItem, serverID: String) async { keepCounts[show.id] = count }

    init(empty: Bool, progressStates: Bool = false) {
        store = DownloadStore(root: FileManager.default.temporaryDirectory.appending(path: "kinofin-downloads-gallery-\(UUID())"), freeSpace: { 112_000_000_000 })
        guard !empty else { return }
        var downloads: [Download] = []
        func add(_ item: BaseItem, bytes: Int64, state: DownloadState, smaller: Bool = false) {
            let manifest = DownloadManifest(itemID: item.id, serverID: "bristol", sourceID: item.id, container: "mp4", total: item.mediaSources?.first?.size ?? bytes, seriesID: item.seriesID, convertedBitrate: smaller ? DownloadRules.smallerBitrate : nil)
            try? store.create(manifest); store.saveItem(item, for: manifest)
            downloads.append(Download(manifest: manifest, bytes: bytes, state: state))
        }
        add(DownloadsGalleryView.episode(8), bytes: 1_350_000_000, state: .downloading)
        var low = BaseItem(id: "low", name: "Low Tide", serverID: "bristol", type: "Movie"); low.runTimeTicks = 112 * 60 * PlaybackClock.tick
        // Its whole size, so its ring shows how far it got rather than a full circle.
        low.mediaSources = [MediaSource(id: "low", container: "mp4", supportsDirectPlay: true, size: 3_800_000_000)]
        add(low, bytes: 1_100_000_000, state: .waiting(.wifi))
        add(DownloadsGalleryView.movie, bytes: 9_400_000_000, state: .done)
        for n in 5...7 { add(DownloadsGalleryView.episode(n), bytes: 2_100_000_000, state: .done) }
        var field = BaseItem(id: "field", name: "A New Season", serverID: "bristol", type: "Episode"); field.seriesID = "field"; field.seriesName = "Field Notes"
        add(field, bytes: 1_100_000_000, state: .done)
        var signal = BaseItem(id: "signal", name: "Signal Hill", serverID: "bristol", type: "Movie"); signal.productionYear = 2021
        signal.runTimeTicks = 108 * 60 * PlaybackClock.tick
        signal.userData = UserData(played: true)
        add(signal, bytes: 4_100_000_000, state: .done)
        if progressStates {
            let states: [(String, Int64, DownloadState, Bool)] = [
                ("The Crossing", 2_646_000_000, .downloading, false),
                ("North of Here", 2_646_000_000, .paused, false),
                ("The Observatory", 0, .downloading, true),
                ("Night Ferry", 0, .queued, false),
                ("The Lamp", 0, .stopped(.cantDownload), false),
                ("Southbound", 2_100_000_000, .waiting(.space(needed: 4_200_000_000, free: 0)), false),
                ("Evening Post", 0, .waiting(.limit), false),
                ("First Light", 0, .waiting(.unreachable), false),
            ]
            for (title, bytes, state, smaller) in states {
                // An ID with a space can't be a folder, and its row was left out.
                var item = BaseItem(id: title.filter { $0 != " " }, name: title, serverID: "bristol", type: "Movie")
                item.mediaSources = [MediaSource(id: item.id, container: "mp4", size: 6_300_000_000)]
                add(item, bytes: bytes, state: state, smaller: smaller)
            }
        }
        visible = downloads
    }

    /// Settings uses the real model's disk scan. A sparse file gives each completed download its displayed size.
    static func settingsModel() -> TouchDownloads {
        let library = DownloadGalleryLibrary(empty: false)
        for download in library.visible {
            var manifest = download.manifest
            if download.state == .done {
                if let url = try? library.store.partURL(manifest), let file = try? FileHandle(forWritingTo: url) {
                    try? file.truncate(atOffset: UInt64(download.bytes))
                    try? file.close()
                    try? library.store.finish(manifest)
                }
            } else {
                manifest.receivedBytes = download.bytes
                try? library.store.save(manifest)
            }
        }
        let defaults = UserDefaults(suiteName: "gallery-downloads-\(UUID())")!
        let model = TouchDownloads(store: library.store, defaults: defaults, configuration: .ephemeral)
        model.removeWatched = true
        return model
    }
}
#endif
