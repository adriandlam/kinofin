import AppKit
import Foundation
import ImageIO
@testable import KinofinKit
import KinofinModels
import KinofinTestSupport
import SwiftUI
import Testing
import UniformTypeIdentifiers

@testable import KinofinUI

/// A solid PNG in a colour picked from `seed`, so each title's art differs.
private func artwork(_ seed: String, width: Int, height: Int) -> Data {
    let hue = CGFloat(ProfileFace.colorIndex(for: seed, owner: "me")) / 11
    let color = NSColor(hue: hue, saturation: 0.45, brightness: 0.42, alpha: 1)
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(color.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    return data as Data
}

let minute: Int64 = 600_000_000

private func movie(_ n: Int, _ name: String, year: Int, genre: String, minutes: Int64) -> BaseItem {
    var m = BaseItem(id: "m\(n)", name: name, serverID: "s1", type: "Movie")
    m.productionYear = year
    m.genres = [genre]
    m.runTimeTicks = minutes * minute
    m.officialRating = "14A"
    m.communityRating = 7.1 + Double(n % 5) / 5
    m.overview = "A lighthouse keeper's daughter crosses a winter sea to find the ship that left without her."
    m.providerIDs = ["Tmdb": "\(1000 + n)"]
    m.imageTags = ["Primary": "p\(n)"]
    m.backdropImageTags = ["b\(n)"]
    m.dateCreated = Date(timeIntervalSince1970: 1_796_000_000 - Double(n) * 3600)
    return m
}

private func show(_ n: Int, _ name: String, year: Int, unplayed: Int) -> BaseItem {
    var s = BaseItem(id: "t\(n)", name: name, serverID: "s1", type: "Series")
    s.productionYear = year
    s.providerIDs = ["Tvdb": "\(2000 + n)"]
    s.imageTags = ["Primary": "tp\(n)"]
    s.userData = UserData(unplayedItemCount: unplayed)
    s.dateCreated = Date(timeIntervalSince1970: 1_795_000_000 - Double(n) * 3600)
    return s
}

func episode(_ id: String, show: String, season: Int, number: Int, minutes: Int64, watched: Int64 = 0, name: String? = nil)
    -> BaseItem
{
    var e = BaseItem(id: id, name: name ?? "Episode \(number)", serverID: "s1", type: "Episode")
    e.seriesName = show
    e.parentIndexNumber = season
    e.indexNumber = number
    e.runTimeTicks = minutes * minute
    e.imageTags = ["Primary": "ep-\(id)"]
    e.userData = UserData(playbackPositionTicks: watched * minute, lastPlayedDate: watched > 0 ? .now : nil)
    return e
}

let movies = [
    movie(1, "The Long Voyage", year: 2026, genre: "Adventure", minutes: 173),
    movie(2, "Quiet Harbour", year: 2025, genre: "Drama", minutes: 112),
    movie(3, "Paper Lanterns", year: 2024, genre: "Romance", minutes: 104),
    movie(4, "North of Nowhere", year: 2026, genre: "Thriller", minutes: 121),
    movie(5, "The Glass Orchard", year: 2023, genre: "Mystery", minutes: 98),
    movie(6, "Small Hours", year: 2025, genre: "Comedy", minutes: 91),
    movie(7, "Salt and Iron", year: 2022, genre: "History", minutes: 140),
    movie(8, "Copper Sky", year: 2026, genre: "Science Fiction", minutes: 132),
    movie(9, "Lowland", year: 2021, genre: "Drama", minutes: 109),
]

let shows = [
    show(1, "Harbour Lights", year: 2024, unplayed: 3), show(2, "The Cartographers", year: 2025, unplayed: 0),
    show(3, "Night Ferry", year: 2023, unplayed: 8), show(4, "Weather Station", year: 2026, unplayed: 0),
    show(5, "Field Notes", year: 2022, unplayed: 1), show(6, "Second Spring", year: 2025, unplayed: 0),
    show(7, "Tidewater", year: 2026, unplayed: 2),
]

func json<T: Encodable>(_ value: T) -> Data { try! JellyfinJSON.encoder.encode(value) }

private struct Page: Encodable {
    let items: [BaseItem]
    var total: Int { items.count }
    enum CodingKeys: String, CodingKey { case items = "Items", total = "TotalRecordCount" }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(items, forKey: .items)
        try c.encode(total, forKey: .total)
    }
}

