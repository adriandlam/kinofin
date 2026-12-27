import AVFoundation
import AppKit
import Foundation
@testable import KinofinKit
import KinofinModels
import KinofinTestSupport
import SwiftUI
import Testing

@testable import KinofinUI

@MainActor func signedIn(_ folder: URL, server: any HTTPTransport = homeServer, pages: PageStore? = nil) async throws
    -> (AppModel, LibraryModel)
{
    let app = makeApp(server, folder: folder)
    app.session.pages = pages
    await app.accounts.add(
        Account(
            serverID: "s1", serverName: "home", baseURL: URL(string: "https://jellyfin.example.com")!, userID: "u1",
            userName: "alex", primaryImageTag: nil), token: "T1")
    await app.start()
    let library = try #require(app.library)
    await library.refreshHome()
    return (app, library)
}

@MainActor @Test func moviePageRenders() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    let movie = try #require(library.home?.recentMovies.first)
    let model = library.detail(movie)
    await model.load()
    #expect(model.copies.map(\.quality) == ["4K HDR", "1080p"] && model.selected != nil)
    #expect(model.item.people?.count == 4)
    library.open(movie)
    let rep = try await renderWindow(
        RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900), name: "movie",
        appearance: .darkAqua)
    #expect(hasContent(rep))
}

/// More Like This, last on a movie's page and a show's, is asked for only once the page's end is on screen, and drawn.
@MainActor @Test(arguments: [("The Long Voyage", "m1"), ("Harbour Lights", "t1")]) func moreLikeThisRenders(title: String, id: String) async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = FakeTransport { request in
        guard request.url?.path.hasSuffix("/Similar") == true else { return try homeServer.handle(request) }
        return (200, Data("{\"Items\":\(String(decoding: json(Array(movies.suffix(4))), as: UTF8.self)),\"TotalRecordCount\":4}".utf8))
    }
    func asked(_ path: String) -> Bool { server.requests.contains { $0.url?.path.hasPrefix(path) == true } }
    let (app, library) = try await signedIn(folder, server: server)
    let item = try #require(((library.home?.recentMovies ?? []) + (library.home?.recentShows ?? [])).first { $0.title == title })
    await library.detail(item).load()
    library.open(item)
    let last = try #require(movies.last)
    var early = true
    let rep = try await renderWindow(
        RootView(app: app).frame(width: 1440, height: 900).transaction { $0.animation = nil }, size: CGSize(width: 1440, height: 900),
        name: "more-like-this-\(id)", appearance: .darkAqua,
        until: { window in
            let scrolls = descendants(of: window.contentView?.superview ?? NSView()).compactMap { $0 as? NSScrollView }
            guard asked("/Items/\(id)/Images"), let page = scrolls.max(by: { $0.frame.height < $1.frame.height }), let content = page.documentView,
                content.frame.height > page.frame.height else { return false }
            if early { early = false; #expect(!asked("/Items/\(id)/Similar")) }
            content.scrollToVisible(NSRect(x: 0, y: content.isFlipped ? content.frame.height - 1 : 0, width: 1, height: 1))
            return asked("/Items/\(last.id)/Images/Primary")
        })
    #expect(hasContent(rep) && !early && asked("/Items/\(id)/Similar") && asked("/Items/\(last.id)/Images/Primary"))
}

@MainActor @Test func showPageRenders() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    let show = try #require(library.home?.recentShows.first { $0.title == "Harbour Lights" })
    let model = library.detail(show)
    await model.load()
    #expect(model.seasons == [3, 4] && model.season == 4)
    #expect(model.nextEpisode?.representative.indexNumber == 7)
    #expect(model.showPlayTitle == "Resume S4, E7")
    #expect(model.watchBar == PageWatchBar(label: "Don't Do Anything Rash", timeLeft: "21 min left", fraction: 29.0 / 50))
    library.open(show)
    let rep = try await renderWindow(
        RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900), name: "show",
        appearance: .darkAqua)
    #expect(hasContent(rep))
}

