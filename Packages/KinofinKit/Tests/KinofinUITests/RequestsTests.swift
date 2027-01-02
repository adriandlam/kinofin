import AppKit
import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import os
import SwiftUI
import Testing

@testable import KinofinUI

private func title(_ id: Int, _ name: String, _ status: SeerrStatus, type: SeerrMediaType = .movie, download: SeerrDownload? = nil) -> SeerrTitle {
    SeerrTitle(tmdbID: id, mediaType: type, title: name, year: 2026, posterPath: nil, backdropPath: nil, overview: nil, status: status, download: download)
}

/// A poster from outside the servers is held once fetched: a tile that comes back (a filter changed, a row scrolled
/// in again) draws it at once. `AsyncImage` fetched and faded it in again each time.
@MainActor @Test func aRemotePosterIsFetchedOnce() async throws {
    let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
    let url = try #require(URL(string: "data:image/png;base64," + png))
    #expect(RemoteArt.held(url) == nil)
    #expect(await RemoteArt.load(url) != nil)
    #expect(RemoteArt.held(url) != nil)
}

/// A TMDB for `URLSession.shared`, which answers every address with one white picture.
private func tmdb(_ width: Int, _ height: Int) throws -> StubServer {
    let rep = try #require(
        NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 3,
            hasAlpha: false,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    memset(rep.bitmapData, 255, rep.bytesPerPlane)
    let picture = try #require(rep.representation(using: .jpeg, properties: [:]))
    URLProtocol.registerClass(StubURLProtocol.self)
    return StubServer("tmdb") { _ in .init(body: picture) }
}

/// One after another: they fill the one cache there is.
@MainActor @Suite(.serialized) struct HeldArtTests {
    /// What the posters seen may weigh has a limit, and each is held as large as its tile draws it. Six hundred were held
    /// whatever they weighed: 922 MB of TMDB's.
    @Test func whatIsHeldOfPostersHasALimit() async throws {
        let tmdb = try tmdb(500, 750)
        let posters = (0..<150).map { tmdb.baseURL.appending(path: "t/p/w500/\($0).jpg") }
        for poster in posters { _ = await RemoteArt.load(poster) }
        let held = posters.compactMap { RemoteArt.held($0) }
        #expect(held.allSatisfy { $0.width == 296 && $0.height == 444 })
        #expect(held.count > 100 && held.reduce(0) { $0 + $1.bytesPerRow * $1.height } <= 64 * 1024 * 1024)
    }

    /// A page's backdrop spans the window: it keeps every pixel TMDB sends.
    @Test func aPagesBackdropKeepsItsPixels() async throws {
        let backdrop = try tmdb(1280, 720).baseURL.appending(path: "t/p/w1280/tide.jpg")
        let (host, window) = offscreen(
            DetailHero(name: "Low Tide", backdropURL: backdrop, heightShare: 0.62) { EmptyView() },
            size: CGSize(width: 1440, height: 900))
        defer { window.contentView = nil }
        await waitUntil {
            host.layoutSubtreeIfNeeded()
            return [444, 1280].contains { RemoteArt.held(backdrop, pixels: $0) != nil }
        }
        #expect(RemoteArt.held(backdrop, pixels: 1280)?.width == 1280)
    }

    /// A tile drawn from what is held keeps its picture when that is let go for others: on a page left open under another,
    /// the posters turned into film marks and stayed that way.
    @Test func aPosterStaysOnItsTileWhenItIsLetGo() async throws {
        let tmdb = try tmdb(500, 750)
        let poster = tmdb.baseURL.appending(path: "t/p/w500/first.jpg")
        _ = await RemoteArt.load(poster)
        let size = CGSize(width: 148, height: 222)
        let (host, window) = offscreen(RemoteArt(url: poster, symbolSize: 20).background(.black), size: size)
        defer { window.contentView = nil }
        func isDrawn() -> Bool { tint(of: window, in: CGRect(origin: .zero, size: size)).allSatisfy { $0 > 240 } }
        await waitUntil(isDrawn)
        RemoteArt.cache.removeAll()
        // Its body runs again, as when the pointer comes or a request changes.
        host.rootView = RemoteArt(url: poster, symbolSize: 21).background(.black)
        await waitUntil(isDrawn)
    }
}

private final class Posts: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.withLock { count += 1 } }
    var total: Int { lock.withLock { count } }
    func reset() { lock.withLock { count = 0 } }
}