/// A server with a full Home: its lists from the items above, every image a solid colour.
let homeServer = FakeTransport { request in
    let path = request.url?.path ?? ""
    let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
    if path.contains("/Images/") {
        let parts = path.split(separator: "/")
        let (id, kind) = (String(parts[1]), String(parts[3]))
        let wide = kind == "Backdrop" || id.hasPrefix("e")
        return (200, artwork(id, width: wide ? 640 : 200, height: wide ? 360 : 300))
    }
    // A title marked watched or a favourite from this Mac: the server takes it.
    if path.hasPrefix("/UserPlayedItems/") || path.hasPrefix("/UserFavoriteItems/") { return (204, Data()) }
    if path.hasSuffix("/LocalTrailers") || path.hasSuffix("/SpecialFeatures") {
        // The Long Voyage has a trailer and two special features; nothing else has extras.
        guard path.hasPrefix("/Items/m1/") else { return (200, json([BaseItem]())) }
        func extra(_ id: String, _ name: String, _ type: String, minutes: Int64) -> BaseItem {
            var x = BaseItem(id: id, name: name, serverID: "s1", type: ItemKind(rawValue: type))
            x.runTimeTicks = minutes * minute
            x.imageTags = ["Primary": "xp-\(id)"]
            return x
        }
        let trailers = [extra("x1", "Trailer", "Trailer", minutes: 2)]
        let features = [extra("x2", "Crossing the Winter Sea", "Video", minutes: 24), extra("x3", "Deleted Scenes", "Video", minutes: 11)]
        return (200, json(path.hasSuffix("/LocalTrailers") ? trailers : features))
    }
    if path.hasPrefix("/Items/h4e") {
        // An episode's full item: one 1080p copy.
        let number = Int(path.dropFirst("/Items/h4e".count)) ?? 1
        var e = episode("h4e\(number)", show: "Harbour Lights", season: 4, number: number, minutes: 50)
        e.seriesID = "t1"
        e.mediaSources = [MediaSource(id: "ms-h4e\(number)", container: "mkv", supportsDirectPlay: true, mediaStreams: [MediaStream(type: "Video", index: 0, width: 1920, height: 1080)])]
        return (200, json(e))
    }
    if path.hasPrefix("/Items/m") || path.hasPrefix("/Items/t") {
        var item = fullItem(String(path.dropFirst("/Items/".count)))
        // As Continue Watching has it: Quiet Harbour was left 61 minutes in.
        if item.id == movies[1].id { item.userData = UserData(playbackPositionTicks: 61 * minute, lastPlayedDate: .now.addingTimeInterval(-3600)) }
        return (200, json(item))
    }
    if path.hasPrefix("/Shows/t1/Episodes") {
        return (200, json(Page(items: (1...10).map { n in
            var e = episode("h4e\(n)", show: "Harbour Lights", season: 4, number: n, minutes: 50, watched: n == 7 ? 29 : 0,
                name: ["The Keeper", "Low Water", "Fog Bank", "Signal Fires", "Give Us a Moment", "Ashore", "Don't Do Anything Rash", "Night Crossing", "The Lamp Room", "Spring Tide"][n - 1])
            e.overview = "The lighthouse keeps its own hours as the winter storms close in on the harbour."
            e.userData = UserData(playbackPositionTicks: n == 7 ? 29 * minute : 0, played: n < 7, lastPlayedDate: n == 7 ? .now : nil)
            return e
        } + [episode("h3e1", show: "Harbour Lights", season: 3, number: 1, minutes: 48)])))
    }
    switch path {
    case "/UserViews": return (200, Fixture.data("views.json"))
    case "/Items":
        let isMovies = query.contains { $0.name == "includeItemTypes" && $0.value == "Movie" }
        return (200, json(Page(items: isMovies ? movies + (10..<19).map { movie($0, "Sequel \($0)", year: 2020, genre: "Drama", minutes: 100) } : shows)))
    case "/UserItems/Resume":
        var resumed = movies[1]
        resumed.userData = UserData(playbackPositionTicks: 61 * minute, lastPlayedDate: .now.addingTimeInterval(-3600))
        // As a server sends it: an episode names its show.
        var harbour = episode("e1", show: "Harbour Lights", season: 4, number: 7, minutes: 54, watched: 33)
        harbour.seriesID = "t1"
        return (200, json(Page(items: [
            harbour, resumed,
            episode("e2", show: "Night Ferry", season: 1, number: 1, minutes: 66, watched: 27),
        ])))
    case "/Shows/NextUp":
        return (200, json(Page(items: [
            episode("e3", show: "Tidewater", season: 2, number: 3, minutes: 48),
            episode("e4", show: "Field Notes", season: 1, number: 6, minutes: 31),
            episode("e5", show: "The Cartographers", season: 3, number: 1, minutes: 57),
        ])))
    case "/Items/Latest":
        let isMovies = query.contains { $0.name == "parentId" && $0.value == "v1" }
        return (200, json(isMovies ? movies : shows))
    default: return (404, Data())
    }
}

