#if os(iOS)
import KinofinKit
import KinofinModels
import Observation
import SwiftUI

@MainActor protocol DownloadLibraryReading {
    var store: DownloadStore { get }
    var quiet: [Download] { get }
    var finished: [Download] { get }
    func item(_ download: Download) -> BaseItem?
    func merged(_ download: Download) -> MergedItem?
}

@MainActor protocol DownloadListReading: DownloadLibraryReading, Observable, AnyObject {
    var visible: [Download] { get }
    var rates: [String: Double] { get }
    var servers: [SignedInServer] { get }
    var issue: String? { get set }
    var artworkRevisions: [String: Int] { get }
    var manualCompletion: TouchDownloads.Completion? { get }
    var listFilter: DownloadsFilter { get set }
    var listSort: DownloadsSort { get set }
    func offersDownloadNow(_ download: Download) -> Bool
    func downloadNow(_ id: String)
    func downloadNext(_ ids: [String])
    func pause(_ id: String)
    func resume(_ id: String)
    func remove(_ id: String)
    func keepCount(show seriesID: String, serverID: String) -> Int
    func setKeep(_ count: Int, show: BaseItem, serverID: String) async
}

extension TouchDownloads: DownloadListReading {}

struct RemoteDownloadsView: View {
    @Environment(TouchDownloads.self) private var downloads
    @Environment(TouchPlayback.self) private var playback
    @Environment(HomeModel.self) private var home
    @Environment(RemoteModel.self) private var remote
    var body: some View {
        PhoneDownloadsView(model: downloads, play: { play($0) }, playFromStart: { play($0, from: 0) })
    }
    private func play(_ download: Download, from ticks: Int64? = nil) {
        guard let item = downloads.merged(download) else { return }
        Task { await playback.play(item, explicit: nil, start: .resume(ticks), servers: home.servers,
            down: home.failingIDs, display: .current(), preferDownload: true) }
    }
}

/// Downloads (`Downloads.png`): one list of what's on this iPhone, a row per movie or show, what's still coming in
/// on top in its own row with a ring. All, Movies or TV Shows under the title once both are here; the sort in the bar.
/// How downloads behave is in Settings › Downloads.
struct PhoneDownloadsView<Model: DownloadListReading>: View {
    @Bindable var model: Model
    var play: (Download) -> Void = { _ in }
    var playFromStart: (Download) -> Void = { _ in }
    @State var question: DestructiveQuestion? = nil
    /// The page a row's menu opened.
    @State private var page: MergedItem?
    @State private var toggled = 0
    @State private var removed = 0
    /// Not the system's edit mode, which this list has no use for: it cuts short every fade and slide that starts with it in
    /// the rows, so the circles stood there at once and the rings were gone (owner, 2026-12-24: "feels sluggish").
    @State var editing = false
    @State var picked: Set<String> = []
    @State var openShow: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var groups: [DownloadGroup] { DownloadGroup.groups(model.visible, item: model.item, coming: true) }
    private var rows: [DownloadGroup] { arranged(groups) }
    private func arranged(_ groups: [DownloadGroup]) -> [DownloadGroup] {
        DownloadsOrder.arranged(groups, filter: model.listFilter, sort: model.listSort, item: model.item)
    }