/// Request asks Seerr once; the button becomes a disabled Requested, and a corner card says so.
@MainActor @Test func requestFlow() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    let posts = Posts()
    await library.useSeerr(SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("K"), transport: FakeTransport { request in
        if request.httpMethod == "POST" { posts.add() }
        return (201, Data("{}".utf8))
    }))
    let page = library.seerr.page(title(603, "The Paper Fleet", .notRequested))
    #expect(page.canRequest)
    await library.sendRequest(page, quality: .hd)
    #expect(posts.total == 1)
    #expect(page.title.status == .requested && !page.canRequest)
    #expect(library.cards.cards.count == 1)
    await page.request(.both)
    #expect(posts.total == 1)
}

/// The Mac says what a cancel came to in a corner card: Request Cancelled, or Seerr's refusal with the request put
/// back. That it shows on the click is `cancelShowsOnTheClick` in KinofinModelsTests.
@MainActor @Test func aCancelSaysWhatItCameToInACard() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    let refuse = Posts()
    await library.useSeerr(SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("K"), transport: FakeTransport { request in
        if request.httpMethod == "DELETE" { return refuse.total > 0 ? (500, Data()) : (204, Data()) }
        if request.url!.path.hasSuffix("/auth/me") { return (200, Data(#"{"permissions":2,"id":9}"#.utf8)) }
        if request.url!.path.hasSuffix("/movie/603") {
            return (200, Data(#"{"id":603,"title":"The Paper Fleet","mediaInfo":{"status":2,"requests":[{"id":7,"status":2,"requestedBy":{"id":9}}]}}"#.utf8))
        }
        return (503, Data())
    }))
    refuse.add()
    let page = library.seerr.page(title(603, "The Paper Fleet", .requested))
    await page.load()
    #expect(page.canCancel && page.title.status == .requested)
    await library.cancelRequest(page)
    #expect(page.title.status == .requested && library.cards.cards.last?.title == "Couldn’t Cancel")
    refuse.reset()
    await library.cancelRequest(page)
    #expect(page.title.status == .notRequested && library.cards.cards.last?.title == "Request Cancelled")
}

/// A click on a request's status opens what can be done about it, as on the iPhone (owner, 2027-01-01): Cancel Request
/// was in …, and a film that had arrived said Requested, with no way to it.
@MainActor
@Test(arguments: [
    (
        #""status":3,"downloadStatus":[{"size":7800000000,"sizeLeft":5500000000}]"#, 2,
        ["2.3 of 7.8 GB", "Request in 4K", "Open in Seerr", "Cancel Request"]
    ),
    (#""status":5"#, 5, ["Go to Movie", "Request in 4K", "Open in Seerr"]),
])
func aRequestsStatusOpensWhatFitsIt(media: String, request: Int, rows: [String]) async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    await library.useSeerr(
        SeerrClient(
            baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("K"),
            transport: FakeTransport { asked in
                let path = asked.url!.path
                // May ask for 4K too, and choose no profile: each quality is one click.
                if path.hasSuffix("/auth/me") { return (200, Data(#"{"permissions":1056,"id":9}"#.utf8)) }
                if path.hasSuffix("/movie/603") {
                    let mine = #"{"id":7,"status":\#(request),"requestedBy":{"id":9}}"#
                    let info = #"{\#(media),"requests":[\#(mine)]}"#
                    return (200, Data(#"{"id":603,"title":"The Paper Fleet","mediaInfo":\#(info)}"#.utf8))
                }
                return Fixture.seerrServices(asked) ?? (404, Data())
            }))
    let page = library.seerr.page(title(603, "The Paper Fleet", .requested))
    await page.load()
    await library.seerr.loadRequestOptions()
    var chosen: [String] = []
    let amount = RequestPagePresentation(title: page.title, choices: [], options: nil, canRequest: false).amount
    let status = RequestStatusRows(
        model: page, amount: amount, open: { chosen.append("open") }, request: { chosen.append("request") },
        cancel: { chosen.append("cancel") })
    let (host, window) = offscreen(
        Color.clear.contentShape(.rect).contextMenu { status }, size: CGSize(width: 100, height: 100))
    host.layoutSubtreeIfNeeded()
    let menu = try #require(host.menu(for: try mouse(.rightMouseDown, at: NSPoint(x: 50, y: 50), in: window)))
    #expect(menu.items.filter { !$0.isSeparatorItem && !$0.title.isEmpty }.map(\.title) == rows)
    for name in ["Go to Movie", "Request in 4K", "Cancel Request"] {
        if let index = menu.items.firstIndex(where: { $0.title == name }) { menu.performActionForItem(at: index) }
    }
    await waitUntil { chosen.count == rows.count - 2 || chosen.count == 2 }
    #expect(chosen == (rows[0] == "Go to Movie" ? ["open", "request"] : ["request", "cancel"]))
}

/// On its way to Seerr it stays Request, with a spinner for its plus: it said Requested before Seerr had answered, and
/// Request once more where Seerr said no.
@MainActor @Test func aRequestOnItsWayIsntRequestedYet() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    let gate = GatedTransport(
        FakeTransport { asked in
            if asked.httpMethod == "POST" { return (201, Data("{}".utf8)) }
            guard asked.url?.path.hasSuffix("/movie/603") == true else { return (404, Data()) }
            return (200, Data(#"{"id":603,"title":"The Paper Fleet"}"#.utf8))
        })
    gate.hold { $0.httpMethod == "POST" }
    await library.useSeerr(
        SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("K"), transport: gate))
    let page = library.seerr.page(title(603, "The Paper Fleet", .notRequested))
    let window = farWindow(
        RequestPage(model: page).environment(library), size: CGSize(width: 1000, height: 800))
    defer { window.orderOut(nil) }
    /// Whether the white button stands on the page: nothing else there is white for 60 points in a row.
    func offersRequest() -> Bool {
        guard let view = window.contentView?.superview, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { return false }
        view.layoutSubtreeIfNeeded()
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = rep.pixelsWide / Int(view.bounds.width)
        for y in stride(from: 0, to: rep.pixelsHigh, by: 12 * scale) {
            var run = 0
            for x in 0..<(200 * scale) {
                let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)
                let white = color.map { min($0.redComponent, $0.greenComponent, $0.blueComponent) > 0.9 }
                run = white == true ? run + 1 : 0
                if run >= 60 * scale { return true }
            }
        }
        return false
    }
    await waitUntil { page.loaded && offersRequest() }
    let sending = Task { await library.sendRequest(page, quality: .hd) }
    await gate.untilHeld()
    // Time for the page to say something else.
    try await Task.sleep(for: .milliseconds(300))
    #expect(page.requesting && library.cards.cards.isEmpty && offersRequest())
    gate.open()
    await sending.value
    #expect(page.title.status == .requested && library.cards.cards.last?.title == "Requested")
    await waitUntil { !offersRequest() }
}

/// Go to Movie where no server here has it after all: a card says so, and the page isn't opened a second time.
@MainActor @Test func aTitleNoServerHasSaysSo() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    library.path = [.request(title(4242, "Not Here", .requested))]
    await library.openSeerr(title(4242, "Not Here", .available))
    #expect(library.path.count == 1 && library.cards.cards.last?.title == "Can’t Open Not Here")
}

/// A Seerr title that's in the library opens the library's page, with Play.
@MainActor @Test func availableBecomesLibraryPage() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    await library.openSeerr(title(1001, "The Long Voyage", .available))
    guard case .item(let item)? = library.path.last else { Issue.record("no library page"); return }
    #expect(item.title == "The Long Voyage")
    await library.openSeerr(title(4242, "Not Here", .notRequested))
    guard case .request(let page)? = library.path.last else { Issue.record("no request page"); return }
    #expect(page.tmdbID == 4242)
}

@MainActor @Test func aPartialShowKeepsItsSeerrTitleOnlyForThatVisit() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = FakeTransport { request in
        if request.url?.path == "/Items", request.url?.query()?.contains("ids=t1") == true {
            return (200, Data(#"{"Items":[{"Id":"t1","Name":"Harbour Lights","ServerId":"s1","Type":"Series","ProviderIds":{"Tmdb":"887"}}],"TotalRecordCount":1,"StartIndex":0}"#.utf8))
        }
        return try homeServer.handle(request)
    }
    let (_, library) = try await signedIn(folder, server: server)
    var show = title(887, "Harbour Lights", .available, type: .tv)
    show.partiallyAvailableHD = true
    show.jellyfinItemIDs = ["t1"]
    await library.openSeerr(show)
    guard case .partialShow(let item, let source)? = library.path.last else { Issue.record("lost the partial show"); return }
    #expect(source == show && item.representative.id == "t1")
    library.open(item)
    #expect(library.path.last == .item(item))
}

/// A Seerr title In Library is found while the pointer rests on its tile: the click opens its page in the click, with
/// nothing more to ask. It waited on a search of every server.
@MainActor @Test func anAvailableTileFoundAheadOpensInTheClick() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = FakeTransport { try homeServer.handle($0) }
    let (_, library) = try await signedIn(folder, server: server)
    let voyage = title(1001, "The Long Voyage", .available)
    #expect(await library.libraryItem(for: voyage)?.title == "The Long Voyage")
    let asked = server.requests.count
    let click = Task.immediate { await library.openSeerr(voyage) }
    guard case .item(let item)? = library.path.last else { Issue.record("the click waited on the servers"); return }
    #expect(item.title == "The Long Voyage" && server.requests.count == asked)
    await click.value
}

/// Seerr down: Requests says so with Try Again, and Search simply has no Seerr group.
@MainActor @Test func seerrUnreachableState() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    await library.useSeerr(SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("K"), transport: FakeTransport { _ in throw JellyfinError.unreachable }))
    await library.seerr.loadRequests()
    #expect(library.seerr.requestsReach == .down)
    library.search.text = "voyage"
    await library.search.settled()
    await waitUntil { library.librarySearch.seerrHasSettled }
    #expect(library.librarySearch.notInLibrary == nil && library.search.results?.top.isEmpty == false)
}

/// Seerr for renders: the fixtures, with no poster paths so nothing reaches TMDB.
let seerrServer = FakeTransport(seerrRoutes)

private func seerrRoutes(_ request: URLRequest) -> (Int, Data) {
    let path = request.url?.path ?? ""
    func page(_ id: Int, _ name: String, _ date: String) -> Data {
        Data("""
        {"id":\(id),"title":"\(name)","releaseDate":"\(date)","runtime":157,"tagline":"Believe in the long night.","overview":"A science teacher wakes alone on a ship light years from home and has to work out why he's there before the sun goes out.","genres":[{"id":878,"name":"Science Fiction"}],"originalLanguage":"en","credits":{"cast":[{"name":"Rae Holm","character":"Teacher"},{"name":"Ines Varga","character":"Commander"}],"crew":[{"name":"Dee Director","job":"Director"},{"name":"Sam Writer","job":"Screenplay"}]},"relatedVideos":[{"url":"https://www.youtube.com/watch?v=x","type":"Trailer"}],"mediaInfo":{"status":3,"requests":[{"id":40,"status":2}],"downloadStatus":[{"estimatedCompletionTime":"2026-12-01T20:15:00.000Z","size":8000000000,"sizeLeft":2000000000}]}}
        """.utf8)
    }
    let stripped = { (name: String) in
        Data(String(decoding: Fixture.data(name), as: UTF8.self).replacingOccurrences(of: #""posterPath":"[^"]*""#, with: #""posterPath":null"#, options: .regularExpression).utf8)
    }
    switch path {
    case "/api/v1/auth/me": return (200, Data(#"{"id":9,"permissions":32}"#.utf8))
    case "/api/v1/request": return (200, Fixture.data("seerr-requests.json"))
    case "/api/v1/movie/812": return (200, page(812, "Low Tide", "2025-02-14"))
    case "/api/v1/movie/900": return (200, Data(#"{"id":900,"title":"Quiet Orbit","releaseDate":"2027-06-01","mediaInfo":{"status":3,"requests":[{"id":41,"status":2}]}}"#.utf8))
    case "/api/v1/discover/trending": return (200, stripped("seerr-trending.json"))
    case "/api/v1/discover/movies/upcoming": return (200, stripped("seerr-search.json"))
    default: return (404, Data())
    }
}

@MainActor @Test func requestsRender() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    await library.useSeerr(SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("K"), transport: seerrServer))
    library.openRequests()
    #expect(library.sidebar == .explore && library.path == [.requests])
    await library.seerr.loadRequests()
    #expect(library.seerr.requestsReach == .ready)
    let size = CGSize(width: 1440, height: 900)
    var rep = try await renderWindow(
        RootView(app: app).frame(width: 1440, height: 900), size: size, name: "requests", appearance: .darkAqua
    ) { window in
        window.contentView?.bounds.size == size
    }
    #expect(hasContent(rep))
    // Nothing under a filter: said in the middle of the page. It sat at the page's leading edge, as wide as its words
    // (owner, 2026-12-02: "looks like no requests isnt centered").
    if let empty = [RequestsFilter.movies, .shows].first(where: { RequestsRules.sections(library.seerr.shownRequests, filter: $0).isEmpty }) {
        library.seerr.requestsFilter = empty
        rep = try await renderWindow(
            RootView(app: app).frame(width: 1440, height: 900), size: size, name: "requests-empty", appearance: .darkAqua)
        let lit = litBox(rep, in: CGRect(x: 300, y: 150, width: 1140, height: 700))
        #expect(abs(lit.midX - 830) < 24 && abs(lit.midY - 480) < 60, "\(lit)")
        library.seerr.requestsFilter = .all
    } else {
        Issue.record("the fixture has both movies and shows: nothing renders the empty page")
    }
    library.go(to: .explore)
    library.explore.mode = .discover
    await library.discover.load()
    rep = try await renderWindow(RootView(app: app).frame(width: 1440, height: 900), size: size, name: "discover", appearance: .darkAqua)
    #expect(hasContent(rep))
    let low = try #require(library.seerr.requests?.first)
    library.path.append(.request(low))
    await library.seerr.page(low).load()
    rep = try await renderWindow(RootView(app: app).frame(width: 1440, height: 900), size: size, name: "request-page", appearance: .darkAqua)
    #expect(hasContent(rep))
}

/// Discover sent the person to an address that was right, when Seerr had refused the key, and when it had nothing to
/// show.
@MainActor @Test func discoverSaysWhatIsWrong() async {
    let answer = Locked((401, Data()))
    let client = SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("K"),
        transport: FakeTransport { _ in answer.value })
    let discover = SeerrDiscover { client }
    let left = Task { await discover.load() }
    left.cancel()
    await left.value
    #expect(discover.shelves == nil && discover.failure == nil)
    await discover.load()
    #expect(discover.shelves == nil && discover.failure == .keyRejected)
    // Shown again, it asks again by itself.
    answer.value = (200, Data(#"{"page":1,"totalPages":1,"totalResults":0,"results":[]}"#.utf8))
    await discover.load()
    #expect(discover.shelves?.isEmpty == true && discover.failure == nil)
    answer.value = (200, Fixture.data("seerr-trending.json"))
    await discover.retry()
    #expect(discover.shelves?.isEmpty == false)
}

/// The message sends people to Settings, and the page stays open behind it: with the new key taken, Discover still said
/// "Key Refused", and Requests was a spinner for good.
@MainActor @Test(arguments: [false, true]) func aKeyPutRightInSettingsFillsTheOpenPage(requests: Bool) async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    let address = URL(string: "https://seerr.example.com")!
    let client = Locked(SeerrClient(baseURL: address, credential: .apiKey("old"), transport: FakeTransport { _ in (401, Data()) }))
    library.seerr = SeerrModel(client: { client.value })
    _ = await library.seerr.client()
    library.go(to: .explore)
    library.explore.mode = .discover
    if requests { library.openRequests() }
    let size = CGSize(width: 1200, height: 700)
    let window = farWindow(RootView(app: app).frame(width: size.width, height: size.height), size: size)
    defer { window.orderOut(nil) }
    func refused() -> Bool { (requests ? library.seerr.requestsRefused : library.discover.failure) == .keyRejected }
    await waitUntil { refused() }
    client.value = SeerrClient(baseURL: address, credential: .apiKey("new"), transport: seerrServer)
    _ = await library.seerr.client()
    func filled() -> Bool { requests ? library.seerr.requests != nil : library.discover.shelves?.isEmpty == false }
    await waitUntil { filled() }
}

/// Refresh on Discover keeps what it shows while Seerr is asked, and when Seerr doesn't answer.
@MainActor @Test func discoverKeepsItsShelvesWhenSeerrGoesAway() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    let away = OSAllocatedUnfairLock(initialState: false)
    await library.useSeerr(SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("K"), transport: FakeTransport { request in
        if away.withLock({ $0 }) { throw JellyfinError.unreachable }
        return seerrRoutes(request)
    }))
    library.go(to: .explore)
    library.explore.mode = .discover
    await library.discover.load()
    let before = library.discover.shelves?.map(\.0)
    #expect(before?.isEmpty == false)
    away.withLock { $0 = true }
    await library.refreshPage()
    #expect(library.discover.shelves?.map(\.0) == before)
}

/// The box round everything lit in `block` (points, from the top left) of a dark page.
@MainActor func litBox(_ rep: NSBitmapImageRep, in block: CGRect) -> CGRect {
    let scale = CGFloat(rep.pixelsWide) / rep.size.width
    var (minX, minY, maxX, maxY) = (CGFloat.infinity, CGFloat.infinity, -CGFloat.infinity, -CGFloat.infinity)
    for y in stride(from: Int(block.minY * scale), to: Int(block.maxY * scale), by: 2) {
        for x in stride(from: Int(block.minX * scale), to: Int(block.maxX * scale), by: 2) {
            guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.brightnessComponent > 0.45 else { continue }
            (minX, maxX) = (min(minX, CGFloat(x) / scale), max(maxX, CGFloat(x) / scale))
            (minY, maxY) = (min(minY, CGFloat(y) / scale), max(maxY, CGFloat(y) / scale))
        }
    }
    return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
}

// MARK: Request's choices

/// What a fake Seerr was asked to request, each body as sent.
private final class Bodies: @unchecked Sendable {
    private let lock = NSLock()
    private var bodies: [NSDictionary] = []
    func add(_ body: Data?) {
        lock.withLock { bodies.append(body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary } ?? [:]) }
    }
    var all: [NSDictionary] { lock.withLock { bodies } }
}

/// A Seerr with 1080p and 4K Radarr and a 1080p Sonarr, its servers answering as `permissions` allow, that takes
/// every request. `services: false` is a Seerr that won't say what it has.
@MainActor private func choosingSeerr(_ library: LibraryModel, permissions: Int = 2, services: Bool = true) async -> Bodies {
    let bodies = Bodies()
    await library.useSeerr(SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("K"), transport: FakeTransport { request in
        if request.httpMethod == "POST" { bodies.add(request.httpBody); return (201, Data("{}".utf8)) }
        if request.url?.path == "/api/v1/auth/me" {
            return services ? (200, Data(#"{"id":1,"permissions":\#(permissions)}"#.utf8)) : (500, Data())
        }
        if services, let answer = Fixture.seerrServices(request) { return answer }
        return (404, Data())
    }))
    return bodies
}

/// Request offers what Seerr has, not a fixed list: each quality with the profile it goes to, and both when both are
/// there (owner, 2026-12-06: "there should be a popup no for what quality we want on request?").
@MainActor @Test func requestOffersWhatSeerrHas() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    _ = await choosingSeerr(library)
    let page = library.seerr.page(title(603, "The Paper Fleet", .notRequested))
    #expect(await library.beginRequest(page))
    #expect(page.choices.map(\.quality) == [.hd, .uhd, .both])
    #expect(page.choices.map(\.detail) == ["HD-1080p", "Ultra-HD", "HD-1080p and Ultra-HD"])
    #expect(page.choices.allSatisfy(\.open) && RequestRules.profileChoice(.hd, options: page.options)?.profiles.count == 3)
    // A show: no 4K Sonarr, so 1080p alone, with its profile to choose.
    let show = library.seerr.page(title(1399, "Signal Hill", .notRequested, type: .tv))
    #expect(show.choices.map(\.quality) == [.hd])
}

/// The popover lists the profiles themselves, under the quality they go to, Seerr's own marked Default; both goes,
/// since each profile is its own request (owner, 2026-12-08: "the popup that shows up should be profiles that the user
/// has"). A picked profile is sent and remembered for that title.
@MainActor @Test func thePopoverListsProfiles() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    let bodies = await choosingSeerr(library)
    let page = library.seerr.page(title(603, "The Paper Fleet", .notRequested))
    #expect(await library.beginRequest(page))
    let hd = page.picks.filter { $0.quality == .hd }
    #expect(hd.count == 3 && hd.allSatisfy { $0.profileID != nil })
    #expect(hd.filter { $0.detail == "Default" }.map(\.title) == ["HD-1080p"])
    #expect(!page.picks.contains { $0.quality == .both })
    #expect(page.firstPick?.title == "HD-1080p")
    await library.askForRequest(page, pick: try #require(hd.first { $0.title == "HD - 720p/1080p" }))
    #expect(bodies.all == [["mediaType": "movie", "mediaId": 603, "is4k": false, "serverId": 0, "profileId": 6]])
    let next = library.seerr.page(title(604, "The Glass Harbour", .notRequested))
    #expect(await library.beginRequest(next))
    #expect(page.profiles[false] == 6 && next.firstPick?.title == "HD-1080p")
}

/// Seerr's other servers are in the popover too, each under its own name, and the one picked goes with the request,
/// its profile with it; it isn't what the next Request opens on (owner, 2026-12-17: "Pressing request doesn't show
/// which server?").
@MainActor @Test func thePopoverNamesServersAndOffersSeerrsOthers() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    let bodies = Bodies()
    await library.useSeerr(SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("K"), transport: FakeTransport { request in
        if request.httpMethod == "POST" { bodies.add(request.httpBody); return (201, Data("{}".utf8)) }
        switch request.url?.path ?? "" {
        case "/api/v1/service/radarr":
            return (200, Data(#"[{"id":0,"name":"Radarr","is4k":false,"isDefault":true,"activeProfileId":4},{"id":2,"name":"Cardiff","is4k":false,"isDefault":false,"activeProfileId":1}]"#.utf8))
        case "/api/v1/service/radarr/2": return (200, Fixture.data("seerr-radarr-0.json"))
        case "/api/v1/movie/603/ratings": return (200, Fixture.data("seerr-movie-ratings.json"))
        default: return Fixture.seerrServices(request) ?? (404, Data())
        }
    }))
    let page = library.seerr.page(title(603, "The Paper Fleet", .notRequested))
    #expect(await library.beginRequest(page))
    #expect(page.picks.compactMap(\.group) == Array(repeating: "Radarr", count: 3) + Array(repeating: "Cardiff", count: 3))
    #expect(page.picks.filter { $0.detail == "Default" }.map(\.title) == ["HD-1080p", "Any"])
    #expect(page.firstPick?.serverID == nil && page.firstPick?.title == "HD-1080p")
    let rows = CommandBarModel.seerrRow(page.title, library: library).list?.rows() ?? []
    #expect(rows.map(\.detail).contains("Cardiff, Default"))
    let other = try #require(page.picks.first { $0.serverID == 2 && $0.title == "HD-1080p" })
    await library.askForRequest(page, pick: other)
    #expect(bodies.all == [["mediaType": "movie", "mediaId": 603, "is4k": false, "serverId": 2, "profileId": 4]])
    // The page that follows the request has Seerr's Tomatometer beside it.
    for _ in 0..<200 where page.title.criticsScore == nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(page.title.criticsScore == 88 && library.seerr.critics.score(.movie, tmdbID: 603) == 88)
    let next = library.seerr.page(title(604, "The Glass Harbour", .notRequested))
    #expect(await library.beginRequest(next))
    #expect(next.firstPick?.serverID == nil && next.firstPick?.title == "HD-1080p")
    // Back on Seerr's default with nothing changed: no server, no profile.
    let own = try #require(next.picks.first { $0.serverID == nil && $0.title == "HD-1080p" })
    await library.askForRequest(next, pick: own)
    #expect(bodies.all.last == ["mediaType": "movie", "mediaId": 604, "is4k": false])
}

/// Requesting both copies uses Seerr's default profiles. The quality asked for opens the next one's choices.
@MainActor @Test func bothCopiesUseSeerrsDefaultProfiles() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    let bodies = await choosingSeerr(library)
    let page = library.seerr.page(title(603, "The Paper Fleet", .notRequested))
    _ = await library.beginRequest(page)
    page.profiles[false] = 6
    #expect(page.choices.first?.detail == "HD - 720p/1080p")
    await page.request(.both)
    #expect(bodies.all == [
        ["mediaType": "movie", "mediaId": 603, "is4k": false],
        ["mediaType": "movie", "mediaId": 603, "is4k": true],
    ])
    let next = library.seerr.page(title(604, "The Glass Harbour", .notRequested))
    #expect(await library.beginRequest(next) && next.defaultQuality == .both)
}

/// Someone who may not choose profiles or ask for 4K has one thing to ask for: Request asks for it at once, with no
/// server or profile, which Seerr would ignore.
@MainActor @Test func nothingToChooseRequestsAtOnce() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    let bodies = await choosingSeerr(library, permissions: 32)
    let page = library.seerr.page(title(603, "The Paper Fleet", .notRequested))
    #expect(await library.beginRequest(page) == false)
    #expect(bodies.all == [["mediaType": "movie", "mediaId": 603, "is4k": false]])
    #expect(page.title.status == .requested && page.title.hdStatus == .requested)
}

