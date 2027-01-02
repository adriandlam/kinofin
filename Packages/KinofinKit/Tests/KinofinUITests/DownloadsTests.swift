import AppKit
import Foundation
@testable import KinofinKit
import KinofinModels
import KinofinTestSupport
import SwiftUI
import Testing

@testable import KinofinUI

private func copy(_ server: String, _ height: Int, size: Int64? = nil) -> PlayableCopy {
    PlayableCopy(
        serverID: server, serverName: server == "s1" ? "home" : "edinburgh", itemID: "m1",
        source: MediaSource(
            id: "ms-\(server)", container: "mkv", supportsDirectPlay: true,
            mediaStreams: [MediaStream(type: "Video", index: 0, width: height * 16 / 9, height: height)], size: size))
}

private func movie(_ type: String = "Movie") -> MergedItem {
    MergedItem(id: "m1", copies: [ItemCopy(serverID: "s1", item: BaseItem(id: "m1", name: "The Long Voyage", serverID: "s1", type: ItemKind(rawValue: type)))])
}

private func download(_ item: String, total: Int64, bytes: Int64, state: DownloadState, server: String = "s1") -> Download {
    Download(manifest: DownloadManifest(itemID: item, serverID: server, sourceID: item, container: "mkv", total: total), bytes: bytes, state: state)
}

/// The menu follows the download: Download; then Pause and Stop on its way, Download Now beside them on a hotspot,
/// Resume once paused; Show in Finder and Remove when done; Resume or Remove for one the server stopped.
@Test func menuFollowsTheDownload() {
    let copies = [copy("s1", 1080), copy("s2", 2160)]
    func entries(_ offer: DownloadOffer?) -> [[ItemMenuEntry]] {
        ItemMenuRule.entries(for: movie(), copies: copies, hasTrailer: false, omit: [], download: offer)
    }
    #expect(entries(.available)[1] == [.download(copies)])
    #expect(entries(.existing(.downloading))[1] == [.pauseDownload, .stopDownload])
    #expect(entries(.existing(.waiting(.wifi)))[1] == [.downloadNow, .pauseDownload, .stopDownload])
    #expect(entries(.existing(.paused))[1] == [.resumeDownload, .stopDownload])
    #expect(entries(.existing(.done))[1] == [.showInFinder, .removeDownload])
    // What a stopped one kept goes on with Resume once the server has it again; Remove is not the only way out.
    #expect(entries(.existing(.stopped(.gone)))[1] == [.resumeDownload, .removeDownload])
    // A show has no file of its own; the page's ⋯ leaves it all to the glyph.
    #expect(entries(nil) == ItemMenuRule.entries(for: movie(), copies: copies, hasTrailer: false, omit: []))
    let page = ItemMenuRule.entries(for: movie(), copies: copies, hasTrailer: false, omit: ItemMenu.pageButtons, download: .existing(.done))
    #expect(!page.joined().contains(.showInFinder) && !page.joined().contains(.download([])))
}

/// Which titles offer it: a movie, an episode, a video; not a show; not from a server that answered 403.
@MainActor @Test func downloadOfferedForFilesOnly() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    #expect(library.downloadOffer(movie()) == .available)
    #expect(library.downloadOffer(movie("Episode")) == .available)
    #expect(library.downloadOffer(movie("Series")) == nil)
    library.downloads.downloads = [download("m1", total: 10, bytes: 4, state: .paused)]
    #expect(library.downloadOffer(movie()) == .existing(.paused))
}

/// Each copy in the menu: its size and server, and how long it takes only where that link has been measured.
@Test func copyLineSaysSizeServerAndTime() {
    let big = copy("s2", 2160, size: 58_000_000_000)
    #expect(DownloadText.copyLine(big, linkSpeed: 800_000_000) == "58 GB from edinburgh, about 10 min")
    #expect(DownloadText.copyLine(big, linkSpeed: 3_000_000) == "58 GB from edinburgh, about 42 hr 58 min")
    #expect(DownloadText.copyLine(big, linkSpeed: nil) == "58 GB from edinburgh")
    #expect(DownloadText.copyLine(copy("s1", 1080), linkSpeed: nil) == "from home")
}

/// Received and expected bytes, with time left once the rate is measured.
@Test func progressIsHonest() {
    let d = download("m1", total: 58_000_000_000, bytes: 18_000_000_000, state: .downloading)
    #expect(DownloadRules.status(d, server: "home") == "18.0 of 58.0 GB")
    #expect(DownloadRules.status(d, server: "home", rate: 5_000_000) == "18.0 of 58.0 GB, 2 hr 13 min left")
    #expect(DownloadRules.fraction(bytes: d.bytes, total: d.manifest.total) == 18.0 / 58)
    #expect(DownloadRules.waitingLine(.wifi, server: "home") == "Waiting for Wi-Fi")
}

