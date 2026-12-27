import Foundation
import KinofinModels
import KinofinTestSupport
import SwiftUI
import Testing

@testable import KinofinKit
@testable import KinofinUI

/// What was watched since a show's page was open reaches the page as it is kept, asked for once: a page on screen asks
/// by itself.
@MainActor @Test(arguments: [true, false]) func aKeptPageFollowsContinueWatching(open: Bool) async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (asked, finished) = (Locked(0), Locked(false))
    let server = FakeTransport { request in
        if request.url?.path == "/Shows/t1/Episodes" { asked.value += 1 }
        if finished.value, request.url?.path == "/UserItems/Resume" {
            return (200, Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8))
        }
        return try homeServer.handle(request)
    }
    let pages = PageStore(directory: folder.appending(path: "pages"))
    let (_, library) = try await signedIn(folder, server: server, pages: pages)
    let show = try #require(library.home?.recentShows.first { $0.title == "Harbour Lights" })
    await library.detail(show).load()
    await waitUntil { pages.episodes(of: "t1", server: "s1", user: "u1") != nil }
    if open { library.open(show) }
    let before = asked.value
    finished.value = true
    await library.titlesChanged()
    await waitUntil { asked.value > before }
    try await Task.sleep(for: .milliseconds(200))
    #expect(asked.value == before + 1)
}

/// An episode that came since its show's page was open, opened from Search: until the server answers the row stands where
/// Play does, and goes to the episode as it joins.
@MainActor @Test func theRowGoesToANewEpisodeAsItJoins() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let aired = Locked(false)
    let gate = GatedTransport(
        FakeTransport { request in
            let path = request.url?.path ?? ""
            if path == "/UserItems/Resume" { return (200, Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8)) }
            let answer = try homeServer.handle(request)
            guard path == "/Shows/t1/Episodes", !aired.value else { return answer }
            var page = try #require(JSONSerialization.jsonObject(with: answer.1) as? [String: Any])
            page["Items"] = (page["Items"] as? [[String: Any]])?.filter { $0["Id"] as? String != "h4e2" }
            return (200, try JSONSerialization.data(withJSONObject: page))
        })
    let pages = PageStore(directory: folder.appending(path: "pages"))
    let (_, before) = try await signedIn(folder, server: gate, pages: pages)
    await before.detail(try #require(before.home?.recentShows.first { $0.title == "Harbour Lights" })).load()
    await waitUntil { pages.episodes(of: "t1", server: "s1", user: "u1")?.count == 10 }

    let (app, library) = try await signedIn(folder, server: gate, pages: pages)
    aired.value = true
    gate.hold { ["/Items/t1", "/Shows/t1/Episodes"].contains($0.url?.path) }
    var new = episode("h4e2", show: "Harbour Lights", season: 4, number: 2, minutes: 50)
    new.seriesID = "t1"
    library.open(MergedItem(serverID: "s1", item: new))
    var stoodAtPlay = false
    _ = try await renderWindow(
        RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900),
        name: "show-new-episode", appearance: .darkAqua
    ) { window in
        let row = descendants(of: window.contentView ?? NSView()).compactMap { $0 as? NSScrollView }
            .first { ($0.documentView?.frame.width ?? 0) > $0.frame.width + 400 }
        guard let x = row?.contentView.bounds.minX else { return false }
        // Play's is the seventh, the sixth tile of 296 pt here; the new one is the second.
        if x > 1300 {
            stoodAtPlay = true
            gate.open()
        }
        return stoodAtPlay && x < 400
    }
}

