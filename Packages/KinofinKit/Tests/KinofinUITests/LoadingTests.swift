import AppKit
import Foundation
import KinofinModels
import SwiftUI
@testable import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinUI

/// Home's fixture server behind a gate, signed in and with Home loaded. `asked` is every request so far.
@MainActor private func gatedLibrary(_ folder: URL) async -> (LibraryModel, GatedTransport, FakeTransport) {
    // Its genres answer, with none: no server answering them is Explore's Can't Reach Your Servers, not a page.
    let server = FakeTransport { request in
        request.url?.path == "/Genres" ? (200, Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8)) : try homeServer.handle(request)
    }
    let gate = GatedTransport(server)
    let store = AccountStore(
        file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain(), service: "t"))
    await store.add(
        Account(
            serverID: "s1", serverName: "home", baseURL: URL(string: "https://jellyfin.example.com")!, userID: "u1",
            userName: "alex", primaryImageTag: nil), token: "T1")
    let library = makeLibrary(
        accounts: store, identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"), transport: gate,
        cache: HomeCache(file: folder.appending(path: "home.json")),
        imageCache: DiskImageCache(directory: folder.appending(path: "images")))
    await library.refreshHome()
    return (library, gate, server)
}

/// A title asked for by its ID ("/Items/m1"), not one of Home's lists ("/Items/Latest").
private func isItem(_ request: URLRequest) -> Bool {
    let parts = request.url?.path.split(separator: "/") ?? []
    return parts.count == 2 && parts[0] == "Items" && !["Latest", "Resume", "Filters"].contains(parts[1])
}

/// A show's episodes are asked for with the show, not after it: one wait before its page is whole, not two.
@MainActor @Test func aShowsEpisodesAreAskedForWithTheShow() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, gate, server) = await gatedLibrary(folder)
    let show = try #require(library.home?.recentShows.first { $0.title == "Harbour Lights" })
    gate.hold(isItem)
    let model = library.detail(show)
    let load = Task { await model.load() }
    await gate.untilHeld()
    for _ in 0..<50 { await Task.yield() }
    #expect(server.requests.contains { $0.url?.path.hasSuffix("/Episodes") == true }, "the episodes wait for the show")
    gate.open()
    await load.value
    #expect(model.loaded && !model.episodes.isEmpty && model.seasons.count == 2)
}

/// A movie's extras come with the rest of its page: answered after the movie, the row dropped in over a cast already
/// up and pushed it down.
@MainActor @Test func extrasLandWithThePageNotAfterIt() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, gate, server) = await gatedLibrary(folder)
    let movie = try #require(library.home?.recentMovies.first { $0.title == "The Long Voyage" })
    gate.hold { $0.url?.path.hasSuffix("/SpecialFeatures") == true }
    let model = library.detail(movie)
    let asked = ContinuousClock.now
    let load = Task { await model.load() }
    await gate.untilHeld()
    for _ in 0..<200 where !server.requests.contains(where: isItem) { await Task.yield() }
    for _ in 0..<50 { await Task.yield() }
    #expect(server.requests.contains(where: isItem))
    // It waits for them so long and no longer, which a busy machine can use up right here.
    #expect(model.copies.isEmpty || .now - asked > PageBuilder.patience, "the movie showed before its extras")
    gate.open()
    await load.value
    await waitUntil { model.extras.count == 3 }
    #expect(!model.copies.isEmpty)
}

/// A server slow to find them holds the page back a moment, not for as long as it takes: Play waits for the page. They
/// join it when they come, asked for once.
@MainActor @Test func slowExtrasDontHoldPlay() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, gate, server) = await gatedLibrary(folder)
    let page = library.detail(try #require(library.home?.recentMovies.first { $0.title == "The Long Voyage" }))
    gate.hold { $0.url?.path.hasSuffix("/SpecialFeatures") == true }
    let play = Task { await page.play() }
    await waitUntil { library.playing != nil }
    #expect(library.playing?.item.id == "m1" && page.loaded && page.extras.isEmpty && gate.held == 1)
    gate.open()
    await play.value
    await waitUntil { page.extras.count == 3 }
    #expect(server.requests.filter { $0.url?.path.hasSuffix("/SpecialFeatures") == true }.count == 1)
}

/// A tile pointed at has its page fetched; the page then opens with nothing more to ask, and Play starts at once.
/// After a minute, or once something has played, it is asked for again.
@MainActor @Test func aPagePointedAtOpensWithNothingToAsk() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, _, server) = await gatedLibrary(folder)
    let movie = try #require(library.home?.recentMovies.first)
    // Two askers at once (the pointer, then the click) share one fetch.
    async let first: Void = library.prefetch(movie)
    async let second: Void = library.detail(movie).load()
    _ = await (first, second)
    let asked = server.requests.filter(isItem).count
    #expect(asked == 1 && library.detail(movie).loaded)
    await library.detail(movie).load()
    await library.play(movie)
    #expect(library.playing?.item.id == library.detail(movie).item.id)
    #expect(server.requests.filter(isItem).count == asked)
    // Something has played: where it stopped is only on the server. The grids ask again too.
    library.playing = nil
    await library.load(library.grid(.movies))
    let listed = server.requests.count
    await library.load(library.grid(.movies))
    #expect(server.requests.count == listed)
    await library.afterPlayback()
    let after = server.requests.count
    await library.load(library.grid(.movies))
    #expect(server.requests.count > after)
    await library.detail(movie).load()
    #expect(server.requests.filter(isItem).count == asked + 1)
    // And a page a minute old is asked for again.
    let then = Date()
    library.now = { then.addingTimeInterval(PageBuilder.freshFor + 1) }
    await library.detail(movie).load()
    #expect(server.requests.filter(isItem).count == asked + 2)
    // So is one whose title was just marked watched: what is Up Next is the servers' word. A favourite changes
    // nothing they know better, and asks for nothing.
    #expect(library.detail(movie).isFresh)
    await library.setFavorite(movie, true)
    #expect(library.detail(movie).isFresh && library.detail(movie).merged.isFavorite)
    await library.setPlayed(movie, true)
    #expect(!library.detail(movie).isFresh)
}

/// Continue Watching's click plays an episode: pointing at it fetches the episode's own copies with its show's page,
/// and Play then asks for nothing.
@MainActor @Test func anEpisodePointedAtPlaysWithNothingToAsk() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, _, server) = await gatedLibrary(folder)
    let show = try #require(library.home?.recentShows.first { $0.title == "Harbour Lights" })
    await library.detail(show).load()
    let episode = try #require(library.detail(show).nextEpisode)
    await library.prefetch(episode, plays: true)
    let asked = server.requests.count
    #expect(server.requests.contains { $0.url?.path == "/Items/\(episode.representative.id)" })
    await library.play(episode)
    #expect(library.playing?.item.id == episode.representative.id)
    #expect(server.requests.count == asked)
}