@MainActor @Test func homeRenders() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let app = makeApp(homeServer, folder: folder)
    await app.accounts.add(
        Account(
            serverID: "s1", serverName: "home", baseURL: URL(string: "https://jellyfin.example.com")!, userID: "u1",
            userName: "alex", primaryImageTag: nil), token: "T1")
    await app.start()
    let library = try #require(app.library)
    await library.refreshHome()
    #expect(library.home?.recentMovies.count == 9 && library.home?.hero.count == 5, "\(String(describing: library.home?.recentMovies.count)) \(String(describing: library.home?.hero.count)) unreachable \(library.unreachable.count) needs \(library.needsSignIn.count)")
    useAnAppIcon()
    // Unanimated: the hero's bar fills for 8 s, so an animated window never holds still long enough to capture.
    var page: NSScrollView?
    let rep = try await renderWindow(
        RootView(app: app).frame(width: 1440, height: 900).transaction { $0.animation = nil },
        size: CGSize(width: 1440, height: 900), name: "home", appearance: .darkAqua,
        until: { window in
            let scrolls = descendants(of: window.contentView?.superview ?? NSView()).compactMap { $0 as? NSScrollView }
            // The page is the scroll view as wide as the window.
            page = scrolls.first { $0.frame.width == 1440 }
            return page != nil
        })
    #expect(hasContent(rep))
    // The hero has its backdrop, not the plain grey fill. A picture another view had fetched between this one's
    // drawing and its own asking was never drawn: nothing told the view it had landed.
    let sky = try #require(rep.colorAt(x: 2000, y: 400)?.usingColorSpace(.sRGB))
    #expect(abs(sky.redComponent - sky.blueComponent) > 0.08, "\(sky)")
    // The page has its scroll bar, over the content: with a mouse plugged in macOS keeps a 17 pt strip for one,
    // which cut the backdrop and every shelf short of the window's right edge. And it doesn't pull past its top.
    let scroll = try #require(page)
    #expect(scroll.hasVerticalScroller && scroll.scrollerStyle == .overlay)
    #expect(scroll.contentView.frame.width == 1440, "\(scroll.contentView.frame.width)")
    #expect(scroll.verticalScrollElasticity == .none)
}

/// A page with nothing to show says why, in its middle: an empty library's Home was bare window. Which reason a page
/// gives is `HomeModel.blankPage`, tested in `HomeTests`: this only sees that something is written.
@MainActor @Test func aPageWithNothingToShowSaysWhy() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let app = makeApp(FakeTransport { request in
        (200, request.url?.path == "/Items/Latest" ? json([BaseItem]()) : json(Page(items: [])))
    }, folder: folder)
    await app.accounts.add(
        Account(
            serverID: "s1", serverName: "home", baseURL: URL(string: "https://jellyfin.example.com")!, userID: "u1",
            userName: "alex", primaryImageTag: nil), token: "T1")
    await app.start()
    let library = try #require(app.library)
    await library.refreshHome()
    let rep = try await renderWindow(
        RootView(app: app).frame(width: 1440, height: 900).transaction { $0.animation = nil },
        size: CGSize(width: 1440, height: 900), name: "home-empty", appearance: .darkAqua)
    // The page's middle, at 2x: right of the sidebar, under the toolbar.
    let bare = try #require(rep.colorAt(x: 700, y: 1500))
    let written = (400..<1300).contains { y in (1200..<2100).contains { x in rep.colorAt(x: x, y: y) != bare } }
    #expect(written)
}

