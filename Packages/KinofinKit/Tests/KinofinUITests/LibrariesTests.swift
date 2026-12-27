import AppKit
import Foundation
import KinofinTestSupport
import SwiftUI
import Testing

@testable import KinofinKit
@testable import KinofinModels
@testable import KinofinUI

private func library(_ name: String, _ kind: CollectionKind?) -> BaseItem {
    var item = BaseItem(id: "lib-\(name)", name: name, serverID: "s1", type: .collectionFolder)
    item.collectionType = kind
    return item
}
private func video(
    _ id: String, _ name: String, _ type: ItemKind, seconds: Int64, year: Int? = nil, artist: String? = nil
) -> BaseItem {
    var item = BaseItem(id: id, name: name, serverID: "s1", type: type)
    item.runTimeTicks = seconds * 10_000_000
    item.productionYear = year
    item.artists = artist.map { [$0] }
    item.imageTags = ["Primary": "p-\(id)"]
    return item
}

private let films = library("Movies", .movies)
private let television = library("TV Shows", .tvShows)
private let anime = library("Anime", .tvShows)
private let homeVideos = library("Home Videos", .homeVideos)
private let concerts = library("Concerts", .musicVideos)
private let music = library("Music", .music)
private let held: [String: [BaseItem]] = [
    anime.id: [BaseItem(id: "t9", name: "Paper Lanterns", serverID: "s1", type: .series)],
    homeVideos.id: [
        BaseItem(id: "f1", name: "2024", serverID: "s1", type: .folder),
        video("e901", "First Steps", .video, seconds: 74),
        video("e902", "Beach Day at Low Tide", .video, seconds: 912, year: 2024),
        BaseItem(id: "ph", name: "IMG 1", serverID: "s1", type: "Photo"),
    ],
    "f1": [video("e903", "Ferry Ride", .video, seconds: 200)],
    concerts.id: [
        video("e904", "Slow Harbour", .musicVideo, seconds: 243, year: 2021, artist: "Ines Varga"),
        video("e905", "Undertow", .musicVideo, seconds: 221, artist: "Kai Lund"),
    ],
]

/// The Home fixture's server with `libraries`, each holding what `held` says, of the types asked for, and Edinburgh's.
private func server(_ libraries: [BaseItem], edinburgh: [BaseItem] = []) -> FakeTransport {
    FakeTransport { request in
        let libraries = request.url?.host() == "edinburgh.example.com" ? edinburgh : libraries
        func answer(_ items: [BaseItem]) throws -> (Int, Data) {
            let list = try JSONSerialization.jsonObject(with: JellyfinJSON.encoder.encode(items))
            return (200, try JSONSerialization.data(withJSONObject: ["Items": list, "TotalRecordCount": items.count]))
        }
        if request.url?.path == "/UserViews" { return try answer(libraries) }
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard request.url?.path == "/Items",
            let items = query.first(where: { $0.name == "parentId" })?.value.flatMap({ held[$0] })
        else {
            return try homeServer.handle(request)
        }
        let types = query.first { $0.name == "includeItemTypes" }?.value?.components(separatedBy: ",") ?? []
        return try answer(items.filter { types.contains($0.type.rawValue) })
    }
}
private func copy(_ item: BaseItem) -> ItemCopy { ItemCopy(serverID: "s1", item: item) }

@Observable private final class PickedSize { var size = Preferences.Default.posterSize }