/// The first card of Continue Watching is what Home is mostly opened for, and no page comes before its click: what Play
/// needs is asked for while Home stands there. The first extra on a title's page is not: nobody asked for it.
@MainActor @Test func theFirstCardPlaysWithNothingToAsk() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, _, server) = await gatedLibrary(folder)
    let movie = try #require(library.home?.recentMovies.first)
    let extra = try #require(library.home?.recentMovies.last)
    let (_, page) = offscreen(ExtrasShelf(extras: [extra]).environment(library))
    let (_, window) = offscreen(
        Shelf(title: "Continue Watching", items: [movie], plays: true, continuesWatching: true) { StillTile(item: $0) }
            .environment(library))
    defer { (window.contentView, page.contentView) = (nil, nil) }
    await waitUntil { library.loadedDetail(movie) != nil }
    try await Task.sleep(for: .milliseconds(200))
    #expect(library.loadedDetail(extra) == nil && extra != movie)
    let asked = server.requests.count
    await library.play(movie)
    #expect(library.playing != nil && server.requests.count == asked)
}

/// ⌘K's Return on an episode plays it, as Up Next's click does, from where it was left; a show or a movie still opens
/// its page.
@MainActor @Test func theCommandBarPlaysAnEpisode() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, _, _) = await gatedLibrary(folder)
    let show = try #require(library.home?.recentShows.first { $0.title == "Harbour Lights" })
    await library.detail(show).load()
    let episode = try #require(library.detail(show).nextEpisode)
    let bar = CommandBarModel(library: library)
    bar.run(.title(episode), play: false) {}
    await waitUntil { library.playing != nil }
    #expect(library.playing?.item.id == episode.representative.id)
    #expect(library.path.isEmpty, "the episode opened its show's page")
    bar.run(.title(show), play: false) {}
    #expect(library.path.count == 1)
}

/// Once Home is up, Movies and TV Shows are fetched behind it, so their grids open full; Explore reads the same
/// Movies list and asks for it no second time.
@MainActor @Test func theLibrariesAreFetchedBehindHome() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, _, server) = await gatedLibrary(folder)
    func lists(_ type: String) -> Int {
        server.requests.filter { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            return request.url?.path == "/Items" && query.contains { $0.name == "includeItemTypes" && $0.value == type }
                && query.contains { $0.name == "startIndex" }
        }.count
    }
    await library.warmUp()
    #expect(library.grid(.movies).loaded && library.grid(.shows).loaded)
    let (movies, shows) = (lists("Movie"), lists("Series"))
    #expect(movies > 0 && shows > 0)
    await library.load(library.grid(.movies))
    await library.loadExplore()
    #expect(library.explore.genres != nil)
    #expect(lists("Movie") == movies && lists("Series") == shows)
}

/// The lists a launch goes by. `launched`: Home is up, they are there, and what was asked for of them is saved. `lists`: what was
/// asked for whole. The sidebar's playlists aren't one of them: Home brings those.
private let launchLists = [GridKind.movies, .shows, .collections, .favorites]
@MainActor private func launched(_ folder: URL) async -> (library: LibraryModel, lists: () -> [String]) {
    let (library, _, server) = await gatedLibrary(folder)
    await library.warmUp()
    await waitUntil { launchLists.allSatisfy { library.grid($0).loaded } && library.explore.genres != nil }
    await saved(library)
    return (library, {
        server.requests.compactMap { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard request.url?.path == "/Items", query.contains(where: { $0.name == "startIndex" }) else { return nil }
            let type = query.first { $0.name == "includeItemTypes" }?.value ?? ""
            return type == "Playlist" ? nil : type
        }
    })
}
@MainActor private func saved(_ library: LibraryModel) async {
    for kind in launchLists { await library.grid(kind).saved() }
}

/// The next launch has them from what this one saved: it fetched every library whole again, each time. A page opened asks,
/// as ever, and so does the launch for a library Home has just named a new title of.
@MainActor @Test func theNextLaunchUsesTheListsThisOneSaved() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let first = await launched(folder)
    #expect(Set(first.lists()).isSuperset(of: ["Movie", "Series", "BoxSet"]))

    let next = await launched(folder)
    #expect(next.lists().isEmpty, "\(next.lists())")
    for kind in launchLists { #expect(next.library.grid(kind).all == first.library.grid(kind).all) }
    // Searched at once; but no download learns a mark from a list this old.
    #expect(next.library.heldForSearch()?.contains { $0.title == "Sequel 10" } == true)
    #expect(next.library.heldForSearch(saved: false)?.contains { $0.title == "Sequel 10" } == false)
    await next.library.load(next.library.grid(.movies))
    #expect(next.lists() == ["Movie"])
    #expect(next.library.heldForSearch(saved: false)?.contains { $0.title == "Sequel 10" } == true)

    // Searched, it asks for both once, as their pages do: a film deleted since was found all day.
    let searched = await launched(folder).library, lists = { launchLists.filter { searched.grid($0).isSaved } }
    #expect(lists() == launchLists)
    searched.search.text = "s"
    searched.search.text = "sequel"
    await searched.search.settled()
    await waitUntil { lists() == [.collections, .favorites] }
}

/// What was watched or marked in one run is on its server, and in the lists saved before it stood as it was. The next launch asks
/// for those that can have it: not for every film after an episode.
@MainActor @Test func theNextLaunchAsksForWhatThisOneChanged() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let first = await launched(folder).library
    await first.setFavorite(try #require(first.home?.recentMovies.first), true)
    await saved(first)

    let second = await launched(folder)
    #expect(second.lists().contains("Movie") && !second.lists().contains("Series"), "\(second.lists())")
    let server = try #require(second.library.detailServers.first)
    let episode = BaseItem(id: "e1", name: "Pilot", serverID: server.id, type: .episode)
    let copy = PlayableCopy(serverID: server.id, serverName: server.name, itemID: episode.id, source: MediaSource(id: "e1", container: "mkv"))
    await second.library.reportWaits(nil, item: episode, copy: copy, copies: [copy], servers: [server])
    await saved(second.library)

    let third = await launched(folder)
    #expect(third.lists().contains("Series") && !third.lists().contains("Movie"), "\(third.lists())")
    #expect(await launched(folder).lists().isEmpty)
}

/// A film plays on in the small window beside its page. Play goes on from where it is by now, not from where it was as the
/// page was opened.
@MainActor @Test func playAsksOnceTheTitleHasGotFurtherThanItsPage() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, _, server) = await gatedLibrary(folder)
    let movie = try #require(library.home?.recentMovies.first)
    await library.play(movie)
    let request = try #require(library.playing)
    await library.detail(movie).load()
    let asked = server.requests.count(where: isItem)
    await library.reportWaits(nil, item: request.item, copy: request.copy, copies: request.copies, servers: library.detailServers)
    await library.play(movie)
    #expect(server.requests.count(where: isItem) == asked + 1 && library.detail(movie).isFresh)
}