/// Along Continue Watching the time is always at the line's right end: an episode's number or a movie's year at the left.
@MainActor @Test func stillTileKeepsTheTimeAtTheRight() {
    var film = movies[1]
    film.userData = UserData(playbackPositionTicks: 61 * minute, lastPlayedDate: .now)
    let movie = StillTile.lines(MergedItem(id: "m", copies: [ItemCopy(serverID: "s1", item: film)]))
    #expect(movie == ("Quiet Harbour", "2025", "51 min left"))
    let started = episode("e1", show: "Harbour Lights", season: 4, number: 7, minutes: 54, watched: 33)
    #expect(StillTile.lines(MergedItem(id: "e", copies: [ItemCopy(serverID: "s1", item: started)])) == ("Harbour Lights", "S4, E7", "21 min left"))
    let next = episode("e3", show: "Tidewater", season: 2, number: 3, minutes: 48)
    #expect(StillTile.lines(MergedItem(id: "n", copies: [ItemCopy(serverID: "s1", item: next)])) == ("Tidewater", "S2, E3", "48 min"))
}

/// A movie's cast opens as people: each once, with their picture, on the movie's server.
@MainActor @Test func castOpensAsPeople() {
    let cast = [
        Person(id: "p1", name: "Ada Example", role: "Mara", type: "Actor", primaryImageTag: "t1"),
        Person(id: "p2", name: "Ben Sample", role: "The Keeper", type: "Actor"),
        Person(id: "p1", name: "Ada Example", role: "Mara's Twin", type: "Actor", primaryImageTag: "t1"),
    ]
    let people = PageRules.people(cast, serverID: "s1")
    #expect(people.map(\.id) == ["p1", "p2"])
    #expect(people.allSatisfy { $0.representative.type == "Person" && $0.copies.map(\.serverID) == ["s1"] })
    #expect(people[0].representative.image(.primary, maxWidth: 208)?.tag == "t1" && people[1].representative.image(.primary, maxWidth: 208) == nil)
}


@MainActor @Test func moviesGridRenders() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let app = makeApp(homeServer, folder: folder)
    await app.accounts.add(
        Account(
            serverID: "s1", serverName: "home", baseURL: URL(string: "https://jellyfin.example.com")!, userID: "u1",
            userName: "alex", primaryImageTag: nil), token: "T1")
    await app.start()
    let library = try #require(app.library)
    library.sidebar = .movies
    await library.loadAccounts()
    await library.load(library.grid(.movies))
    #expect(library.items(in: library.grid(.movies)).count == 18)
    let rep = try await renderWindow(
        RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900), name: "movies",
        appearance: .darkAqua)
    #expect(hasContent(rep))
}

/// The full item a detail page asks for: a movie with two copies' worth of streams and a cast, or a show.
func fullItem(_ id: String) -> BaseItem {
    if let show = shows.first(where: { $0.id == id }) {
        var s = show
        s.genres = ["Drama"]
        s.officialRating = "14+"
        s.overview = "A lighthouse family keeps the harbour lit through four winters, and the town keeps its secrets."
        s.backdropImageTags = ["sb"]
        s.people = [
            Person(id: "p1", name: "Ada Example", role: "The Keeper's Daughter", type: "Actor"),
            Person(id: "p5", name: "Edmund Longer-Surname", role: "Harbourmaster", type: "Actor"),
        ]
        return s
    }
    var m = movies.first { $0.id == id } ?? movies[0]
    let video = MediaStream(type: "Video", index: 0, videoRange: "HDR", videoRangeType: "DOVIWithHDR10", width: 3840, height: 2160)
    let audio = MediaStream(type: "Audio", index: 1, language: "eng")
    let subs = ["eng", "fre", "spa"].enumerated().map { MediaStream(type: "Subtitle", index: 2 + $0.offset, language: $0.element) }
    let hd = MediaStream(type: "Video", index: 0, videoRange: "SDR", videoRangeType: "SDR", width: 1920, height: 1080)
    // Two copies, so the page draws Play's chevron (the case that once stretched the button).
    m.mediaSources = [
        MediaSource(id: "ms-\(id)", container: "mkv", supportsDirectPlay: true, mediaStreams: [video, audio] + subs),
        MediaSource(id: "ms-\(id)-hd", container: "mkv", supportsDirectPlay: true, mediaStreams: [hd, audio] + subs),
    ]
    m.people = [
        Person(id: "p1", name: "Ada Example", role: "Mara", type: "Actor"),
        Person(id: "p2", name: "Ben Sample", role: "The Keeper", type: "Actor"),
        Person(id: "p3", name: "Cleo Placeholder", role: "Ferry Captain", type: "Actor"),
        Person(id: "p4", name: "Dee Director", type: "Director"),
    ]
    return m
}

