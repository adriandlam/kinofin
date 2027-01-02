import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinModels

/// A film and a show on Bristol, a page of each opened there before, and Bristol gone since.
@MainActor private final class Shelf {
    let folder: URL
    let pages: PageStore
    let store: DownloadStore
    var downloads: [Download] = []
    /// Who uses Bristol now.
    var person: String? = "alex"
    /// What Bristol says: an item's or a show's path to its status and body. Empty, it answers nothing.
    let answers = Locked<[String: (Int, Data)]>([:])
    let transport: FakeTransport
    let gate: GatedTransport

    static let down: Set = ["bristol"]
    static let display = DisplayCapabilities(supportsHDR: false, maxHeight: 1080)

    init() throws {
        let folder = try scratchFolder()
        let answers = answers
        self.folder = folder
        pages = PageStore(directory: folder.appending(path: "pages"))
        store = DownloadStore(root: folder.appending(path: "Downloads"))
        transport = FakeTransport { request in
            guard !answers.value.isEmpty else { throw JellyfinError.unreachable }
            return answers.value[request.url!.path] ?? (404, Data())
        }
        gate = GatedTransport(transport)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    var servers: [SignedInServer] { servers(user: "alex") }
    func servers(user: String) -> [SignedInServer] {
        [
            SignedInServer(
                id: "bristol", name: "Bristol",
                client: JellyfinClient(
                    baseURL: URL(string: "https://bristol.example.com")!,
                    identity: ClientIdentity(deviceID: "phone", deviceName: "iPhone"), token: "token", userID: user,
                    transport: gate))
        ]
    }

    /// The pages' source; `Play`'s has the downloads alone.
    var saved: SavedTitles {
        SavedTitles(
            store: store, downloads: { [weak self] in self?.downloads ?? [] }, pages: pages,
            person: { [weak self] _ in self?.person })
    }
    var forPlay: SavedTitles { SavedTitles(store: store) { [weak self] in self?.downloads ?? [] } }
    var here: Set<String> { Set(downloads.map(\.id)) }

    /// What a grid's tile knows.
    static func tile(_ show: Bool = false, played: Bool = false) -> MergedItem {
        var item = BaseItem(
            id: show ? "show" : "film", name: show ? "Harbour Lights" : "Far Shore", serverID: "bristol",
            type: show ? .series : .movie)
        item.backdropImageTags = ["b"]
        item.imageTags = ["Primary": "p", "Logo": "l"]
        item.userData = UserData(played: played)
        return MergedItem(id: item.id, copies: [ItemCopy(serverID: "bristol", item: item)])
    }
    static func full(_ show: Bool = false) -> BaseItem {
        var item = tile(show).representative
        item.overview = "The harbour keeps its secrets."
        item.people = [
            Person(id: "p1", name: "Ines Varga", role: "Ada", type: .actor),
            Person(id: "p2", name: "Mara Ilves", type: .director),
        ]
        if !show {
            item.mediaSources = [
                MediaSource(
                    id: "file", container: "mkv",
                    mediaStreams: [
                        MediaStream(type: .video, index: 0, width: 1920, height: 1080),
                        MediaStream(type: .audio, index: 1, language: "eng"),
                        MediaStream(type: .subtitle, index: 2, language: "fre"),
                    ], size: 9)
            ]
        }
        return item
    }
    /// Two seasons of four, the first one watched and the rest not.
    static let episodes = (1...2).flatMap { season in
        (1...4).map { number in
            var item = BaseItem(
                id: "s\(season)e\(number)", name: "Episode \(number)", serverID: "bristol", type: .episode)
            item.seriesID = "show"
            item.seriesName = "Harbour Lights"
            item.parentIndexNumber = season
            item.indexNumber = number
            item.runTimeTicks = 50 * 600_000_000
            item.overview = "Synopsis"
            item.userData = UserData(played: season == 1 && number == 1)
            return item
        }
    }

    private static let json = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
    private static func list(_ items: [BaseItem]) throws -> Data {
        let rows = try items.map { try JSONSerialization.jsonObject(with: json.encode($0)) }
        return try JSONSerialization.data(
            withJSONObject: ["Items": rows, "TotalRecordCount": rows.count] as [String: Any])
    }
    /// Bristol has both, with these episodes; nil, their request fails.
    func answer(film: BaseItem = Shelf.full(), episodes: [BaseItem]? = Shelf.episodes) throws {
        answers.value = [
            "/Items/film": (200, try Self.json.encode(film)),
            "/Items/show": (200, try Self.json.encode(Self.full(true))),
            "/Shows/show/Episodes": try episodes.map { (200, try Self.list($0)) } ?? (500, Data()),
        ]
    }

    func page(_ tile: MergedItem) -> TitlePageModel { TitlePageModel(tile, saved: saved) }
    func open(_ tile: MergedItem, down: Set<String> = []) async -> TitlePageModel {
        let page = page(tile)
        await page.load(servers: servers, down: down)
        return page
    }
    /// Both pages opened with Bristol there, then Bristol gone.
    func openedBefore() async throws {
        try answer()
        _ = await open(Self.tile())
        _ = await open(Self.tile(true))
        await waitUntil {
            pages.item("film", server: "bristol", user: "alex") != nil
                && pages.episodes(of: "show", server: "bristol", user: "alex") != nil
        }
        answers.value = [:]
    }
    func download(_ item: BaseItem) throws {
        let manifest = DownloadManifest(
            itemID: item.id, serverID: "bristol", sourceID: "file", container: "mkv", total: 1, seriesID: item.seriesID)
        try store.create(manifest)
        try Data([1]).write(to: store.partURL(manifest))
        try store.finish(manifest)
        store.saveItem(item, for: manifest)
        downloads.append(Download(manifest: manifest, bytes: 1, state: .done))
    }
    func values(
        _ page: TitlePageModel, servers: [SignedInServer]? = nil, down: Set<String> = Shelf.down,
        hideSpoilers: Bool = false,
        project: (MergedItem) -> MergedItem = { $0 }
    ) -> PagePresentation {
        page.presentation(
            servers: servers ?? self.servers, destination: nil, down: down, display: Self.display,
            hideSpoilers: hideSpoilers, saved: here, project: project)
    }
}

@MainActor @Suite struct KeptPagesTests {
    /// Online too, the page has everything in its first frame; nothing on it that needs an answer is offered before one.
    @Test func aPageOpenedBeforeIsWholeFromTheFirstFrame() async throws {
        let shelf = try Shelf()
        try await shelf.openedBefore()
        let page = shelf.page(Shelf.tile())
        #expect(!page.loaded && page.item == Shelf.full())
        let first = shelf.values(page, down: [])
        #expect(first.isWhole && first.cast.map(\.title) == ["Ines Varga"])
        #expect(first.facts.map(\.label) == ["Director", "Audio", "Subtitles"])
        #expect(page.copies(names: [:]).isEmpty && page.answeringServers.isEmpty && page.failed.isEmpty)
        #expect(first.sources.count == 1 && first.infoCopies.isEmpty)
        // The same answer changes nothing of it: it only says now that there are no scene thumbnails.
        try shelf.answer()
        await page.load(servers: shelf.servers, down: [])
        let then = shelf.values(page, down: [])
        var answered = page.item
        answered.previews = nil
        #expect(page.loaded && page.item.previews != nil && answered == Shelf.full() && then.canPlay)
        #expect(
            (then.cast, then.metadata, then.facts, then.backdrop) == (
                first.cast, first.metadata, first.facts, first.backdrop
            ))
    }