/// A page still on its way offers Play at full strength, and a click then waits for it: Play dimmed and came back a
/// moment later, as if the title couldn't play. Dimmed is for a title the servers have answered for with nothing.
@MainActor @Test func aPageStillLoadingOffersPlay() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, gate, _) = await gatedLibrary(folder)
    let movie = try #require(library.home?.recentMovies.first)
    let show = try #require(library.home?.recentShows.first { $0.title == "Harbour Lights" })
    gate.hold(isItem)
    for title in [movie, show] {
        let model = library.detail(title)
        #expect(!model.loaded && model.offersPlay)
        let click = Task { await model.play() }
        await gate.untilHeld()
        #expect(library.playing == nil)
        gate.open()
        await click.value
        #expect(model.loaded && library.playing != nil, "\(title.title)")
        library.playing = nil
        gate.hold(isItem)
    }
    gate.open()
    // The servers answered, and there is nothing to play: now it is dimmed.
    let gone = ItemCopy(serverID: "s1", item: BaseItem(id: "zz9", name: "Gone", serverID: "s1", type: "Movie"))
    let empty = library.detail(MergedItem(id: "x", copies: [gone]))
    await empty.load()
    #expect(empty.loaded && !empty.offersPlay)
}

/// The first row down a column of a render whose pixel isn't the page's own colour, from `from` points down.
private func firstMark(in rep: NSBitmapImageRep, x: CGFloat, from: CGFloat) -> CGFloat? {
    let scale = CGFloat(rep.pixelsWide) / 1440
    func channels(_ y: Int) -> [CGFloat] {
        guard let color = rep.colorAt(x: Int(x * scale), y: y)?.usingColorSpace(.sRGB) else { return [] }
        return [color.redComponent, color.greenComponent, color.blueComponent]
    }
    let page = channels(rep.pixelsHigh - 4)
    for y in Int(from * scale)..<rep.pixelsHigh where zip(channels(y), page).contains(where: { abs($0 - $1) > 0.04 }) {
        return CGFloat(y) / scale
    }
    return nil
}

/// A show's page still on its way has the shape it will have: the season tabs' line is held, so the stills stay
/// where they are when the seasons land. They dropped 35 pt.
@MainActor @Test func aShowStillLoadingHoldsItsShape() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let gate = GatedTransport(FakeTransport { try homeServer.handle($0) })
    let app = makeApp(gate, folder: folder)
    await app.accounts.add(
        Account(
            serverID: "s1", serverName: "home", baseURL: URL(string: "https://jellyfin.example.com")!, userID: "u1",
            userName: "alex", primaryImageTag: nil), token: "T1")
    await app.start()
    let library = try #require(app.library)
    await library.refreshHome()
    let show = try #require(library.home?.recentShows.first { $0.title == "Harbour Lights" })
    gate.hold { $0.url?.path.hasPrefix("/Items/t") == true || $0.url?.path.hasPrefix("/Shows/") == true }
    library.open(show)
    // Home's Continue Watching already says which episode resumes: Play and the watch bar say so at once, and the
    // hero's words don't climb 45 pt when the episodes land.
    let model = library.detail(show)
    #expect(!model.loaded && model.showPlayTitle == "Resume S4, E7" && model.watchBar?.timeLeft == "21 min left")
    let size = CGSize(width: 1440, height: 900)
    let loading = try await renderWindow(RootView(app: app).frame(width: 1440, height: 900), size: size, name: "show-loading", appearance: .darkAqua)
    #expect(!library.detail(show).loaded)
    gate.open()
    for _ in 0..<400 where !library.detail(show).loaded { try await Task.sleep(for: .milliseconds(5)) }
    let loaded = try await renderWindow(RootView(app: app).frame(width: 1440, height: 900), size: size, name: "show-loaded", appearance: .darkAqua)
    // Down the middle of the second still, from under the tabs' line: the still's top edge.
    let (before, after) = (firstMark(in: loading, x: 760, from: 480), firstMark(in: loaded, x: 760, from: 480))
    #expect(before != nil && after != nil)
    #expect(abs((before ?? 0) - (after ?? 100)) <= 1, "the stills moved from \(before ?? -1) to \(after ?? -1)")
}

/// The first row down a column, between `from` and `to` points, where the render is white: the top of the hero's
/// title or of the Play button.
private func firstWhite(in rep: NSBitmapImageRep, x: CGFloat, from: CGFloat, to: CGFloat) -> CGFloat? {
    let scale = CGFloat(rep.pixelsWide) / 1440
    for y in Int(from * scale)..<Int(to * scale) {
        guard let color = rep.colorAt(x: Int(x * scale), y: y)?.usingColorSpace(.sRGB) else { continue }
        if min(color.redComponent, color.greenComponent, color.blueComponent) > 0.92 { return CGFloat(y) / scale }
    }
    return nil
}

/// A click on Home's hero opens the movie's page with the hero where it was: the same picture at the same size, the
/// title, the facts, the synopsis and Play on the same lines. They jumped 40 to 70 pt and the synopsis dropped out of
/// the hero (owner, 2026-12-02: "layout shifting between clicking details and on a specific page for a movie").
@MainActor @Test func theHeroStaysPutFromHomeToAMoviesPage() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    let size = CGSize(width: 1440, height: 900)
    let home = try await renderWindow(RootView(app: app).frame(width: 1440, height: 900), size: size, name: "hero-home", appearance: .darkAqua)
    let movie = try #require(library.home?.hero.first)
    #expect(movie.representative.type == "Movie")
    await library.detail(movie).load()
    // Its picture landed, as the hero's pointer-rest fetch has it: the grids warming behind Home share the downloads.
    for ref in TitlePage.art(library.detail(movie).merged) { _ = await library.images.image(ref) }
    library.open(movie)
    let page = try await renderWindow(RootView(app: app).frame(width: 1440, height: 900), size: size, name: "hero-page", appearance: .darkAqua)
    for (what, x, from) in [("the title", CGFloat(268), CGFloat(300)), ("Play", 330, 540)] {
        let (before, after) = (firstWhite(in: home, x: x, from: from, to: 700), firstWhite(in: page, x: x, from: from, to: 700))
        #expect(before != nil && after != nil, "\(what) wasn't found")
        #expect(abs((before ?? 0) - (after ?? 100)) <= 1, "\(what) moved from \(before ?? -1) to \(after ?? -1)")
    }
    // The picture behind them too: the same crop under the same shade.
    func shade(_ rep: NSBitmapImageRep) -> [Int] {
        let scale = CGFloat(rep.pixelsWide) / 1440
        let color = rep.colorAt(x: Int(900 * scale), y: Int(360 * scale))?.usingColorSpace(.sRGB)
        return [color?.redComponent, color?.greenComponent, color?.blueComponent].map { Int(($0 ?? 0) * 255) }
    }
    #expect(zip(shade(home), shade(page)).allSatisfy { abs($0 - $1) <= 2 }, "\(shade(home)) became \(shade(page))")
}