@MainActor @Suite struct LibrariesTests {
    private func open(
        _ libraries: [BaseItem], edinburgh: [BaseItem] = [], _ body: (AppModel, LibraryModel) async throws -> Void
    ) async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (app, library) = try await signedIn(folder, server: server(libraries, edinburgh: edinburgh))
        if !edinburgh.isEmpty {
            await app.accounts.add(
                Account(
                    serverID: "s2", serverName: "edinburgh", baseURL: URL(string: "https://edinburgh.example.com")!,
                    userID: "u2", userName: "alex", primaryImageTag: nil), token: "T2")
            await library.loadAccounts()
            await library.refreshHome()
        }
        let suite = "libraries-\(UUID().uuidString)"
        library.remembers = Preferences(defaults: try #require(testDefaults(suiteName: suite)))
        defer { testDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        try await body(app, library)
    }

    /// Films and shows alone: the sidebar and ⌘K are as they were.
    @Test func aServerWithFilmsAndShowsAloneGetsNoRow() async throws {
        try await open([films, television, music]) { app, library in
            #expect(!library.sidebarRows.contains(.libraries))
            let bar = CommandBarModel(library: library, app: app)
            bar.query = "movies"
            #expect(!bar.rows.contains { $0.id.hasPrefix("action/library-") })
        }
    }

    @Test func theRowComesWithALibraryOfAnotherKindAndGoesWithIt() async throws {
        try await open([films, television, anime]) { _, library in
            let rows = library.sidebarRows
            #expect(rows.firstIndex(of: .libraries) == rows.firstIndex(of: .genres).map { $0 + 1 })
            library.browse.setLibrary(LibraryID(server: "s1", item: anime.id), shown: false)
            #expect(!library.sidebarRows.contains(.libraries))
        }
    }

    @Test func aLibraryIsFoundInTheCommandBar() async throws {
        try await open([films, television, anime, music]) { app, library in
            let bar = CommandBarModel(library: library, app: app)
            bar.query = "anime"
            let row = try #require(bar.rows.first)
            #expect(row.name.hasPrefix("Anime Library"))
            bar.run(row, play: false, openSettings: {})
            #expect(library.path == [.grid(.library(copy(anime)))])
            let grid = library.grid(.library(copy(anime)))
            await library.load(grid)
            #expect(library.items(in: grid).map(\.title) == ["Paper Lanterns"])
            #expect(library.canShowFolders && !library.showsFolders)
            // On its page the bar has the grid's controls, under its name.
            #expect(CommandBarModel(library: library, app: app).sections.first?.title == "Anime")
            bar.query = "music"
            #expect(!bar.rows.contains { $0.id == "action/library-s1-\(music.id)" }, "Kinofin can't play it")
        }
    }

    /// View › Show Folders on a library's page is that library's, and the page it is asked on stays.
    @Test func showFoldersKeepsALibrarysPageOpen() async throws {
        try await open([films, homeVideos]) { _, library in
            let page = LibraryModel.Route.grid(.library(copy(homeVideos)))
            library.sidebar = .libraries
            library.path = [page]
            let grid = library.grid(.library(copy(homeVideos)))
            await library.load(grid)
            #expect(
                library.showsFolders
                    && library.items(in: grid).map(\.title) == ["2024", "First Steps", "Beach Day at Low Tide"])
            library.open(try #require(library.items(in: grid).first))
            #expect(library.path.count == 2)
            library.toggleFolders()
            #expect(library.path == [page] && !library.showsFolders && library.grid(.movies).showsFolders == false)
            await library.load(grid)
            #expect(library.items(in: grid).map(\.title) == ["First Steps", "Beach Day at Low Tide"])
        }
    }

    /// See All on an added library's row on Home was a folder's page: no sort of its own, no filter.
    @Test func anAddedLibrarysRowOpensItsPage() async throws {
        try await open([films, anime]) { _, library in
            library.showAll(of: HomePin(.library(LibraryID(server: "s1", item: anime.id)), title: "Anime"))
            #expect(library.path == [.grid(.library(copy(anime)))])
        }
    }

    @Test func aGridAsksForAVideosFrameLargerThanAPoster() {
        let clip = MergedItem(copy(held[concerts.id]![0]))
        var film = BaseItem(id: "m", name: "Low Tide", serverID: "s1", type: .movie)
        func pixels(_ item: MergedItem) -> [Int] {
            SettingsChoices.namedPosterSizes.map { PosterTile.gridPixels(item, posterSize: $0.size) }
        }
        #expect(pixels(clip) == [600, 600, 600] && pixels(MergedItem(copy(film))) == [320, 320, 400])
        // A film with no poster has a frame of itself, cut to a poster's shape, and a folder what is in it.
        film.primaryImageAspectRatio = 1.78
        #expect(pixels(MergedItem(copy(film))) == [400, 400, 400])
        #expect(pixels(MergedItem(copy(held[homeVideos.id]![0]))) == [400, 400, 400])
        // Continue Watching's line: who it is by, where a film has its year, and the time at the end, a home video's
        // too.
        #expect(StillTile.lines(clip) == ("Slow Harbour", "Ines Varga", "4 min"))
        var under = video("v", "Beach Day", .video, seconds: 600, year: 2024)
        under.userData = UserData(playbackPositionTicks: 120 * 10_000_000)
        #expect(StillTile.lines(MergedItem(copy(under))) == ("Beach Day", "2024", "8 min left"))
        #expect(StillTile.still(clip.representative, width: 560)?.tag == "p-e904")
    }

    /// The page itself, its tiles and what it fetches ahead: each poster once, a third lighter than at 400.
    @Test func aGridAsksForItsPostersNearTheSizeTheyAreDrawn() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = FakeTransport { try homeServer.handle($0) }
        let (_, library) = try await signedIn(folder, server: server)
        let page = LibraryGridView(model: library.grid(.movies)).environment(library)
            .environment(\.images, library.images)
        let (_, window) = offscreen(page, size: CGSize(width: 900, height: 600))
        defer { window.contentView = nil }
        func posters() -> [URL] { server.requests.compactMap(\.url).filter { $0.path().hasSuffix("/Images/Primary") } }
        await waitUntil {
            window.layoutIfNeeded()
            let held = library.items(in: library.grid(.movies))
            return !held.isEmpty && posters().count >= held.count
        }
        #expect(posters().allSatisfy { $0.query()?.contains("maxWidth=320&") == true }, "\(posters())")
        #expect(Set(posters()).count == posters().count)
    }