/// The Mac's side of the pages kept for reading with no server, from one launch to the next. The rules are in
/// `KeptPagesTests`.
@MainActor @Test func aShowOpenedBeforeReadsWithNoServerAndPlaysWhatIsHere() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let down = Locked(false)
    let pages = PageStore(directory: folder.appending(path: "pages"))
    /// The pictures asked for of a server that isn't there.
    let asked = Locked(0)
    let server = FakeTransport { request in
        if down.value {
            if request.url?.path.contains("/Images/") == true { asked.value += 1 }
            throw JellyfinError.unreachable
        }
        return try homeServer.handle(request)
    }
    let (_, before) = try await signedIn(folder, server: server, pages: pages)
    let show = try #require(before.home?.recentShows.first { $0.title == "Harbour Lights" })
    let seen = before.detail(show)
    await seen.load()
    // What its page draws.
    let stills = seen.shownEpisodes.compactMap { StillTile.still($0.representative, width: Int(EpisodeTile.width * 2)) }
    for picture in TitlePage.art(seen.merged) + stills { #expect(await before.images.image(picture) != nil) }
    await waitUntil { pages.episodes(of: "t1", server: "s1", user: "u1")?.count == 11 }

    // The next launch, and its server gone quiet: 30 s on it is known to be away.
    let (app, library) = try await signedIn(folder, server: server, pages: pages)
    let clock = TestClock()
    library.now = { clock.date }
    down.value = true
    await library.refreshHome()
    clock.date += 30
    await library.refreshHome()
    #expect(library.unreachableIDs == ["s1"])
    let page = library.detail(show)
    #expect(page.item.overview == fullItem("t1").overview && page.item.people?.isEmpty == false)
    await page.load()
    #expect(page.episodes.count == 11 && page.season == 4 && page.nextEpisode == nil && !page.offersPlay)
    #expect(
        page.resumeItem?.representative.id == "h4e7" && library.awayNote(page.merged, playing: page.nextEpisode) != nil)
    await library.play(show)
    #expect(library.playing == nil)
    library.open(show)
    let rep = try await renderWindow(
        RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900), name: "show-kept",
        appearance: .darkAqua)
    #expect(hasContent(rep) && asked.value == 0)

    // A later one is on this Mac: Play goes on with that.
    var saved = episode("h4e9", show: "Harbour Lights", season: 4, number: 9, minutes: 50)
    saved.seriesID = "t1"
    saved.mediaSources = [MediaSource(id: "ms-h4e9", container: "mkv", mediaStreams: [])]
    let manifest = DownloadManifest(
        itemID: "h4e9", serverID: "s1", sourceID: "ms-h4e9", container: "mkv", total: 4, seriesID: "t1")
    try library.downloadStore.create(manifest)
    try Data(count: 4).write(to: library.downloadStore.partURL(manifest))
    try library.downloadStore.finish(manifest)
    library.downloadStore.saveItem(saved, for: manifest)
    library.downloads = Downloader(
        store: library.downloadStore, configuration: StubServer.configuration, client: { _ in nil })
    await page.reload()
    #expect(page.episodes.count == 11 && page.nextEpisode?.representative.id == "h4e9")
    #expect(
        page.offersPlay && page.showPlayTitle == "Play S4, E9"
            && library.awayNote(page.merged, playing: page.nextEpisode) == nil)
    await library.play(show)
    #expect(library.playingFile?.manifest.itemID == "h4e9")
    library.playing = nil

    // Its server is back while the page is open: it asks by itself, and Play goes on where the show was left.
    clock.date += 30
    _ = try await renderWindow(
        RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900), name: "show-back",
        appearance: .darkAqua
    ) { _ in
        if down.value {
            down.value = false
            Task { await library.refreshHome() }
        }
        return page.model.answeringServers == ["s1"]
    }
    #expect(page.showPlayTitle == "Resume S4, E7" && page.offersPlay)

    // Settings' one number counts the pages, its one button clears them, and signing out takes them along.
    #expect(await app.artworkCacheSize() >= pages.byteCount())
    #expect(await pages.byteCount() > 0)
    await app.clearArtwork()
    #expect(await pages.byteCount() == 0)
    await pages.keep(fullItem("t1"), server: "s1", user: "u1")
    await app.signOut(try #require(library.accounts.first))
    #expect(pages.item("t1", server: "s1", user: "u1") == nil)
}
