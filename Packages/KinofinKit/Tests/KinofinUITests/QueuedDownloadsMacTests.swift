import Foundation
import KinofinModels
import KinofinTestSupport
import Testing

@testable import KinofinKit
@testable import KinofinUI

/// Download on the Mac with no server in reach, from the tile, or from a page opened before the server went, to the file.
/// Which copy it takes is in `QueuedDownloadsTests`, the queue in `DownloadQueueTests`.
@MainActor @Test(arguments: [false, true]) func aFilmAddedWithNoServerComesOnceItIsBack(fromItsPage: Bool) async throws
{
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let down = Locked(false)
    let server = FakeTransport { request in
        if down.value { throw JellyfinError.unreachable }
        switch request.url?.path {
        case "/System/Info/Public": return (200, Data(#"{"Id":"s1","ServerName":"home","Version":"12.4.0"}"#.utf8))
        case "/Items/m1":
            var film = fullItem("m1")
            film.mediaSources = film.mediaSources?.map {
                var source = $0
                source.size = 200_000
                return source
            }
            return (200, json(film))
        default: return try homeServer.handle(request)
        }
    }
    let pages = PageStore(directory: folder.appending(path: "pages"))
    let (_, before) = try await signedIn(folder, server: server, pages: pages)
    await before.detail(try #require(before.home?.recentMovies.first { $0.title == "The Long Voyage" })).load()
    await waitUntil { pages.item("m1", server: "s1", user: "u1") != nil }

    // The next launch, and its server gone.
    let (_, library) = try await signedIn(folder, server: server, pages: pages)
    let films = try #require(library.home?.recentMovies)
    let film = try #require(films.first { $0.title == "The Long Voyage" })
    let other = try #require(films.first { $0.id != film.id })
    let files = StubServer(
        handler: StubServer.file(Data(count: 200_000), lastModified: "Wed, 02 Dec 2026 10:00:00 GMT"))
    let client = JellyfinClient(
        baseURL: files.baseURL, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T",
        transport: server)
    // Details aren't asked for on a disk as full as the one the tests may run on.
    library.downloadStore = DownloadStore(root: library.downloadStore.root, freeSpace: { 1_000_000_000_000 })
    library.downloads = Downloader(
        store: library.downloadStore, configuration: StubServer.configuration, freeSpace: { 1_000_000_000_000 },
        client: { _ in client })
    library.health.setForeground(true)
    defer { library.health.setForeground(false) }
    await library.health.check()
    // A copy whose server answers is asked for as ever.
    #expect(library.unreachableIDs.isEmpty && library.queuedCopy(film) == nil)
    if fromItsPage { await library.detail(film).load() }
    down.value = true
    await library.refreshHome()
    await library.health.check()
    #expect(library.unreachableIDs == ["s1"])

    // Its page was never open: nothing here says what file it is, so its menu has no Download, and a tap says why.
    #expect(library.queuedCopy(other) == nil)
    await library.startDownload(other)
    #expect(library.cards.cards.last?.title == TouchDownloads.cantStart && library.downloads.downloads.isEmpty)

    #expect(library.queuedCopy(film)?.serverID == "s1")
    if fromItsPage {
        // It still has its copies, and its button takes one of them.
        let page = library.detail(film)
        library.startDownload(page.merged, copy: try #require(library.downloadable(page.copies).first))
    } else {
        await library.startDownload(film)
    }
    #expect(library.downloads.downloads.map(\.state) == [.waiting(.unreachable)] && files.requests.isEmpty)
    let card = try #require(library.cards.cards.last)
    #expect(
        card.title == "Waiting to Download The Long Voyage" && card.detail == "Can’t Reach home"
            && card.action?.label == "Stop")
    // Its tile has its name meanwhile; the rest is asked for once its server is back.
    let manifest = try #require(library.downloads.downloads.first?.manifest)
    #expect(library.downloadStore.item(for: manifest)?.name == "The Long Voyage" && manifest.wantsDetails)

    down.value = false
    await library.health.check()
    await waitUntil { library.downloads.downloads.map(\.state) == [.done] }
    #expect(files.requests.count == 1)
    await waitUntil { library.downloads.downloads.first?.manifest.wantsDetails == false }
}

/// A server can say who it is and let the account have nothing, outside its hours say. It counts as back every time it is
/// asked, and the file waits until the account is let in.
@MainActor @Test func aServerThatRefusesForNowIsAskedForNoFile() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let refuses = Locked(false)
    let server = FakeTransport { request in
        if request.url?.path == "/System/Info/Public" {
            return (200, Data(#"{"Id":"s1","ServerName":"home","Version":"12.4.0"}"#.utf8))
        }
        return refuses.value ? (403, Data()) : try homeServer.handle(request)
    }
    let (_, library) = try await signedIn(folder, server: server)
    let files = StubServer(
        handler: StubServer.file(Data(count: 200_000), lastModified: "Wed, 02 Dec 2026 10:00:00 GMT"))
    let client = JellyfinClient(
        baseURL: files.baseURL, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T",
        transport: server)
    library.downloads = Downloader(
        store: library.downloadStore, configuration: StubServer.configuration, freeSpace: { 1_000_000_000_000 },
        client: { _ in client })
    library.health.setForeground(true)
    defer { library.health.setForeground(false) }
    refuses.value = true
    await library.refreshHome()
    library.downloads.add(
        [DownloadManifest(itemID: "m1", serverID: "s1", sourceID: "m1", container: "mkv", total: 200_000)], away: true)
    for _ in 1...3 { await library.health.check() }
    #expect(library.downloads.downloads.map(\.state) == [.waiting(.unreachable)] && files.requests.isEmpty)
    refuses.value = false
    await library.health.check()
    await waitUntil { library.downloads.downloads.map(\.state) == [.done] }
}

/// Waiting shows what comes next first, and Downloaded what was asked for first, whichever came first.
@MainActor @Test func theRowsFollowTheQueue() {
    var downloads = ["a", "b", "c", "d", "e"].enumerated().map { at, id in
        Download(
            manifest: DownloadManifest(
                itemID: id, serverID: "s1", sourceID: id, container: "mkv", total: 10,
                addedAt: Date(timeIntervalSince1970: Double(at))), bytes: 0, state: at < 3 ? .queued : .done)
    }
    _ = downloads.putNext(["s1/c"], after: [])
    downloads[downloads.firstIndex { $0.id == "s1/e" }!].manifest.turn = -9
    downloads.sortQueue()
    let rows = DownloadRow.rows(
        downloads, item: { BaseItem(id: $0.manifest.itemID, name: $0.manifest.itemID, serverID: "s1", type: .movie) },
        server: { $0 }, rates: [:])
    #expect(rows.flatMap { $0.1.map(\.caption) } == ["c", "a", "b", "d", "e"])
}