/// The file keeps its own extension: from its path on the server, else Jellyfin's first container name.
@Test func fileKeepsItsExtension() {
    #expect(DownloadRules.fileExtension(MediaSource(id: "a", container: "mkv", path: "/media/Dune (2021).MKV")) == "mkv")
    #expect(DownloadRules.fileExtension(MediaSource(id: "a", container: "mov,mp4,m4a,3gp,3g2,mj2")) == "mov")
    #expect(DownloadRules.fileExtension(MediaSource(id: "a", container: nil, path: "/media/odd.../")) == "mkv")
    // A server names the file: only a video container's extension is taken, so Open With never runs a program.
    #expect(DownloadRules.fileExtension(MediaSource(id: "a", container: "mp4", path: "/media/Dune.command")) == "mp4")
    #expect(DownloadRules.fileExtension(MediaSource(id: "a", container: "app,pkg", path: "/media/Dune.app")) == "mkv")
}

/// Downloading, then Waiting, then Downloaded; a show's finished episodes are one tile.
@MainActor @Test func pageRowsInOrder() {
    func episode(_ id: String, _ n: Int) -> BaseItem {
        var e = BaseItem(id: id, name: "Episode \(n)", serverID: "s1", type: "Episode")
        (e.seriesID, e.seriesName, e.parentIndexNumber, e.indexNumber) = ("t1", "Harbour Lights", 4, n)
        return e
    }
    let items: [String: BaseItem] = [
        "m1": BaseItem(id: "m1", name: "The Long Voyage", serverID: "s1", type: "Movie"),
        "m2": BaseItem(id: "m2", name: "Quiet Harbour", serverID: "s1", type: "Movie"),
        "e1": episode("e1", 1), "e2": episode("e2", 2), "e3": episode("e3", 3),
    ]
    let downloads = [
        download("e1", total: 2_000_000_000, bytes: 2_000_000_000, state: .done),
        download("m2", total: 6_000_000_000, bytes: 1_000_000_000, state: .paused),
        download("m1", total: 58_000_000_000, bytes: 29_000_000_000, state: .downloading),
        download("e2", total: 3_100_000_000, bytes: 3_100_000_000, state: .done),
        download("e3", total: 2_000_000_000, bytes: 500_000_000, state: .downloading),
    ]
    let rows = DownloadRow.rows(downloads, item: { items[$0.manifest.itemID]! }, server: { _ in "home" }, rates: [:])
    #expect(rows.map(\.0) == [.downloading, .waiting, .downloaded])
    #expect(rows[0].1.map(\.caption) == ["The Long Voyage", "Harbour Lights"])
    #expect(rows[0].1.map(\.line) == ["29.0 of 58.0 GB", "S4, E3, 500 MB of 2.0 GB"])
    #expect(rows[1].1.map(\.line) == ["Paused, 17%"])
    #expect(rows[2].1.map(\.caption) == ["Harbour Lights"] && rows[2].1.map(\.line) == ["2 Episodes, 5.1 GB"])
    #expect(rows[2].1[0].item.representative.type == "Series")
    #expect(DownloadRow.rows([], item: { _ in items["m1"]! }, server: { $0 }, rates: [:]).isEmpty)
}

/// Download starts at once, with a card that names it and its size; the title goes beside the file; Stop on the card
/// takes it all back. The server is a stub: nothing leaves this Mac.
@MainActor @Test func startCardAndStop() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    let hold = Locked(true)
    let stub = StubServer(handler: StubServer.file(Data(count: 200_000), lastModified: "Wed, 02 Dec 2026 10:00:00 GMT", chunk: 1000, hold: hold))
    let client = JellyfinClient(
        baseURL: stub.baseURL, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T",
        transport: FakeTransport { _ in (500, Data()) })
    library.downloads = Downloader(
        store: library.downloadStore, configuration: StubServer.configuration, freeSpace: { 1_000_000_000_000 },
        client: { _ in client })
    library.startDownload(movie(), copy: copy("s1", 1080, size: 200_000))
    let card = try #require(library.cards.cards.last)
    #expect(card.title == "Downloading The Long Voyage" && card.detail == "200 KB" && card.action?.label == "Stop")
    #expect(library.downloadStore.item(for: try #require(library.downloads.downloads.first).manifest)?.name == "The Long Voyage")
    await waitUntil { !stub.requests.isEmpty }
    #expect(stub.requests.first?.url?.path == "/Items/ms-s1/Download")
    card.action?.run()
    hold.value = false
    #expect(library.downloads.downloads.isEmpty && library.download(of: movie()) == nil)
}