/// A quality asked for already says so and can't be chosen; the other still can, so Request stays.
@MainActor @Test func aRequestedQualityIsTaken() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    let bodies = await choosingSeerr(library, permissions: 32 | 1024)
    var asked = title(603, "The Paper Fleet", .downloading)
    asked.hdStatus = .downloading
    let page = library.seerr.page(asked)
    await library.seerr.loadRequestOptions()
    #expect(page.choices.map(\.quality) == [.hd, .uhd] && page.choices.map(\.taken) == ["Downloading", nil])
    #expect(page.canRequest && !RequestRules.open(page.title.status))
    // One open, nothing else to choose: asked for at once, and the page keeps saying it's downloading.
    #expect(await library.beginRequest(page) == false)
    #expect(bodies.all.map { $0["is4k"] as? Bool } == [true])
    #expect(page.title.status == .downloading && !page.canRequest)
}

/// If Seerr can't say what it has, the popover offers the default quality and a retry.
@MainActor @Test func withoutSeerrsAnswerRequestWaitsForAChoice() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    let bodies = await choosingSeerr(library, services: false)
    let page = library.seerr.page(title(603, "The Paper Fleet", .notRequested))
    #expect(await library.beginRequest(page))
    #expect(page.defaultQuality == .hd && page.profilesSettled && bodies.all.isEmpty)
}