/// A movie's trailers and special features come with its page, as a row of stills that play; a show with none has no
/// row at all.
@MainActor @Test func extrasComeWithThePage() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    let movie = try #require(library.home?.recentMovies.first { $0.title == "The Long Voyage" })
    let model = library.detail(movie)
    await model.load()
    // A page waits for them so long, which a busy machine can use up.
    await waitUntil { !model.extras.isEmpty }
    #expect(model.extras.map(\.title) == ["Trailer", "Crossing the Winter Sea", "Deleted Scenes"])
    #expect(StillTile.lines(model.extras[1]) == (caption: "Crossing the Winter Sea", detail: "24 min", trailing: ""))
    let show = try #require(library.home?.recentShows.first { $0.title == "Harbour Lights" })
    await library.detail(show).load()
    #expect(library.detail(show).extras.isEmpty)
    library.open(movie)
    let rep = try await renderWindow(
        RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900), name: "movie-extras",
        appearance: .darkAqua)
    #expect(hasContent(rep))
    // The row alone, names and times under the stills.
    let row = try renderWithHostingView(
        ExtrasShelf(extras: model.extras).environment(library).frame(width: 1100).padding(.vertical, 20)
            .background(Palette.window),
        name: "extras-row", appearance: .darkAqua)
    #expect(hasContent(row))
}

/// Get Info's words for a copy, from what a server sends: the tags, then the file, the picture and each track.
@Test func getInfoSaysWhatTheFileIs() throws {
    let item = try JellyfinJSON.decoder.decode(BaseItem.self, from: Fixture.data("item-movie.json"))
    let copy = PlayableCopy(serverID: "s1", serverName: "home", itemID: item.id, source: try #require(item.mediaSources?.first))
    #expect(MediaFacts.tags(copy) == ["4K", "Dolby Vision, HDR10", "HEVC", "Dolby TrueHD 7.1", "MKV", "4.4 GB"])
    let sections = MediaFacts.sections(copy, added: nil, runtime: item.runTimeTicks)
    #expect(sections.map(\.title) == ["File", "Video", "Audio", "Subtitles"])
    func rows(_ title: String) -> [String] { sections.first { $0.title == title }?.rows.map { "\($0.label): \($0.value)" } ?? [] }
    #expect(
        rows("File") == [
            "Server: home", "Location: /media/movies/The Long Voyage (2026)/The Long Voyage (2026) 2160p.mkv", "Size: 4.4 GB",
            "Duration: 2 hr 53 min", "Bit Rate: 20.8 Mbps",
        ])
    #expect(
        rows("Video") == [
            "Codec: HEVC, Main 10", "Resolution: 3840 × 2160", "Aspect Ratio: 16:9", "Frame Rate: 23.976 fps",
            "Dynamic Range: Dolby Vision, HDR10", "Bit Depth: 10-bit", "Color Space: BT.2020", "Bit Rate: 20 Mbps",
        ])
    #expect(rows("Audio") == ["English 7.1: Dolby TrueHD 7.1, 4.1 Mbps", "English 5.1: Dolby Digital Plus 5.1, 640 kbps"])
    let notes: [String?] = sections.first { $0.title == "Audio" }?.rows.map(\.note) ?? []
    #expect(notes == ["Default", nil])
    #expect(rows("Subtitles") == ["English: PGS"])
    // A server on Windows, a container of many names, a codec nobody has named.
    #expect(MediaFacts.fileName("D:\\Films\\Low Tide.mp4") == "Low Tide.mp4")
    #expect(MediaFacts.kind(MediaSource(id: nil, container: "mov,mp4,m4a,3gp,3g2,mj2")) == "MOV")
    #expect(MediaWording.codec("zzz9") == "ZZZ9" && MediaWording.codec("pcm_s24le") == "PCM")
    #expect(MediaFacts.frameRate(24) == "24 fps" && MediaFacts.frameRate(59.94006) == "59.94 fps")
}