/// One downloaded copy per title: a second Download of it (a slow tile clicked twice, the copy on the other server)
/// starts nothing and brings no new card, whose Stop would delete the first.
@MainActor @Test func oneDownloadPerTitle() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    library.downloads = Downloader(
        store: library.downloadStore, configuration: StubServer.configuration, freeSpace: { 1_000_000_000_000 },
        client: { _ in nil })
    let both = MergedItem(
        id: "m1",
        copies: ["s1", "s2"].map { ItemCopy(serverID: $0, item: BaseItem(id: "m1", name: "The Long Voyage", serverID: $0, type: "Movie")) })
    library.startDownload(both, copy: copy("s1", 1080, size: 1000))
    let card = try #require(library.cards.cards.last)
    library.startDownload(both, copy: copy("s2", 2160, size: 1000))
    library.startDownload(both, copy: copy("s1", 1080, size: 1000))
    #expect(library.downloads.downloads.map(\.id) == ["s1/m1"])
    #expect(library.cards.cards.last?.id == card.id)
}

/// Without the room to keep 20 GB free, the card says it waits and why.
@MainActor @Test func startCardSaysItWaitsForSpace() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    library.downloads = Downloader(
        store: library.downloadStore, configuration: StubServer.configuration, freeSpace: { 61_000_000_000 },
        client: { _ in nil })
    library.startDownload(movie(), copy: copy("s2", 2160, size: 58_000_000_000))
    let card = try #require(library.cards.cards.last)
    #expect(card.title == "Waiting to Download The Long Voyage" && card.detail == "Not Enough Storage")
}

/// Downloads is a permanent row in Library, last, so ⌘K and the Go menu have it too.
@MainActor @Test func downloadsRowInLibrary() {
    #expect(SidebarItem.allCases.last == .downloads)
    #expect(SidebarItem.downloads.title == "Downloads" && SidebarItem.downloads.symbol == "arrow.down.circle")
}

// MARK: Snapshots

@MainActor private func filled(_ library: LibraryModel) {
    func save(_ d: Download, _ item: BaseItem) {
        library.downloadItems[d.id] = item
    }
    var harbour = BaseItem(id: "h4e3", name: "The Lamp Room", serverID: "s1", type: "Episode")
    (harbour.seriesID, harbour.seriesName, harbour.parentIndexNumber, harbour.indexNumber) = ("t1", "Harbour Lights", 4, 3)
    let list = [
        (download("m1", total: 58_000_000_000, bytes: 21_000_000_000, state: .downloading), movies[0]),
        (download("m3", total: 6_200_000_000, bytes: 1_400_000_000, state: .waiting(.wifi)), movies[2]),
        (download("m4", total: 7_100_000_000, bytes: 2_000_000_000, state: .paused), movies[3]),
        (download("m2", total: 9_400_000_000, bytes: 9_400_000_000, state: .done), movies[1]),
        (download("h4e3", total: 2_100_000_000, bytes: 2_100_000_000, state: .done), harbour),
    ]
    library.downloads.downloads = list.map(\.0)
    library.downloads.rates = ["s1/m1": 12_000_000]
    for (d, item) in list { save(d, item) }
}

@MainActor @Test func downloadsPageRowOrder() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    library.downloads = Downloader(store: library.downloadStore, configuration: StubServer.configuration, client: { _ in nil })
    filled(library)
    library.sidebar = .downloads
    let rep = try await renderWindow(
        RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900), name: "downloads",
        appearance: .darkAqua)
    #expect(hasContent(rep))
}

@MainActor @Test func downloadsEmptyState() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    library.sidebar = .downloads
    let rep = try await renderWindow(
        RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900), name: "downloads-empty",
        appearance: .darkAqua)
    #expect(hasContent(rep))
}

/// A started movie downloading: the download's line sits above the watch bar, the glyph between ♡ and ⋯.
@MainActor @Test func detailDownloadLineAboveWatchBar() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    library.downloads = Downloader(store: library.downloadStore, configuration: StubServer.configuration, client: { _ in nil })
    library.downloads.downloads = [download("m2", total: 9_400_000_000, bytes: 3_900_000_000, state: .downloading)]
    library.downloads.rates = ["s1/m2": 12_000_000]
    let quiet = try #require(library.home?.continueWatching.first { $0.title == "Quiet Harbour" })
    await library.detail(quiet).load()
    library.open(quiet)
    let rep = try await renderWindow(
        RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900), name: "movie-downloading",
        appearance: .darkAqua)
    #expect(hasContent(rep))
}

/// A show's episodes say theirs in the text line: a ring while one downloads, a filled arrow once it is here.
@MainActor @Test func episodeRowShowsDownloads() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    library.downloads = Downloader(store: library.downloadStore, configuration: StubServer.configuration, client: { _ in nil })
    library.downloads.downloads = [
        download("h4e7", total: 2_000_000_000, bytes: 1_300_000_000, state: .downloading),
        download("h4e8", total: 2_000_000_000, bytes: 2_000_000_000, state: .done),
    ]
    let show = try #require(library.home?.recentShows.first { $0.title == "Harbour Lights" })
    await library.detail(show).load()
    let episodes = library.detail(show).shownEpisodes
    #expect(library.download(of: try #require(episodes.first { $0.representative.indexNumber == 8 }))?.state == .done)
    library.open(show)
    let rep = try await renderWindow(
        RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900), name: "show-downloads",
        appearance: .darkAqua)
    #expect(hasContent(rep))
}