    /// Poster Size moved to Large asks for each poster again, larger. Until that is in, the one on screen stands, and
    /// in a tile that is new the one kept on the disk.
    @Test func aPosterStandsUntilItsLargerOneIsIn() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // The larger one waits for the line, and is another film's, to tell the two apart.
        @Sendable func larger(_ request: URLRequest) -> Bool { request.url?.query()?.contains("maxWidth=320&") != true }
        let other = URLRequest(url: URL(string: "https://jellyfin.example.com/Items/m3/Images/Primary")!)
        let line = GatedTransport(FakeTransport { try homeServer.handle(larger($0) ? other : $0) })
        line.hold(larger)
        let images = ImageLoader(
            cache: DiskImageCache(directory: folder), transport: line,
            baseURL: { _ in URL(string: "https://jellyfin.example.com") })
        struct Tile: View {
            let film: MergedItem, picked: PickedSize
            var body: some View { PosterTile(item: film, width: nil, posterSize: picked.size) }
        }
        var film = BaseItem(id: "m1", name: "Low Tide", serverID: "s1", type: .movie)
        film.imageTags = ["Primary": "p1"]
        let picked = PickedSize()
        let tile = Tile(film: MergedItem(copy(film)), picked: picked).environment(\.images, images)
            .transaction { $0.animation = nil }
        func window() -> NSWindow { offscreen(tile, size: CGSize(width: 150, height: 270), appearance: .darkAqua).1 }
        func middle(_ window: NSWindow) -> [Int] { tint(of: window, in: CGRect(x: 50, y: 50, width: 50, height: 100)) }
        let old = window()
        defer { old.contentView = nil }
        let empty = middle(old)
        await waitUntil { middle(old) != empty }
        let small = middle(old)
        picked.size = SettingsChoices.posterSizes.upperBound
        await waitUntil {
            old.layoutIfNeeded()
            return line.held == 1
        }
        #expect(middle(old) == small)
        let new = window()
        defer { new.contentView = nil }
        await waitUntil { middle(new) != empty }
        #expect(middle(new) == small)
        line.open()
        await waitUntil { [old, new].allSatisfy { ![empty, small].contains(middle($0)) } }
    }

    /// Each server's under its name; ⌘K and the library's page say whose it is.
    @Test func theLibrariesPageRenders() async throws {
        try await open([films, television, anime, homeVideos, concerts, music], edinburgh: [anime, films]) {
            app, library in
            #expect(library.libraries.sections.map(\.title) == ["home", "edinburgh"])
            let bar = CommandBarModel(library: library, app: app)
            bar.query = "anime"
            #expect(
                bar.rows.compactMap { if case .action(let action) = $0 { action.detail } else { nil } }.prefix(2) == [
                    "home", "edinburgh",
                ])
            for (row, name) in [(SidebarItem.libraries, "libraries"), (.playlists, "playlists")] {
                library.sidebar = row
                let rep = try await renderWindow(
                    RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900),
                    name: name, appearance: .darkAqua)
                #expect(hasContent(rep))
            }
        }
    }

    @Test(arguments: [("library-home-videos", homeVideos), ("library-music-videos", concerts)])
    func aLibraryOfVideosRenders(name: String, item: BaseItem) async throws {
        try await open([films, homeVideos, concerts]) { app, library in
            library.sidebar = .libraries
            library.path = [.grid(.library(copy(item)))]
            await library.load(library.grid(.library(copy(item))))
            let rep = try await renderWindow(
                RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900),
                name: name, appearance: .darkAqua)
            #expect(hasContent(rep))
        }
    }
}