/// A started movie's bar hangs under Play and the hero is that much taller: with it the title, the facts and Play
/// stood 54 pt higher than on Home and on every other movie's page.
@MainActor @Test func aStartedMoviesBarHangsUnderPlay() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    let size = CGSize(width: 1440, height: 900)
    let home = try await renderWindow(RootView(app: app).frame(width: 1440, height: 900), size: size, name: "hero-home", appearance: .darkAqua)
    let started = try #require(library.home?.continueWatching.first { $0.representative.type == "Movie" })
    library.open(started)
    let page = try await renderWindow(
        RootView(app: app).frame(width: 1440, height: 900), size: size, name: "hero-page-started", appearance: .darkAqua)
    #expect(library.detail(started).watchBar != nil)
    let (before, after) = (firstWhite(in: home, x: 330, from: 540, to: 700), firstWhite(in: page, x: 330, from: 540, to: 700))
    #expect(before != nil && abs((before ?? 0) - (after ?? 100)) <= 1, "Play moved from \(before ?? -1) to \(after ?? -1)")
}

/// Every episode's tile is as tall as the next, whatever it has to say: a season whose synopses are hidden, or
/// missing, was shorter than one with three lines, and the cast under the row moved with each season picked.
@MainActor @Test func everyEpisodeTileIsAsTallAsTheNext() {
    func height(_ overview: String?, hiddenBehind next: BaseItem? = nil) -> CGFloat {
        var episode = BaseItem(id: "e2", name: "Low Water", serverID: "s1", type: "Episode")
        (episode.parentIndexNumber, episode.indexNumber, episode.overview) = (1, 2, overview)
        let tile = EpisodeTile(episode: MergedItem(id: "e2", copies: [ItemCopy(serverID: "s1", item: episode)]), behind: next)
        return NSHostingView(rootView: tile).fittingSize.height
    }
    var first = BaseItem(id: "e1", name: "The Keeper", serverID: "s1", type: "Episode")
    (first.parentIndexNumber, first.indexNumber) = (1, 1)
    let long = String(repeating: "The lighthouse keeps its own hours as the winter storms close in. ", count: 6)
    let heights = [height(long), height("Short."), height(nil), height(long, hiddenBehind: first)]
    #expect(Set(heights.map { ($0 * 2).rounded() }).count == 1, "\(heights)")
}

/// A season picked to the right of the one showing brings its episodes in from the right, one to the left from the
/// left; specials, last in the row, count as last.
@Test func aSeasonArrivesFromItsTabsSide() {
    #expect(ShowView.arrivesFromTrailing(from: 1, to: 2, in: [1, 2, 0]))
    #expect(!ShowView.arrivesFromTrailing(from: 2, to: 1, in: [1, 2, 0]))
    #expect(ShowView.arrivesFromTrailing(from: 2, to: 0, in: [1, 2, 0]) && !ShowView.arrivesFromTrailing(from: 0, to: 1, in: [1, 2, 0]))
    #expect(ShowView.arrivesFromTrailing(from: nil, to: 1, in: [1, 2]))
}

/// The sideways scroll views in `view`, the widest content first.
@MainActor private func rows(in view: NSView) -> [NSScrollView] {
    var found: [NSScrollView] = []
    func walk(_ view: NSView) {
        if let scroll = view as? NSScrollView, let content = scroll.documentView, content.frame.width > scroll.contentView.bounds.width + 1 {
            found.append(scroll)
        }
        view.subviews.forEach(walk)
    }
    walk(view)
    return found.sorted { ($0.documentView?.frame.width ?? 0) > ($1.documentView?.frame.width ?? 0) }
}

/// A season's row arrives where it stays: at the next episode to watch from its first frame. Scrolled there once it
/// had appeared, the season holding that episode slid sideways as it came in and no other season did (owner,
/// 2026-12-02: "season 1 to season 2 then back to season 1 don't have consistent transition animations").
@MainActor @Test func aSeasonsRowArrivesWhereItStays() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    let show = try #require(library.home?.recentShows.first { $0.title == "Harbour Lights" })
    let model = library.detail(show)
    await model.load()
    library.open(show)
    let window = farWindow(RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900))
    defer { window.orderOut(nil) }
    let root = try #require(window.contentView)
    // Season 4's ten episodes; season 3 is one, and nothing else on the page is as wide.
    func row() -> NSScrollView? { rows(in: root).first { ($0.documentView?.frame.width ?? 0) > 2800 } }
    #expect(model.season == 4 && model.seasons == [3, 4])
    await waitUntil { row() != nil }
    model.season = 3
    await waitUntil { row() == nil }
    model.season = 4
    await waitUntil { row() != nil }
    var seen: [CGFloat] = []
    for _ in 0..<120 {
        if let x = row()?.contentView.bounds.origin.x.rounded(), seen.last != x { seen.append(x) }
        try await Task.sleep(for: .milliseconds(4))
    }
    #expect(seen.count == 1 && (seen.first ?? 0) > 100, "the row was at \(seen)")
    // The season left still fades out over its 0.1 s: its transition runs with no animation over the page.
    let went = ContinuousClock.now
    model.season = 3
    await waitUntil { row() == nil }
    #expect(ContinuousClock.now - went > .milliseconds(50), "the old row was gone after \(ContinuousClock.now - went)")
}

/// An episode opened from Search or a playlist stands first in its season's row, which stood at the next one to watch;
/// the show opened by its poster starts there again.
@MainActor @Test func anEpisodeOpenedStandsFirstInItsSeasonsRow() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    let show = try #require(library.home?.recentShows.first { $0.title == "Harbour Lights" })
    let model = library.detail(show)
    await model.load()
    let window = farWindow(RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900))
    defer { window.orderOut(nil) }
    let root = try #require(window.contentView)
    func row() -> NSScrollView? { rows(in: root).first { ($0.documentView?.frame.width ?? 0) > 2800 } }
    func start(_ item: MergedItem) async throws -> CGFloat {
        library.path = []
        await waitUntil { row() == nil }
        // A page pushed while the last one is still leaving is dropped.
        try await Task.sleep(for: .milliseconds(600))
        library.open(item)
        // SwiftUI misses a change that lands right behind a window's update, until another draws the same view (measured
        // 2026-12-25: 20 of 537 pages opened just after the window came up). The app started by a link showed its page
        // 98 times of 98; here nothing else changed, and the page stayed away for good.
        try await gesture(until: row() != nil) { library.cards.show(CornerCard(title: item.title)) }
        await waitUntil { row() != nil }
        return row()?.contentView.bounds.origin.x ?? .infinity
    }
    let next = try await start(show)
    let first = try #require(model.shownEpisodes.first)
    #expect(first.id != model.nextEpisode?.id)
    // The fixture's episodes don't say whose they are.
    let opened = try await start(MergedItem(id: first.id, copies: first.copies.map { copy in
        var item = copy.item
        item.seriesID = show.copies.first { $0.serverID == copy.serverID }?.item.id
        return ItemCopy(serverID: copy.serverID, item: item)
    }))
    #expect(opened < next - 100, "the row was at \(opened), the next one's place is \(next)")
    #expect(try await start(show) == next)
}