/// Settings › Downloads: the opt-in toggle, off, and the size with Remove All.
@MainActor @Test func downloadsPaneRenders() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    library.downloads = Downloader(store: library.downloadStore, configuration: StubServer.configuration, client: { _ in nil })
    filled(library)
    let rep = try renderWithHostingView(DownloadsPane(app: app).frame(width: 680), name: "settings-downloads", appearance: .darkAqua)
    #expect(hasContent(rep))
}

// MARK: Offline

/// A finished download, as it lies on disk: its file, its item.json, and for an episode its show's.
@MainActor private func downloaded(_ library: LibraryModel, _ item: BaseItem, series: BaseItem? = nil) throws {
    let m = DownloadManifest(itemID: item.id, serverID: "s1", sourceID: "ms-\(item.id)", container: "mkv", total: 4, seriesID: series?.id)
    try library.downloadStore.create(m)
    try Data(count: 4).write(to: library.downloadStore.partURL(m))
    try library.downloadStore.finish(m)
    library.downloadStore.saveItem(item, for: m)
    if let series { try JellyfinJSON.encoder.encode(series).write(to: try library.downloadStore.folder(m).appending(path: "series.json")) }
}

/// Home's server, gone quiet once `down` is set: failing at once, down 30 s on.
@MainActor private func offline(_ folder: URL, before: (LibraryModel) throws -> Void) async throws -> (AppModel, LibraryModel) {
    let down = Locked(false)
    let server = FakeTransport { request in
        if down.value { throw JellyfinError.unreachable }
        return try homeServer.handle(request)
    }
    let (app, library) = try await signedIn(folder, server: server)
    try before(library)
    library.downloads = Downloader(store: library.downloadStore, configuration: StubServer.configuration, client: { _ in nil })
    let clock = TestClock()
    library.now = { clock.date }
    down.value = true
    await library.refreshHome()
    clock.date += 30
    await library.refreshHome()
    #expect(library.unreachableIDs == ["s1"])
    return (app, library)
}

/// With its server down, a downloaded movie's page draws from its item.json from the first frame, and its tile stays
/// at full strength; a title that isn't downloaded still dims.
@MainActor @Test func detailFromItemJSONWhenServerDown() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    var saved = fullItem("m1")
    saved.overview = "Saved beside the file: a ferry crosses the winter sea with the last of the island's lamps."
    let (app, library) = try await offline(folder) { try downloaded($0, saved) }
    let movie = try #require(library.home?.recentMovies.first { $0.id == "m1" || $0.title == "The Long Voyage" })
    #expect(library.downloadedIDs.contains("s1/m1"))
    let page = library.detail(movie)
    #expect(page.item.overview == saved.overview && page.item.people?.count == 4)
    await page.load()
    #expect(page.item.overview == saved.overview)
    // Its file is here, so its Play is as it was with the server there.
    #expect(page.copies.map(\.itemID) == ["m1"] && page.offersPlay && library.awayNote(page.merged) == nil)
    library.open(movie)
    let rep = try await renderWindow(
        RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900), name: "movie-offline",
        appearance: .darkAqua)
    #expect(hasContent(rep))
}

/// With its server away a download plays from its file: Home's tile, its page, a playlist's entry, a link and Shortcuts.
@MainActor @Test func aDownloadPlaysWithItsServerAway() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await offline(folder) { library in
        library.display = { DisplayCapabilities(supportsHDR: true, maxHeight: 2_160) }
        var started = fullItem("m1")
        started.userData = UserData(playbackPositionTicks: 40 * minute, lastPlayedDate: .now)
        try downloaded(library, started)
    }
    let movie = try #require(library.home?.recentMovies.first { $0.title == "The Long Voyage" })
    func plays(_ how: String, _ press: () async -> Void) async {
        await press()
        #expect(library.playing?.copy.itemID == "m1" && library.playingFile?.manifest.itemID == "m1", "\(how)")
        // Other downloads from that server don't wait for a stream there isn't.
        #expect(library.downloads.streamingServer == nil)
        library.playing = nil
    }
    await plays("Home") { await library.play(movie) }
    await plays("page") {
        let page = library.detail(movie)
        await page.load()
        await page.play()
    }
    await plays("playlist") { await library.play(movie, queue: [movie]) }
    let link = KinofinLink(action: .play, serverID: "s1", itemID: "m1")
    await plays("link") { await library.follow(link, trusted: true) }
    #expect(await app.title(link)?.name == "The Long Voyage")
    #expect(await app.findTitles(named: "voyage").map(\.name) == ["The Long Voyage"])
    await plays("Resume Watching") { #expect(await app.resumeWatching() == "Playing The Long Voyage.") }
    #expect(library.cards.cards.isEmpty)

    // One that isn't here still says why.
    let other = try #require(library.home?.recentMovies.first { $0.title == "Paper Lanterns" })
    await library.play(other)
    #expect(library.playing == nil && library.cards.cards.last?.detail.hasPrefix("Can’t reach home") == true)
}

