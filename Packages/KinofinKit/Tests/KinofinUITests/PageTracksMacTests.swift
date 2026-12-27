// The line under Play on the Mac's title pages: what is chosen there, up to the request its player is made from.
import AppKit
import AVFoundation
import Foundation
@testable import KinofinKit
import KinofinModels
import KinofinTestSupport
import SwiftUI
import Testing

@testable import KinofinUI

@MainActor @Suite struct PageTracksMacTests {
    /// Bristol's 4K file, its French at 3; Edinburgh's in 1080p, its French at 1.
    private static let bristol = [track(.audio, 1, "eng"), track(.audio, 2, "eng", "Commentary"), track(.audio, 3, "fre"), track(.subtitle, 4, "eng"), track(.subtitle, 5, "fre")]
    private static let edinburgh = [track(.audio, 1, "fre"), track(.audio, 2, "eng"), track(.subtitle, 3, "eng")]

    private static func track(_ type: StreamKind, _ index: Int, _ language: String, _ title: String? = nil) -> MediaStream {
        var stream = MediaStream(type: type, index: index, codec: type == .audio ? "ac3" : "subrip", language: language, channels: type == .audio ? 6 : nil)
        stream.title = title
        return stream
    }
    private static func file(_ id: String, _ width: Int, _ tracks: [MediaStream]) -> MediaSource {
        MediaSource(id: id, container: "mkv", supportsDirectPlay: true, mediaStreams: [MediaStream(type: .video, index: 0, width: width, height: width * 9 / 16)] + tracks,
            size: width == 3840 ? 58_200_000_000 : 9_400_000_000)
    }
    private static func film(_ server: String, _ id: String, _ file: MediaSource) -> BaseItem {
        var item = BaseItem(id: id, name: "The Long Voyage", serverID: server, type: .movie)
        (item.productionYear, item.providerIDs, item.runTimeTicks, item.mediaSources) = (2021, ["Tmdb": "603"], 120 * minute, [file])
        return item
    }
    private static let films = [film("s1", "m1", file("4k", 3840, bristol)), film("s2", "v1", file("hd", 1920, edinburgh))]
    private static func show(_ server: String) -> BaseItem {
        var item = BaseItem(id: "show-\(server)", name: "Harbour Lights", serverID: server, type: .series)
        (item.productionYear, item.providerIDs) = (2024, ["Tvdb": "9"])
        return item
    }
    private static func episode(_ server: String, _ number: Int) -> BaseItem {
        var item = BaseItem(id: "e\(number)-\(server)", name: "Episode \(number)", serverID: server, type: .episode)
        (item.seriesID, item.seriesName, item.parentIndexNumber, item.indexNumber) = ("show-\(server)", "Harbour Lights", 1, number)
        (item.providerIDs, item.runTimeTicks) = (["Tvdb": "9\(number)"], 50 * minute)
        item.mediaSources = [server == "s1" ? file("4k-\(number)", 3840, bristol) : file("hd-\(number)", 1920, edinburgh)]
        return item
    }