@MainActor @Test func exploreRenders() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = FakeTransport { request in
        switch request.url?.path {
        case "/Genres":
            let names = ["Adventure", "Animation", "Drama", "Fantasy", "Music", "Romance", "Crime"]
            return (200, json(Page(items: names.map { BaseItem(id: "g-\($0)", name: $0, serverID: "s1", type: "Genre") })))
        case "/Movies/Recommendations":
            let row: [String: Any] = [
                "BaselineItemName": "The Long Voyage", "RecommendationType": "SimilarToRecentlyPlayed",
                "Items": try JSONSerialization.jsonObject(with: json(Array(movies.dropFirst(2).prefix(4)))),
            ]
            return (200, try JSONSerialization.data(withJSONObject: [row]))
        default: return try homeServer.handle(request)
        }
    }
    let app = makeApp(server, folder: folder)
    await app.accounts.add(
        Account(
            serverID: "s1", serverName: "home", baseURL: URL(string: "https://jellyfin.example.com")!, userID: "u1",
            userName: "alex", primaryImageTag: nil), token: "T1")
    await app.start()
    let library = try #require(app.library)
    library.sidebar = .explore
    // With Seerr, so Library | Discover shows on the title line.
    await library.useSeerr(SeerrClient(
        baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("K"), transport: FakeTransport { _ in (404, Data()) }))
    await library.loadAccounts()
    await library.loadExplore()
    #expect(library.explore.genres?.count == 7 && library.explore.becauseYouWatched.count == 1)
    #expect(library.explore.decades.map(\.label) == ["2020s"])
    let rep = try await renderWindow(
        RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900), name: "explore",
        appearance: .darkAqua)
    #expect(hasContent(rep))
}

@MainActor @Test func searchRenders() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    // A collection with a poster and a playlist with none, each under its own heading.
    let app = makeApp(FakeTransport { request in
        let lists = [("BoxSet", "The Harbour Collection"), ("Playlist", "Harbour Nights")].filter { request.url?.query()?.contains("includeItemTypes=\($0.0)") == true }
        guard request.url?.path == "/Items", !lists.isEmpty else { return try homeServer.handle(request) }
        return (200, json(Page(items: lists.map { type, name in
            var item = BaseItem(id: type, name: name, serverID: "s1", type: ItemKind(rawValue: type))
            item.imageTags = type == "BoxSet" ? ["Primary": "box"] : nil
            return item
        })))
    }, folder: folder)
    await app.accounts.add(
        Account(
            serverID: "s1", serverName: "home", baseURL: URL(string: "https://jellyfin.example.com")!, userID: "u1",
            userName: "alex", primaryImageTag: nil), token: "T1")
    await app.start()
    let library = try #require(app.library)
    await library.loadAccounts()
    library.search.text = "harbour"
    // As while typing: the field has the keys, and the best match is ringed.
    library.search.focused = true
    await library.search.settled()
    #expect(library.search.results?.top.isEmpty == false && library.search.best?.title == "Harbour Lights")
    #expect(library.search.results?.collections.count == 1 && library.search.results?.playlists.count == 1)
    // The command bar finds them too, under the same headings; Return opens a collection; ⌘Return would play it.
    let bar = CommandBarModel(library: library)
    bar.query = "harbour"
    await bar.search.settled()
    #expect(bar.sections.compactMap(\.title) == ["Titles", "Collections", "Playlists"])
    bar.run(try #require(bar.sections.first { $0.title == "Collections" }?.rows.first), play: false, openSettings: {})
    #expect(library.path.last.map { if case .grid(.collection) = $0 { true } else { false } } == true)
    library.path.removeLast()
    let rep = try await renderWindow(
        RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900), name: "search",
        appearance: .darkAqua)
    #expect(hasContent(rep))
}