/// Most 4K downloads are HDR in an MKV, which only mpv opens: with the server there it streams, in HDR. Played from
/// Downloads the file plays.
@MainActor @Test func anHDRDownloadStreamsWhileItsServerAnswers() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    library.display = { DisplayCapabilities(supportsHDR: true, maxHeight: 2_160) }
    let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "hdr-download-\(UUID().uuidString)")))
    library.remembers = prefs
    try downloaded(library, fullItem("m1"))
    library.downloads = Downloader(store: library.downloadStore, configuration: StubServer.configuration, client: { _ in nil })
    let movie = try #require(library.home?.recentMovies.first { $0.title == "The Long Voyage" })
    // Its page has the answer already, so no wait for the server is timed here: the whole suite running takes longer than one.
    await library.detail(movie).load()
    await library.play(movie)
    #expect(library.playing?.copy.isHDR == true && library.playingFile == nil && library.downloads.streamingServer == "s1")
    library.playing = nil
    let tile = try #require(library.onThisMac.first)
    await library.play(tile, preferDownload: true)
    #expect(library.playingFile != nil && library.downloads.streamingServer == nil)
    library.playing = nil
    // Its link is too slow for it by now: the file, for a Play sent from another device too.
    for _ in 0..<20 { prefs.rememberStreamRate(1_000_000, for: "s1") }
    await library.playRemote(RemotePlay(itemIDs: ["m1"], mediaSourceID: "ms-m1"), from: "s1")
    #expect(library.playing?.copy.itemID == "m1" && library.playingFile != nil)
}

/// A download outlives its sign-in. No player can open for it, so Play says what helps, and the window stays usable.
@MainActor @Test func aDownloadFromAServerSignedOutOfSaysToSignIn() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    let item = fullItem("m1")
    library.play(item, copy: try #require(library.copies([(serverID: "s9", item: item)]).first), from: .resume(nil))
    #expect(library.playing == nil)
    await waitUntil { !library.cards.cards.isEmpty }
    #expect(library.cards.cards.last?.detail == "It’s from a server you’re not signed in to. Sign in there to play it.")
}

/// Where it stopped, and what was marked, is in the saved details at once: the next Play with no connection starts there.
@MainActor @Test func aDownloadKeepsWhereItWasLeft() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await offline(folder) { try downloaded($0, fullItem("m1")) }
    let here = try #require(library.onThisMac.first)
    let copy = try #require(library.withSaved([], of: here).first)
    #expect(library.savedUnderWay.isEmpty)
    library.noteStop(copy, at: 40 * minute, runtime: 173 * minute, credits: nil)
    let tile = try #require(library.savedUnderWay.first)
    #expect(tile.resumeTicks == 40 * minute)
    await library.play(tile)
    #expect(library.playing?.start == .resume(40 * minute))
    library.playing = nil
    await library.setPlayed(tile, true)
    #expect(library.savedUnderWay.isEmpty && library.onThisMac.first?.isPlayed == true)
    // Taken off Continue Watching, it stays off with no connection.
    library.now = { .now }
    library.noteStop(copy, at: 40 * minute, runtime: 173 * minute, credits: nil)
    await library.removeFromContinueWatching(try #require(library.savedUnderWay.first))
    #expect(library.savedUnderWay.isEmpty)
}

/// A favourite made with no server in reach waits for it, and shows meanwhile: Downloads and offline Home draw a title by
/// its saved details.
@MainActor @Test func aFavoriteMadeWithNoServerShowsHere() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await offline(folder) { try downloaded($0, fullItem("m1")) }
    for on in [true, false] {
        await library.setFavorite(try #require(library.onThisMac.first), on)
        #expect(library.onThisMac.first?.isFavorite == on && library.titles.waiting.map(\.kind) == [.favorite(on)])
    }
}

/// With no server in reach Movies and TV Shows are what is on this Mac, though neither was opened before.
@MainActor @Test func withNoServerMoviesIsWhatIsHere() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await offline(folder) { library in
        try downloaded(library, fullItem("m1"))
        var e = episode("h4e7", show: "Harbour Lights", season: 4, number: 7, minutes: 50)
        e.seriesID = "t1"
        try downloaded(library, e, series: fullItem("t1"))
    }
    #expect(library.homeModel.onlyDownloaded(nil) == true)
    let (movies, shows) = (library.grid(.movies), library.grid(.shows))
    await library.load(movies)
    #expect(movies.failed && library.items(in: movies).isEmpty)
    #expect(library.items(in: movies, onlyDownloaded: true).map(\.representative.id) == ["m1"])
    #expect(library.items(in: shows, onlyDownloaded: true).map(\.representative.type) == [.series])
}