    var body: some View {
        // Grouped once a pass: the body runs on every progress beat.
        let all = groups
        let shown = arranged(all)
        List {
            if DownloadsOrder.offersFilter(all) { filter }
            // Lines between rows only, none above the first or under the last.
            ForEach(shown) { group in row(group, lined: group.id != shown.last?.id) }.listSectionSeparator(.hidden)
            if let issue = model.issue {
                Text(issue).font(.footnote).foregroundStyle(.secondary).listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        // A failed save is said once, here; it doesn't stay under the list for good.
        .onDisappear { model.issue = nil }
        .overlay {
            if model.visible.isEmpty {
                // The owner's: just "No Downloads".
                ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle")
            }
        }
        // Nobody types here. An iPad keeps the room of a keyboard used before, and "No Downloads" stood too high.
        .ignoresSafeArea(.keyboard)
        .navigationTitle("Downloads").navigationBarTitleDisplayMode(.large)
        .toolbar { toolbar }
        .asksFirst($question)
        .navigationDestination(item: $openShow) { id in DownloadedEpisodesView(model: model, groupID: id, play: play, playFromStart: playFromStart) }
        .navigationDestination(item: $page) { LibraryDestinationView(destination: .item($0)) }
        .onChange(of: model.visible.isEmpty) { _, empty in if empty { editing = false } }
        .onChange(of: editing) { _, editing in if !editing { picked = [] } }
        // A row the filter hides is no longer picked, so Delete counts only what's shown.
        .onChange(of: shown.map(\.id)) { _, ids in picked.formIntersection(ids) }
        // Play, pause and resume are small commits; the sort is a menu, which plays its own.
        .touchHaptic(.impact(weight: .light), trigger: toggled)
        .touchHaptic(.warning, trigger: removed)
        .downloadCompletionFeedback(model.manualCompletion, visible: shown.filter { !$0.isShow && $0.coming.isEmpty }.flatMap(\.downloads).map(\.id),
            active: openShow == nil)
        .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: model.visible.map { "\($0.id):\($0.state == .done)" })
        // A new filter or sort moves the rows to their places rather than swapping the list.
        .animation(reduceMotion ? nil : TouchMotion.move, value: shown.map(\.id))
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if editing {
            ToolbarItem(placement: .topBarLeading) {
                Button("Delete", role: .destructive) {
                    let chosen = rows.filter { picked.contains($0.id) }
                    let done = { withAnimation(reduceMotion ? nil : TouchMotion.move) { editing = false } }
                    // One row asks as its swipe does, a show by its episodes; several count their rows.
                    if chosen.count == 1, let group = chosen.first { ask(group, then: done) } else {
                        question = DestructiveQuestion(.delete(count: chosen.count, device: DeviceIdiom.current.name)) {
                            remove(chosen.flatMap(\.downloads))
                            done()
                        }
                    }
                }
                .disabled(picked.isEmpty)
                .accessibilityLabel(picked.isEmpty ? "Delete" : "Delete \(picked.count) \(picked.count == 1 ? "Download" : "Downloads")")
            }
        }
        if !model.visible.isEmpty {
            if !editing {
                ToolbarItem(placement: .topBarTrailing) { sortMenu }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
            }
            ToolbarItem(placement: .topBarTrailing) {
                ListEditButton(editing: editing) { withAnimation(reduceMotion ? nil : TouchMotion.move) { editing.toggle() } }
            }
        }
    }

    /// All, Movies or TV Shows, as Requests offers them; the list's first row, under the large title.
    private var filter: some View {
        Picker("Show", selection: $model.listFilter) {
            ForEach(DownloadsFilter.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden()
        .listRowSeparator(.hidden)
        // The list's own side insets, so it lines up with the large title and the rows.
        .listRowInsets(.top, 4).listRowInsets(.bottom, 8)
    }

    /// The order, its choice checked; what's still coming in stays on top whatever it is.
    private var sortMenu: some View {
        Menu {
            Picker("Sort By", selection: $model.listSort) {
                ForEach(DownloadsSort.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
        } label: { Image(systemName: "arrow.up.arrow.down") }
        .accessibilityLabel("Sort Downloads")
        .accessibilityValue(model.listSort.title)
    }

    /// A movie plays on a tap; a show opens its episodes. Something still coming has a ring where the chevron would be.
    private func row(_ group: DownloadGroup, lined: Bool) -> some View {
        let done = group.downloads.filter { $0.state == .done }
        let caption = group.rowCaption(server: server(group.downloads[0]), rates: model.rates)
        let watched =
            group.isShow
            ? group.downloads.allSatisfy { model.item($0)?.userData?.played == true }
            : group.item.userData?.played == true
        let label = DownloadRowLabel(
            title: group.title, caption: caption, item: group.item, store: model.store,
            // No watched check in Edit, where it would read as a second selection circle.
            watched: !editing && !done.isEmpty && watched, progress: group.isShow ? 0 : DownloadRowLabel.resume(group.item),
            ringed: !editing && group.progress != nil, chevron: !editing && group.isShow, lined: lined)
        let row = SelectionRow(mark: !editing ? nil : picked.contains(group.id) ? .on : .off) {
            if editing { picked.formSymmetricDifference([group.id]) }
            else if group.isShow { openShow = group.id }
            else if let d = done.first { toggled += 1; play(d) }
            else if group.stopped { toggled += 1; toggle(group.coming) }
        } content: { label }
        .overlay(alignment: .trailing) { if !editing { accessory(group) } }
        // One view, as in `ItemContextMenu`.
        return ZStack {
            // A film that is here has the menu it has everywhere.
            if !group.isShow, let film = done.first {
                row.itemMenu(model.merged(film), play: { _, _ in toggled += 1; play(film) }, playFromStart: { _ in toggled += 1; playFromStart(film) },
                    open: { page = $0 }, offersOpen: true)
            } else {
                row.holdHaptic().contextMenu {
                    ShowMenuButtons(downloads: group.isShow ? group.downloads : [], model: model, play: play, open: { page = $0 })
                    if !waiting(group).isEmpty {
                        Button("Download Now", systemImage: "antenna.radiowaves.left.and.right") { downloadNow(waiting(group)) }
                    }
                    DownloadNextButton(downloads: group.coming, model: model)
                    if !group.coming.isEmpty {
                        Button(TouchItemMenu.title(group.stopped ? .resumeDownload : .pauseDownload), systemImage: group.stopped ? "arrow.down.circle" : "pause.circle") { toggle(group.coming) }
                    }
                    if done.isEmpty {
                        Button("Stop Download", systemImage: "xmark", role: .destructive) { ask(group) }
                    } else {
                        Button("Delete Download", systemImage: "trash", role: .destructive) { ask(group) }
                    }
                }
            }
        }
        .listRowInsets(.vertical, DownloadRowLabel.inset).listRowSeparator(.hidden)
        // Nothing here yet: the Mac's Stop Download, which takes what arrived with it. Waiting for Wi-Fi: Download Now.
        // Not the destructive role: the system would take the row away before the question is answered.
        // Pause and Resume are the ring's and the menu's, not the swipe's.
        .swipeActions {
            if !editing {
                Button(done.isEmpty ? "Stop" : "Delete", systemImage: done.isEmpty ? "xmark" : "trash") { ask(group) }.tint(.red)
                if !waiting(group).isEmpty {
                    // The tap is the swipe's alone: the menu's Download Now plays the system's own.
                    Button("Download Now", systemImage: "antenna.radiowaves.left.and.right") { toggled += 1; downloadNow(waiting(group)) }.tint(.gray)
                }
            }
        }
    }
    private func ask(_ group: DownloadGroup, then done: @escaping () -> Void = {}) {
        let episodes = group.isShow ? group.downloads.count : 0
        let words: DestructiveWords = group.downloads.allSatisfy { $0.state != .done } ? .stop(group.title, episodes: episodes)
            : .delete(group.title, episodes: episodes, device: DeviceIdiom.current.name)
        question = DestructiveQuestion(words) { remove(group.downloads); done() }
    }
    private func waiting(_ group: DownloadGroup) -> [Download] { group.coming.filter(model.offersDownloadNow) }
    private func downloadNow(_ downloads: [Download]) {
        for d in downloads { model.downloadNow(d.id) }
    }

    /// A show's chevron stays after its ring: every show row opens its episodes.
    @ViewBuilder private func accessory(_ group: DownloadGroup) -> some View {
        HStack(spacing: 8) {
            if let progress = group.progress {
                DownloadRing(progress: progress, stopped: group.stopped, outOfSpace: group.coming.contains(where: \.state.isOutOfSpace),
                    status: group.line(server: server(group.downloads[0]), rates: model.rates)) {
                    toggled += 1
                    toggle(group.coming)
                }
            }
            if group.isShow {
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
        }
    }

    private func server(_ d: Download) -> String { model.servers.first { $0.id == d.manifest.serverID }?.name ?? d.manifest.serverID }
    /// Pauses what runs; with nothing running, starts it all again.
    private func toggle(_ downloads: [Download]) {
        if downloads.allSatisfy(\.state.isResumable) { return downloads.forEach { model.resume($0.id) } }
        let pause: @MainActor () -> Void = { for d in downloads where d.state.isPausable { model.pause(d.id) } }
        guard DownloadRules.pauseLosesPart(downloads), let first = downloads.first.flatMap(model.item) else { return pause() }
        question = DestructiveQuestion(.pauseConverted(first.seriesName ?? first.name, episodes: downloads.count), action: pause)
    }
    private func remove(_ downloads: [Download]) {
        guard !downloads.isEmpty else { return }
        removed += 1
        for d in downloads { model.remove(d.id) }
    }
}

/// A show's downloaded episodes: the one coming in first, then the queue, then the rest, each in aired order. Each plays
/// on a tap; one still coming has its ring.
struct DownloadedEpisodesView<Model: DownloadListReading>: View {
    @Bindable var model: Model
    let groupID: String
    var play: (Download) -> Void
    var playFromStart: (Download) -> Void
    @State private var page: MergedItem?
    @State private var toggled = 0
    @State private var removed = 0
    @State private var question: DestructiveQuestion?
    @State private var savedShows: [String: (load: ArtworkLoad, show: BaseItem?)] = [:]
    @Environment(TouchBrowsePreferences.self) private var browsePreferences: TouchBrowsePreferences?
    @Environment(HomeModel.self) private var home: HomeModel?
    @AppStorage(Preferences.Key.hideSpoilers.rawValue) private var hideSpoilers = Preferences.Default.hideSpoilers
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var group: DownloadGroup? { DownloadGroup.groups(model.visible, item: model.item, coming: true).first { $0.id == groupID } }

    private struct ArtworkLoad: Equatable {
        let addedAt: Date
        let revision: Int
    }

    var body: some View {
        // Grouped and put in order once a pass: the body runs on every progress beat.
        let group = group
        let episodes = DownloadGroup.episodeOrder(group?.downloads ?? [], item: model.item)
        // Hide Spoilers: stills after the first unwatched one stay blurred, as on the show's page.
        let next = DownloadRules.ordered(episodes.compactMap(model.item)).first { $0.userData?.played != true }
        List {
            Section { ForEach(episodes) { d in episode(d, next: next) } }.listSectionSeparator(.hidden)
            keepRow(group)
        }
        .listStyle(.plain)
        .navigationTitle(group?.title ?? "").navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $page) { LibraryDestinationView(destination: .item($0)) }
        .asksFirst($question)
        .onChange(of: group == nil) { _, gone in if gone { dismiss() } }
        .touchHaptic(.impact(weight: .light), trigger: toggled)
        .touchHaptic(.warning, trigger: removed)
        .downloadCompletionFeedback(model.manualCompletion, visible: episodes.map(\.id))
        .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: episodes.map { "\($0.id):\($0.state == .done)" })
    }

    private func episode(_ d: Download, next: BaseItem?) -> some View {
        let item = model.item(d)
        let source = model.servers.first { $0.id == d.manifest.serverID }
        let server = source?.name ?? d.manifest.serverID
        let artwork = browsePreferences?.values.episodeArtwork ?? .still
        let load = artwork == .still ? nil : ArtworkLoad(addedAt: d.manifest.addedAt, revision: model.artworkRevisions[d.id, default: 0])
        let saved = savedShows[d.id]
        let client = home?.failingIDs.contains(d.manifest.serverID) == true ? nil : source?.client
        let caption = DownloadGroup.episodeCaption(d, item: item, server: server, rate: model.rates[d.id])
        let row = Button {
            if d.state == .done { toggled += 1; play(d) }
            else if d.state.isResumable { toggled += 1; toggle(d) }
        } label: {
            DownloadRowLabel(title: item?.name ?? group?.title ?? "Episode", caption: caption,
                item: item, store: model.store, landscape: true, still: true, watched: item?.userData?.played == true,
                progress: DownloadRowLabel.resume(item),
                hidden: item.map { artwork.hidesSpoilers($0, next: next, on: hideSpoilers) } ?? false, ringed: d.state != .done,
                episodeArtwork: artwork, artworkClient: client, savedShow: load?.addedAt == saved?.load.addedAt ? saved?.show : nil)
        }
        .task(id: load, priority: .utility) {
            guard let load, savedShows[d.id]?.load != load else { return }
            let store = model.store
            let manifest = d.manifest
            let show = await Task.detached(priority: .utility) { store.series(for: manifest) }.value
            if !Task.isCancelled { savedShows[d.id] = (load, show) }
        }
        .foregroundStyle(.primary)
        .overlay(alignment: .trailing) {
            if d.state != .done {
                DownloadRing(progress: DownloadRules.fraction(bytes: d.bytes, total: d.manifest.total),
                    stopped: d.state.isResumable, outOfSpace: d.state.isOutOfSpace, status: caption.text) {
                        toggled += 1
                        toggle(d)
                    }
            }
        }
        return ZStack {
            if d.state == .done {
                row.itemMenu(model.merged(d), play: { _, _ in toggled += 1; play(d) }, playFromStart: { _ in toggled += 1; playFromStart(d) }, open: { page = $0 })
            } else {
                row.holdHaptic().contextMenu {
                    if model.offersDownloadNow(d) {
                        Button("Download Now", systemImage: "antenna.radiowaves.left.and.right") { model.downloadNow(d.id) }
                    }
                    DownloadNextButton(downloads: [d], model: model)
                    Button(TouchItemMenu.title(d.state.isResumable ? .resumeDownload : .pauseDownload), systemImage: d.state.isResumable ? "arrow.down.circle" : "pause.circle") { toggle(d) }
                    Button("Stop Download", systemImage: "xmark", role: .destructive) { ask(d, name: item?.name) }
                }
            }
        }
        .listRowInsets(.vertical, 8)
        // As the Downloads rows: not the destructive role, and no Pause or Resume on the swipe.
        .swipeActions {
            Button(d.state == .done ? "Delete" : "Stop", systemImage: d.state == .done ? "trash" : "xmark") { ask(d, name: item?.name) }.tint(.red)
            if model.offersDownloadNow(d) {
                Button("Download Now", systemImage: "antenna.radiowaves.left.and.right") { toggled += 1; model.downloadNow(d.id) }.tint(.gray)
            }
        }
    }
    private func ask(_ d: Download, name: String?) {
        let name = name ?? group?.title ?? "Episode"
        question = DestructiveQuestion(d.state == .done ? .delete(name, device: DeviceIdiom.current.name) : .stop(name)) { remove(d) }
    }

    /// The show's own Keep choice, from the server its downloads came from; Settings › Downloads sets the rest.
    @ViewBuilder private func keepRow(_ group: DownloadGroup?) -> some View {
        if let first = group?.downloads.first, let item = model.item(first), let seriesID = item.seriesID {
            Section {
                // Read from the model, which Settings › Downloads changes too: never a stale or first-frame Off.
                Picker("Keep Unwatched Episodes", selection: Binding(get: { model.keepCount(show: seriesID, serverID: first.manifest.serverID) }, set: { count in
                    var show = BaseItem(id: seriesID, name: item.seriesName ?? group?.title ?? "", serverID: first.manifest.serverID, type: .series)
                    show.imageTags = item.seriesPrimaryImageTag.map { ["Primary": $0] }
                    Task { await model.setKeep(count, show: show, serverID: first.manifest.serverID) }
                })) {
                    ForEach(DownloadRules.keepCounts, id: \.self) { Text(DownloadRules.keepTitle($0)).tag($0) }
                }
            } header: {
                // Its own group, apart from the episodes above it.
                Text("This Show")
            } footer: {
                Text("Other shows use the choice in Settings › Downloads.").font(.footnote).foregroundStyle(.secondary)
            }
            .listSectionSeparator(.hidden)
        }
    }

    private func toggle(_ d: Download) {
        if d.state.isResumable { return model.resume(d.id) }
        guard DownloadRules.pauseLosesPart([d]) else { return model.pause(d.id) }
        question = DestructiveQuestion(.pauseConverted(model.item(d)?.name ?? "Episode")) { model.pause(d.id) }
    }
    private func remove(_ d: Download) {
        removed += 1
        model.remove(d.id)
    }
}

/// Artwork, the title, and one short line under it; room on the right for the row's accessory.
private struct DownloadRowLabel: View {
    let title: String
    let caption: CaptionFacts
    let item: BaseItem?
    let store: DownloadStore
    var landscape = false
    /// An episode's own still rather than its show's backdrop.
    var still = false
    var watched = false
    /// How far it was played, as Home's tiles show it; 0 for none.
    var progress: Double = 0
    /// Hide Spoilers: the still blurred.
    var hidden = false
    /// Room for the ring of something still coming in, and for a show's chevron.
    var ringed = false
    var chevron = false
    /// The line under the row is its own, from its title on, and moves with it. The list's stays where it was as Edit moves
    /// the row: a list reads where a title starts one change late.
    var lined = false
    static let inset: CGFloat = 8
    var episodeArtwork = EpisodeArtwork.still
    var artworkClient: JellyfinClient? = nil
    var savedShow: BaseItem? = nil
    static func resume(_ item: BaseItem?) -> Double {
        guard let item, item.userData?.played != true else { return 0 }
        return DownloadRules.fraction(bytes: item.userData?.playbackPositionTicks ?? 0, total: item.runTimeTicks ?? 0)
    }
    /// A list row's picture height from the shared table, scaled with Dynamic Type.
    @ScaledMetric(relativeTo: .body) private var row = Artwork.rowHeight
    @ScaledMetric(relativeTo: .caption2) private var ring = 28
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        // The largest text sizes have no room for a second column: the size goes back under the title.
        let column = typeSize.isAccessibilitySize ? nil : caption.size
        // Nor for a picture that grows with them: a still never does, a poster up to those sizes.
        let row = landscape || typeSize.isAccessibilitySize ? Artwork.rowHeight : row
        let picture = landscape ? row * 16 / 9 : row * 2 / 3
        HStack(spacing: 12) {
            DownloadArtwork(item: item, title: nil, landscape: landscape, still: still, store: store,
                episodeArtwork: episodeArtwork, artworkClient: artworkClient, savedShow: savedShow)
                .frame(width: picture, height: row)
                .spoilerHidden(hidden)
                .watchedArtwork(watched, episode: landscape)
                .overlay(alignment: .bottom) { HomeTileProgress(progress: progress, inset: landscape ? 6 : 8) }
                .clipShape(.rect(cornerRadius: Artwork.cornerRadius))
                // The watched check fades as Edit moves the row: on its picture, not where that was.
                .geometryGroup()
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body).lineLimit(2)
                Group {
                    if typeSize.isAccessibilitySize { Text(caption.text).lineLimit(4) } else { FactRun(parts: caption.parts).lineLimit(1) }
                }
                .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let column { Text(column).font(.subheadline).foregroundStyle(.secondary).monospacedDigit().fixedSize() }
            if ringed || chevron { Color.clear.frame(width: (ringed ? max(44, ring) : 0) + (chevron ? (ringed ? 18 : 8) : 0), height: 0).accessibilityHidden(true) }
        }
        .overlay(alignment: .bottom) {
            if lined { Color(.separator).frame(height: 1).padding(.leading, picture + 12).offset(y: Self.inset) }
        }
        .contentShape(.rect)
        // The title first, then its line; Watched last.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, caption.text.isEmpty ? nil : caption.text, watched ? "Watched" : nil].compactMap { $0 }.joined(separator: ", "))
    }
}

/// A downloaded show's hold menu starts as its tile's elsewhere: the episode its page would go on with, and the page.
private struct ShowMenuButtons: View {
    let downloads: [Download]
    let model: any DownloadLibraryReading
    let play: (Download) -> Void
    let open: ((MergedItem) -> Void)?
    var body: some View {
        if let next = DownloadGroup.next(downloads, merged: model.merged) {
            Button(PageRules.showPlayTitle(next.title), systemImage: TouchItemMenu.symbol(.play)) { play(next.download) }
        }
        if let open, let show = downloads.first.flatMap(model.merged).flatMap(PageRules.show) {
            Button(TouchItemMenu.title(.goToShow), systemImage: TouchItemMenu.symbol(.goToShow)) { open(show) }
        }
    }
}

/// A title's, or all a show has waiting, where others of its server are ahead.
private struct DownloadNextButton: View {
    let downloads: [Download]
    let model: any DownloadListReading
    var body: some View {
        let ids = downloads.map(\.id)
        if DownloadRules.offersDownloadNext(Set(ids), in: model.visible) {
            Button(TouchItemMenu.title(.downloadNext), systemImage: TouchItemMenu.symbol(.downloadNext)) {
                model.downloadNext(ids)
            }
        }
    }
}

/// The trailing ring of something still coming in: a tap pauses it, or resumes it once paused.
private struct DownloadRing: View {
    let progress: Double
    let stopped: Bool
    var outOfSpace = false
    let status: String
    let toggle: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The ring and its glyph grow with Dynamic Type, as the row's words do.
    @ScaledMetric(relativeTo: .caption2) private var ring: CGFloat = 28
    var body: some View {
        // Full, it says so and goes on by itself once there is room: a pause would only hide why. The menu has Pause.
        if outOfSpace {
            glyph.foregroundStyle(.tint).allowsHitTesting(false).accessibilityHidden(true)
        } else {
            Button(action: toggle) { glyph }
                .buttonStyle(.borderless)
                .accessibilityLabel(stopped ? "Resume Download" : "Pause Download")
                .accessibilityValue(status)
        }
    }

    private var glyph: some View {
        DownloadProgressRing(progress: progress, stopped: stopped, outOfSpace: outOfSpace)
            .frame(width: ring, height: ring)
            // Its edge on the sizes' edge; the rest of the 44 pt is to its left.
            .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
            .contentShape(.rect)
            .animation(reduceMotion ? nil : .linear(duration: 0.2), value: progress)
    }
}

/// iOS's circular ProgressView may be indeterminate even when given a value. With `stopped` it draws its state inside,
/// so it can't pass for a spinner: pause while it runs, the arrow once paused, an exclamation mark while the disk is full,
/// in amber, as the Mac's notice is (owner, 2026-12-23).
struct DownloadProgressRing: View {
    let progress: Double
    var stopped: Bool? = nil
    var outOfSpace = false
    var indeterminate = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            // A track that shows what's still to come. Amber too without room, as nothing may have arrived yet.
            Circle().stroke(outOfSpace ? AnyShapeStyle(.orange.opacity(0.35)) : AnyShapeStyle(.tertiary), lineWidth: 2.5)
            if indeterminate {
                DownloadWaitingArc()
            } else {
                Circle().trim(from: 0, to: progress)
                    .stroke(outOfSpace ? AnyShapeStyle(.orange) : AnyShapeStyle(.tint), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            if let stopped {
                Image(systemName: outOfSpace ? "exclamationmark" : stopped ? "arrow.down" : "pause.fill")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(outOfSpace ? AnyShapeStyle(.orange) : AnyShapeStyle(.foreground))
                    .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
            }
        }
        .animation(TouchMotion.easeOut(0.2), value: indeterminate)
        .accessibilityHidden(true)
    }
}

private struct DownloadWaitingArc: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spinning = false

    var body: some View {
        Circle().trim(from: 0, to: 0.25)
            .stroke(.tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            .rotationEffect(.degrees(spinning ? 270 : -90))
            .task(id: reduceMotion) {
                if reduceMotion { spinning = false }
                else { withAnimation(TouchMotion.downloadSpin) { spinning = true } }
            }
    }
}

/// Offline Home's shelf of what's on this iPhone or iPad.
struct DownloadShelf: View {
    let model: any DownloadLibraryReading
    var play: (Download) -> Void
    var playFromStart: (Download) -> Void = { _ in }
    var offline = false
    /// By ID: a title two servers' downloads both have is told apart by its server.
    var serverNames: [String: String] = [:]
    @Environment(\.openTitle) private var openTitle
    @Environment(\.horizontalSizeClass) private var width
    /// Home's poster size and titles, so going offline changes neither.
    @AppStorage(Preferences.Key.posterSize.rawValue) private var posterSize = Preferences.Default.posterSize
    @AppStorage(Preferences.Key.showTitles.rawValue) private var showTitles = Preferences.Default.showTitles
    @ScaledMetric(relativeTo: .body) private var tileScale = 1.0
    private var poster: CGSize {
        Artwork.homeTile(landscape: false, wide: PadLayout.wide(width), scale: tileScale, posterSize: posterSize)
    }
    var body: some View {
        VStack(alignment: .leading) {
            SectionTitle("On This \(DeviceIdiom.current.name)")
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top) {
                    // Finished ones only, so it reads the list without byte counts and a progress beat passes it by.
                    ForEach(DownloadGroup.groups(model.quiet, item: model.item)) { group in
                        // A film plays on a tap; a show opens, as it does everywhere.
                        let tile = Button { tapped(group) } label: { tile(group) }
                            .buttonStyle(TilePress()).contentShape(.hoverEffect, .rect(cornerRadius: Artwork.cornerRadius)).hoverEffect(.lift)
                        let preview = ItemMenuPreview(request: nil, title: group.title,
                            detail: group.item.productionYear.map(String.init), overview: group.item.overview,
                            store: model.store, localItem: group.item)
                        ZStack {
                            if group.isShow {
                                tile.holdHaptic().contextMenu {
                                    ShowMenuButtons(downloads: group.downloads, model: model, play: play, open: openTitle)
                                } preview: { preview.onTapGesture { tapped(group) } }
                            } else {
                                tile.itemMenu(model.merged(group.downloads[0]), play: { _, _ in play(group.downloads[0]) },
                                    playFromStart: { _ in playFromStart(group.downloads[0]) }, open: openTitle, offersOpen: true, preview: preview)
                            }
                        }
                    }
                }.scrollTargetLayout()
            }.scrollTargetBehavior(.viewAligned).scrollClipDisabled().scrollIndicators(.hidden).contentMargins(.trailing, 16)
        }
    }
    private func tapped(_ group: DownloadGroup) {
        if group.isShow, let openTitle, let show = model.merged(group.downloads[0]).flatMap(PageRules.show) { return openTitle(show) }
        if let d = DownloadGroup.next(group.downloads, merged: model.merged)?.download { play(d) }
    }
    private func tile(_ group: DownloadGroup) -> some View {
        let watched = group.downloads.allSatisfy { model.item($0)?.userData?.played == true }
        let own = offline && !group.isShow ? group.item.productionYear.map(String.init) ?? "" : group.detail
        let detail = group.namesServer ? serverNames[group.downloads[0].manifest.serverID] ?? own : own
        // No download badge: the shelf's title says every tile is one.
        return VStack(alignment: .leading) {
            DownloadArtwork(item: group.item, title: group.title, store: model.store).frame(width: poster.width, height: poster.height)
                .watchedArtwork(watched)
                .clipShape(.rect(cornerRadius: Artwork.cornerRadius))
            if showTitles {
                VStack(alignment: .leading) {
                    Text(group.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .frame(width: poster.width)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([group.title, detail.isEmpty ? nil : detail, watched ? "Watched" : nil].compactMap { $0 }.joined(separator: ", "))
    }
}

struct DownloadArtwork: View {
    let item: BaseItem?
    let title: String?
    var landscape = false
    /// Landscape: an episode's own still, when it has one, rather than its show's backdrop.
    var still = false
    var store = DownloadStore()
    var episodeArtwork = EpisodeArtwork.still
    var artworkClient: JellyfinClient? = nil
    var savedShow: BaseItem? = nil
    @Environment(\.images) private var images

    var body: some View {
        let poster = savedShow?.image(.primary, maxWidth: 360) ?? item?.seriesPoster(maxWidth: 360)
        let episode = still && item?.type == .episode
        let ref: ImageRef?
        if episode, let item {
            ref = episodeArtwork == .show && poster != nil ? poster : episodeArtwork.reference(for: item, width: 360, backdropWidth: 600)
        } else {
            ref = landscape ? item?.image(.backdrop, maxWidth: 600) : item?.seriesPoster(maxWidth: 360) ?? item?.image(.primary, maxWidth: 360)
        }
        let request = ref.map { URLRequest(url: store.root.appending(path: $0.cacheName)) }
        let client = episode && episodeArtwork != .still ? artworkClient : nil
        let fallback = episode && episodeArtwork != .still ? poster : nil
        let color = images.downloadBackground(item?.seriesName ?? item?.name ?? title)
        return HomePicture(request: request, fallbackColor: color, fallbackTitle: title,
            localData: { if let ref { await Self.episodeData(ref, store: store, client: client, fallback: fallback) } else { nil } })
    }

    @concurrent private static func episodeData(_ ref: ImageRef, store: DownloadStore, client: JellyfinClient?, fallback: ImageRef?) async -> Data? {
        if let saved = store.image(ref) { return saved }
        if let client {
            var request = URLRequest(url: ref.url(baseURL: client.baseURL))
            request.setValue(client.identity.authorization(token: client.token), forHTTPHeaderField: "Authorization")
            if let data = await TouchPictures.data(request) { return data }
        }
        if let show = fallback.flatMap(store.image) { return show }
        return await TouchPictures.shown(ref)
    }
}
#endif