    @Test func aFilmReadsWithNoServerAndDoesNotPlay() async throws {
        let shelf = try Shelf()
        try await shelf.openedBefore()
        let asked = shelf.transport.requests.count
        let page = await shelf.open(Shelf.tile(), down: Shelf.down)
        let values = shelf.values(page)
        #expect(page.loaded && page.failed == Shelf.down && page.answeringServers.isEmpty)
        #expect(values.item.overview == "The harbour keeps its secrets." && values.cast.count == 1)
        #expect(values.facts.map(\.value) == ["Mara Ilves", "English", "French"])
        #expect(!values.canPlay && values.downNote == "Can’t reach Bristol")
        // Its copy is listed as one that can't play, and its pictures are looked for on the disk by the names they had.
        #expect(values.sources.map(\.disabled) == [true, true])
        #expect(values.backdrop?.url == shelf.values(page, down: []).backdrop?.url && values.logo != nil)
        #expect(shelf.transport.requests.count == asked)
        // Asked again once that server is back, not for another one.
        #expect(page.asksAgain(away: Shelf.down, now: []) && !page.asksAgain(away: ["leeds"], now: []))
    }

    @Test func aShowListsEveryEpisodeAndStartsNone() async throws {
        let shelf = try Shelf()
        try await shelf.openedBefore()
        let page = await shelf.open(Shelf.tile(true), down: Shelf.down)
        #expect(page.episodes.count == 8 && PageRules.seasons(page.episodes) == [1, 2] && !page.episodesFailed)
        let values = shelf.values(page)
        #expect(values.season == 1 && values.episodes.count == 4 && values.episodes.allSatisfy(\.dimmed))
        #expect(values.episodes[1].accessibilityLabel.hasSuffix("Server Unavailable"))
        #expect(!values.canPlay && values.downNote == "Can’t reach Bristol")
        // It stands where the show was left.
        #expect(values.resumeItem?.representative.id == "s1e2" && values.scrollID == page.next?.id)
        // Play's own way to the next episode finds none to start.
        #expect(
            await PageBuilder.nextEpisode(
                of: page.merged, servers: shelf.servers, down: Shelf.down, saved: shelf.forPlay) == NextEpisode.none)
    }

    /// On the page's button, from the hold menu and for Siri, which go by the downloads alone.
    @Test func playAimsAtTheNextEpisodeThatIsHere() async throws {
        let shelf = try Shelf()
        try await shelf.openedBefore()
        for episode in Shelf.episodes where ["s1e1", "s1e4", "s2e2"].contains(episode.id) {
            try shelf.download(episode)
        }
        let page = await shelf.open(Shelf.tile(true), down: Shelf.down)
        #expect(page.episodes.count == 8 && page.next?.representative.id == "s1e4")
        let values = shelf.values(page, hideSpoilers: true)
        #expect(values.canPlay && values.downNote == nil && values.resumeItem?.representative.id == "s1e4")
        #expect(values.episodes.map(\.dimmed) == [false, true, true, false])
        // Spoilers go by where the show was left, as with the server there.
        #expect(values.episodes.map(\.row.hidden) == [false, false, true, true])
        let next = await PageBuilder.nextEpisode(
            of: page.merged, servers: shelf.servers, down: Shelf.down, saved: shelf.forPlay)
        #expect(next.episode?.representative.id == "s1e4")
        // On another device a download is no help.
        #expect(PageRules.playable(page.episodes, away: Shelf.down, saved: []).isEmpty)
        // With the server there, the next one is the next one.
        try shelf.answer()
        await page.load(servers: shelf.servers, down: [], force: true)
        #expect(
            page.next?.representative.id == "s1e2" && !shelf.values(page, down: []).episodes.contains(where: \.dimmed))
    }

    /// With an episode here, Play goes on without a server that says nothing. One that answers and is only slow with
    /// its list, or with all but who it is, is waited for: it knows of a later one.
    @Test(arguments: [false, true]) func aDownloadWaitsForAServerThatIsOnlySlow(isWaking: Bool) async throws {
        let shelf = try Shelf()
        try shelf.download(Shelf.episodes[0])
        try shelf.answer()
        let info = PublicSystemInfo(id: "bristol", serverName: "Bristol", version: "12")
        shelf.answers.value["/System/Info/Public"] = (200, try JSONEncoder().encode(info))
        shelf.gate.hold {
            $0.url?.path.hasSuffix("/Episodes") == true || isWaking && $0.url?.path.hasSuffix("/Public") != true
        }
        let asking = Task {
            await Waits.$pace.withValue(0.25) {
                await PageBuilder.nextEpisode(
                    of: Shelf.tile(true), servers: shelf.servers, down: [], saved: shelf.forPlay)
            }
        }
        await shelf.gate.untilHeld()
        try await Task.sleep(for: PageBuilder.showPatience * 0.3)
        shelf.gate.open()
        #expect(await asking.value.episode?.representative.id == "s1e2")
    }

    /// One of a show's two servers is away: what only that one has is there to read, and the other's leads and plays.
    @Test func aServerAwayAddsWhatOnlyItHas() async throws {
        let shelf = try Shelf()
        try shelf.answer(episodes: Shelf.episodes.filter { $0.parentIndexNumber == 1 })
        let servers = [SignedInServer(id: "york", name: "York", client: shelf.servers[0].client)] + shelf.servers
        await shelf.pages.keep(Shelf.full(true), server: "york", user: "alex")
        await shelf.pages.keep(Shelf.episodes, of: "show", server: "york", user: "alex")
        let tile = Shelf.tile(true)
        let page = shelf.page(
            MergedItem(id: tile.id, copies: [ItemCopy(serverID: "york", item: tile.representative)] + tile.copies))
        await page.load(servers: servers, down: ["york"])
        #expect(
            page.answeringServers == ["bristol"] && page.episodes.count == 8
                && page.merged.copies.map(\.serverID) == ["bristol", "york"])
        #expect(
            page.episodes[0].copies.map(\.serverID) == ["bristol", "york"]
                && page.episodes[4].copies.map(\.serverID) == ["york"])
        let first = shelf.values(page, servers: servers, down: ["york"])
        #expect(
            first.canPlay && first.resumeItem?.representative.id == "s1e2" && !first.episodes.contains(where: \.dimmed))
        // A mark made now waits for York as well.
        #expect(first.seasonMark?.episodes.allSatisfy { $0.copies.count == 2 } == true)
        page.season = 2
        let second = shelf.values(page, servers: servers, down: ["york"])
        #expect(second.episodes.count == 4 && second.episodes.allSatisfy { $0.dimmed } && second.canPlay)
    }

    /// Watched, position and favourite: the tile's, a download's own and what was changed here since, never the old ones.
    @Test func whatWasKeptKeepsNoMarksOfItsOwn() async throws {
        let shelf = try Shelf()
        try await shelf.openedBefore()
        #expect(shelf.page(Shelf.tile(played: true)).item.userData?.played == true)
        var watched = Shelf.episodes[1]
        watched.userData = UserData(played: true)
        try shelf.download(watched)
        let page = await shelf.open(Shelf.tile(true), down: Shelf.down)
        #expect(page.episodes.first { $0.representative.id == "s1e2" }?.isPlayed == true && page.episodes.count == 8)
        let values = shelf.values(page) { item in
            item.representative.id == "s1e3" ? item.updatingUserData { $0.played = true } : item
        }
        #expect(values.episodes.map { $0.merged.isPlayed } == [true, true, true, false])
        #expect(values.scrollID == page.episodes.first { $0.representative.id == "s1e2" }?.id)
    }

    @Test func aShowsEpisodesAreThereWhileItsServerIsAsked() async throws {
        let shelf = try Shelf()
        try await shelf.openedBefore()
        try shelf.answer(
            episodes: Shelf.episodes.map { episode in
                var episode = episode
                episode.userData = UserData(played: episode.parentIndexNumber == 1)
                return episode
            })
        shelf.gate.hold { _ in true }
        let page = shelf.page(Shelf.tile(true))
        let load = Task { await page.load(servers: shelf.servers, down: []) }
        await waitUntil { !page.episodes.isEmpty }
        #expect(!page.loaded && !page.episodesFailed && page.answeringServers.isEmpty && page.season == 1)
        #expect(shelf.values(page, down: []).seasons == [1, 2] && page.next?.representative.id == "s1e2")
        shelf.gate.open()
        await load.value
        // Season 1 was watched to its end elsewhere: the page goes along to the season Play goes on with.
        #expect(page.loaded && page.next?.representative.id == "s2e1" && page.season == 2)
    }

    /// "Season 1 in Downloads", and a show's Downloaded: said once a server has listed the episodes and each is here.
    /// The menu ticked a season before any had answered, and with none to ask one episode was the whole of it.
    @Test func aSeasonIsHereOnceAServerSaysWhatIsInIt() async throws {
        func holds(_ page: TitlePageModel, _ shelf: Shelf) -> Bool {
            page.holdsAll(page.episodes.filter { $0.representative.parentIndexNumber == 1 }, in: shelf.here)
        }
        let shelf = try Shelf()
        try shelf.download(Shelf.episodes[0])
        // Never opened before, and no server: the page has the one that is here.
        let alone = await shelf.open(Shelf.tile(true), down: Shelf.down)
        #expect(alone.episodes.count == 1 && !holds(alone, shelf))
        // Bristol knows the show, and its list of episodes fails.
        try shelf.answer(episodes: nil)
        let failed = await shelf.open(Shelf.tile(true))
        #expect(failed.episodes.count == 1 && failed.answeringServers == Shelf.down && !holds(failed, shelf))

        try await shelf.openedBefore()
        try shelf.answer()
        let one = await shelf.open(Shelf.tile(true))
        #expect(one.episodes.count == 8 && !holds(one, shelf))
        for episode in Shelf.episodes[1...3] { try shelf.download(episode) }
        #expect(holds(one, shelf) && !one.holdsAll(one.episodes, in: shelf.here) && !one.holdsAll([], in: shelf.here))
        // Opened again, not answered yet.
        shelf.gate.hold { _ in true }
        let page = shelf.page(Shelf.tile(true))
        let load = Task { await page.load(servers: shelf.servers, down: []) }
        await waitUntil { !page.episodes.isEmpty }
        #expect(!holds(page, shelf))
        shelf.gate.open()
        await load.value
        #expect(holds(page, shelf))
    }

    /// Leeds lists its one season. Bristol, the only one with a second, answers for the show and its list fails: the
    /// one episode of it here isn't all of it, nor is the show.
    @Test func aSeasonItsOnlyServerNeverListedIsNotHere() async throws {
        let shelf = try Shelf()
        for episode in Shelf.episodes[...4] { try shelf.download(episode) }
        try shelf.answer(episodes: Array(Shelf.episodes[...3]))
        let theirs = shelf.answers.value
        try shelf.answer(episodes: nil)
        let leeds = SignedInServer(
            id: "leeds", name: "Leeds",
            client: JellyfinClient(
                baseURL: URL(string: "https://leeds.example.com")!,
                identity: ClientIdentity(deviceID: "phone", deviceName: "iPhone"), token: "token", userID: "alex",
                transport: FakeTransport { theirs[$0.url!.path] ?? (404, Data()) }))
        let show = Shelf.tile(true)
        let page = shelf.page(
            MergedItem(id: show.id, copies: show.copies + [ItemCopy(serverID: "leeds", item: show.representative)]))
        await page.load(servers: shelf.servers + [leeds], down: [])
        let seasons = Dictionary(grouping: page.episodes) { $0.representative.parentIndexNumber }
        #expect(page.answeringServers == ["bristol", "leeds"] && !page.episodesFailed)
        #expect(seasons[1]?.count == 4 && seasons[2]?.count == 1)
        #expect(page.holdsAll(seasons[1] ?? [], in: shelf.here) && !page.holdsAll(seasons[2] ?? [], in: shelf.here))
        #expect(!page.holdsAll(page.episodes, in: shelf.here))
    }

    /// Picked by hand before the answer, a season stays.
    @Test func aSeasonPickedBeforeTheAnswerStays() async throws {
        let shelf = try Shelf()
        try await shelf.openedBefore()
        try shelf.answer()
        shelf.gate.hold { _ in true }
        let page = shelf.page(Shelf.tile(true))
        let load = Task { await page.load(servers: shelf.servers, down: []) }
        await waitUntil { !page.episodes.isEmpty }
        page.season = 2
        shelf.gate.open()
        await load.value
        #expect(page.loaded && page.season == 2)
    }

    /// What was kept is a first frame, not an answer: a server that gives no episodes is believed, and one whose
    /// episodes fail says so, with Try Again.
    @Test func aServerThatAnswersIsBelieved() async throws {
        let shelf = try Shelf()
        try await shelf.openedBefore()
        try shelf.answer(episodes: nil)
        let failed = await shelf.open(Shelf.tile(true))
        #expect(
            failed.loaded && failed.episodes.isEmpty && failed.episodesFailed && failed.answeringServers == ["bristol"])
        try shelf.answer(episodes: [])
        let empty = await shelf.open(Shelf.tile(true))
        #expect(
            empty.episodes.isEmpty && !empty.episodesFailed
                && shelf.values(empty, down: []).emptyNote == "No episodes yet")
    }

    /// It didn't answer and nothing says yet that it is away: Play is off all the same.
    @Test func aServerThatGaveNoAnswerStartsNothing() async throws {
        let shelf = try Shelf()
        try await shelf.openedBefore()
        for show in [false, true] {
            let page = await shelf.open(Shelf.tile(show))
            let values = shelf.values(page, down: [])
            #expect(
                page.failed == Shelf.down && values.isWhole && !values.canPlay
                    && values.downNote == "Couldn’t load this title")
            #expect(values.episodes.allSatisfy { $0.dimmed })
        }
    }

    /// Back in the app the first question is often lost, before the network is up, and nothing says its server is away:
    /// Play went off, and the page said it couldn't load. What it had stays, and is still to be asked for.
    @Test(arguments: [false, true]) func aLostQuestionLeavesAnOpenPageAsItWas(show: Bool) async throws {
        let shelf = try Shelf()
        try shelf.answer()
        let page = await shelf.open(Shelf.tile(show))
        try #require(page.isFresh && shelf.values(page, down: []).canPlay)
        // Nothing answers, then for the show all but its episodes.
        for episodesAlone in show ? [false, true] : [false] {
            page.expire()
            if episodesAlone { try shelf.answer(episodes: nil) } else { shelf.answers.value = [:] }
            await page.load(servers: shelf.servers, down: [])
            let values = shelf.values(page, down: [])
            #expect(values.canPlay && values.downNote == nil && page.episodes.count == (show ? 8 : 0))
            #expect(!page.isFresh && page.missed == Shelf.down && page.failed.isEmpty && !page.episodesFailed)
            #expect(page.asksAgain(away: Shelf.down, now: []))
        }
        // Lost once more, now that its server has said it is there, the page says so.
        shelf.answers.value = [:]
        await page.load(servers: shelf.servers, down: [], force: true)
        #expect(page.failed == Shelf.down && shelf.values(page, down: []).downNote == "Couldn’t load this title")
        try shelf.answer()
        await page.load(servers: shelf.servers, down: [])
        #expect(page.isFresh && page.missed.isEmpty && shelf.values(page, down: []).canPlay)
        page.expire()
        await page.load(servers: shelf.servers, down: Shelf.down)
        #expect(page.failed == Shelf.down && !shelf.values(page).canPlay)
    }

    /// Taken off the server, or out of this person's sight: its page goes too. A proxy says 404 to everything while the
    /// server behind it is off, and that is no answer.
    @Test(arguments: [true, false]) func aTitleItsServerNoLongerHasIsForgotten(fromTheServer: Bool) async throws {
        let shelf = try Shelf()
        try await shelf.openedBefore()
        shelf.answers.value = [
            "/System/Info/Public": fromTheServer
                ? (
                    200,
                    try JSONEncoder().encode(PublicSystemInfo(id: "bristol", serverName: "Bristol", version: "10.11.0"))
                ) : (404, Data())
        ]
        for show in [false, true] {
            let page = await shelf.open(Shelf.tile(show))
            #expect(
                (page.item == Shelf.tile(show).representative) == fromTheServer
                    && page.episodes.isEmpty == (fromTheServer || !show))
        }
        #expect((shelf.pages.item("film", server: "bristol", user: "alex") == nil) == fromTheServer)
        #expect((shelf.pages.episodes(of: "show", server: "bristol", user: "alex") == nil) == fromTheServer)
    }

    @Test func somebodyElseSeesNothingOfIt() async throws {
        let shelf = try Shelf()
        try await shelf.openedBefore()
        shelf.person = "sam"
        #expect(shelf.page(Shelf.tile()).item == Shelf.tile().representative)
        #expect(await shelf.open(Shelf.tile(true), down: Shelf.down).episodes.isEmpty)
        // An answer that was on its way to the last person isn't kept for this one, nor for them.
        await shelf.pages.removeAll()
        try shelf.answer()
        _ = await shelf.open(Shelf.tile())
        // One they asked for themselves is, and would be there after it.
        await shelf.page(Shelf.tile(true)).load(servers: shelf.servers(user: "sam"), down: [])
        await waitUntil { shelf.pages.item("show", server: "bristol", user: "sam") != nil }
        #expect(
            shelf.pages.item("film", server: "bristol", user: "alex") == nil
                && shelf.pages.item("film", server: "bristol", user: "sam") == nil)
    }

    /// Signed out while a page was being written: it had been there for good, with nobody left to take it away.
    @Test func aPageWrittenAsSomebodySignsOutGoesToo() async throws {
        let shelf = try Shelf()
        var asked = 0
        let saved = SavedTitles(
            store: shelf.store, downloads: { [] }, pages: shelf.pages,
            person: { _ in
                asked += 1
                return asked == 1 ? "alex" : nil
            })
        saved.keep([(serverID: "bristol", item: Shelf.full())], episodes: [:], servers: shelf.servers)
        await waitUntil { asked == 2 }
        await waitUntil { shelf.pages.item("film", server: "bristol", user: "alex") == nil }
    }

    /// A list can lead to a title never opened: what its tile knows, why it doesn't play, and nothing still turning.
    @Test func aTitleNeverOpenedShowsWhatItsTileKnows() async throws {
        let shelf = try Shelf()
        for show in [false, true] {
            let page = await shelf.open(Shelf.tile(show), down: Shelf.down)
            let values = shelf.values(page)
            #expect(page.loaded && !page.loading && page.item == Shelf.tile(show).representative)
            #expect(values.downNote == "Can’t reach Bristol" && !values.canPlay && values.isWhole)
            #expect(values.seasons.isEmpty && values.emptyNote == nil && !page.episodesFailed && values.backdrop != nil)
        }
    }

    /// Home knows a show's episode under way before its page's old marks do.
    @Test func homesEpisodeUnderWayComesBeforeAnOldPagesNext() async throws {
        let shelf = try Shelf()
        try await shelf.openedBefore()
        var item = Shelf.episodes[4]
        item.userData = UserData(playbackPositionTicks: 20 * 600_000_000)
        let begun = MergedItem(serverID: "bristol", item: item)
        let home = HomeSnapshot(
            hero: [], continueWatching: [begun], nextUp: [], recentMovies: [], recentShows: [], savedAt: .now)
        let page = TitlePageModel(Shelf.tile(true), home: home, saved: shelf.saved)
        try shelf.answer()
        shelf.gate.hold { _ in true }
        let load = Task { await page.load(servers: shelf.servers, down: []) }
        await waitUntil { !page.episodes.isEmpty }
        #expect(page.next?.representative.id == "s2e1" && page.season == 2)
        #expect(shelf.values(page, down: []).mainAccessibilityLabel == "Resume S2, E1, 30 min left")
        shelf.gate.open()
        await load.value
    }

    /// The same once nobody answered, and by when each was played: the page went back to where its last visit had left it.
    /// A half-watched episode left before the last one finished doesn't hold Play back, as with the server there.
    @Test(arguments: [true, false]) func homesEpisodeCountsByWhenItWasPlayed(later: Bool) async throws {
        let shelf = try Shelf()
        func day(_ number: Double) -> Date { Date(timeIntervalSince1970: 1_796_083_200 + number * 86_400) }
        var episodes = Shelf.episodes
        episodes[1].userData = UserData(playbackPositionTicks: 10 * 600_000_000, lastPlayedDate: day(1))
        episodes[3].userData = UserData(played: true, lastPlayedDate: day(2))
        await shelf.pages.keep(Shelf.full(true), server: "bristol", user: "alex")
        await shelf.pages.keep(episodes, of: "show", server: "bristol", user: "alex")
        var item = episodes[1]
        if later { item.userData = UserData(playbackPositionTicks: 20 * 600_000_000, lastPlayedDate: day(3)) }
        let home = HomeSnapshot(
            hero: [], continueWatching: [MergedItem(serverID: "bristol", item: item)], nextUp: [], recentMovies: [],
            recentShows: [], savedAt: day(4))
        let page = TitlePageModel(Shelf.tile(true), home: home, saved: shelf.saved)
        try shelf.answer()
        shelf.gate.hold { _ in true }
        let load = Task { await page.load(servers: shelf.servers, down: []) }
        await waitUntil { !page.episodes.isEmpty }
        let label = later ? "Resume S1, E2, 30 min left" : "Play S2, E1"
        #expect(shelf.values(page, down: []).mainAccessibilityLabel == label)
        shelf.answers.value = [:]
        shelf.gate.open()
        await load.value
        #expect(page.loaded && page.answeringServers.isEmpty)
        #expect(shelf.values(page).mainAccessibilityLabel == label && page.season == (later ? 1 : 2))
    }

    /// Watched on from Home or on a TV, its page not opened since: with no server the show stands where it was left then.
    /// Home asks each time the app opens and after every play.
    @Test func whatMovesInContinueWatchingMovesItsKeptPage() async throws {
        let shelf = try Shelf()
        try await shelf.openedBefore()
        let watching = Locked([Shelf.episodes[1], Shelf.tile().representative])
        func openedHome() async -> HomeModel {
            let home = HomeModel(
                cache: HomeCache(file: shelf.folder.appending(path: "home.json")),
                fetch: { _ in
                    var part = HomeSnapshotBuilder.ServerHome()
                    part.nextUp = watching.value
                    return [.init(serverID: "bristol", outcome: .home(part))]
                })
            home.titlePages.saved = shelf.saved
            await home.replaceServers(shelf.servers)
            await home.refresh()
            return home
        }
        let home = await openedHome()
        let watched = Shelf.episodes.map { episode in
            var episode = episode
            episode.userData = UserData(played: episode.parentIndexNumber == 1)
            return episode
        }
        var film = Shelf.full()
        film.userData = UserData(played: true, lastPlayedDate: Date(timeIntervalSince1970: 1_796_083_200))
        try shelf.answer(film: film, episodes: watched)
        var next = watched[4]
        let dates = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        next.dateCreated = try dates.parse("2026-12-24T18:30:11.002Z")
        watching.value = [next]
        await home.refresh()
        await waitUntil { shelf.pages.item("film", server: "bristol", user: "alex")?.userData == film.userData }
        await waitUntil { shelf.pages.episodes(of: "show", server: "bristol", user: "alex") == watched }
        // Nothing moved since: nothing more is asked, nor by the app opened again. A title never opened isn't asked about.
        let asked = shelf.transport.requests.count
        await home.refresh()
        let opened = await openedHome()
        watching.value.append(BaseItem(id: "other", name: "Night Ferry", serverID: "bristol", type: .movie))
        await opened.refresh()
        try await Task.sleep(for: .milliseconds(200))
        #expect(shelf.transport.requests.count == asked)
        // Marked here, a film nobody is watching moves nothing there.
        try shelf.answer(episodes: watched)
        shelf.answers.value["/UserPlayedItems/film"] = (204, Data())
        #expect(await home.markWatched(Shelf.tile(played: true), false))
        await waitUntil { shelf.pages.item("film", server: "bristol", user: "alex")?.userData?.played == false }
        shelf.answers.value = [:]
        let page = await shelf.open(Shelf.tile(true), down: Shelf.down)
        #expect(page.season == 2 && page.next?.representative.id == "s2e1")
        #expect(PageRules.shownEpisodes(page.episodes, season: 1).allSatisfy { $0.isPlayed })
    }

    /// Begun on the TV before the page here has heard of it: the page waits for the answer, as one never opened does,
    /// and Play says what Home says.
    @Test func anEpisodeOnlyHomeHasIsWaitedFor() async throws {
        let shelf = try Shelf()
        try await shelf.openedBefore()
        var item = BaseItem(id: "s2e5", name: "Low Water", serverID: "bristol", type: .episode)
        (item.seriesID, item.parentIndexNumber, item.indexNumber) = ("show", 2, 5)
        item.userData = UserData(playbackPositionTicks: 20 * 600_000_000, lastPlayedDate: .now)
        let home = HomeSnapshot(
            hero: [], continueWatching: [MergedItem(serverID: "bristol", item: item)], nextUp: [], recentMovies: [],
            recentShows: [], savedAt: .now)
        let page = TitlePageModel(Shelf.tile(true), home: home, saved: shelf.saved)
        try shelf.answer(episodes: Shelf.episodes + [item])
        shelf.gate.hold { _ in true }
        let load = Task { await page.load(servers: shelf.servers, down: []) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(page.episodes.isEmpty && page.next?.representative.id == "s2e5")
        shelf.gate.open()
        await load.value
        #expect(page.episodes.count == 9 && page.next?.representative.id == "s2e5" && page.season == 2)
    }

    /// Where a season's row stands on a page drawn from what was kept: the episode that opened the page may join it with
    /// the answer, which can also aim Play elsewhere. After that it goes along with Play, as one is watched.
    @Test func theRowStaysAtTheEpisodeThatOpenedThePage() {
        func stand(_ opened: String?, _ next: String?, _ answered: Bool) -> EpisodeStand {
            EpisodeStand(opened: opened, next: next, answered: answered)
        }
        #expect(stand("e3", "e2", false).start == "e3" && stand(nil, "e2", false).start == "e2")
        #expect(stand(nil, "e2", false).moves(to: stand("e9", "e5", true)) == "e9")
        #expect(stand("e3", "e2", false).moves(to: stand("e3", "e5", true)) == nil)
        #expect(stand("e3", "e5", true).moves(to: stand("e3", "e6", true)) == "e6")
        #expect(stand(nil, "e2", false).moves(to: stand(nil, "e5", true)) == "e5")
        #expect(stand(nil, "e2", false).moves(to: stand(nil, "e2", true)) == nil)
    }

    /// A list can be older than the page, and the page than the list: the later play counts, with the tile's heart.
    @Test(arguments: [true, false]) func aFilmStandsWhereItWasPlayedLast(keptIsLater: Bool) async throws {
        let shelf = try Shelf()
        func state(_ minutes: Int64, _ day: Double, heart: Bool) -> UserData {
            UserData(
                playbackPositionTicks: minutes * 600_000_000, isFavorite: heart,
                lastPlayedDate: Date(timeIntervalSince1970: 1_796_083_200 + day * 86_400))
        }
        var film = Shelf.full()
        film.userData = state(40, keptIsLater ? 3 : 1, heart: false)
        await shelf.pages.keep(film, server: "bristol", user: "alex")
        let tile = Shelf.tile().updatingUserData { $0 = state(10, 2, heart: true) }
        let page = await shelf.open(tile, down: Shelf.down)
        let minutes: Int64 = keptIsLater ? 40 : 10
        #expect(page.merged.resumeTicks == minutes * 600_000_000)
        #expect(page.merged.isFavorite && page.item.userData == page.merged.representative.userData)
    }

    /// Its episodes came and its own request failed: they play, as they did, and the title is asked for again.
    @Test func aShowWhoseEpisodesCamePlays() async throws {
        let shelf = try Shelf()
        try shelf.answer()
        shelf.answers.value["/Items/show"] = (500, Data())
        let page = await shelf.open(Shelf.tile(true))
        let values = shelf.values(page, down: [])
        #expect(page.failed == Shelf.down && !page.isFresh)
        #expect(values.canPlay && values.downNote == nil && values.resumeItem?.representative.id == "s1e2")
        #expect(!values.episodes.contains { $0.dimmed })
        // The season menu's download goes by it as well.
        #expect(page.answeringServers == Shelf.down)
    }

    /// A show marked with no server, and one episode of it before or after: the later word on each, after a relaunch too.
    @Test func aShowMarkedWithNoServerIsWatchedAfterARelaunch() async throws {
        let shelf = try Shelf()
        try await shelf.openedBefore()
        let page = await shelf.open(Shelf.tile(true), down: Shelf.down)
        func opened() -> TitleStateLog {
            let log = TitleStateLog(folder: shelf.folder)
            log.replaceServers(shelf.servers)
            return log
        }
        let log = opened()
        /// Which are watched, now and in the app opened again.
        func watched() -> [Set<String>] {
            [log, opened()].map { log in
                Set(page.episodes.map(log.shown).filter(\.isPlayed).map(\.representative.id))
            }
        }
        let all = Set(Shelf.episodes.map(\.id))
        let third = page.episodes[2]
        await log.change(page.merged, .played(true), away: Shelf.down)
        #expect(watched() == [all, all])
        await log.change(third, .played(false), away: Shelf.down)
        #expect(watched() == [all.subtracting(["s1e3"]), all.subtracting(["s1e3"])])
        await log.change(page.merged, .played(true), away: Shelf.down)
        #expect(watched() == [all, all])
        await log.change(page.merged, .played(false), away: Shelf.down)
        #expect(watched() == [[], []])
    }

    /// Set up anew, a server has another ID at the address it had, and two homes can each have one at the same: the entry
    /// that is away held back the other's pictures.
    @Test func aServerThatAnswersKeepsItsPictures() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        func server(_ id: String, _ address: String) -> SignedInServer {
            SignedInServer(
                id: id, name: id.capitalized,
                client: JellyfinClient(
                    baseURL: URL(string: address)!, identity: ClientIdentity(deviceID: "phone", deviceName: "iPhone"),
                    token: "token", userID: "alex", transport: FakeTransport { _ in (404, Data()) }))
        }
        let outcomes: [String: HomeSnapshotBuilder.Outcome] = ["bristol": .home(.init()), "cardiff": .needsSignIn]
        let home = HomeModel(
            cache: HomeCache(file: folder.appending(path: "home.json")),
            fetch: { asked in asked.map { .init(serverID: $0.id, outcome: outcomes[$0.id] ?? .unreachable) } })
        await home.replaceServers([
            server("leeds", "http://192.168.1.20:8096"), server("bristol", "http://192.168.1.20:8096"),
            server("york", "https://york.example.com"), server("cardiff", "https://cardiff.example.com"),
        ])
        await home.refresh()
        #expect(home.health.down == ["leeds", "york"] && home.signedOutIDs == ["cardiff"])
        #expect(home.awayAddresses == [URL(string: "https://york.example.com")!])
    }

    /// A row that can't start has no Play in its menu either; what is kept about the title stays.
    @Test func theHoldMenuOfATitleAwayHasNoPlay() {
        let episode = MergedItem(serverID: "bristol", item: Shelf.episodes[1])
        let entries = TouchItemMenu.entries(for: episode, place: .tile, facts: .init(away: true)).joined()
        #expect(!entries.contains(.play) && entries.contains(.markWatched) && entries.contains(.addFavorite))
        #expect(TouchItemMenu.entries(for: episode, place: .tile).joined().contains(.play))
        #expect(
            !TouchItemMenu.entries(for: Shelf.tile(true), place: .page, facts: .init(away: true)).joined().contains(
                .playFromBeginning))
    }
}