/// Refresh asks the servers for the page on screen again, whichever that is. Downloads has nobody to ask: the menu
/// item is off there, and choosing it asks nothing.
@MainActor @Test func refreshAsksForThePageOnScreen() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = FakeTransport { try homeServer.handle($0) }
    let (app, library) = try await signedIn(folder, server: server)
    func asked(_ refresh: () async -> Void) async -> [String] {
        let before = server.requests.count
        await refresh()
        return server.requests.dropFirst(before).compactMap { $0.url?.path }
    }
    #expect(app.canRefresh)
    #expect(await asked(library.refreshPage).contains("/Items/Latest"))
    library.sidebar = .movies
    await library.load(library.grid(.movies))
    #expect(await asked(library.refreshPage).contains("/Items"))
    let movie = try #require(library.home?.recentMovies.first)
    library.open(movie)
    await library.detail(movie).load()
    #expect(await asked(library.refreshPage).contains("/Items/\(movie.representative.id)"))
    library.path = []
    library.sidebar = .downloads
    #expect(!app.canRefresh)
    #expect(await asked(library.refreshPage).isEmpty)
}

/// The sheet itself: the title and its tags, a copy to pick between two, then the file, the picture and the tracks.
@MainActor @Test func getInfoRenders() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    let movie = try #require(library.home?.recentMovies.first)
    let model = library.detail(movie)
    await model.load()
    #expect(model.copies.map(\.quality) == ["4K HDR", "1080p"])
    let sheet = InfoSheet(item: movie).environment(library).transaction { $0.animation = nil }
    let rep = try await renderWindow(sheet, size: CGSize(width: 520, height: 620), name: "get-info", appearance: .darkAqua)
    #expect(hasContent(rep))
    // A show has no file: where it is, how much of it, and when it came.
    let show = try #require(library.home?.recentShows.first { $0.title == "Harbour Lights" })
    let page = library.detail(show)
    await page.load()
    #expect(InfoSheet.general(page, library: library).map(\.label) == ["Server", "Seasons", "Episodes", "Date Added"])
}

/// The sheet on a file as a server describes one in full: every tag, the path, the picture and each track.
@MainActor @Test func getInfoRendersAWholeFile() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = FakeTransport { request in
        request.url?.path == "/Items/m1" ? (200, Fixture.data("item-movie.json")) : try homeServer.handle(request)
    }
    let (_, library) = try await signedIn(folder, server: server)
    let movie = try #require(library.home?.recentMovies.first { $0.representative.id == "m1" })
    await library.detail(movie).load()
    #expect(library.detail(movie).copies.first?.source.path != nil)
    let sheet = InfoSheet(item: movie).environment(library).transaction { $0.animation = nil }
    let rep = try await renderWindow(sheet, size: CGSize(width: 520, height: 620), name: "get-info-full", appearance: .darkAqua)
    #expect(hasContent(rep))
}

@MainActor @Test func commandBarRenders() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    let show = try #require(library.home?.recentShows.first { $0.title == "Harbour Lights" })
    await library.detail(show).load()
    library.open(show)
    app.toggleCommandBar()
    let bar = try #require(library.commandBar)
    #expect(bar.sections.map(\.title) == ["Harbour Lights", "Continue Watching", "Go To"])
    #expect(bar.rows.first.map { if case .action(let a) = $0 { a.title + " " + (a.detail ?? "") } else { "" } } == "Resume S4, E7")
    let rep = try await renderWindow(
        RootView(app: app).frame(width: 1440, height: 900).transaction { $0.animation = nil }, size: CGSize(width: 1440, height: 900),
        name: "command-bar", appearance: .darkAqua)
    #expect(hasContent(rep))
}