/// A title favourited joins Favorites at once, before the servers have been told: Favorites only patched the titles
/// it already held, and opened without it until it was asked again.
@MainActor @Test func favouritingPutsTheTitleInFavoritesAtOnce() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, gate, _) = await gatedLibrary(folder)
    let favorites = library.grid(.favorites)
    await library.load(favorites)
    let movie = try #require(library.home?.recentMovies.first { !$0.isFavorite })
    #expect(!library.items(in: favorites).contains { $0.id == movie.id })
    gate.hold { _ in true }
    let favourite = Task { await library.setFavorite(movie, true) }
    await waitUntil { gate.held > 0 }
    #expect(library.items(in: favorites).contains { $0.id == movie.id }, "Favorites waited on the servers")
    gate.open()
    await favourite.value
}

/// A page's load already on its way when a title is marked brings the servers' word from before the mark: assigned,
/// it took the mark back off for the minute the page counts as fresh.
@MainActor @Test func aDetailLoadInFlightDoesNotUndoAMark() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, gate, _) = await gatedLibrary(folder)
    let movie = try #require(library.home?.recentMovies.first { !$0.isPlayed })
    let page = library.detail(movie)
    gate.hold(isItem)
    let load = Task { await page.load() }
    await waitUntil { gate.held > 0 }
    let mark = Task { await library.titles.change(movie, .played(true)) }
    await waitUntil { page.merged.isPlayed }
    gate.open()
    await load.value
    #expect(page.merged.isPlayed && page.item.userData?.played == true, "the load took the mark back off")
    #expect(await mark.value == .sent && page.merged.isPlayed)
}

/// Marked while Home is refreshing: the refresh on its way was asked before the mark and lands without it, and the
/// refresh the mark asks for was dropped because one was running.
@MainActor @Test func aMarkDuringAHomeRefreshIsNotUndone() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, gate, server) = await gatedLibrary(folder)
    let movie = try #require(library.home?.recentMovies.first { !$0.isPlayed })
    func shown() -> Bool? { library.home?.recentMovies.first { $0.id == movie.id }?.isPlayed }
    gate.hold { $0.url?.path == "/UserItems/Resume" }
    let refresh = Task { await library.refreshHome() }
    await waitUntil { gate.held > 0 }
    let asked = server.requests.filter { $0.url?.path == "/UserItems/Resume" }.count
    let watched = Task { await library.setPlayed(movie, true) }
    await waitUntil { shown() == true }
    gate.open()
    await refresh.value
    #expect(shown() == true, "the refresh on its way took the mark back off")
    await watched.value
    #expect(server.requests.filter { $0.url?.path == "/UserItems/Resume" }.count > asked, "the mark's own refresh was dropped")
}

/// Resting on a collection, a person or a folder fetches the grid it opens, with its first posters, so the click
/// opens it full: hovering one fetched nothing, and its page opened on grey tiles.
@MainActor @Test func restingOnACollectionLoadsItsGrid() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, _, server) = await gatedLibrary(folder)
    func item(_ id: String, _ type: String) -> MergedItem {
        MergedItem(id: id, copies: [ItemCopy(serverID: "s1", item: BaseItem(id: id, name: id, serverID: "s1", type: ItemKind(rawValue: type)))])
    }
    let (box, person, shelf) = (item("b1", "BoxSet"), item("p1", "Person"), item("f1", "Folder"))
    #expect(LibraryDestination.item(box) == .grid(.collection(box)) && LibraryDestination.item(person) == .grid(.person(person)))
    #expect(LibraryDestination.item(shelf) == .grid(.folder(shelf)) && LibraryDestination.item(item("m9", "Movie")) == .title(item("m9", "Movie")))
    await library.prefetch(box)
    #expect(library.grid(.collection(box)).loaded)
    let asked = server.requests.count
    library.open(box)
    #expect(library.path == [.grid(.collection(box))])
    await library.load(library.grid(.collection(box)))
    #expect(server.requests.count == asked)
}

/// Every sidebar grid is fetched behind Home, the folders Show Folders shows instead of Movies included, and Explore
/// with them; Home's next step (the Trakt Watchlist) never waits behind Explore.
// The limit is longer than the whole suite takes: its tests share the main actor, and a minute's wait here ran out in the queue.
@MainActor @Test(.timeLimit(.minutes(5))) func warmUpLoadsEverySidebarGrid() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, gate, _) = await gatedLibrary(folder)
    let suite = "warm-\(UUID().uuidString)"
    let prefs = Preferences(defaults: try #require(testDefaults(suiteName: suite)))
    prefs.folderViews = [.movies]
    library.remembers = prefs
    gate.hold { $0.url?.path == "/Genres" }
    // Explore's answer is held: waiting for it, this never came back.
    await library.warmUp()
    await waitUntil { [GridKind.movies, .shows, .collections, .favorites].allSatisfy { library.grid($0).loaded } }
    #expect(library.grid(.movies).showsFolders == true && library.grid(.shows).showsFolders == false)
    #expect(library.explore.genres == nil)
    gate.open()
    await waitUntil { library.explore.genres != nil }
}

/// After playback, Home is asked again only once the player's last report has landed: asked sooner, the server
/// answered with where things stood before, and an episode just finished stayed in Continue Watching.
@MainActor @Test func homeIsAskedAfterThePlayersLastReport() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, _, server) = await gatedLibrary(folder)
    func asked() -> Int { server.requests.filter { $0.url?.path.hasSuffix("/Resume") == true }.count }
    let before = asked()
    var whenReported = -1
    await library.afterPlayback {
        try? await Task.sleep(for: .milliseconds(80))
        whenReported = asked()
    }
    #expect(whenReported == before, "Home was asked before the report landed")
    #expect(asked() == before + 1)
}

/// Home shown again within a minute asks nothing: Home, Movies and back cost five requests a time. After a minute it
/// asks, and a change made here (something played or marked) asks at once.
@MainActor @Test func homeShownAgainSoonAsksNothing() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, _, server) = await gatedLibrary(folder)
    // Home's own alone: what the launch asks for the other pages can still come in.
    func asked() -> Int { server.requests.filter { $0.url?.path.hasSuffix("/Resume") == true }.count }
    let before = asked()
    await library.refreshHome(unlessFresh: true)
    #expect(asked() == before)
    await library.refreshHome()
    #expect(asked() == before + 1)
    let then = Date()
    library.now = { then.addingTimeInterval(HomeSnapshotBuilder.freshFor + 1) }
    await library.refreshHome(unlessFresh: true)
    #expect(asked() == before + 2)
}

/// Movies and TV Shows each open sorted as they were left, the next launch too. A collection's order is its own.
@MainActor @Test func aLibraryOpensSortedAsItWasLeft() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)")))
    let (library, _, _) = await gatedLibrary(folder)
    library.remembers = prefs
    let movies = library.grid(.movies)
    #expect(movies.choice == GridChoice())
    movies.choice.sort = .title
    movies.choice.ascending = true
    library.grid(.collections).choice.sort = .year
    let (next, _, _) = await gatedLibrary(folder)
    next.remembers = prefs
    #expect(next.grid(.movies).choice.sort == .title && next.grid(.movies).choice.ascending)
    #expect(next.grid(.shows).choice.sort == .dateAdded && next.grid(.collections).choice.sort == .title)
}