/// ⌘K's Request rows are the popover's: never a 4K Seerr has no server for, or that the person may not ask for.
@MainActor @Test func theBarOffersWhatSeerrHas() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    _ = await choosingSeerr(library, permissions: 32)
    await library.seerr.loadRequestOptions()
    let movie = CommandBarModel.seerrRow(title(603, "The Paper Fleet", .notRequested), library: library)
    #expect(movie.list?.rows().map(\.title) == ["Request in 1080p", "Open Page"])
    _ = await choosingSeerr(library)
    await library.seerr.loadRequestOptions()
    let fourK = CommandBarModel.seerrRow(title(603, "The Paper Fleet", .notRequested), library: library)
    // Someone who may choose profiles gets them, as the popover lists them.
    #expect(fourK.list?.rows().map(\.title) == ["Request Any", "Request HD-1080p", "Request HD - 720p/1080p", "Request Any", "Request Ultra-HD", "Open Page"])
    // Under each, the server it goes to: "which server" (owner, 2026-12-17).
    #expect(fourK.list?.rows().map(\.detail) == ["Radarr", "Radarr, Default", "Radarr", "Radarr 4K", "Radarr 4K, Default", nil])
    let show = CommandBarModel.seerrRow(title(1399, "Signal Hill", .notRequested, type: .tv), library: library)
    #expect(show.list?.rows().map(\.title) == ["Request HD-1080p", "Request WEB-1080p", "Open Page"])
}