/// Watched further on another device, a download goes on from there: from its older place, stopping sent that over the
/// newer one. Home's refresh saves it too, for when no server answers.
@MainActor @Test func aDownloadGoesOnFromWhereAnotherDeviceStopped() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    struct Page: Encodable { let Items: [BaseItem]; let TotalRecordCount: Int }
    var there = fullItem("m1")
    there.userData = UserData(playbackPositionTicks: 70 * minute, lastPlayedDate: Date(timeIntervalSince1970: 2_000))
    let (one, listed) = (json(there), json(Page(Items: [there], TotalRecordCount: 1)))
    let server = FakeTransport { request in
        if request.url?.path == "/Items/m1" { return (200, one) }
        if request.url?.path == "/Items", request.url?.query()?.contains("ids=m1") == true { return (200, listed) }
        return try homeServer.handle(request)
    }
    let (_, library) = try await signedIn(folder, server: server)
    var here = fullItem("m1")
    here.userData = UserData(playbackPositionTicks: 40 * minute, lastPlayedDate: Date(timeIntervalSince1970: 1_000))
    try downloaded(library, here)
    library.downloads = Downloader(store: library.downloadStore, configuration: StubServer.configuration, client: { _ in nil })
    // The whole suite running takes longer than the three seconds a server gets.
    library.savedWait = .seconds(300)
    let tile = try #require(library.savedUnderWay.first)
    #expect(tile.resumeTicks == 40 * minute)
    await library.play(tile, preferDownload: true)
    #expect(library.playing?.start == .resume(70 * minute) && library.playingFile != nil)
    library.playing = nil
    await library.learnDownloads()
    #expect(library.savedUnderWay.first?.resumeTicks == 70 * minute)
}

/// Home's server until it is switched off: it takes a request then, and says nothing. Edinburgh's has no titles.
private struct SwitchedOff: HTTPTransport {
    let isOff = Locked(false)
    let silent = SilentTransport(for: .seconds(30))
    private let edinburgh = FakeTransport { request in
        (200, Data((request.url?.path == "/Items/Latest" ? "[]" : #"{"Items":[],"TotalRecordCount":0}"#).utf8))
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if request.url?.host() == "edinburgh.example.com" { return try await edinburgh.send(request) }
        return isOff.value ? try await silent.send(request) : try await homeServer.send(request)
    }
}

/// A show with an episode on this Mac, its server just switched off: Play and Shuffle waited ten seconds for the
/// show's page and three more for the episode. `alone`: with no other server, which doesn't have the show.
@MainActor @Test(arguments: [true, false]) func aDownloadedShowPlaysWithoutItsServer(alone: Bool) async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = SwitchedOff()
    let app = makeApp(transport, folder: folder)
    for (id, name) in [("s1", "home"), ("s2", "edinburgh")].prefix(alone ? 1 : 2) {
        await app.accounts.add(
            Account(
                serverID: id, serverName: name, baseURL: URL(string: "https://\(name).example.com")!, userID: "u1",
                userName: "alex", primaryImageTag: nil), token: "T")
    }
    await app.start()
    let library = try #require(app.library)
    await library.refreshHome()
    var saved = episode("h4e8", show: "Harbour Lights", season: 4, number: 8, minutes: 50)
    saved.seriesID = "t1"
    saved.mediaSources = [MediaSource(id: "ms-h4e8", container: "mkv", supportsDirectPlay: true)]
    try downloaded(library, saved, series: fullItem("t1"))
    library.downloads = Downloader(
        store: library.downloadStore, configuration: StubServer.configuration, client: { _ in nil })
    let show = try #require(library.home?.recentShows.first { $0.title == "Harbour Lights" })
    #expect(library.failingIDs.isEmpty)
    transport.isOff.value = true
    for shuffled in [false, true] {
        library.playing = nil
        await Waits.$pace.withValue(0.1) {
            if shuffled { await library.shuffle(show) } else { await library.play(show) }
        }
        #expect(library.playing?.item.id == "h4e8" && library.playingFile != nil)
    }
    // Asked for the show, and not once more for its episode.
    #expect(transport.silent.waitedOut == 0 && !transport.silent.paths.contains("/Items/h4e8"))
}

/// A quit, or a server going away, just after Download: what didn't come is asked for again, the subtitles inside the
/// film too, and where it was left meanwhile stays.
@MainActor @Test func savedDetailsAreAskedForAgain() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    var item = fullItem("m1")
    item.mediaSources = [MediaSource(id: "ms-m1", container: "mkv", mediaStreams: [MediaStream(type: "Subtitle", index: 2, codec: "subrip", language: "eng")])]
    let served = json(item)
    let server = FakeTransport { request in
        let path = request.url?.path ?? ""
        if path == "/Items/m1" { return (200, served) }
        if path.contains("/Subtitles/2/") { return (200, Data("1\n00:00:01,000 --> 00:00:02,000\nHello\n".utf8)) }
        return try homeServer.handle(request)
    }
    let (_, library) = try await signedIn(folder, server: server)
    library.downloadStore = DownloadStore(root: library.downloadStore.root, freeSpace: { 1_000_000_000_000 })
    item.userData = UserData(playbackPositionTicks: 40 * minute)
    try downloaded(library, item)
    library.downloads = Downloader(store: library.downloadStore, configuration: StubServer.configuration, client: { _ in nil })
    let manifest = try #require(library.downloads.downloads.first?.manifest)
    #expect(manifest.wantsDetails)
    await library.refreshHome()
    let subs = try library.downloadStore.folder(manifest).appending(path: "subs")
    await waitUntil { library.downloads.downloads.first?.manifest.detailsAt != nil }
    #expect(try FileManager.default.contentsOfDirectory(atPath: subs.path).count == 1)
    #expect(library.downloadStore.item(for: manifest)?.userData?.playbackPositionTicks == 40 * minute)
}

/// item.json is from the click; the title Home cached knows what happened since. With the server down the page keeps
/// the newer position and favourite, never the click's.
@MainActor @Test func savedPageKeepsTheNewerWatchState() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    var saved = fullItem("m1")
    saved.userData = UserData()
    let (_, library) = try await offline(folder) { try downloaded($0, saved) }
    let cached = try #require(library.home?.recentMovies.first { $0.id == "m1" || $0.title == "The Long Voyage" })
    let movie = cached.updatingUserData {
        $0.playbackPositionTicks = 36_000_000_000
        $0.isFavorite = true
    }
    let page = library.detail(movie)
    #expect(page.item.userData?.isFavorite == true)
    await page.load()
    #expect(page.merged.resumeTicks == 36_000_000_000 && page.merged.isFavorite)
    #expect(page.item.userData?.isFavorite == true)
}