/// Signing out ends the session on the server too: forgotten only on this Mac, the token went on working.
@MainActor @Test func signingOutEndsTheSessionOnTheServer() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = FakeTransport { _ in (204, Data()) }
    let app = makeApp(server, folder: folder)
    let account = Account(
        serverID: "s1", serverName: "home", baseURL: URL(string: "https://jellyfin.example.com")!, userID: "u1", userName: "alex",
        primaryImageTag: nil)
    await app.accounts.add(account, token: "T1")
    await app.signOut(account)
    await waitUntil { server.requests.contains { $0.url?.path == "/Sessions/Logout" } }
    let ended = try #require(server.requests.first { $0.url?.path == "/Sessions/Logout" })
    #expect(ended.httpMethod == "POST" && ended.value(forHTTPHeaderField: "Authorization")?.contains("T1") == true)
}

/// Signing out of any server forgets the grids' saved lists: they hold its titles.
@MainActor @Test func signingOutForgetsTheSavedLists() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let app = makeApp(FakeTransport { _ in (204, Data()) }, folder: folder)
    let cache = HomeCache(file: folder.appending(path: "home.json"))
    let (home, away) = (
        Account(serverID: "s1", serverName: "home", baseURL: URL(string: "https://a.example.com")!, userID: "u1", userName: "alex", primaryImageTag: nil),
        Account(serverID: "s2", serverName: "away", baseURL: URL(string: "https://b.example.com")!, userID: "u2", userName: "alex", primaryImageTag: nil))
    await app.accounts.add(home, token: "T1")
    await app.accounts.add(away, token: "T2")
    cache.makeListsFolder()
    cache.saveList(["Arrival"], as: "movies")
    await app.signOut(away)
    #expect(cache.loadList("movies", as: [String].self) == nil)
}

// MARK: Search

private func found(_ id: String, _ name: String, _ type: String = "Movie") -> MergedItem {
    MergedItem(id: id, copies: [ItemCopy(serverID: "s1", item: BaseItem(id: id, name: name, serverID: "s1", type: ItemKind(rawValue: type)))])
}

/// The servers' answers, handed over when the test says. A question given up leaves the line, as a request does: it
/// stayed there on a slow machine, took the answer meant for the next one, and the test never ended.
@MainActor private final class Answers {
    private var waiting: [(id: UUID, question: CheckedContinuation<SearchResults, Never>)] = []
    private var ready: [SearchResults] = []

    func next() async -> SearchResults {
        if !ready.isEmpty { return ready.removeFirst() }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { waiting.append((id, $0)) }
        } onCancel: {
            Task { @MainActor in
                guard let at = waiting.firstIndex(where: { $0.id == id }) else { return }
                waiting.remove(at: at).question.resume(returning: SearchResults())
            }
        }
    }

    func send(_ results: SearchResults) {
        if waiting.isEmpty { ready.append(results) } else { waiting.removeFirst().question.resume(returning: results) }
    }
}

/// Titles answer as they are typed, from the lists already held: nothing waits on a server (it lagged a round trip
/// behind every key). What only the servers know (episodes, people) joins when they answer, and until they do, what
/// they found for the text before stays where it still answers. "No Results" waits for the servers' word.
@MainActor @Test func searchAnswersAsItIsTyped() async throws {
    let held = [found("1", "Tidewater"), found("2", "Low Tide"), found("3", "Harbour Lights")]
    let server = Answers()
    var opened: [String] = []
    let model = SearchModel(held: { held }) { _ in await server.next() }
    model.open = { opened.append($0.title) }
    model.text = "tid"
    await waitUntil { model.shownTerm == "tid" }
    #expect(model.results?.top.map(\.title) == ["Tidewater", "Low Tide"] && model.searching && !model.nothingFound)
    // Return opens the best match, without waiting for anything.
    model.submit()
    #expect(opened == ["Tidewater"])
    var known = SearchResults()
    (known.top, known.episodes) = ([held[0], held[1]], [found("e1", "Tide Pool", "Episode"), found("e2", "Tidings", "Episode")])
    server.send(known)
    await model.settled()
    #expect(!model.searching && model.results?.episodes.count == 2)
    model.text = "tide"
    await waitUntil { model.shownTerm == "tide" }
    #expect(model.results?.top.map(\.title) == ["Tidewater", "Low Tide"] && model.results?.episodes.map(\.title) == ["Tide Pool"])
    model.text = "zzz"
    await waitUntil { model.shownTerm == "zzz" }
    #expect(model.results?.isEmpty == true && !model.nothingFound)
    server.send(SearchResults())
    await model.settled()
    #expect(model.nothingFound)
    model.text = ""
    #expect(model.results == nil && !model.nothingFound)
}

/// A sidebar row ends the search, the row already chosen too: with results up no row is lit, and each leads out.
@MainActor @Test func aSidebarRowEndsTheSearch() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, _, _) = await gatedLibrary(folder)
    library.search.text = "harbour"
    library.go(to: .home)
    #expect(library.search.text.isEmpty && library.sidebar == .home)
    library.search.text = "harbour"
    library.go(to: .movies)
    #expect(library.search.text.isEmpty && library.sidebar == .movies)
}

/// Search works from any page. Its results come up over whatever page is showing, a title's too (typed there, they
/// drew underneath it and nothing changed), and typing more brings them back over a page opened from them. Emptied,
/// they go and what was under them is there again; Back from them empties the field.
@MainActor @Test func resultsComeOverWhateverPageIsUp() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, _, _) = await gatedLibrary(folder)
    let (show, tide) = (found("9", "Harbour Lights", "Series"), found("1", "Tidewater"))
    // Each a turn after the letter, which draws first.
    library.search.text = "tid"
    #expect(library.path.isEmpty, "the results page was built in the keystroke")
    await waitUntil { library.path == [.search] }
    library.search.text = ""
    #expect(library.path == [.search])
    await waitUntil { library.path.isEmpty }
    library.open(show)
    library.search.text = "tid"
    await waitUntil { library.path == [.item(show), .search] }
    library.open(tide)
    #expect(library.path == [.item(show), .search, .item(tide)])
    library.search.text = "tide"
    await waitUntil { library.path == [.item(show), .search] }
    // Emptied over a page opened from them: that page stays, and Back from it is the page before the search.
    library.open(tide)
    library.search.text = ""
    await waitUntil { library.path == [.item(show), .item(tide)] }
    // Back from the results.
    library.search.text = "tid"
    await waitUntil { library.path.last == .search }
    library.path.removeLast()
    #expect(library.search.text.isEmpty && library.path == [.item(show), .item(tide)])
}