/// The popover's rows, drawn offscreen: the 1080p and 4K profiles under their headers.
@MainActor @Test func requestChoicesRender() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    _ = await choosingSeerr(library)
    let page = library.seerr.page(title(603, "The Paper Fleet", .notRequested))
    #expect(await library.beginRequest(page))
    let rep = try await renderWindow(
        // The popover's glass is a compositing filter an offscreen capture can't draw: its dark fill stands in.
        RequestChoices(model: page) { _ in }.background(Palette.raised, in: .rect(cornerRadius: 14)).padding(24).background(Palette.window),
        name: "request-choices", appearance: .darkAqua)
    #expect(hasContent(rep))
}

/// Seerr disconnected in Settings while Explore showed Discover: placeholders for good, and no switch to leave them by. Not
/// when Explore was opened again either.
@MainActor @Test(arguments: [true, false]) func exploreShowsTheLibraryOnceSeerrIsGone(open: Bool) async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    let seerr = FakeTransport { _ in (404, Data()) }
    await library.useSeerr(
        SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("K"), transport: seerr))
    library.sidebar = .explore
    library.explore.mode = .discover
    func show() -> (view: NSView, window: NSWindow) {
        offscreen(
            ExploreView(model: library.explore).environment(library).environment(\.images, library.images),
            size: CGSize(width: 1000, height: 700))
    }
    var page = open ? show() : nil
    page?.view.layoutSubtreeIfNeeded()
    #expect(library.explore.mode == .discover)
    await library.seerr.disconnectSeerr()
    page = page ?? show()
    await waitUntil {
        page?.view.layoutSubtreeIfNeeded()
        return library.explore.mode == .library
    }
    page?.window.contentView = nil
}

@MainActor extension LibraryModel {
    func useSeerr(_ client: SeerrClient) async {
        seerr = SeerrModel(client: { client })
        _ = await seerr.client()
    }
}