/// A show whose server is down opens on its saved page with the episodes downloaded from it; its tile and theirs stay
/// lit through `downloadedIDs`.
@MainActor @Test func showFromSavedEpisodesWhenServerDown() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    var e8 = episode("h4e8", show: "Harbour Lights", season: 4, number: 8, minutes: 50, name: "The Long Night")
    e8.seriesID = "t1"
    e8.mediaSources = [MediaSource(id: "ms-h4e8", container: "mp4", mediaStreams: [])]
    let (app, library) = try await offline(folder) { try downloaded($0, e8, series: fullItem("t1")) }
    #expect(library.downloadedIDs.isSuperset(of: ["s1/h4e8", "s1/t1"]))
    let show = try #require(library.home?.recentShows.first { $0.title == "Harbour Lights" })
    let page = library.detail(show)
    await page.load()
    #expect(page.item.overview == fullItem("t1").overview)
    #expect(page.episodes.map(\.representative.id) == ["h4e8"] && page.season == 4)
    #expect(library.awayNote(page.merged, playing: page.nextEpisode) == nil)
    await library.play(show)
    #expect(library.playingFile?.manifest.itemID == "h4e8")
    library.playing = nil
    library.open(show)
    let rep = try await renderWindow(
        RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900), name: "show-offline",
        appearance: .darkAqua)
    #expect(hasContent(rep))
}

/// Home with its server away: what is on this Mac, what is under way first. A click there plays; Home is back when the
/// server is.
@MainActor @Test func offlineHomeShowsWhatIsHere() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await offline(folder) { library in
        var started = fullItem("m1")
        started.userData = UserData(playbackPositionTicks: 40 * minute, lastPlayedDate: .now)
        try downloaded(library, started)
        var seen = fullItem("m2")
        seen.userData = UserData(played: true, lastPlayedDate: .now)
        try downloaded(library, seen)
        for n in 7...8 {
            let watched: Int64 = n == 7 ? 20 : 5
            var e = episode(
                "h4e\(n)", show: "Harbour Lights", season: 4, number: n, minutes: 50, watched: watched)
            e.seriesID = "t1"
            e.userData?.lastPlayedDate = .now.addingTimeInterval(n == 7 ? -600 : -1200)
            try downloaded(library, e, series: fullItem("t1"))
        }
    }
    #expect(library.homeModel.isOffline && library.homeModel.lastReached != nil)
    #expect(library.savedUnderWay.map(\.representative.id) == ["m1", "h4e7"])
    #expect(Set(library.onThisMac.map(\.title)) == ["The Long Voyage", "Quiet Harbour", "Harbour Lights"])
    let rep = try await renderWindow(
        RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900), name: "home-offline",
        appearance: .darkAqua)
    #expect(hasContent(rep))
    library.homeModel.online = false
    _ = try await renderWindow(
        RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900), name: "home-no-network",
        appearance: .darkAqua)
    // Deleted in the Finder: the show goes on with the other one started.
    let gone = try #require(library.downloads.downloads.first { $0.manifest.itemID == "h4e7" })
    let file = try SavedFile(store: library.downloadStore, manifest: gone.manifest).url
    try FileManager.default.removeItem(at: file)
    #expect(library.savedUnderWay.map(\.representative.id) == ["m1", "h4e8"])
}