/// The field is the window's own search field, there on every page, a title's too: it was a toolbar item of the
/// sidebar's pages only, so a title's page had no search at all (owner, 2026-12-02: "the search feels off"). ⌘F
/// gives it the keys, and it keeps them while the results come up under what is typed.
@MainActor @Test func theSearchFieldIsOnEveryPage() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    let show = try #require(library.home?.recentShows.first { $0.title == "Harbour Lights" })
    let window = farWindow(RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900))
    defer { window.orderOut(nil) }
    func hasField() -> Bool { window.toolbar?.items.contains { $0 is NSSearchToolbarItem } == true }
    await waitUntil { hasField() }
    library.open(show)
    await waitUntil { library.path == [.item(show)] }
    for _ in 0..<20 { await Task.yield() }
    try await Task.sleep(for: .milliseconds(600))
    #expect(hasField())
    app.focusSearch()
    await waitUntil { window.firstResponder is NSText }
    let editor = window.firstResponder
    library.search.text = "har"
    await waitUntil { library.path == [.item(show), .search] }
    try await Task.sleep(for: .milliseconds(600))
    #expect(window.firstResponder === editor && hasField())
}

/// Results coming up unlight the sidebar's row, and SwiftUI empties the stack when the row's selection changes: that
/// pop took the results, the text typed and the page they were typed over, a moment after they came up.
@MainActor @Test func resultsStayUpInTheWindow() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    let show = try #require(library.home?.recentShows.first { $0.title == "Harbour Lights" })
    let window = farWindow(RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900))
    defer { window.orderOut(nil) }
    await waitUntil { window.toolbar?.items.contains { $0 is NSSearchToolbarItem } == true }
    library.search.text = "har"
    await waitUntil { library.path == [.search] }
    try await Task.sleep(for: .milliseconds(600))
    #expect(library.path == [.search] && library.search.text == "har", "typed over Home")
    library.search.text = ""
    await waitUntil { library.path.isEmpty }
    library.open(show)
    await waitUntil { library.path == [.item(show)] }
    try await Task.sleep(for: .milliseconds(300))
    library.search.text = "har"
    await waitUntil { library.path == [.item(show), .search] }
    try await Task.sleep(for: .milliseconds(600))
    #expect(library.path == [.item(show), .search] && library.search.text == "har", "typed over a title's page")
    library.search.text = ""
    await waitUntil { library.path == [.item(show)] }
    try await Task.sleep(for: .milliseconds(600))
    #expect(library.path == [.item(show)], "emptied, the page under them went too")
}

/// Marked watched shows at once wherever the title is on screen, as the corner card already says: a show's episode
/// tiles and Search's results waited on three network phases.
@MainActor @Test func aMarkShowsOnEveryTileAtOnce() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, gate, _) = await gatedLibrary(folder)
    let show = try #require(library.home?.recentShows.first { $0.title == "Harbour Lights" })
    let page = library.detail(show)
    await page.load()
    let episode = try #require(page.episodes.first { !$0.isPlayed })
    library.search.text = "harbour"
    await library.search.settled()
    #expect(library.search.results?.top.first { $0.id == show.id }?.isFavorite == false)
    gate.hold { _ in true }
    let watched = Task { await library.setPlayed(episode, true) }
    await gate.untilHeld()
    #expect(page.episodes.first { $0.id == episode.id }?.isPlayed == true, "the episode's tile waited on the servers")
    gate.open()
    await watched.value
    gate.hold { _ in true }
    let favourite = Task { await library.setFavorite(show, true) }
    await gate.untilHeld()
    #expect(library.search.results?.top.first { $0.id == show.id }?.isFavorite == true, "Search's tile waited on the servers")
    gate.open()
    await favourite.value
}

/// ⌘K's titles answer as they are typed, from the lists already held, as the toolbar's search does: they waited on
/// the servers. Seerr is asked too, for what isn't in the library, and nothing typed waits on it.
@MainActor @Test func theCommandBarsTitlesAnswerAsTheyAreTyped() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, gate, _) = await gatedLibrary(folder)
    for kind in [GridKind.movies, .shows] { await library.load(library.grid(kind)) }
    let seerr = FakeTransport { _ in (200, Data(#"{"results":[]}"#.utf8)) }
    await library.useSeerr(SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("K"), transport: seerr))
    gate.hold { _ in true }
    let bar = CommandBarModel(library: library)
    bar.query = "harbour"
    await waitUntil { bar.search.results != nil }
    #expect(bar.search.results?.top.first?.title == "Harbour Lights", "the bar's titles waited on the servers")
    gate.open()
    await bar.search.settled()
    #expect(!seerr.requests.isEmpty)
}

/// Undo pressed while the mark it undoes is still on its way stays undone: the mark's own second patch, once its
/// servers answered, put it back on.
@MainActor @Test func undoingAMarkStillOnItsWayStaysUndone() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, gate, _) = await gatedLibrary(folder)
    let movie = try #require(library.home?.recentMovies.first { !$0.isPlayed })
    let page = library.detail(movie)
    gate.hold { $0.httpMethod == "POST" && $0.url?.path.hasPrefix("/UserPlayedItems/") == true }
    let watched = Task { await library.setPlayed(movie, true) }
    await waitUntil { gate.held > 0 }
    // One write after another: the undo waits for the mark it undoes, and shows at once.
    let undone = Task { await library.setPlayed(movie, false) }
    await waitUntil { !page.merged.isPlayed }
    gate.open()
    await watched.value
    await undone.value
    #expect(!page.merged.isPlayed, "the mark undone came back")
}

/// A title favourited while Favorites is being asked for again stays in it: the list on its way was asked before the
/// favourite, and replaced the one holding it.
@MainActor @Test func aTitleFavouritedDuringARefreshStaysInFavorites() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, gate, _) = await gatedLibrary(folder)
    let favorites = library.grid(.favorites)
    await library.load(favorites)
    let movie = try #require(library.home?.recentMovies.first { !$0.isFavorite })
    let then = Date()
    library.now = { then.addingTimeInterval(GridRules.freshFor + 1) }
    gate.hold { $0.url?.path == "/Items" && $0.url?.query?.contains("IsFavorite") == true }
    let refresh = Task { await library.load(favorites) }
    await waitUntil { gate.held > 0 }
    await library.setFavorite(movie, true)
    gate.open()
    await refresh.value
    #expect(library.items(in: favorites).contains { $0.id == movie.id }, "the refresh dropped the new favourite")
}

/// Coming back to the app asks again for the grid on screen once its list is stale, and only that one: a grid left up
/// for an hour showed the hour-old list until it was left and opened again.
@MainActor @Test func activationReloadsOnlyAStaleVisibleGrid() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, _, server) = await gatedLibrary(folder)
    func lists(_ type: String) -> Int {
        server.requests.filter { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            return request.url?.path == "/Items" && query.contains { $0.name == "includeItemTypes" && $0.value == type }
                && query.contains { $0.name == "startIndex" }
        }.count
    }
    library.sidebar = .movies
    for kind in [GridKind.movies, .shows] { await library.load(library.grid(kind)) }
    let (movies, shows) = (lists("Movie"), lists("Series"))
    await library.becameActive()
    #expect(lists("Movie") == movies, "a fresh list was asked for again")
    let then = Date()
    library.now = { then.addingTimeInterval(GridRules.freshFor + 1) }
    await library.becameActive()
    #expect(lists("Movie") > movies && lists("Series") == shows)
}