/// A movie's page in the bar: its menu's rows, then Play From's copies pushed in.
@MainActor @Test func commandBarTitleRenders() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    let movie = try #require(library.home?.recentMovies.first { $0.title == "The Long Voyage" })
    await library.detail(movie).load()
    library.open(movie)
    let bar = CommandBarModel(library: library)
    let main = try await renderWindow(
        CommandBar(model: bar, close: {}).environment(library).transaction { $0.animation = nil }, size: CGSize(width: 800, height: 520),
        name: "command-bar-title", appearance: .darkAqua)
    #expect(hasContent(main))
    bar.run(try #require(bar.rows.first { $0.id == "action/playFrom([])" }), play: false) {}
    let copies = try await renderWindow(
        CommandBar(model: bar, close: {}).environment(library).transaction { $0.animation = nil }, size: CGSize(width: 800, height: 420),
        name: "command-bar-play-from", appearance: .darkAqua)
    #expect(hasContent(copies) && bar.rows.count == 2)
}

/// Movies' controls in the bar under its name, and typed "settings", a row for each pane.
@MainActor @Test func commandBarGridRenders() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    library.remembers = Preferences(defaults: try #require(testDefaults(suiteName: "bar-grid-\(UUID().uuidString)")))
    library.sidebar = .movies
    _ = library.grid(.movies)
    let bar = CommandBarModel(library: library, app: app)
    let grid = try await renderWindow(
        CommandBar(model: bar, close: {}).environment(library).transaction { $0.animation = nil }, size: CGSize(width: 800, height: 560),
        name: "command-bar-grid", appearance: .darkAqua)
    #expect(hasContent(grid) && bar.sections.first?.title == "Movies")
    bar.query = "settings"
    let settings = try await renderWindow(
        CommandBar(model: bar, close: {}).environment(library).transaction { $0.animation = nil }, size: CGSize(width: 800, height: 560),
        name: "command-bar-settings", appearance: .darkAqua)
    #expect(hasContent(settings))
}

