// What was changed on this Mac, as Play and the downloads have it before a server says so.
import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

@testable import KinofinUI

/// Quiet Harbour was left 61 minutes in. Taken off Continue Watching with its page open, it starts over: Play goes by
/// what the page was told a moment ago, which is from before that.
@MainActor @Test func aFilmTakenOffContinueWatchingStartsOverFromItsPage() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = FakeTransport { request in
        if request.httpMethod == "POST", request.url?.path == "/UserItems/m2/UserData" { return (204, Data()) }
        return try homeServer.handle(request)
    }
    let (_, library) = try await signedIn(folder, server: server)
    // It stands still: in a full run this can take longer than the minute a page is fresh for.
    library.now = { [now = Date.now] in now }
    let page = library.detail(try #require(library.home?.continueWatching.first { $0.title == "Quiet Harbour" }))
    await page.load()
    #expect(page.moviePlayTitle == "Resume")
    await library.removeFromContinueWatching(try #require(page.resumeItem))
    #expect(page.moviePlayTitle == "Play")
    let asked = server.requests.count
    await page.play()
    #expect(library.playing?.start == .resume(nil) && server.requests.count == asked)
}

/// While its server is still being told, it has the old place: Play asked it, and went back there.
@MainActor @Test func aFilmBeingTakenOffContinueWatchingStartsOver() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let gate = GatedTransport(
        FakeTransport { request in
            if request.httpMethod == "POST", request.url?.path == "/UserItems/m2/UserData" { return (204, Data()) }
            return try homeServer.handle(request)
        })
    let (_, library) = try await signedIn(folder, server: gate)
    let film = try #require(library.home?.continueWatching.first { $0.title == "Quiet Harbour" })
    gate.hold { $0.httpMethod == "POST" && $0.url?.path == "/UserItems/m2/UserData" }
    let removing = Task { await library.removeFromContinueWatching(film) }
    await gate.untilHeld()
    await library.play(film)
    #expect(library.playing?.start == .resume(nil))
    gate.open()
    await removing.value
}

/// A favourite its server has is in the download's own details, for when the Mac is opened with no server.
@MainActor @Test func aDownloadOnThisMacKeepsItsFavorite() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    let film = fullItem("m1")
    let store = library.downloadStore
    let manifest = DownloadManifest(itemID: film.id, serverID: "s1", sourceID: "ms-m1", container: "mkv", total: 1)
    try store.create(manifest)
    try Data([1]).write(to: store.partURL(manifest))
    try store.finish(manifest)
    store.saveItem(film, for: manifest)
    library.downloads = Downloader(store: store, configuration: StubServer.configuration, client: { _ in nil })
    for on in [true, false] {
        await library.setFavorite(try #require(library.onThisMac.first), on)
        #expect(store.item(for: manifest)?.userData?.isFavorite == on)
    }
}