/// Continue Watching on offline Home is the only place a film's wide picture is drawn: it is saved with the download.
@MainActor @Test func aFilmsStillIsSavedForOfflineHome() throws {
    var film = fullItem("m1")
    film.imageTags = ["Primary": "p", "Thumb": "t"]
    let still = try #require(StillTile.still(film, width: Int(StillTile(item: MergedItem(serverID: "s1", item: film)).width * 2)))
    #expect(LibraryModel.savedArt(film, series: nil).contains(still))
}

/// The server refused the session: its downloads still play, so Home shows them, with the way to sign in again.
@MainActor @Test func offlineHomeShowsWhatIsHereWhenSignedOut() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let refused = Locked(false)
    let server = FakeTransport { request in refused.value ? (401, Data()) : try homeServer.handle(request) }
    let (app, library) = try await signedIn(folder, server: server)
    var started = fullItem("m1")
    started.userData = UserData(playbackPositionTicks: 40 * minute, lastPlayedDate: .now)
    try downloaded(library, started)
    library.downloads = Downloader(store: library.downloadStore, configuration: StubServer.configuration, client: { _ in nil })
    refused.value = true
    await library.refreshHome()
    #expect(library.homeModel.allSignedOut)
    let rep = try await renderWindow(
        RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900), name: "home-signed-out",
        appearance: .darkAqua)
    #expect(hasContent(rep))
    await library.play(try #require(library.savedUnderWay.first))
    #expect(library.playingFile?.manifest.itemID == "m1")
}

/// Nothing downloaded: the page every other list has, not two empty rows.
@MainActor @Test func offlineHomeWithNothingHereSaysWhy() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await offline(folder) { _ in }
    #expect(library.homeModel.isOffline && library.onThisMac.isEmpty)
    let rep = try await renderWindow(
        RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900), name: "home-offline-empty",
        appearance: .darkAqua)
    #expect(hasContent(rep))
}

/// What the tiles read: finished downloads, by their title and by their show; one on its way lights nothing.
@MainActor @Test func onlyFinishedDownloadsLightTiles() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    library.downloads = Downloader(store: library.downloadStore, configuration: StubServer.configuration, client: { _ in nil })
    var e = download("h4e8", total: 4, bytes: 4, state: .done)
    e.manifest.seriesID = "t1"
    library.downloads.downloads = [e, download("m2", total: 4, bytes: 1, state: .downloading)]
    #expect(library.downloadedIDs == ["s1/h4e8", "s1/t1"])
}

/// A Smaller download starts over after a pause: Pause and Pause All ask first, as on iPhone and iPad, once for all of
/// them. One that goes on where it stopped is paused at once.
@MainActor @Test func aPauseThatLosesWhatCameAsksFirst() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    library.downloads = Downloader(
        store: library.downloadStore, configuration: StubServer.configuration, client: { _ in nil })
    var smaller = download("m1", total: 10, bytes: 9, state: .downloading)
    smaller.manifest.convertedBitrate = DownloadRules.smallerBitrate
    let original = download("m2", total: 10, bytes: 9, state: .downloading)
    var states: [DownloadState] { library.downloads.downloads.map(\.state) }

    library.downloads.downloads = [smaller, original]
    library.perform(.pauseDownload, on: original)
    #expect(library.titleMenuQuestion == nil && states == [.downloading, .paused])
    library.perform(.pauseDownload, on: smaller)
    #expect(library.titleMenuQuestion?.words == .pauseConverted(library.item(of: smaller).name))
    #expect(states == [.downloading, .paused])
    library.titleMenuQuestion?.run()
    #expect(states == [.paused, .paused])

    library.titleMenuQuestion = nil
    library.downloads.downloads = [smaller, original]
    library.pauseAll()
    #expect(library.titleMenuQuestion?.words == .pauseAllConverted && states == [.downloading, .downloading])
    library.titleMenuQuestion?.run()
    #expect(states == [.paused, .paused])

    library.titleMenuQuestion = nil
    library.downloads.downloads = [original]
    library.pauseAll()
    #expect(library.titleMenuQuestion == nil && states == [.paused])
}