/// A question asked in the bar: the field asks it, the answer is one red row, highlighted for Return. And a list a
/// row opens: its heading, the one chosen checked. Both as the bar offers them: signed in to Trakt, a player playing.
@MainActor @Test func commandBarPagesRender() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = FakeTransport { _ in (204, Data()) }
    let library = makeLibrary(
        accounts: AccountStore(
            file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain(), service: "t")),
        identity: ClientIdentity(deviceID: "D1", deviceName: "Den"), transport: transport,
        cache: HomeCache(file: folder.appending(path: "home.json")), imageCache: DiskImageCache(directory: folder.appending(path: "images")),
        traktApp: TraktApp(clientID: "CID", redirectURI: "kinofin://trakt"))
    let token = TraktToken(accessToken: "A", refreshToken: "R", expiresAt: .distantFuture, username: "traktfan")
    await library.store.setSecret(String(decoding: try JSONEncoder().encode(token), as: UTF8.self), for: TraktRules.secretKey)
    await library.trakt.load()
    let bar = CommandBarModel(library: library)
    bar.query = "sign out"
    bar.run(try #require(bar.rows.first), play: false) {}
    let question = try await renderWindow(
        CommandBar(model: bar, close: {}).transaction { $0.animation = nil }, size: CGSize(width: 800, height: 420),
        name: "command-bar-question", appearance: .darkAqua)
    #expect(hasContent(question) && bar.placeholder == "Sign Out of Trakt?" && bar.rows.count == 1)
    #expect(bar.back())

    let client = JellyfinClient(
        baseURL: URL(string: "https://a.example.com")!, identity: ClientIdentity(deviceID: "D1", deviceName: "Den"), token: "T",
        userID: "u1", transport: transport)
    let copy = PlayableCopy(serverID: "s1", serverName: "home", itemID: "m1", source: MediaSource(id: "m1", container: "mkv"))
    let player = PlayerModel(
        copy: copy, client: client, start: .resume(nil), title: "Heat",
        prefs: Preferences(defaults: try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)"))),
        makePlayer: { _ in AVPlayer() })
    var sdh = MediaStream(type: "Subtitle", index: 4, language: "eng")
    sdh.isHearingImpaired = true
    let streams = [MediaStream(type: "Subtitle", index: 3, language: "eng"), sdh, MediaStream(type: "Subtitle", index: 5, language: "fre")]
    player.freeze(time: 60, duration: 6000, buffered: 120, chapters: [], playing: true, streams: streams, subtitle: 3)
    library.activePlayer = player
    bar.query = ""
    bar.run(try #require(bar.rows.first { $0.id == "action/subtitles" }), play: false) {}
    let page = try await renderWindow(
        CommandBar(model: bar, close: {}).transaction { $0.animation = nil }, size: CGSize(width: 800, height: 420),
        name: "command-bar-subtitles", appearance: .darkAqua)
    #expect(hasContent(page) && bar.rows.count == 4)

    // The player's own: its most-asked rows, then Quality's page, the limit playing checked.
    #expect(bar.back())
    player.focus = {
        PlayerFocus(
            playing: true, step: 5, bigStep: 20, quality: .original,
            qualityRows: QualityRow.rows(bitrate: 60_000_000, hdr: true, current: .original)
        ) { _ in }
    }
    let main = try await renderWindow(
        CommandBar(model: bar, close: {}).transaction { $0.animation = nil }, size: CGSize(width: 800, height: 420),
        name: "command-bar-player", appearance: .darkAqua)
    #expect(hasContent(main))
    bar.run(try #require(bar.rows.first { $0.id == "action/quality" }), play: false) {}
    let quality = try await renderWindow(
        CommandBar(model: bar, close: {}).transaction { $0.animation = nil }, size: CGSize(width: 800, height: 420),
        name: "command-bar-quality", appearance: .darkAqua)
    #expect(hasContent(quality) && bar.opened?.id == "quality")
}

/// A synopsis is drawn whole, however long, and its hero grows to hold it: it was cut at two lines.
@MainActor @Test func aSynopsisIsNeverCut() async throws {
    let long = String(repeating: "A lighthouse family keeps the harbour lit through four winters. ", count: 14)
    let short = try renderWithHostingView(Synopsis(text: "A lighthouse family keeps the harbour lit.").frame(width: 560, alignment: .leading), name: "synopsis")
    let whole = try renderWithHostingView(Synopsis(text: long).frame(width: 560, alignment: .leading), name: "synopsis", appearance: .darkAqua)
    // Fourteen sentences of sixty-odd letters at about ninety a line: ten lines or so, not two.
    #expect(whole.size.height > short.size.height * 8, "\(short.size.height) \(whole.size.height)")
    let (roomy, grown): (CGFloat, CGFloat) = (440, 520 + 36 + 76)
    #expect(DetailHero<EmptyView, EmptyView>.height(share: 440, words: 250) == roomy)
    #expect(DetailHero<EmptyView, EmptyView>.height(share: 440, words: 520) == grown)
    // In its hero: the title stays clear of the toolbar.
    var item = BaseItem(id: "m1", name: "Harbour Lights", serverID: "s1", type: "Movie")
    item.overview = long
    let rep = try await renderWindow(
        ScrollView {
            DetailHero(item: MergedItem(serverID: "s1", item: item), heightShare: 0.49) {
                Synopsis(text: long)
                Color.white.frame(width: 160, height: 44).clipShape(.capsule)
            } below: {
                EmptyView()
            }
        }
        .frame(width: 1200, height: 700).background(Palette.window), size: CGSize(width: 1200, height: 700), name: "hero-long-synopsis",
        appearance: .darkAqua)
    #expect(hasContent(rep))
}

/// A tile under the pointer, and a watched one, on light, mid and dark artwork: both must read on all three.
@MainActor @Test func tileHoverAndWatchedRender() throws {
    func art(_ white: Double, mark: TileMark, hovering: Bool, still: Bool = false) -> some View {
        LinearGradient(colors: [Color(white: white), Color(white: max(white - 0.12, 0))], startPoint: .top, endPoint: .bottom)
            .frame(width: still ? 280 : 148, height: still ? 158 : 222)
            .tileArt(cornerRadius: still ? 10 : 12, mark: mark)
            .environment(\.tileHovering, hovering)
            .itemMenu(Shelf<EmptyView>.placeholder)
    }
    let rep = try renderWithHostingView(
        VStack(alignment: .leading, spacing: 20) {
            ForEach([false, true], id: \.self) { hovering in
                HStack(spacing: 20) {
                    ForEach([0.92, 0.5, 0.1], id: \.self) { white in art(white, mark: .watched, hovering: hovering) }
                    art(0.3, mark: .progress(0.4), hovering: hovering, still: true)
                }
            }
        }
        .padding(24)
        .background(Palette.window), name: "tile-hover", appearance: .darkAqua)
    #expect(hasContent(rep))
}

/// A tile under the pointer carries no … of its own: right-click has its menu (owner, 2026-12-05). Its art's bottom
/// right corner, where the … sat, is the art's one colour.
@MainActor @Test func tileHasNoMoreButton() throws {
    let rep = try renderWithHostingView(
        Color(white: 0.5).frame(width: 148, height: 222)
            .tileArt(cornerRadius: 12, mark: .none)
            .environment(\.tileHovering, true)
            .itemMenu(Shelf<EmptyView>.placeholder),
        name: "tile-no-more", appearance: .darkAqua)
    let scale = CGFloat(rep.pixelsWide) / 148
    let corner = (Int(scale * 108)..<Int(scale * 134)).flatMap { x in
        (Int(scale * 182)..<Int(scale * 208)).compactMap { y in rep.colorAt(x: x, y: y) }
    }
    #expect(Set(corner).count == 1)
}

/// A kinofin:// link opens its title's page (an episode's, its show's), or plays it from where it was left; one to a
/// title no server has says so in a card.
@MainActor @Test func linksOpenAndPlay() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    await app.open(try #require(URL(string: "kinofin://item/s1/m1")))
    guard case .item(let page)? = library.path.last else { Issue.record("no page"); return }
    #expect(page.representative.id == "m1" && library.playing == nil)
    // The same link again doesn't stack a second copy of the page.
    await app.open(try #require(URL(string: "kinofin://item/s1/m1")))
    #expect(library.path.count == 1)
    await app.open(try #require(URL(string: "kinofin://item/s1/h4e3")))
    guard case .item(let show)? = library.path.last else { Issue.record("no show"); return }
    #expect(show.representative.type == "Series" && show.copies.first?.item.id == "t1")
    // A play link from outside (a web page, any app) only opens the page: a link can't start playback unasked.
    await app.open(KinofinLink(action: .play, serverID: "s1", itemID: "m2").url)
    guard case .item(let asked)? = library.path.last else { Issue.record("no page for the play link"); return }
    #expect(asked.representative.id == "m2" && library.playing == nil)
    // Shortcuts and Siri, run by the person, play it.
    await app.open(KinofinLink(action: .play, serverID: "s1", itemID: "m2").url, trusted: true)
    #expect(library.playing?.item.id == "m2" && library.playing?.start == .resume(61 * minute))
    library.playing = nil
    await app.open(try #require(URL(string: "kinofin://play/s9/m1")))
    #expect(library.playing == nil && library.cards.cards.last?.title == "Can’t Open This Link")
}

/// A title the lists in memory hold opens as its tile does. A link to one waited for its server's answer, and with that
/// server asleep it didn't open at all.
@MainActor @Test(.timeLimit(.minutes(1))) func aLinkToATitleInMemoryWaitsForNoServer() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = GatedTransport(homeServer)
    let (app, library) = try await signedIn(folder, server: server)
    let held = try #require(library.home?.recentMovies.first { $0.title == "The Long Voyage" })
    server.hold { $0.url?.path == "/Items/m1" }
    let link = KinofinLink(action: .open, serverID: "s1", itemID: "m1")
    #expect(await app.title(link)?.name == "The Long Voyage")
    await app.open(link.url)
    #expect(library.path.last?.titleItem == held)
    server.open()
}

/// Typed, what Seerr has that the library hasn't, under its own heading after the library's titles; Return on one opens
/// its choices. Seerr's pictures are left out: TMDB isn't asked from a test.
@MainActor @Test func commandBarSeerrRenders() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    let search = String(decoding: Fixture.data("seerr-search.json"), as: UTF8.self)
        .replacing(/"(posterPath|backdropPath)":"[^"]*"/, with: { "\"\($0.1)\":null" })
    await library.useSeerr(SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("K"), transport: FakeTransport { request in
        request.url?.path.hasSuffix("/search") == true ? (200, Data(search.utf8)) : (404, Data())
    }))
    let bar = CommandBarModel(library: library, app: app)
    bar.query = "fleet"
    await bar.search.settled()
    // Seerr's group joins when Seerr answers, which the library's results don't wait for.
    await waitUntil { bar.sections.contains { $0.title == "Not in Your Library" } }
    let found = try await renderWindow(
        CommandBar(model: bar, close: {}).environment(library).transaction { $0.animation = nil }, size: CGSize(width: 800, height: 560),
        name: "command-bar-seerr", appearance: .darkAqua)
    #expect(hasContent(found) && bar.sections.contains { $0.title == "Not in Your Library" })
    bar.run(try #require(bar.rows.first { $0.id.hasPrefix("action/seerr-") }), play: false) {}
    let choices = try await renderWindow(
        CommandBar(model: bar, close: {}).environment(library).transaction { $0.animation = nil }, size: CGSize(width: 800, height: 420),
        name: "command-bar-seerr-request", appearance: .darkAqua)
    #expect(hasContent(choices) && bar.rows.count == 4)
}

/// Back from a Seerr title's choices, its row is in view and highlighted: it sits under the library's titles, below
/// the fold, and the main list came back scrolled to the top with the highlight out of sight.
@MainActor @Test func backFromASeerrTitleShowsItsRow() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    let search = String(decoding: Fixture.data("seerr-search.json"), as: UTF8.self)
        .replacing(/"(posterPath|backdropPath)":"[^"]*"/, with: { "\"\($0.1)\":null" })
    await library.useSeerr(SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("K"), transport: FakeTransport { request in
        request.url?.path.hasSuffix("/search") == true ? (200, Data(search.utf8)) : (404, Data())
    }))
    let bar = CommandBarModel(library: library, app: app)
    bar.query = "fleet"
    await bar.search.settled()
    // Seerr's group joins when Seerr answers, which the library's results don't wait for.
    await waitUntil { bar.sections.contains { $0.title == "Not in Your Library" } }
    let last = try #require(bar.rows.last { $0.id.hasPrefix("action/seerr-") && $0.opens })
    bar.run(last, play: false) {}
    #expect(bar.back() && bar.rows[bar.selection] == last)
    var shown: NSWindow?
    _ = try await renderWindow(
        CommandBar(model: bar, close: {}).environment(library).transaction { $0.animation = nil }, size: CGSize(width: 800, height: 560),
        name: "command-bar-seerr-back", appearance: .darkAqua, until: { shown = $0; return true })
    let content = try #require(shown?.contentView)
    let scroll = try #require(descendants(of: content).compactMap { $0 as? NSScrollView }.first)
    #expect(scroll.documentVisibleRect.minY > 0, "the highlighted row is below the fold")
}
