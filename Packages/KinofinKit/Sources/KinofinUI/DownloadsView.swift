import AppKit
import KinofinKit
import KinofinModels
import SwiftUI

/// One poster on the Downloads page: a download, or a show's finished episodes together.
struct DownloadTile: Identifiable, Equatable {
    let id: String
    /// What a click opens and the right-click menu is for.
    let item: MergedItem
    let caption: String
    let line: String
    /// The accent bar, while it is on its way.
    var fraction: Double?
    let poster: ImageRef?
}

enum DownloadRow: CaseIterable {
    case downloading, waiting, downloaded

    var title: String {
        switch self {
        case .downloading: "Downloading"
        case .waiting: "Waiting"
        case .downloaded: "Downloaded"
        }
    }

    static func of(_ state: DownloadState) -> DownloadRow {
        if state == .done { return .downloaded }
        return state.isPausable && !state.isWaiting ? .downloading : .waiting
    }

    /// The page's rows in order, each only when it has something: what is coming in first, then what comes next, and
    /// what is here as it was asked for. A show's finished episodes are one tile.
    @MainActor static func rows(
        _ downloads: [Download], item: (Download) -> BaseItem, server: (String) -> String, rates: [Download.ID: Double]
    ) -> [(DownloadRow, [DownloadTile])] {
        let width = Int(RequestTile.width * 2)
        func tile(_ d: Download) -> DownloadTile {
            let base = item(d)
            let episode = base.type == .episode
            let row = of(d.state)
            let say = DownloadRules.status(d, server: server(d.manifest.serverID), rate: rates[d.id], tapRetries: false) ?? ""
            let number = episode ? Spoilers.number(base) : ""
            let line = row == .downloaded ? DownloadManifest.size(d.bytes) : number.isEmpty ? say : say.isEmpty ? number : "\(number), \(say)"
            return DownloadTile(
                id: d.id, item: MergedItem(id: d.id, copies: [ItemCopy(serverID: d.manifest.serverID, item: base)]),
                caption: episode ? base.seriesName ?? base.name : base.name, line: line,
                fraction: row == .downloaded ? nil : DownloadRules.fraction(bytes: d.bytes, total: d.manifest.total),
                poster: (episode ? base.seriesPoster(maxWidth: width) : nil) ?? base.image(.primary, maxWidth: width))
        }
        var rows: [DownloadRow: [DownloadTile]] = [:]
        var shows: [String: (tile: DownloadTile, count: Int, bytes: Int64)] = [:]
        var showOrder: [String] = []
        let active = downloads.filter(\.state.isActive)
        let waiting = downloads.filter { !$0.state.isActive && $0.state != .done }
        let done = downloads.filter { $0.state == .done }.sorted { $0.manifest.addedAt < $1.manifest.addedAt }
        for d in active + waiting + done {
            let row = of(d.state)
            let base = item(d)
            guard row == .downloaded, base.type == .episode, let series = base.seriesID else {
                rows[row, default: []].append(tile(d))
                continue
            }
            let key = Download.id(serverID: d.manifest.serverID, itemID: series)
            if shows[key] == nil {
                showOrder.append(key)
                let one = tile(d)
                let page = LibraryModel.page(for: one.item) ?? one.item
                shows[key] = (DownloadTile(id: key, item: page, caption: one.caption, line: "", poster: one.poster), 0, 0)
            }
            shows[key]!.count += 1
            shows[key]!.bytes += d.bytes
        }
        for key in showOrder {
            let (tile, count, bytes) = shows[key]!
            let line = "\(count) \(count == 1 ? "Episode" : "Episodes"), \(DownloadManifest.size(bytes))"
            rows[.downloaded, default: []].append(DownloadTile(id: tile.id, item: tile.item, caption: tile.caption, line: line, poster: tile.poster))
        }
        return allCases.compactMap { row in rows[row].map { (row, $0) } }
    }
}