    private struct Page: Encodable {
        let items: [BaseItem]
        enum CodingKeys: String, CodingKey { case items = "Items", total = "TotalRecordCount" }
        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(items, forKey: .items)
            try container.encode(items.count, forKey: .total)
        }
    }

    /// Signed in to both servers, on a Mac with its own settings. Each holds those of `held` that are its own, as they are
    /// by then; one in `away` doesn't answer, and one with no episode has nothing to say about a show's. `opens`: what they
    /// say about how a file plays.
    private func library(_ folder: URL, _ held: Locked<[BaseItem]>, away: Locked<Set<String>> = Locked([]),
        opens: @escaping @Sendable (URLRequest) throws -> (Int, Data) = { _ in (500, Data()) }) async throws -> (LibraryModel, Preferences) {
        let transport = FakeTransport { request in
            let server = request.url?.host() == "bristol.example.com" ? "s1" : "s2", path = request.url?.path ?? ""
            if away.value.contains(server) { throw JellyfinError.unreachable }
            if Fixture.isPlaybackInfo(request) { return try opens(request) }
            let items = held.value.filter { $0.serverID == server }
            if path.hasPrefix("/Shows/"), path.hasSuffix("/Episodes") {
                let episodes = items.filter { $0.type == .episode }
                return episodes.isEmpty ? (500, Data()) : (200, json(Page(items: episodes)))
            }
            if let item = items.first(where: { path == "/Items/\($0.id)" }) { return (200, json(item)) }
            // Searched for by name, as on the servers a title isn't known to be on.
            if path == "/Items", request.url?.query()?.contains("searchTerm") == true { return (200, json(Page(items: items))) }
            // Nothing else is here, said as Jellyfin says it: 404 to every list is a proxy whose server is off.
            return (200, json(Page(items: [])))
        }
        let store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain(), service: "t"))
        for (id, name) in [("s1", "Bristol"), ("s2", "Edinburgh")] {
            await store.add(Account(serverID: id, serverName: name, baseURL: URL(string: "https://\(name.lowercased()).example.com")!, userID: "u-\(id)", userName: "alex",
                primaryImageTag: nil), token: "T-\(id)")
        }
        let library = makeLibrary(accounts: store, identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"), transport: transport,
            cache: HomeCache(file: folder.appending(path: "home.json")), imageCache: DiskImageCache(directory: folder.appending(path: "images")))
        library.display = { DisplayCapabilities(supportsHDR: true, maxHeight: 2160) }
        // It stands still: in a full run these can take longer than the minute a page is fresh for.
        library.now = { [now = Date.now] in now }
        let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "page-tracks-mac-\(UUID())")))
        prefs.audioLanguage = "eng"
        library.remembers = prefs
        await library.loadAccounts()
        return (library, prefs)
    }
    private static func merged(_ items: [BaseItem]) -> MergedItem {
        MergedItem(id: items[0].name, copies: items.map { ItemCopy(serverID: $0.serverID, item: $0) })
    }

    /// A film's page: the rows name each copy's quality, server and size, the line the server once one is picked. Nothing
    /// starts until Play, which takes the choice along, and takes nothing over from what played before it.
    @Test func aFilmPlaysAsChosen() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (library, prefs) = try await library(folder, Locked(Self.films))
        let page = library.detail(Self.merged(Self.films))
        #expect(page.tracks == nil, "nothing to say yet")
        await page.load()
        var tracks = try #require(page.tracks)
        #expect(tracks.copies.map(\.title) == ["Automatic", "4K", "1080p"])
        #expect(tracks.copies.map(\.detail) == ["Best for This Mac", "Bristol, 58.2 GB", "Edinburgh, 9.4 GB"])
        #expect(tracks.quality == "4K" && tracks.server == nil && tracks.audioName == "English 5.1" && tracks.subtitleName == "Off")
        page.pick(audio: 3)
        page.pick(subtitle: 4)
        tracks = try #require(page.tracks)
        #expect(tracks.audioName == "French" && tracks.subtitleName == "English")
        // The same French in Edinburgh's file, and its English subtitles.
        page.choose(tracks.copies[2].copy)
        tracks = try #require(page.tracks)
        #expect(tracks.quality == "1080p" && tracks.server == "Edinburgh")
        #expect(tracks.audio.first { $0.selected }?.index == 1 && tracks.subtitles.first { $0.selected }?.index == 3)
        #expect(library.playing == nil && prefs.audioLanguage == "eng", "choosing starts nothing, and is no default yet")

        (library.queue, library.quality) = ([Self.merged([Self.episode("s1", 1)])], .limit(4_000_000))
        await page.play()
        let playing = try #require(library.playing)
        #expect(playing.copy.serverID == "s2" && playing.item.id == "v1" && playing.audio == 1 && playing.subtitle == 3)
        #expect(library.queue == nil && library.quality == nil)
        #expect(prefs.audioLanguage == "fre" && prefs.subtitlesOn && prefs.subtitleLanguage == "eng")
        // Gone from the page, which shows the defaults they have become; the server stays as picked.
        #expect(page.model.picks == nil && page.tracks?.audioName == "French" && page.tracks?.server == "Edinburgh")
        library.playing = nil
        page.choose(nil)
        #expect(page.tracks?.server == nil && page.tracks?.quality == "4K")
    }

    /// So does the other copy, chosen in Play From, in the Title menu or the command bar: it played in English.
    @Test func playFromTakesTheTracksAlong() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (library, prefs) = try await library(folder, Locked(Self.films))
        let page = library.detail(Self.merged(Self.films))
        await page.load()
        page.pick(audio: 3)
        page.pick(subtitle: 4)
        ItemMenu.choices(.playFrom(page.copies), item: page.merged, copies: page.copies, library: library).last?.run()
        #expect(library.playing?.copy.serverID == "s2" && library.playing?.audio == 1 && library.playing?.subtitle == 3)
        #expect(page.model.picks == nil && prefs.audioLanguage == "fre" && page.tracks?.audioName == "French")
        library.playing = nil
    }

    /// The menu as the Mac draws it: a row's second line was dropped once, and the copies showed no server (owner,
    /// 2026-12-12). A press on a row picks it.
    @Test func theMenuNamesEachCopysServer() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (library, _) = try await library(folder, Locked(Self.films))
        let page = library.detail(Self.merged(Self.films))
        await page.load()
        func menu() throws -> NSMenu {
            let rows = PageTracksRows(tracks: try #require(page.tracks), page: page)
            let (host, window) = offscreen(Color.clear.contentShape(.rect).contextMenu { rows }, size: CGSize(width: 100, height: 100))
            host.layoutSubtreeIfNeeded()
            let press = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: NSPoint(x: 50, y: 50), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            return try #require(host.menu(for: press))
        }
        var items = try menu().items.filter { !$0.title.isEmpty }
        #expect(items.map(\.title) == ["Copy", "Automatic", "4K", "1080p", "Audio", "English 5.1", "English Commentary", "French", "Subtitles", "Off", "English", "French"])
        #expect(items[1...3].map(\.subtitle) == ["Best for This Mac", "Bristol, 58.2 GB", "Edinburgh, 9.4 GB"])
        #expect(items.filter { $0.state == .on }.map(\.title) == ["Automatic", "English 5.1", "Off"])
        let edinburgh = items[3]
        edinburgh.menu?.performActionForItem(at: try #require(edinburgh.menu?.index(of: edinburgh)))
        await waitUntil { page.model.selected?.serverID == "s2" }
        items = try menu().items.filter { !$0.title.isEmpty }
        #expect(items.filter { $0.state == .on }.map(\.title).first == "1080p" && library.playing == nil)
    }

    /// A show's page offers the copies of the episode Play starts. The choice is that episode's: the one after it plays
    /// from the server Settings say, in the language the show was given.
    @Test func aShowsChoiceIsForItsNextEpisode() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let episodes = ["s1", "s2"].flatMap { server in (1...3).map { Self.episode(server, $0) } }
        let shows = [Self.show("s1"), Self.show("s2")]
        let (library, prefs) = try await library(folder, Locked(shows + episodes))
        let page = library.detail(Self.merged(shows))
        await page.load()
        let next = try #require(page.playing)
        #expect(next.merged.copies.map(\.item.id) == ["e1-s1", "e1-s2"])
        await next.load()
        #expect(next.tracks?.copies.map(\.detail) == ["Best for This Mac", "Bristol, 58.2 GB", "Edinburgh, 9.4 GB"])
        next.choose(next.tracks?.copies.last?.copy)
        next.pick(audio: 1)
        #expect(next.tracks?.server == "Edinburgh" && library.playing == nil)
        await page.play()
        let playing = try #require(library.playing)
        #expect(playing.item.id == "e1-s2" && playing.copy.serverID == "s2" && playing.audio == 1 && playing.subtitle == nil)
        #expect(prefs.audioLanguage == "eng" && prefs.tracks(forShow: "s2/show-s2").audioLanguage == "fre")
        library.playNext(Self.episode("s2", 2), after: playing, fromStart: false, unattended: 0)
        await waitUntil { library.playing?.item.indexNumber == 2 }
        #expect(library.playing?.item.indexNumber == 2 && library.playing?.audio == nil && library.playing?.subtitle == nil)
        library.playing = nil
        // From the beginning, Play is about that same first episode: the server picked still holds.
        await page.play(fromStart: true)
        #expect(library.playing?.item.id == "e1-s2" && library.playing?.start == .resume(nil))
        library.playing = nil
    }

    /// 40 minutes in, the 130-minute cut chosen under Play has an hour and a half left. The bar said an hour, by the file
    /// the title has first.
    @Test(arguments: [false, true]) func theBarSaysWhatIsLeftOfTheChosenCut(ofShow: Bool) async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var item = ofShow ? Self.episode("s1", 1) : Self.films[0], cuts = [Self.file("first", 1920, Self.edinburgh), Self.file("longer", 1280, Self.edinburgh)]
        (cuts[0].runTimeTicks, cuts[1].runTimeTicks) = (100 * minute, 130 * minute)
        (item.runTimeTicks, item.mediaSources, item.userData) = (100 * minute, cuts, UserData(playbackPositionTicks: 40 * minute, lastPlayedDate: .now))
        let show = Self.show("s1")
        let (library, _) = try await library(folder, Locked(ofShow ? [show, item] : [item]))
        let page = library.detail(Self.merged([ofShow ? show : item]))
        await page.load()
        let playing = try #require(page.playing)
        await playing.load()
        #expect(page.watchBar?.timeLeft == "1 hr left")
        playing.choose(playing.tracks?.copies.last?.copy)
        #expect(page.watchBar?.timeLeft == "1 hr 30 min left" && page.watchBar?.fraction == 4.0 / 13)
    }

    /// The next episode's picture in the season's row, and Play from Beginning in its menu, play it as chosen under Play:
    /// they played it from Bristol, in English. The episode after it is held to nothing.
    @Test func anEpisodesPicturePlaysItAsChosen() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shows = [Self.show("s1"), Self.show("s2")]
        let episodes = ["s1", "s2"].flatMap { server in (1...3).map { number in
            var item = Self.episode(server, number)
            if number == 1 { item.userData = UserData(playbackPositionTicks: 10 * minute, lastPlayedDate: .now) }
            return item
        } }
        let (library, _) = try await library(folder, Locked(shows + episodes))
        let page = library.detail(Self.merged(shows))
        await page.load()
        let next = try #require(page.playing)
        await next.load()
        next.choose(next.tracks?.copies.last?.copy)
        next.pick(audio: 1)
        let window = farWindow(ShowView(model: page).environment(library), size: CGSize(width: 1000, height: 1000))
        defer { window.orderOut(nil) }
        /// What a right click there opens, asked for as AppKit does.
        func menu(at point: NSPoint) -> NSMenu? {
            guard let press = try? mouse(.rightMouseDown, at: point, in: window), let hit = window.contentView?.hitTest(point) else { return nil }
            return sequence(first: hit, next: \.superview).lazy.compactMap { $0.menu(for: press) }.first
        }
        /// Held for a moment, and again until it plays: beside the other tests' windows SwiftUI misses a click.
        func click(_ point: NSPoint) async throws {
            for _ in 0..<10 where library.playing == nil {
                window.sendEvent(try mouse(.leftMouseDown, at: point, in: window))
                try await Task.sleep(for: .milliseconds(80))
                window.sendEvent(try mouse(.leftMouseUp, at: point, in: window))
                for _ in 0..<100 where library.playing == nil { try await Task.sleep(for: .milliseconds(10)) }
            }
        }
        // Up from the window's end, the season's row is the first thing that has one.
        var found: NSPoint?
        await waitUntil {
            window.contentView?.layoutSubtreeIfNeeded()
            found = stride(from: 20.0, to: 900, by: 40).map { NSPoint(x: 140, y: $0) }.first { menu(at: $0) != nil }
            return found != nil
        }
        let first = try #require(found)

        try await click(first)
        #expect(library.playing?.item.id == "e1-s2" && library.playing?.copy.serverID == "s2" && library.playing?.audio == 1)
        #expect(library.playing?.start == .resume(10 * minute))
        library.playing = nil

        next.pick(audio: 2)
        let its = try #require(menu(at: first)), row = its.indexOfItem(withTitle: "Play from Beginning")
        try #require(row >= 0, "\(its.items.map(\.title))")
        its.performActionForItem(at: row)
        await waitUntil { library.playing != nil }
        #expect(library.playing?.item.id == "e1-s2" && library.playing?.audio == 2 && library.playing?.start == .resume(nil))
        library.playing = nil

        try await click(NSPoint(x: 440, y: first.y))
        #expect(library.playing?.item.id == "e2-s1" && library.playing?.audio == nil)
        library.playing = nil
    }

    /// Pressed on a page from more than a minute ago, Play asks the servers again, as a tile's does: the film was watched on
    /// elsewhere since, and the show has another next episode. Without its episodes the show is asked for them again, and
    /// says so when they still don't come.
    @Test func anOldPageAsksAgainBeforeItPlays() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shows = [Self.show("s1"), Self.show("s2")], held = Locked(Self.films + shows)
        let (library, _) = try await library(folder, held)
        let (film, show) = (library.detail(Self.merged(Self.films)), library.detail(Self.merged(shows)))
        await film.load()
        await show.load()
        #expect(film.loaded && show.loaded && show.nextEpisode == nil)
        await show.play()
        #expect(library.playing == nil && library.cards.cards.last?.title == "Can’t Play Harbour Lights")
        func episodes(watched: Int) -> [BaseItem] {
            ["s1", "s2"].flatMap { server in (1...3).map { number in
                var item = Self.episode(server, number)
                item.userData = UserData(played: number <= watched)
                return item
            } }
        }
        held.value += episodes(watched: 0)
        await show.play()
        #expect(library.playing?.item.indexNumber == 1)
        library.playing = nil

        var film4K = Self.films[0]
        film4K.userData = UserData(playbackPositionTicks: 80 * minute, lastPlayedDate: .now)
        held.value = [film4K, Self.films[1]] + shows + episodes(watched: 1)
        await film.play()
        #expect(library.playing?.start == .resume(nil), "asked for within the minute, it starts at once")
        library.playing = nil
        let later = library.now().addingTimeInterval(PageBuilder.freshFor + 1)
        library.now = { later }
        await film.play()
        #expect(library.playing?.start == .resume(80 * minute))
        library.playing = nil
        await show.play()
        #expect(library.playing?.item.indexNumber == 2)
        library.playing = nil
    }

    /// French was picked on Bristol's file and Bristol went away: the line is about Edinburgh's, and Play opens that one at
    /// once, in French by its own number. Bristol's opened, and Try Again opened it again.
    @Test func aFilmPlaysFromTheServerThatIsThere() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let away = Locked<Set<String>>([])
        let (library, _) = try await library(folder, Locked(Self.films), away: away)
        let page = library.detail(Self.merged(Self.films))
        await page.load()
        page.pick(audio: 3)
        #expect(page.tracks?.quality == "4K" && page.tracks?.audioName == "French")
        away.value = ["s1"]
        await library.refreshHome()
        #expect(library.unreachableIDs == ["s1"] && page.isFresh)
        #expect(page.tracks?.quality == "1080p" && page.tracks?.audioName == "French")
        let transport = try #require(library.transport as? FakeTransport)
        func asked() -> Int { transport.requests.count { $0.url?.path.hasPrefix("/Items/") == true } }
        let before = asked()
        await page.play()
        #expect(library.playing?.copy.serverID == "s2" && library.playing?.audio == 1 && asked() == before)
        library.playing = nil
    }

    /// The server would take the 4K copy's HDR away, so Edinburgh's plays on from there: with the commentary and the
    /// subtitles picked, by its own numbers, and without making the commentary's language anyone's default.
    @Test func theCopyThatTakesOverKeepsTheTracks() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var films = Self.films
        films[0].mediaSources?[0].mediaStreams[0].videoRange = "HDR"
        films[1].mediaSources?[0].mediaStreams.append(Self.track(.audio, 4, "eng", "Commentary"))
        let (library, prefs) = try await library(folder, Locked(films))
        let copies = library.copies(films.map { ($0.serverID, $0) })
        library.play(films[0], copy: copies[0], from: .resume(30 * minute), copies: copies, picks: TrackPicks(copy: copies[0], audio: 2, subtitle: 4))
        let request = try #require(library.playing)
        let client = JellyfinClient(baseURL: URL(string: "https://bristol.example.com")!, identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"), token: "T",
            userID: "u-s1", transport: Fixture.playbackServer(.hdrTranscode))
        let player = PlayerModel(copy: request.copy, client: client, start: request.start, item: request.item, alternatives: [copies[1]], prefs: prefs,
            tracks: (request.audio, request.subtitle), makePlayer: { _ in AVPlayer() }, mpv: nil)
        await player.start()
        library.fallBack(to: try #require(player.fallback), from: request)
        #expect(library.playing?.copy == copies[1] && library.playing?.start == .resume(30 * minute))
        #expect(library.playing?.audio == 4 && library.playing?.subtitle == 3)
        library.playing = nil
        await player.stop()
    }

    /// Every copy would lose its HDR here. Each is tried once, in the window the app shows; the first two took turns for
    /// good. The last one's server can't say how it plays, which ends it with a card.
    @Test func eachCopyIsTriedOnce() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var films = Self.films
        films[1].mediaSources? += [Self.file("cut", 1920, Self.edinburgh), Self.file("last", 1280, Self.edinburgh)]
        for film in films.indices {
            for file in films[film].mediaSources?.indices ?? 0..<0 { films[film].mediaSources?[file].mediaStreams[0].videoRange = "HDR" }
        }
        let asked = Locked<[String]>([])
        let (library, _) = try await library(folder, Locked(films), opens: { request in
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
            let file = body?["MediaSourceId"] as? String ?? ""
            if asked.value.last != file { asked.value.append(file) }
            return file == "last" ? (500, Data()) : (200, Fixture.data("playbackinfo-hdr-transcode.json"))
        })
        let window = farWindow(LibraryView(app: makeApp(library.transport, folder: folder), library: library), size: CGSize(width: 1200, height: 700))
        defer { window.orderOut(nil) }
        await library.play(Self.merged(films))
        await waitUntil { asked.value.count > 4 || library.playing == nil }
        #expect(asked.value == ["4k", "hd", "cut", "last"])
        #expect(library.cards.cards.last?.title.hasPrefix("Can’t Play") == true)
        // Its Try Again starts afresh, still with the film as each server has it.
        library.cards.cards.last?.action?.run()
        #expect(library.playing?.tried.isEmpty == true && library.playing?.items.count == 2)
        library.closePlayer()
    }

    /// Edinburgh's copy of an episode takes over from Bristol's, to keep its HDR or chosen in the command bar or a menu: it
    /// plays as Edinburgh knows it. Asked there for Bristol's show, the player had no episode before or after.
    @Test func anotherServersCopyPlaysAsItsOwnEpisode() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let episodes = [Self.episode("s1", 2), Self.episode("s2", 2)]
        let (library, prefs) = try await library(folder, Locked([Self.show("s1"), Self.show("s2")] + episodes))
        await library.play(Self.merged(episodes))
        let bristol = try #require(library.playing), copy = try #require(bristol.copies.last)
        #expect(bristol.item.id == "e2-s1" && bristol.item.seriesID == "show-s1" && copy.serverID == "s2")
        library.fallBack(to: .init(copy: copy, reason: "The 4K HDR copy would lose HDR.", start: .resume(nil), tracks: TrackChoice(audio: nil, subtitle: -1)),
            from: bristol)
        let edinburgh = try #require(library.playing)
        #expect(edinburgh.copy == copy && edinburgh.item.id == "e2-s2" && edinburgh.item.seriesID == "show-s2")

        let client = try #require(library.client(for: "s2"))
        let player = PlayerModel(copy: edinburgh.copy, client: client, start: .resume(nil), item: edinburgh.item,
            alternatives: edinburgh.copies.filter { $0 != edinburgh.copy }, prefs: prefs, mpv: nil)
        library.activePlayer = player
        let copies = CommandBarModel(library: library).here.typed.first { $0.id == "copies" }?.list?.rows() ?? []
        #expect(copies.map(\.title) == ["4K Bristol"], "given way or not, it can be chosen")
        copies.first?.run()
        #expect(library.playing?.copy.serverID == "s1" && library.playing?.item.id == "e2-s1" && library.playing?.item.seriesID == "show-s1")

        ItemMenu.choices(.playFrom([bristol.copy, copy]), item: Self.merged(episodes), copies: [], library: library).last?.run()
        #expect(library.playing?.copy == copy && library.playing?.item.id == "e2-s2" && library.playing?.items.count == 2)
        library.playing = nil
    }

    /// Tracks picked on a phone, sent with the film's only file: this Mac plays that file, with them.
    @Test func tracksSentWithAFilmAreObeyed() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (library, prefs) = try await library(folder, Locked(Self.films))
        await library.playRemote(RemotePlay(itemIDs: ["v1"], startIndex: 0, startPositionTicks: 30 * minute, mediaSourceID: "hd", audioStreamIndex: 1, subtitleStreamIndex: -1), from: "s2")
        let playing = try #require(library.playing)
        #expect(playing.copy.serverID == "s2" && playing.audio == 1 && playing.subtitle == -1 && playing.start == .resume(30 * minute))
        #expect(prefs.audioLanguage == "fre")
        library.playing = nil
    }

    /// The copy picked on a phone, sent without a track: this Mac plays it, not its own first choice, and still has the other
    /// to fall back on. Jellyfin's web app names its page's one file with every Play, picked or not.
    @Test func aCopySentWithAFilmIsObeyed() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (library, _) = try await library(folder, Locked(Self.films))
        await library.playRemote(RemotePlay(itemIDs: ["v1"], startIndex: 0, startPositionTicks: 0, mediaSourceID: "hd"), from: "s2")
        #expect(library.playing?.copy.serverID == "s2" && library.playing?.copies.count == 2)
        await library.playRemote(RemotePlay(itemIDs: ["v1"], startPositionTicks: 0, mediaSourceID: "hd"), from: "s2")
        #expect(library.playing?.copy.serverID == "s1")
        library.playing = nil
    }

    /// With its servers away a 720p download plays: the line is about that file, which has one soundtrack, and the
    /// subtitles chosen on the 4K file while it was there are its own by now.
    @Test func aDownloadsTracksAreItsOwn() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (library, _) = try await library(folder, Locked([Self.films[0]]))
        var manifest = DownloadManifest(itemID: "m1", serverID: "s1", sourceID: "4k", container: "mp4", total: 4)
        manifest.convertedBitrate = DownloadRules.smallerBitrate
        let store = library.downloadStore
        try store.create(manifest)
        try Data(count: 4).write(to: store.partURL(manifest))
        try store.finish(manifest)
        store.saveItem(Self.films[0], for: manifest)
        let subs = try store.folder(manifest).appending(path: "subs")
        try FileManager.default.createDirectory(at: subs, withIntermediateDirectories: true)
        for index in [4, 5] { try Data("1\n00:00:01,000 --> 00:00:02,000\nHello\n".utf8).write(to: subs.appending(path: "\(index).srt")) }
        library.downloads = Downloader(store: store, configuration: StubServer.configuration, client: { _ in nil })
        let file = SavedFile(store: store, manifest: manifest)
        let saved = try #require(file.item)
        let here = try #require(PageRules.copies([("s1", saved)], names: ["s1": "Bristol"]).first)
        #expect(library.asPlayed(here, audio: nil, onlyFile: true) == here)
        let there = try #require(PageRules.copies([("s1", Self.films[0])], names: ["s1": "Bristol"]).first)
        library.play(Self.films[0], copy: here, from: .resume(nil), picks: TrackPicks(copy: there, audio: 3, subtitle: 5), fresh: true, onlyFile: true)
        #expect(library.playingFile != nil && library.playing?.audio == nil && library.playing?.subtitle == 5)
        library.playing = nil
    }
}