/// An open Favorites is asked for beside Home: what was marked on another device came into it only after all of Home
/// and the playlists.
@MainActor @Test func activationRenewsAnOpenGridBesideHome() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, gate, server) = await gatedLibrary(folder)
    func lists() -> Int { server.requests.count { $0.url?.query()?.contains("IsFavorite") == true } }
    library.sidebar = .favorites
    await library.load(library.grid(.favorites))
    let asked = lists()
    let then = Date()
    library.now = { then.addingTimeInterval(GridRules.freshFor + 1) }
    gate.hold { $0.url?.path == "/Items/Latest" }
    let active = Task { await library.becameActive() }
    await gate.untilHeld()
    await waitUntil { lists() > asked }
    // Home gives a held question up after ten seconds: then the grid was asked for too.
    #expect(library.homeModel.isRefreshing)
    gate.open()
    await active.value
    #expect(asked > 0 && lists() == asked + 1)
}

/// Home sends a favourite that waited for its server. Asked for before that, the list would come without it, and stand
/// so for five minutes.
@MainActor @Test func aWaitingFavouriteIsSentBeforeItsGridIsAskedFor() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let offline = Locked(false)
    let server = FakeTransport { request in
        if offline.value { throw JellyfinError.unreachable }
        return request.url?.path == "/System/Info/Public"
            ? (200, Fixture.data("public-info.json")) : try homeServer.handle(request)
    }
    let (_, library) = try await signedIn(folder, server: server)
    library.sidebar = .favorites
    await library.load(library.grid(.favorites))
    let movie = try #require(library.home?.recentMovies.first { !$0.isFavorite })
    offline.value = true
    await library.setFavorite(movie, true)
    offline.value = false
    try #require(library.waiting.count == 1)
    let before = server.requests.count
    let then = Date()
    library.now = { then.addingTimeInterval(GridRules.freshFor + 1) }
    await library.becameActive()
    let asked = server.requests.dropFirst(before)
    let sent = try #require(asked.firstIndex { $0.httpMethod == "POST" && $0.url?.path.contains("Favorite") == true })
    let listed = try #require(asked.firstIndex { $0.url?.query()?.contains("IsFavorite") == true })
    #expect(sent < listed)
}

/// Asleep, a Mac isn't told what was watched elsewhere, or added: Play on a show's open page started the episode
/// already seen on the TV. Awake it asks again for the page on screen, and for a grid that has gone stale.
@MainActor @Test func awakeAgainWhatIsOnScreenIsAskedFor() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, _, server) = await gatedLibrary(folder)
    func asked(_ path: String, _ types: String? = nil) -> Int {
        server.requests.count { request in
            guard let url = request.url, url.path == path else { return false }
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            return types == nil || query.contains { $0.name == "includeItemTypes" && $0.value == types }
        }
    }
    let show = try #require(library.home?.recentShows.first { $0.title == "Harbour Lights" })
    library.open(show)
    await library.detail(show).load()
    let before = asked("/Shows/t1/Episodes")
    await library.becameActive()
    #expect(asked("/Shows/t1/Episodes") == before)
    await library.woke()
    #expect(asked("/Shows/t1/Episodes") == before + 1)

    library.go(to: .movies)
    await library.load(library.grid(.movies))
    let lists = asked("/Items", "Movie")
    try #require(lists > 0)
    await library.woke()
    #expect(asked("/Items", "Movie") == lists, "a fresh list was asked for again")
    let then = Date()
    library.now = { then.addingTimeInterval(GridRules.freshFor + 1) }
    await library.woke()
    #expect(asked("/Items", "Movie") > lists)
}

/// A Mac wakes before its network is up. Behind another app nothing asks whether its server is there, and an open page
/// said it couldn't load until Try Again was pressed: it stays as it was, and asks once Kinofin is in front. In front, a
/// question that is lost is followed by another.
@MainActor @Test func anOpenPageOutlivesAQuestionThatIsLost() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (offline, losing) = (Locked(false), Locked(0))
    let server = FakeTransport { request in
        if offline.value { throw JellyfinError.unreachable }
        if losing.value > 0, isItem(request) {
            losing.value -= 1
            throw JellyfinError.unreachable
        }
        return request.url?.path == "/System/Info/Public"
            ? (200, Fixture.data("public-info.json")) : try homeServer.handle(request)
    }
    let (_, library) = try await signedIn(folder, server: server)
    library.health.setForeground(true)
    await library.health.check()
    library.health.setForeground(false)
    let movie = try #require(library.home?.recentMovies.first)
    library.open(movie)
    let page = library.detail(movie)
    await page.load()
    try #require(page.isFresh && page.offersPlay)

    offline.value = true
    await library.woke()
    #expect(page.offersPlay && page.emptyNote == nil && !page.isFresh && library.failingIDs.isEmpty)
    offline.value = false
    library.health.setForeground(true)
    defer { library.health.setForeground(false) }
    await library.becameActive()
    #expect(page.isFresh && page.offersPlay)

    page.model.expire()
    losing.value = 1
    await page.load()
    #expect(losing.value == 0 && page.isFresh && page.offersPlay)
}

/// Search open under a film just played asks again too: only its server knows where the film was left.
@MainActor @Test func searchFollowsAFilmPlayedFromIt() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, _, server) = await gatedLibrary(folder)
    func searches() -> Int { server.requests.count { $0.url?.query()?.contains("searchTerm=") == true } }
    library.search.text = "long"
    await library.search.settled()
    await waitUntil { library.path == [.search] }
    library.open(try #require(library.search.results?.top.first))
    let (path, before) = (library.path, searches())
    #expect(path.count == 2 && before > 0)
    await library.afterPlayback()
    #expect(searches() > before && library.path == path)
    library.go(to: .movies)
    let after = searches()
    await library.afterPlayback()
    #expect(searches() == after)
}

/// A grid with nothing to show yet draws no grey tiles for its first 300 ms: most cold pages land within that, and
/// the skeleton flashed up and away.
@MainActor @Test func aColdGridShowsNoSkeletonBeforeItsWait() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let gate = GatedTransport(homeServer)
    let (app, library) = try await signedIn(folder, server: gate)
    gate.hold { $0.url?.path == "/Items" && $0.url?.query?.contains("BoxSet") == true }
    library.sidebar = .collections
    let window = farWindow(RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900))
    defer {
        window.orderOut(nil)
        gate.open()
    }
    let tiles = CGRect(x: 320, y: 200, width: 1000, height: 400)
    let early = tint(of: window, in: tiles)
    await waitUntil { tint(of: window, in: tiles) != early }
    #expect(tint(of: window, in: tiles) != early, "the skeleton was up at once")
}