/// Signing out, on either app: `SignedInAccounts`.
@MainActor @Test func signingOutTakesOnlyThatPersonsPages() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = AccountStore(
        file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain()))
    func account(_ server: String, _ user: String) -> Account {
        Account(
            serverID: server, serverName: server.capitalized, baseURL: URL(string: "https://\(server).example.com")!,
            userID: user, userName: user, primaryImageTag: nil)
    }
    for (server, user) in [("bristol", "alex"), ("york", "alex"), ("bristol", "sam")] {
        await store.add(account(server, user), token: "token")
    }
    let defaults = try #require(testDefaults(suiteName: #function))
    let session = SignedInAccounts(
        accounts: store, identity: ClientIdentity(deviceID: "phone", deviceName: "iPhone"),
        transport: FakeTransport { _ in (404, Data()) }, prefs: Preferences(defaults: defaults), discover: nil,
        sleep: { _ in })
    let pages = PageStore(directory: folder.appending(path: "pages"))
    session.pages = pages
    await session.reload()
    // `leeds`: signed out of before these were kept by account, or by hand in the Keychain.
    for (server, user) in [("bristol", "alex"), ("york", "alex"), ("bristol", "sam"), ("leeds", "alex")] {
        await pages.keep(Shelf.full(), server: server, user: user)
    }
    func there() -> [Bool] {
        [("bristol", "alex"), ("york", "alex"), ("bristol", "sam"), ("leeds", "alex")].map {
            pages.item("film", server: $0.0, user: $0.1) != nil
        }
    }
    await session.signOut([account("bristol", "alex")])
    #expect(there() == [false, true, true, true])
    await session.signOut(session.allAccounts)
    #expect(there() == [false, false, false, false] && session.phase == .firstRun)
}