/// Downloads: Downloading, Waiting and Downloaded, each only when it has something, as Requests' rows are.
struct DownloadsView: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let columns = [GridItem(.adaptive(minimum: RequestTile.width, maximum: RequestTile.width), spacing: 16, alignment: .top)]

    var body: some View {
        let rows = DownloadRow.rows(
            library.shownDownloads, item: library.item(of:), server: library.serverName, rates: library.downloads.rates)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Downloads").font(.system(size: 26, weight: .bold)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    if !library.shownDownloads.isEmpty { sizeMenu }
                }
                .frame(height: 52)
                VStack(alignment: .leading, spacing: 32) {
                    if rows.isEmpty && library.keptShows.isEmpty {
                        ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle")
                            .centeredInPage(taken: Self.taken)
                    }
                    ForEach(rows, id: \.0) { row, tiles in
                        VStack(alignment: .leading, spacing: 12) {
                            Text(row.title).font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader)
                            LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
                                ForEach(tiles) { tile in
                                    Button { library.open(tile.item) } label: { DownloadPoster(tile: tile) }
                                        .buttonStyle(.plain)
                                        .itemMenu(tile.item)
                                        .environment(\.playsDownloads, true)
                                }
                            }
                        }
                    }
                    if !library.keptShows.isEmpty { rulesRow }
                }
                // A tile moving from Downloading to Downloaded leaves one row and arrives in the other.
                .animation(reduceMotion ? nil : Motion.easeOut(0.2), value: rows.map { $0.1.map(\.id) })
            }
            .padding(.horizontal, 40)
            .padding(.top, 4)
            .padding(.bottom, 40)
            .pageScrolling()
        }
        .background(Palette.window)
    }

    /// Each show's keep rule goes last, with its poster and the server it keeps from. Its menu turns it off.
    private var rulesRow: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Keeping Unwatched Episodes").font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
                ForEach(library.keptShows) { rule in
                    let show = Self.show(rule)
                    let tile = DownloadTile(
                        id: rule.id, item: show, caption: rule.show.name, line: library.serverName(rule.serverID),
                        poster: rule.show.image(.primary, maxWidth: Int(RequestTile.width * 2)))
                    Button { library.open(show) } label: { DownloadPoster(tile: tile) }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(DownloadRules.stopKeepingTitle) {
                            Task { await library.keepNext(show, serverID: nil) }
                        }
                    }
                }
            }
        }
    }

    /// The show for a keep rule, as its page and menu take it.
    static func show(_ rule: DownloadRule) -> MergedItem {
        MergedItem(serverID: rule.serverID, item: rule.show)
    }

    /// "48 GB": what the downloads here take, with what can be done to all of them.
    private var sizeMenu: some View {
        let total = library.shownDownloads.reduce(0) { $0 + $1.bytes }
        return Menu {
            Button(MenuCommand.pauseAll.title) { library.pauseAll() }
                .disabled(!library.canPauseAll)
            Button(MenuCommand.resumeAll.title) { library.resumeAll() }
                .disabled(!library.canResumeAll)
            Divider()
            Button(MenuCommand.showDownloads.title) { library.showDownloadsInFinder() }
        } label: {
            Hover { hovering in
                HStack(spacing: 6) {
                    Text(DownloadManifest.size(total)).monospacedDigit()
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(hovering ? Palette.onMedia : Palette.onMediaSecondary)
                .padding(.horizontal, 14)
                .frame(height: 36)
                .glassEffect(.regular, in: .capsule)
                .glassWash(Capsule(), hovering: hovering)
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Downloads on this Mac")
    }

    private static let taken: CGFloat = 4 + 52 + 12 + 40
}

/// The Downloads page's Pause All, Resume All and Show in Finder, which the File menu and the command bar offer too.
extension LibraryModel {
    var canPauseAll: Bool { shownDownloads.contains(where: \.state.isPausable) }
    var canResumeAll: Bool { shownDownloads.contains { $0.state == .paused } }
    func pauseAll() { pause(shownDownloads.map(\.id), asking: .pauseAllConverted) }
    /// As on iPhone and iPad, it asks first when what has come of one of them would be lost, once for all of them.
    private func pause(_ ids: [Download.ID], asking words: DestructiveWords) {
        let run: @MainActor () -> Void = { [downloads] in
            for id in ids where downloads.download(id)?.state.isPausable == true { downloads.pause(id) }
        }
        guard DownloadRules.pauseLosesPart(ids.compactMap(downloads.download)) else { return run() }
        titleMenuQuestion = (words, run)
    }
    func resumeAll() { for d in shownDownloads { downloads.resume(d.id, asked: false) } }
    func showDownloadsInFinder() { NSWorkspace.shared.open(downloadStore.root) }
}

/// Requests' poster: the accent bar inside its foot while it is on its way.
private struct DownloadPoster: View {
    let tile: DownloadTile

    var body: some View {
        TileBody(caption: tile.caption, detail: tile.line, width: RequestTile.width) {
            Artwork(ref: tile.poster)
                .aspectRatio(2 / 3, contentMode: .fit)
                .frame(width: RequestTile.width)
                .overlay(alignment: .bottom) {
                    if let fraction = tile.fraction {
                        ProgressBar(fraction: fraction, fill: .accentColor, spoken: "downloaded").padding(8)
                            .animation(Motion.easeOut(0.2), value: fraction)
                    }
                }
                .tileArt(cornerRadius: 12, mark: .none)
        }
    }
}

// MARK: Menus

/// Download, in a title's menu: one copy at once, several as a submenu, none known yet asks the servers first.
struct DownloadCopiesMenu: View {
    let item: MergedItem
    let copies: [PlayableCopy]
    @Environment(LibraryModel.self) private var library

    var body: some View {
        let copies = copies.isEmpty ? library.downloadable(library.loadedDetail(item)?.copies ?? []) : copies
        let title = ItemMenuRule.title(.download([]))
        if copies.count > 1 {
            Menu(title) { DownloadCopyButtons(item: item, copies: copies) }
        } else {
            Button(title) { ItemMenu.run(.download(copies), item: item, copies: copies, library: library, open: { _ in }) }
        }
    }
}

/// Each copy: its quality, and under it its size, server and about how long it takes.
struct DownloadCopyButtons: View {
    let item: MergedItem
    let copies: [PlayableCopy]
    @Environment(LibraryModel.self) private var library

    var body: some View {
        ForEach(copies) { copy in
            Button {
                library.startDownload(item, copy: copy)
            } label: {
                Text(copy.quality)
                Text(DownloadText.copyLine(copy, linkSpeed: Preferences.shared.streamRate(for: copy.serverID)))
            }
        }
    }
}

/// Pause, Resume, Stop, Remove, Show in Finder, Download Now or Download Next.
struct DownloadActionButton: View {
    let entry: ItemMenuEntry
    let download: Download
    @Environment(LibraryModel.self) private var library

    var body: some View {
        Button(ItemMenu.menuTitle(entry)) {
            ItemMenu.choose(entry, library: library) { [weak library] in library?.perform(entry, on: download) }
        }
    }
}

extension LibraryModel {
    /// Pause, Resume, Stop, Remove, Show in Finder, Download Now or Download Next, from a menu or the command bar.
    func perform(_ entry: ItemMenuEntry, on download: Download) {
        switch entry {
        case .pauseDownload: pause([download.id], asking: .pauseConverted(item(of: download).name))
        case .resumeDownload: downloads.resume(download.id)
        case .stopDownload, .removeDownload: removeDownload(download.id)
        case .showInFinder: showInFinder(download)
        case .downloadNow: downloads.downloadNow(download.id)
        case .downloadNext: downloads.downloadNext([download.id])
        default: break
        }
    }
}

// MARK: A title's page

/// A show page's glyph between ♡ and ⋯: the season's and the show's downloads. Filled while the show's keep rule is on.
struct EpisodesDownloadButton: View {
    let show: MergedItem
    let season: Int?
    @Environment(LibraryModel.self) private var library

    var body: some View {
        let keeping = library.rule(for: show).map { $0.count > 0 } == true
        Menu {
            SeasonDownloadMenu(show: show, season: season)
        } label: {
            Image(systemName: keeping ? "arrow.down.circle.fill" : "arrow.down.circle")
                .contentTransition(.symbolEffect(.replace))
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(GlassCapsuleStyle(circle: true))
        .help("Download Episodes")
        .accessibilityLabel("Download Episodes")
        .accessibilityValue(keeping ? "Keeping unwatched episodes" : "")
    }
}

/// Download Season (a submenu of servers when both have it) and the show's keep rule (the chosen count, from one server):
/// behind a show page's glyph and on its season tab's right-click.
struct SeasonDownloadMenu: View {
    let show: MergedItem
    let season: Int?
    @Environment(LibraryModel.self) private var library

    @AppStorage(Preferences.Key.keepDownloads.rawValue) private var storedKeepCount: Int?
    private var keepCount: Int { storedKeepCount ?? Preferences.shared.keepDownloads }

    /// Each server once, in order, but one that refused downloads.
    private func servers(_ ids: [String]) -> [String] {
        ids.reduce(into: []) { list, id in
            if !list.contains(id), !library.downloads.forbiddenServers.contains(id) { list.append(id) }
        }
    }

    var body: some View {
        // Unknown Season's episodes are downloaded one at a time, each from its own menu.
        if let season, season != EpisodesPresentation.unknownSeason {
            let page = library.detail(show)
            let episodes = page.episodes.filter { $0.representative.parentIndexNumber == season }
            // Only from a server that answered: a kept page lists the episodes of one that is away too.
            let from = servers(episodes.flatMap(\.copies).map(\.serverID)).filter(page.model.answeringServers.contains)
            let title = DownloadRules.seasonTitle(season)
            if page.model.holdsAll(episodes, in: library.hereOrComingIDs) {
                Toggle(DownloadRules.seasonInDownloads(season), isOn: .constant(true)).disabled(true)
            } else if from.count > 1 {
                Menu(title) {
                    ForEach(from, id: \.self) { id in
                        Button(library.serverName(id)) { Task { await library.downloadSeason(show, season: season, serverID: id) } }
                    }
                }
            } else {
                Button(title) {
                    if let id = from.first { Task { await library.downloadSeason(show, season: season, serverID: id) } }
                }
                .disabled(from.isEmpty)
            }
        }
        let rule = library.rule(for: show).flatMap { $0.count > 0 ? $0 : nil }
        let title = DownloadRules.keepMenuTitle(DownloadRules.nextCount(keepCount))
        let from = servers(show.copies.map(\.serverID))
        let keep = { (id: String?) in Task { await library.keepNext(show, serverID: id) } }
        if from.count > 1 {
            Menu(title) {
                ForEach(from, id: \.self) { id in
                    Toggle(library.serverName(id), isOn: Binding(get: { rule?.serverID == id }, set: { _ = keep($0 ? id : nil) }))
                }
            }
        } else {
            Toggle(title, isOn: Binding(get: { rule != nil }, set: { _ = keep($0 ? from.first : nil) }))
        }
    }
}

/// The glyph between the heart and ⋯: Download (a menu of copies when there are several), then Pause or Resume and
/// Stop while it is on its way, and once it is done, filled, with Show in Finder and Remove.
struct DownloadButton: View {
    let item: MergedItem
    let copies: [PlayableCopy]
    let download: Download?
    /// Filled only once the line's bar has filled and gone.
    @State private var shownDone: Bool

    init(item: MergedItem, copies: [PlayableCopy], download: Download?) {
        self.item = item
        self.copies = copies
        self.download = download
        _shownDone = State(initialValue: download?.state == .done)
    }

    @Environment(LibraryModel.self) private var library

    @AppStorage(Preferences.Key.playFrom.rawValue) private var playFrom: String?

    var body: some View {
        let copies = library.downloadable(copies, playFrom: playFrom)
        let queued = download == nil && copies.isEmpty ? library.queuedCopy(item) : nil
        let label = Self.label(download?.state, copies: copies.count)
        Group {
            if let download, let offer = library.downloadOffer(item) {
                Menu {
                    ForEach(ItemMenuRule.downloadEntries(offer, copies: []), id: \.self) {
                        DownloadActionButton(entry: $0, download: download)
                    }
                } label: {
                    glyph
                }
            } else if copies.count > 1 {
                Menu { DownloadCopyButtons(item: item, copies: copies) } label: { glyph }
            } else {
                Button {
                    if let copy = copies.first ?? queued { library.startDownload(item, copy: copy, away: queued != nil) }
                } label: {
                    glyph
                }
                .disabled(copies.isEmpty && queued == nil)
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(GlassCapsuleStyle(circle: true))
        .help(label)
        .accessibilityLabel(label)
        .onChange(of: download?.state == .done) { _, done in
            guard done else { return shownDone = false }
            Task {
                try? await Task.sleep(for: DownloadLine.linger)
                withAnimation(Motion.easeOut(0.2)) { shownDone = true }
            }
        }
    }

    private var glyph: some View {
        Image(systemName: shownDone && download?.state == .done ? "arrow.down.circle.fill" : "arrow.down.circle")
            .contentTransition(.symbolEffect(.replace))
    }

    static func label(_ state: DownloadState?, copies: Int) -> String {
        switch state {
        case nil: copies > 1 ? "Download a Copy" : "Download"
        case .done?: "Downloaded"
        default: "Download Options"
        }
    }
}

/// Under a movie's actions while it downloads, above the watch bar. Once done, the bar fills, then the line goes.
struct DownloadLine: View {
    let download: Download?
    let server: String
    let rate: Double?
    /// The watch bar follows: it sits 16 pt under this line, not the 26 pt it keeps from the actions.
    var aboveWatchBar = false
    @State private var finished: Bool

    /// How long a full bar stays before the line fades.
    static let linger: Duration = .milliseconds(450)

    init(download: Download?, server: String, rate: Double?, aboveWatchBar: Bool = false) {
        self.download = download
        self.server = server
        self.rate = rate
        self.aboveWatchBar = aboveWatchBar
        _finished = State(initialValue: download?.state == .done)
    }

    var body: some View {
        if let download, !(download.state == .done && finished) {
            let status = DownloadRules.statusFacts(download, server: server, rate: rate, tapRetries: false) ?? CaptionFacts(["Downloaded"])
            let fraction = DownloadRules.fraction(bytes: download.bytes, total: download.manifest.total)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(status.leading).fontWeight(.semibold)
                        .foregroundStyle(download.state.isStopped ? Palette.red : download.state.isOutOfSpace ? .orange : Palette.onMedia).lineLimit(1)
                    Spacer(minLength: 12)
                    Text(status.trailing).monospacedDigit().foregroundStyle(Palette.onMediaSecondary)
                }
                .font(.system(size: 13))
                ProgressBar(fraction: fraction, fill: .accentColor, spoken: "downloaded")
                    .animation(Motion.easeOut(0.2), value: fraction)
            }
            .frame(width: 300)
            .padding(.top, 26)
            // Leaves with the line, so the watch bar settles back under the actions as it fades.
            .padding(.bottom, aboveWatchBar ? -20 : 0)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(status.text), \(Int(fraction * 100)) percent")
            .transition(.opacity)
            .onAppear { if download.state != .done { finished = false } }
            .onChange(of: download.state == .done) { _, done in
                guard done else { return }
                Task {
                    try? await Task.sleep(for: Self.linger)
                    withAnimation(Motion.easeOut(Motion.fade)) { finished = true }
                }
            }
        }
    }
}

// MARK: Sidebar and Settings

/// The Downloads row's trailing ring while anything is on its way: all of it as one share.
struct DownloadsRing: View {
    @Environment(LibraryModel.self) private var library

    var body: some View {
        // Not what waits for somebody else to come back: the ring would stand still until then.
        let active = library.shownDownloads.filter {
            DownloadRow.of($0.state) == .downloading && !library.downloads.rests($0)
        }
        if !active.isEmpty {
            let total = active.map(\.manifest.total).sizeSum()
            let bytes = active.map(\.bytes).sizeSum()
            DownloadRing(fraction: DownloadRules.fraction(bytes: bytes, total: total), size: 13)
        }
    }
}

/// A download's share as a thin accent arc on a faint track, the size of the text beside it. The system's mini
/// progress circle drew as a pie twice the height of an 11 pt line.
struct DownloadRing: View {
    let fraction: Double
    var size: CGFloat = 10
    /// In hundredths, under a pixel at this size. Followed to the byte, its animation began anew with each of four messages
    /// a second, and the window was drawn nearly all the time anything came in.
    var share: Double { (fraction * 100).rounded(.down) / 100 }

    var body: some View {
        ZStack {
            Circle().stroke(.secondary.opacity(0.35), lineWidth: 1.5)
            Circle().trim(from: 0, to: share)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(Motion.easeOut(0.2), value: share)
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel("Downloading, \(Int(fraction * 100)) percent")
    }
}

/// Settings › Downloads: removing watched downloads (the owner's opt-in), and what downloads take, with Remove All.
struct DownloadsPane: View {
    let app: AppModel
    @AppStorage(Preferences.Key.removeWatchedDownloads.rawValue) private var storedRemoveWatched: Bool?
    @AppStorage(Preferences.Key.keepDownloads.rawValue) private var storedKeepCount: Int?
    @AppStorage(Preferences.Key.downloadQuality.rawValue) private var storedQuality: String?
    @AppStorage(Preferences.Key.downloadLimit.rawValue) private var limit = Preferences.Default.downloadLimit
    @State private var confirming = false
    private var keepCount: Int { storedKeepCount ?? Preferences.shared.keepDownloads }

    var body: some View {
        let downloads = app.library?.shownDownloads ?? []
        let total = downloads.reduce(0) { $0 + $1.bytes }
        Form {
            Section {
                Picker("Keep unwatched episodes", selection: Binding(get: { keepCount }, set: { storedKeepCount = $0 })) {
                    ForEach(DownloadRules.keepCounts, id: \.self) { Text(DownloadRules.keepTitle($0)).tag($0) }
                }
                Toggle("Remove when watched", isOn: Binding(
                    get: { storedRemoveWatched ?? Preferences.shared.removeWatchedDownloads },
                    set: { storedRemoveWatched = $0 }
                ))
            }
            Section {
                Picker("Quality", selection: Binding(
                    get: { Preferences.downloadQuality(stored: storedQuality) },
                    set: { storedQuality = $0.rawValue }
                )) {
                    ForEach(DownloadRules.Copy.allCases, id: \.self) { copy in
                        Text(copy.rawValue).tag(copy)
                    }
                }
            } footer: {
                Text("Smaller downloads use \(DownloadRules.smallerSummary).").foregroundStyle(.secondary)
            }
            Section {
                Picker("Storage limit", selection: $limit) {
                    ForEach(DownloadRules.limits, id: \.self) { Text(DownloadRules.limitTitle($0)).tag($0) }
                }
                LabeledContent("Storage used") {
                    HStack(spacing: 10) {
                        Text(DownloadManifest.size(total)).foregroundStyle(.secondary).monospacedDigit()
                        Button("Remove All…") { confirming = true }.disabled(downloads.isEmpty)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: keepCount) { _, count in
            Task { await app.library?.setKeepCount(count) }
        }
        .onChange(of: limit) { _, limit in app.library?.downloads.limit = limit }
        .confirmationDialog("Remove All Downloads?", isPresented: $confirming) {
            Button("Remove All", role: .destructive) {
                app.library?.removeAllDownloads()
            }
        } message: {
            Text("\(DownloadManifest.size(total)) of movies and episodes will be deleted from this Mac. They stay on your servers.")
        }
    }
}
