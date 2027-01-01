import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Synchronization
import Testing

private func pageMovie(resume: Bool = false, server: String = "s1") -> MergedItem {
    var item = BaseItem(id: "movie", name: "The Long Voyage", serverID: server, type: "Movie")
    item.providerIDs = ["Tmdb": "1"]; item.runTimeTicks = 100 * 600_000_000
    item.userData = UserData(playbackPositionTicks: resume ? 58 * 600_000_000 : 0)
    var video = MediaStream(type: "Video", index: 0); video.width = 1920; video.height = 1080
    item.mediaSources = [MediaSource(id: "source", container: "mkv", mediaStreams: [video], size: 9_400_000_000)]
    return MergedItem(id: "tmdb:1", copies: [ItemCopy(serverID: server, item: item)])
}
private func pageEpisode(_ season: Int, _ number: Int, resume: Bool = false, played: Bool = false) -> MergedItem {
    var item = BaseItem(id: "s\(season)e\(number)", name: "Don't Do Anything Rash", serverID: "s1", type: "Episode")
    item.seriesID = "show"; item.seriesName = "Harbour Lights"; item.parentIndexNumber = season; item.indexNumber = number
    item.runTimeTicks = 50 * 600_000_000
    item.userData = UserData(playbackPositionTicks: resume ? 29 * 600_000_000 : 0, played: played)
    return MergedItem(id: item.id, copies: [ItemCopy(serverID: "s1", item: item)])
}
private func pageShow() -> MergedItem {
    let base = BaseItem(id: "show", name: "Harbour Lights", serverID: "s1", type: "Series")
    return MergedItem(id: "show", copies: [ItemCopy(serverID: "s1", item: base)])
}
private func pageServer(_ id: String, user: String = "alex", transport: any HTTPTransport) -> SignedInServer {
    SignedInServer(id: id, name: id == "s1" ? "Bristol" : "Edinburgh", client: JellyfinClient(
        baseURL: URL(string: "https://\(id).example.com")!, identity: ClientIdentity(deviceID: "phone", deviceName: "iPhone"),
        token: "token-\(id)", userID: user, transport: transport))
}

@Suite struct PagePresentationTests {
    @Test func theMainButtonNamesLocalPlaybackTheDestinationAndTheResumePoint() {
        let movie = pageMovie(); let resumed = pageMovie(resume: true)
        #expect(PagePresentation.mainTitle(item: movie, next: nil, destination: nil) == "Play")
        #expect(PagePresentation.mainTitle(item: resumed, next: nil, destination: nil) == "Resume")
        #expect(PagePresentation.mainTitle(item: movie, next: nil, destination: "Living Room") == "Play on Living Room")
        #expect(PagePresentation.mainTitle(item: resumed, next: nil, destination: "Living Room") == "Resume on Living Room")
        let watch = PagePresentation(merged: resumed, copies: [])
        // One layout for movies and shows: the time left trails, with no bare elapsed time.
        #expect(watch.watchLeading == "42 min left" && watch.watchTrailing == "42 min left")
        #expect(watch.touchWatchCaption.parts.isEmpty)
        #expect(watch.mainAccessibilityLabel == "Resume, 42 min left")
        let remote = PagePresentation(merged: resumed, copies: [], destination: "Living Room")
        #expect(remote.mainTitle == "Resume on Living Room")
        #expect(remote.mainActionTitle == "Resume" && remote.destinationName == "Living Room")
        #expect(remote.mainAccessibilityLabel == "Resume on Living Room, 42 min left")
        #expect(PagePresentation(merged: movie, copies: []).mainAccessibilityLabel == "Play")
    }

    /// Files the server couldn't number were nowhere on the page, and unwatched they kept the show from reading as
    /// watched with nothing to say why.
    @Test func episodesWithNoSeasonNumberHaveAnEntryAtTheEnd() {
        func unnumbered(resume: Bool = false) -> MergedItem {
            var item = BaseItem(id: "bonus", name: "Behind the Scenes", serverID: "s1", type: "Episode")
            item.runTimeTicks = 50 * 600_000_000
            item.userData = UserData(playbackPositionTicks: resume ? 29 * 600_000_000 : 0)
            return MergedItem(id: item.id, copies: [ItemCopy(serverID: "s1", item: item)])
        }
        let numbered = [pageEpisode(0, 1), pageEpisode(2, 1), pageEpisode(1, 1)]
        let page = PagePresentation(merged: pageShow(), copies: [], episodes: numbered + [unnumbered()])
        #expect(page.seasons.map(EpisodesPresentation.seasonLabel) == ["Season 1", "Season 2", "Specials", "Unknown Season"])
        #expect(page.season == 1 && page.metadata.length == "2 Seasons", "it isn't a season to count")
        let picked = PagePresentation(merged: pageShow(), copies: [], episodes: numbered + [unnumbered()], season: page.seasons.last)
        #expect(picked.episodes.map(\.id) == ["bonus"])
        // Part way through one, the page opens where it is.
        let resumed = PagePresentation(merged: pageShow(), copies: [], episodes: numbered + [unnumbered(resume: true)])
        #expect(resumed.season == page.seasons.last && resumed.episodes.map(\.id) == ["bonus"])
        #expect(PagePresentation(merged: pageShow(), copies: [], episodes: [unnumbered()]).episodes.map(\.id) == ["bonus"])
    }

    @Test func theShowsMainButtonResumesItsEpisodeOrStartsAtTheFirstSeason() {
        let show = pageShow(); let episode = pageEpisode(4, 7, resume: true)
        let resumable = PagePresentation(merged: show, copies: [], episodes: [pageEpisode(0, 1), pageEpisode(1, 1), episode])
        #expect(resumable.mainTitle == "Resume S4, E7" && resumable.season == 4)
        #expect(resumable.watchBar?.timeLeft == "21 min left")
        #expect(resumable.watchBar?.label == "Don't Do Anything Rash")
        #expect(resumable.watchLeading == "Don't Do Anything Rash" && resumable.watchTrailing == "21 min left")
        #expect(resumable.touchWatchCaption.text == "S4, E7, Don't Do Anything Rash")
        #expect(resumable.touchWatchCaption.leading == "S4, E7")
        #expect(resumable.touchWatchCaption.trailing == "Don't Do Anything Rash")
        #expect(resumable.mainAccessibilityLabel == "Resume S4, E7, 21 min left")
        let start = PagePresentation(merged: show, copies: [], episodes: [pageEpisode(0, 1), pageEpisode(1, 1), pageEpisode(1, 2)])
        #expect(start.mainTitle == "Play S1, E1" && start.seasons == [1, 0])
        // Not begun, the phone's Play says only Play: the line under it still names the episode.
        #expect(start.touchWatchCaption.text == "S1, E1, Don't Do Anything Rash" && start.watchBar == nil)
        // Specials are listed but not counted, as Library counts seasons.
        #expect(start.metadata.line.parts.contains("1 Season"))
        #expect(PageRules.regularEpisodes([pageEpisode(0, 1), pageEpisode(1, 1, played: true)]).map(\.id) == ["s1e1"])
        #expect(PagePresentation.mainTitle(item: show, next: episode, destination: "Living Room") == "Resume S4, E7 on Living Room")
        let remote = PagePresentation(merged: show, copies: [], episodes: [episode], destination: "Living Room")
        #expect(remote.mainActionTitle == "Resume" && remote.destinationName == "Living Room")
        #expect(remote.mainAccessibilityLabel == "Resume S4, E7 on Living Room, 21 min left")
        let fresh = PagePresentation(merged: show, copies: [], episodes: [pageEpisode(1, 1)], destination: "Living Room")
        #expect(fresh.mainActionTitle == "Play")
    }

    @Test func thePhonesPlaySaysOnlyPlayOrResume() {
        #expect(PagePresentation(merged: pageMovie(), copies: []).playLabel == "Play")
        #expect(PagePresentation(merged: pageMovie(resume: true), copies: []).playLabel == "Resume")
        #expect(PagePresentation(merged: pageMovie(resume: true), copies: [], destination: "Living Room").playLabel == "Resume")
        let show = pageShow()
        #expect(PagePresentation(merged: show, copies: []).playLabel == "Play")
        #expect(PagePresentation(merged: show, copies: [], episodes: [pageEpisode(4, 7)]).playLabel == "Play")
        let resumed = PagePresentation(merged: show, copies: [], episodes: [pageEpisode(4, 7, resume: true)])
        #expect(resumed.playLabel == "Resume" && resumed.mainAccessibilityLabel == "Resume S4, E7, 21 min left")
        #expect(PagePresentation(merged: show, copies: [], episodes: [pageEpisode(4, 7, resume: true)], destination: "Living Room").playLabel
            == "Resume")
    }

    @Test func sourceRowsStartWithAutomaticAndDimOnlyTheUnreachableServer() throws {
        let movie = pageMovie()
        let copies = PageRules.copies([("s1", movie.representative), ("s2", movie.representative)], names: ["s1": "Bristol", "s2": "Edinburgh"])
        let values = PagePresentation(merged: movie, copies: copies, down: ["s2"])
        #expect(values.sources.map(\.title) == ["Automatic", "1080p", "1080p"])
        #expect(values.sources.map(\.selected) == [true, false, false])
        #expect(values.sources.map(\.disabled) == [false, false, true])
        #expect(values.sources[0].detail == "Best for This iPhone")
        #expect(PagePresentation(merged: movie, copies: copies, idiom: .pad).sources[0].detail == "Best for This iPad")
        #expect(values.sources[1].detail == "Bristol, 9.4 GB")
        var video = MediaStream(type: "Video", index: 0); video.width = 3840; video.videoRangeType = "DOVI"
        let vision = PlayableCopy(serverID: "s2", serverName: "Edinburgh", itemID: "movie", source: MediaSource(id: "vision", container: "mkv", mediaStreams: [video]))
        let visionRow = PageSourceRow(copy: vision, destination: "This iPhone", selected: nil, down: [])
        #expect(visionRow.title == "4K Dolby Vision" && visionRow.quality == "4K HDR")
        let explicit = PagePresentation(merged: movie, copies: copies, destination: "Living Room", selected: copies[1], down: ["s2"])
        #expect(explicit.sources[0].detail == "Best for Living Room" && explicit.sources[2].selected)
    }

    @Test func bothCopyMenusWarnOnlyForTheMeasuredCopyThatMayBuffer() {
        let movie = pageMovie()
        let copies = PageRules.copies([("s1", movie.representative), ("s2", movie.representative), ("s3", movie.representative)],
            names: ["s1": "Bristol", "s2": "Edinburgh", "s3": "Zürich"])
        let values = PagePresentation(merged: movie, copies: copies, speeds: ["s1": 3_000_000, "s2": 20_000_000])
        #expect(values.sources.map(\.warning) == [nil, "May buffer from here", nil, nil])
        #expect(values.infoCopies.map(\.warning) == ["May buffer from here", nil, nil])
        #expect(values.sources[1].detail == "Bristol, 9.4 GB")
    }

    @Test func aPageWithNoReachableCopyHasOneDownLineAndNoPlay() {
        let movie = pageMovie()
        let server = pageServer("s1", transport: FakeTransport { _ in (200, Data()) })
        let copies = PageRules.copies([("s1", movie.representative)], names: ["s1": "Bristol"])
        let values = PagePresentation(merged: movie, copies: copies, servers: [server], down: ["s1"])
        #expect(values.downNote == "Can’t reach Bristol" && !values.canPlay)
        // No network: the server isn't blamed.
        let offline = PagePresentation(merged: movie, copies: copies, servers: [server], down: ["s1"], online: false)
        #expect(offline.downNote == "You’re offline" && !offline.canPlay)
        // Downloaded, it plays with no server.
        let saved = PagePresentation(merged: movie, copies: copies, servers: [server], down: ["s1"],
            saved: [Download.id(serverID: "s1", itemID: movie.representative.id)], online: false)
        #expect(saved.downNote == nil && saved.canPlay)
    }

    @Test func episodesUseTheSharedSpoilerRuleAndTheFinishedSeasonStaysVisible() {
        let current = pageEpisode(4, 7, resume: true)
        let episodes = [pageEpisode(2, 1, played: true), current, pageEpisode(4, 8)]
        let now = PagePresentation(merged: pageShow(), copies: [], episodes: episodes)
        #expect(now.scrollID == current.id)
        #expect(now.episodes[1].row.hidden && now.episodes[1].synopsis == "Synopsis hidden until you watch E7")
        let finished = PagePresentation(merged: pageShow(), copies: [], episodes: episodes, season: 2)
        #expect(finished.episodes.count == 1 && !finished.episodes[0].row.hidden && finished.episodes[0].row.watched)
        let row = PagePresentation(merged: pageShow(), copies: [], episodes: [pageEpisode(4, 5, played: true), pageEpisode(4, 6, played: true), current, pageEpisode(4, 8)])
        #expect(row.scrollID == current.id && PagePresentation(merged: pageShow(), copies: []).scrollID == nil)
        #expect(PageRules.show(from: current)?.copies[0].item.id == "show")
        #expect(PageRules.show(from: pageMovie()) == nil)
    }

    @Test func aDownServerKeepsItsCopyAndTheCastIsDeduplicatedWithoutChangingOrder() {
        let old = pageMovie()
        let fresh = pageMovie(server: "s2")
        let merged = PageRules.merged(old, found: fresh.copies, down: ["s1"])
        #expect(merged.copies.map(\.serverID) == ["s2", "s1"])
        let people = [Person(id: "a", name: "Alex", type: "Actor"), Person(id: "b", name: "Sam", type: "Actor"), Person(id: "a", name: "Alex", type: "Actor")]
        #expect(PageRules.people(people, serverID: "s1").map(\.title) == ["Alex", "Sam"])
    }

    @Test func theMoreMenuHoldsWhatThePageButtonsDontAndTheRareOnes() {
        let movie = TouchItemMenu.entries(for: pageMovie(), place: .page, facts: TouchItemMenu.Facts(hasTrailer: true))
        #expect(movie == [[.trailer], [.markWatched], [.addFavorite, .addToPlaylist], [.getInfo, .openInJellyfin]])
        let show = TouchItemMenu.entries(for: pageShow(), place: .page, facts: TouchItemMenu.Facts(watchlisted: true, remembersTracks: true, hasWeb: false))
        #expect(show == [[.playFromBeginning], [.markWatched, .rateOnTrakt], [.addFavorite, .removeFromWatchlist, .addToPlaylist],
            [.getInfo, .forgetTracks]])
    }
}

@MainActor @Suite struct TitlePageModelTests {
    @Test func theSharedLookupFindsTheSameTitleOnAnotherServerAndKeepsAccountOrder() async throws {
        let s1 = pageMovie().representative; let s2 = pageMovie(server: "s2").representative
        let servers = [pageServer("s1", transport: FakeTransport { request in
            if request.url?.path.hasSuffix("/SpecialFeatures") == true || request.url?.path.hasSuffix("/LocalTrailers") == true { return (200, Data("[]".utf8)) }
            return (200, try JSONEncoder().encode(s1))
        }), pageServer("s2", transport: FakeTransport { request in
            if request.url?.path == "/Items" {
                let json: [String: Any] = ["Items": [try JSONSerialization.jsonObject(with: JSONEncoder().encode(s2))], "TotalRecordCount": 1]
                return (200, try JSONSerialization.data(withJSONObject: json))
            }
            return (200, try JSONEncoder().encode(s2))
        })]
        let found = await PageBuilder.details(pageMovie(), servers: servers, skipping: [])
        #expect(found.map(\.serverID) == ["s1", "s2"])
        #expect(found.map(\.item.serverID) == ["s1", "s2"])
        let model = TitlePageModel(pageMovie())
        await model.load(servers: servers, down: [])
        #expect(model.loaded && model.merged.copies.map(\.serverID) == ["s1", "s2"])
    }

    /// The other server reads TheTVDB, or is an older Jellyfin: only the IMDb ID is in common, and the page missed its copy.
    /// A remake it also has stays out.
    @Test func theLookupFindsACopyThatSharesAnyID() async throws {
        func copy(_ id: String, ids: [String: String], on server: String) -> BaseItem {
            var item = BaseItem(id: id, name: "The Long Voyage", serverID: server, type: "Movie")
            item.providerIDs = ids
            return item
        }
        let mine = copy("movie", ids: ["Tmdb": "1", "Imdb": "tt1"], on: "s1")
        let theirs = [copy("remake", ids: ["Imdb": "tt2", "Tvdb": "9"], on: "s2"), copy("theirs", ids: ["Imdb": "tt1", "Tvdb": "8"], on: "s2")]
        func server(_ id: String, _ items: [BaseItem]) -> SignedInServer {
            pageServer(id, transport: FakeTransport { request in
                if let item = items.first(where: { request.url?.path == "/Items/\($0.id)" }) { return (200, try JSONEncoder().encode(item)) }
                let list = try items.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) }
                return (200, try JSONSerialization.data(withJSONObject: ["Items": list, "TotalRecordCount": list.count] as [String: Any]))
            })
        }
        let found = await PageBuilder.details(MergedItem(serverID: "s1", item: mine), servers: [server("s1", [mine]), server("s2", theirs)], skipping: [])
        #expect(found.map(\.item.id) == ["movie", "theirs"])
    }

    @Test func favoriteAndWatchedReachEveryCopyAndAnUnreachableCopyWaitsForRefresh() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let good = FakeTransport { _ in (204, Data()) }
        let bad = FakeTransport { _ in throw JellyfinError.unreachable }
        let servers = [pageServer("s1", transport: good), pageServer("s2", transport: bad)]
        let item = MergedItem(id: "tmdb:1", copies: pageMovie().copies + pageMovie(server: "s2").copies)
        let model = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")), fetch: { _ in [] })
        await model.replaceServers(servers)
        await model.change(item, favorite: true)
        #expect(model.pendingTitleChanges().map(\.serverID) == ["s2"])
        #expect(good.requests.contains { $0.url?.path == "/UserFavoriteItems/movie" && $0.httpMethod == "POST" })
        let recovered = FakeTransport { _ in (204, Data()) }
        let next = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")), fetch: { _ in
            [HomeSnapshotBuilder.Result(serverID: "s2", outcome: .home(HomeSnapshotBuilder.ServerHome()))]
        })
        await next.replaceServers([pageServer("s2", transport: recovered)])
        await next.refresh()
        #expect(next.pendingTitleChanges().isEmpty)
        #expect(recovered.requests.first?.url?.path == "/UserFavoriteItems/movie")
        await next.change(item, played: true)
        #expect(recovered.requests.last?.url?.path == "/UserPlayedItems/movie")
        let otherUser = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")), fetch: { _ in [] })
        await otherUser.replaceServers([pageServer("s2", user: "sam", transport: recovered)])
        #expect(otherUser.pendingTitleChanges().isEmpty)
    }
}

private actor PageItemGate: HTTPTransport {
    private var item: CheckedContinuation<Data, Never>?
    private var observer: CheckedContinuation<Void, Never>?
    private(set) var itemRequests = 0
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        if request.url?.path == "/Items/movie" {
            itemRequests += 1
            data = await withCheckedContinuation { item = $0; observer?.resume(); observer = nil }
        } else if request.url?.path == "/Items" { data = Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8) }
        else { data = Data("[]".utf8) }
        return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
    func waitForItem() async { if item == nil { await withCheckedContinuation { observer = $0 } } }
    func answer() throws { item?.resume(returning: try JSONEncoder().encode(pageMovie().representative)); item = nil }
}

@MainActor @Suite struct PageLoadingTests {
    @Test func playCanWaitForTheSameLoadAndFreshPagesAskNothingMore() async throws {
        let transport = PageItemGate()
        let model = TitlePageModel(pageMovie())
        let servers = [pageServer("s1", transport: transport)]
        let first = Task { await model.load(servers: servers, down: []) }
        await transport.waitForItem()
        var entered = false
        let play = Task { entered = true; await model.load(servers: servers, down: []); return model.loaded }
        while !entered { await Task.yield() }
        #expect(model.loading && !model.loaded)
        try await transport.answer()
        #expect(await play.value)
        await first.value
        await model.load(servers: servers, down: [])
        #expect(await transport.itemRequests == 1)
    }

    /// Extras slower than the details don't hold the page, nor a Play that waits for it: they join it when they come.
    @Test func thePageCommitsBeforeItsExtras() async throws {
        let inner = FakeTransport { request in
            switch request.url?.path {
            case "/Items/movie": (200, try JSONEncoder().encode(pageMovie().representative))
            case "/Items": (200, Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8))
            case "/Items/movie/LocalTrailers": (200, Data(#"[{"Id":"trailer","Name":"Trailer","ServerId":"s1","Type":"Trailer"}]"#.utf8))
            default: (200, Data("[]".utf8))
            }
        }
        let gate = GatedTransport(inner)
        gate.hold { $0.url?.path == "/Items/movie/LocalTrailers" }
        let model = TitlePageModel(pageMovie())
        var isIn = false
        let loading = Task {
            await model.load(servers: [pageServer("s1", transport: gate)], down: [])
            isIn = true
        }
        await waitUntil { isIn }
        #expect(model.loaded && !model.loading && model.extras.isEmpty)
        await gate.untilHeld()
        gate.open()
        await loading.value
        await waitUntil { !model.extras.isEmpty }
        #expect(model.extras.map(\.representative.name) == ["Trailer"])
    }

    @Test func aMissingTitleIsNotDescribedAsAnUnreachableServer() async {
        let model = TitlePageModel(pageMovie())
        let servers = [pageServer("s1", transport: FakeTransport { _ in (404, Data()) })]
        await model.load(servers: servers, down: [])
        let values = model.presentation(servers: servers, destination: nil, down: [], display: .init(supportsHDR: false, maxHeight: 1080), hideSpoilers: true)
        #expect(values.downNote == "Couldn’t load this title" && !values.canPlay)
        #expect(values.sources.allSatisfy { $0.disabled })
    }

    @Test func thePagesPlaylistsAreInATilesOrderAndTakeThePickedVersion() async throws {
        func lists(_ name: String, on server: String) -> FakeTransport {
            FakeTransport { _ in (200, Data(#"{"Items":[{"Id":"\#(name)","Name":"\#(name)","ServerId":"\#(server)","Type":"Playlist"}],"TotalRecordCount":1}"#.utf8)) }
        }
        let servers = [pageServer("s1", transport: lists("Zed", on: "s1")), pageServer("s2", transport: lists("Alpha", on: "s2"))]
        let other = BaseItem(id: "movie-edinburgh", name: "The Long Voyage", serverID: "s2", type: "Movie")
        let item = MergedItem(id: "movie", copies: pageMovie().copies + [ItemCopy(serverID: "s2", item: other)])
        let playlists = LibraryPlaylists()
        await playlists.load(servers: servers, failing: [])
        let rows = playlists.rows(for: item, servers: servers)
        try #require(rows.map(\.title) == ["Alpha", "Zed"])
        // A second version on the same server, picked in Versions: the playlist gets that one.
        let source = MediaSource(id: "4k", container: "mkv", supportsDirectPlay: true, size: 1)
        let picked = PlayableCopy(serverID: "s2", serverName: "Edinburgh", itemID: "movie-edinburgh-4k", source: source)
        #expect(rows[0].adding(picked).itemID == "movie-edinburgh-4k")
        #expect(rows[1].adding(picked).itemID == rows[1].itemID && rows[0].adding(nil) == rows[0])
    }

    @MainActor @Test func playlistsUseTheItemIDFromTheirOwnServer() async throws {
        let body = Data(#"{"Items":[{"Id":"friday","Name":"Friday Films","ServerId":"s1","Type":"Playlist"}],"TotalRecordCount":1}"#.utf8)
        let s1 = FakeTransport { _ in (200, body) }
        let s2 = FakeTransport { request in request.httpMethod == "POST" ? (204, Data()) : (200, body) }
        let servers = [pageServer("s1", transport: s1), pageServer("s2", transport: s2)]
        let other = BaseItem(id: "movie-edinburgh", name: "The Long Voyage", serverID: "s2", type: "Movie")
        let item = MergedItem(id: "movie", copies: pageMovie().copies + [ItemCopy(serverID: "s2", item: other)])
        let playlists = LibraryPlaylists()
        await playlists.load(servers: servers, failing: [])
        let rows = playlists.rows(for: item, servers: servers)
        #expect(rows.map(\.title) == ["Friday Films (Bristol)", "Friday Films (Edinburgh)"])
        #expect(await playlists.add(rows[1], servers: servers) == .added)
        let sent = try #require(s2.requests.last)
        #expect(sent.url?.path == "/Playlists/friday/Items" && sent.httpMethod == "POST")
        #expect(URLComponents(url: sent.url!, resolvingAgainstBaseURL: false)?.queryItems?.contains(URLQueryItem(name: "ids", value: "movie-edinburgh")) == true)
        #expect(s1.requests.count == 1)
    }

    /// A server that is asleep held the lists up for ten seconds: every playlist, and every library in Settings. The
    /// other's come without it, and its own join them when it answers after all.
    @MainActor @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aServerThatIsAsleepHoldsUpNoList(inSettings: Bool) async throws {
        func list(_ name: String) -> FakeTransport {
            let kind = inSettings ? #""Type":"CollectionFolder","CollectionType":"movies""# : #""Type":"Playlist""#
            let item = #"{"Id":"\#(name)","Name":"\#(name)","ServerId":"s",\#(kind)}"#
            return FakeTransport { _ in (200, Data(#"{"Items":[\#(item)],"TotalRecordCount":1}"#.utf8)) }
        }
        let asleep = GatedTransport(list("Attic"))
        asleep.hold { _ in true }
        let servers = [pageServer("s1", transport: asleep), pageServer("s2", transport: list("Films"))]
        let playlists = LibraryPlaylists()
        let settings = TouchBrowsePreferences(
            defaults: try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)")))
        func shown() -> [String] { inSettings ? settings.libraries.map(\.name) : playlists.all.map(\.item.name) }
        let load = Task {
            if inSettings {
                await settings.loadLibraries(servers: servers, skipping: [])
            } else {
                await playlists.load(servers: servers, failing: [])
            }
        }
        await waitUntil { !shown().isEmpty }
        #expect(shown() == ["Films"])
        asleep.open()
        await load.value
        #expect(shown() == ["Attic", "Films"])
    }

    /// The first tile to ask left the screen, and Add to Playlist offered only New Playlist… for half a minute. The
    /// playlists' own page, left as it loaded and opened again, said that the servers couldn't be reached.
    @MainActor @Test(arguments: [true, false]) func theTileThatAskedForThePlaylistsMayLeave(isTile: Bool) async throws {
        let servers = [pageServer("s1", transport: FakeTransport { _ in
            if Task.isCancelled { throw CancellationError() }
            return (200, Data(#"{"Items":[{"Id":"friday","Name":"Friday Films","ServerId":"s1","Type":"Playlist"}],"TotalRecordCount":1}"#.utf8))
        })]
        let playlists = LibraryPlaylists()
        // Nor does a tile drawn before any server has answered start the wait.
        if isTile { await playlists.loadOnce(servers: servers, failing: ["s1"]) }
        let asked = Task {
            if isTile { await playlists.loadOnce(servers: servers, failing: []) }
            else { await playlists.load(servers: servers, failing: []) }
        }
        asked.cancel()
        await asked.value
        #expect(playlists.all.map(\.item.name) == ["Friday Films"] && !playlists.failed)
        // So does a playlist's.
        let page = playlists.page(try #require(playlists.all.first))
        let opened = Task { await page.load(servers: servers) }
        opened.cancel()
        await opened.value
        #expect(!page.failed && !page.loaded)
    }

    /// Counted empty when it was listed, a playlist kept its Play off after a film went in.
    @MainActor @Test func aPlaylistAddedToIsNoLongerCountedEmpty() async throws {
        let list = Data(#"{"Items":[{"Id":"friday","Name":"Friday Films","ServerId":"s1","Type":"Playlist","ChildCount":0}],"TotalRecordCount":1}"#.utf8)
        let servers = [pageServer("s1", transport: FakeTransport { request in
            request.httpMethod == "POST" ? (204, Data())
                : (200, request.url!.path.hasPrefix("/Playlists") ? Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8) : list)
        })]
        let playlists = LibraryPlaylists()
        await playlists.load(servers: servers, failing: [])
        #expect(playlists.all.first?.item.childCount == 0)
        #expect(await playlists.add(try #require(playlists.rows(for: pageMovie(), servers: servers).first), servers: servers) == .added)
        #expect(playlists.all.first.map { $0.item.childCount == nil } == true)
    }

    /// Jellyfin 12 lists a title added twice twice, under one entry ID, and removing either row takes both. So what a
    /// playlist holds isn't sent again: a film, and of a show only the episodes missing. An opened page shows the rest.
    @MainActor @Test func whatAPlaylistHoldsIsNotAddedAgain() async throws {
        let held = Mutex(["voyage", "s1e1"])
        let transport = FakeTransport { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func items(_ ids: [String]) -> Data {
                let rows = ids.map { id in
                    let kind = id.hasPrefix("s1") ? #""Type":"Episode","SeriesId":"show","SeasonId":"season""# : #""Type":"Movie""#
                    return #"{"Id":"\#(id)","Name":"\#(id)","ServerId":"s1","PlaylistItemId":"\#(id)",\#(kind)}"#
                }
                return Data(#"{"Items":[\#(rows.joined(separator: ","))],"TotalRecordCount":\#(ids.count)}"#.utf8)
            }
            switch request.url!.path {
            case "/Playlists/friday/Items" where request.httpMethod == "POST":
                let ids = query.first { $0.name == "ids" }?.value?.split(separator: ",").map(String.init) ?? []
                held.withLock { $0 += ids }
                return (204, Data())
            case "/Playlists/friday/Items": return (200, items(held.withLock { $0 }))
            case "/Shows/show/Episodes": return (200, items(["s1e1", "s1e2", "s1e3"]))
            default: return (404, Data())
            }
        }
        let servers = [pageServer("s1", transport: transport)]
        let playlists = LibraryPlaylists()
        let page = playlists.page(ItemCopy(serverID: "s1", item: BaseItem(id: "friday", name: "Friday Films", serverID: "s1", type: "Playlist")))
        await page.load(servers: servers)
        func add(_ item: String) async -> PlaylistAdd {
            await playlists.add(PagePlaylistRow(serverID: "s1", playlistID: "friday", itemID: item, title: "Friday Films"), servers: servers)
        }
        #expect(await add("voyage") == .alreadyThere)
        #expect(await add("tide") == .added)
        #expect(page.entries.map(\.id) == ["voyage", "s1e1", "tide"], "the open page shows it")
        #expect(await add("show") == .added)
        #expect(await add("season") == .alreadyThere)
        #expect(held.withLock { $0 } == ["voyage", "s1e1", "tide", "s1e2", "s1e3"])
        #expect(await playlists.add(PagePlaylistRow(serverID: "gone", playlistID: "friday", itemID: "tide", title: ""), servers: servers) == .failed)
    }
}

@MainActor @Suite struct WatchedTests {
    @Test func watchedIsOneTileMarkAndUpNextDropsIt() {
        let resumed = pageMovie(resume: true)
        // As Jellyfin 12 sends one that was watched and started again.
        let mixed = resumed.updatingUserData { $0 = UserData(playbackPositionTicks: $0.playbackPositionTicks, played: true) }
        #expect(!LibraryPoster(mixed, servers: [], down: []).watched)
        #expect(!SearchTitleRow(mixed, servers: []).watched)
        #expect(!HomeTile(item: mixed, landscape: false, servers: []).watched)

        let change = StateChange(kind: .played(true), itemID: "movie", serverID: "s1")
        let watched = PageRules.applying([change], to: resumed)
        #expect(LibraryPoster(watched, servers: [], down: []).watched)
        #expect(SearchTitleRow(watched, servers: []).watched)
        #expect(HomeTile(item: watched, landscape: false, servers: []).watched)
        #expect(PageRules.tileProgress(watched) == 0)
        #expect(!HomeTile(entry: WatchlistEntry(title: TraktTitle(kind: .movie, title: "Unowned", year: nil,
            ids: TraktIDs(trakt: 1))), servers: []).watched)
        let snapshot = HomeSnapshot(hero: [], continueWatching: [watched, pageEpisode(1, 1)], nextUp: [],
            recentMovies: [watched], recentShows: [], savedAt: .now)
        let home = HomePresentation(snapshot: snapshot, watchlist: [], servers: [], allServersDown: false, targets: [])
        #expect(home.shelves.first { $0.kind == .upNext }?.tiles?.map(\.id) == ["s1e1"])
        #expect(HomeShelfPage(kind: .movies, in: home).tiles?.first?.accessibilityLabel.contains("Watched") == true)
        let menu = TouchItemMenu.groups(for: watched, place: .tile, facts: .init()).flatMap(\.entries)
        #expect(menu.contains(.markUnwatched) && !menu.contains(.markWatched))
    }

    @Test func theWatchedLineRequiresTheWholeShowAndTheStillsShowTheirOwnState() {
        let show = pageShow()
        let first = pageEpisode(1, 1, played: true)
        let second = pageEpisode(2, 1)
        let special = pageEpisode(0, 1, played: true)
        #expect(!PagePresentation(merged: show, copies: []).watched)
        #expect(!PagePresentation(merged: show.updatingUserData { $0.played = true }, copies: [], episodes: [first, second]).watched)
        let complete = PagePresentation(merged: show, copies: [], episodes: [first, second.updatingUserData { $0.played = true }, special], season: 1)
        #expect(complete.watched && complete.episodes.first?.row.watched == true)
        #expect(PagePresentation(merged: first, copies: []).watched)
        #expect(PagePresentation(merged: pageMovie().updatingUserData { $0.played = true }, copies: []).watched)
        #expect(!PagePresentation(merged: pageMovie(), copies: []).watched)
    }

    @Test func rejectingAWholeShowRestoresItsEpisodesAndTheirProgress() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let show = pageShow()
        let episode = pageEpisode(1, 1, resume: true)
        let data = try JSONEncoder().encode(show.representative)
        let transport = GatedTransport(FakeTransport { request in
            request.url?.path == "/UserPlayedItems/show" ? (400, Data()) : (200, data)
        })
        let home = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")), fetch: { _ in [] })
        await home.replaceServers([pageServer("s1", transport: transport)])
        transport.hold { $0.url?.path == "/UserPlayedItems/show" }
        let mark = Task { await home.markWatched(show, true) }
        await transport.untilHeld()
        #expect(transport.held == 1)
        #expect(home.projectWatched(episode).isPlayed)
        #expect(home.projectWatched(episode).resumeTicks == nil)
        transport.open()
        #expect(await mark.value == false)
        #expect(home.projectWatched(episode) == episode)
        #expect(home.pendingTitleChanges().isEmpty)
    }

    @Test func watchedSendsBothVerbsAndSearchProjectsPendingStateAndRollback() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let item = pageMovie(resume: true)
        let body = try JSONEncoder().encode(item.representative)
        let status = Locked(400)
        let fixture = StubServer("watched") { request in
            if request.url?.path == "/UserPlayedItems/movie" { return .init(status: status.value) }
            return .init(body: body)
        }
        let transport = GatedTransport(WatchedFixtureTransport())
        let client = JellyfinClient(baseURL: fixture.baseURL, identity: ClientIdentity(deviceID: "phone", deviceName: "iPhone"),
            token: "test-token", userID: "alex", transport: transport)
        let cache = HomeCache(file: folder.appending(path: "home.json"))
        cache.save(HomeSnapshot(hero: [], continueWatching: [item], nextUp: [], recentMovies: [item], recentShows: [], savedAt: .now))
        let home = HomeModel(cache: cache, fetch: { _ in [] })
        await home.replaceServers([.init(id: "s1", name: "Bristol", client: client)])
        let search = LibrarySearchModel(held: { [item] }, servers: { ([], []) }, project: home.projectWatched)
        search.search.text = "voyage"
        await search.search.settled()
        #expect(search.results?.top.first?.resumeTicks == item.resumeTicks)

        transport.hold { $0.url?.path == "/UserPlayedItems/movie" }
        let mark = Task { await home.markWatched(item, true) }
        await transport.untilHeld()
        #expect(transport.held == 1)
        #expect(search.results?.top.first?.isPlayed == true)
        #expect(search.results?.top.first?.resumeTicks == nil)
        #expect(home.projectedSnapshot?.continueWatching.first?.isPlayed == true)
        transport.open()

        #expect(await mark.value == false)
        #expect(search.results?.top.first?.isPlayed == false)
        #expect(search.results?.top.first?.resumeTicks == item.resumeTicks)
        #expect(home.projectedSnapshot?.continueWatching.first?.resumeTicks == item.resumeTicks)
        #expect(home.pendingTitleChanges().isEmpty)
        #expect(home.watchedIssueTitle == "Couldn’t Mark as Watched" && home.watchedIssue?.contains("Bristol") == true)
        // The soft tap comes with the tap itself, whatever the server says after.
        #expect(home.watchedFeedback == 1)

        status.value = 204
        #expect(await home.markWatched(item, true))
        #expect(search.results?.top.first?.isPlayed == true)
        #expect(home.watchedFeedback == 2)
        #expect(await home.markWatched(item, false))
        #expect(search.results?.top.first?.isPlayed == false)
        #expect(home.watchedFeedback == 3)
        let writes = fixture.requests.filter { $0.url?.path == "/UserPlayedItems/movie" }
        #expect(writes.map(\.httpMethod) == ["POST", "POST", "DELETE"])
        #expect(writes.allSatisfy { $0.url?.query?.hasPrefix("userId=alex") == true && $0.value(forHTTPHeaderField: "Authorization")?.contains("test-token") == true })
    }
}

private struct WatchedFixtureTransport: HTTPTransport {
    private let session = URLSession(configuration: StubServer.configuration)
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        return (data, try #require(response as? HTTPURLResponse))
    }
}

@Test @MainActor func relatedTitlesUseThePageServerAndMergeCopiesInRecommendationOrder() async throws {
    let main = FakeTransport { _ in (200, Fixture.data("items-similar.json")) }
    // It knows the film by its IMDb ID alone.
    let other = FakeTransport { _ in
        let data = Data(#"{"Items":[{"Id":"another-copy","Name":"Marea Baja","ServerId":"other","Type":"Movie","ProviderIds":{"Imdb":"tt0000121"}}],"TotalRecordCount":1,"StartIndex":0}"#.utf8)
        return (200, data)
    }
    let identity = ClientIdentity(deviceID: "test", deviceName: "test")
    let servers = [("main", main), ("other", other)].map { id, transport in
        SignedInServer(id: id, name: id, client: JellyfinClient(baseURL: URL(string: "https://\(id).example.com")!,
            identity: identity, token: "token", userID: "user", transport: transport))
    }
    let source = ItemCopy(serverID: "main", item: BaseItem(id: "source", name: "The Long Voyage", serverID: "main", type: "Movie"))
    let items = await TitlePageModel.similar(to: source, servers: servers, down: [], held: [])
    #expect(items.map(\.title) == ["Low Tide", "Quiet Orbit"])
    #expect(items.first?.copies.map(\.item.id) == ["related-1", "another-copy"])
    #expect(main.requests.map { $0.url?.path } == ["/Items/source/Similar"])
    #expect(other.requests.allSatisfy { $0.url?.path == "/Items" })
    // A copy the library's lists already hold needs no question.
    let (held, asked) = (try #require(items.first), other.requests.count)
    #expect(await TitlePageModel.similar(to: source, servers: servers, down: [], held: [held]).first == held)
    #expect(other.requests.dropFirst(asked).allSatisfy { $0.url?.query?.contains("Quiet") == true })
}

/// More Like This asks other servers by name a few at a time, every server together, not one title after another.
@Test @MainActor func relatedTitleSearchesRunAFewAtOnce() async {
    let main = FakeTransport { _ in (200, Fixture.data("items-similar.json")) }
    let empty = FakeTransport { _ in (200, Data(#"{"Items":[],"TotalRecordCount":0,"StartIndex":0}"#.utf8)) }
    let gate = GatedTransport(empty)
    gate.hold { _ in true }
    let identity = ClientIdentity(deviceID: "test", deviceName: "test")
    let servers = [("main", main as any HTTPTransport)] + ["a", "b", "c"].map { ($0, gate as any HTTPTransport) }
    let remote = servers.map { id, transport in
        SignedInServer(id: id, name: id, client: JellyfinClient(baseURL: URL(string: "https://\(id).example.com")!,
            identity: identity, token: "token", userID: "user", transport: transport))
    }
    let source = ItemCopy(serverID: "main", item: BaseItem(id: "source", name: "The Long Voyage", serverID: "main", type: "Movie"))
    let found = Task { await TitlePageModel.similar(to: source, servers: remote, down: [], held: []) }
    await gate.untilHeld(TitlePageModel.similarSearchesAtOnce)
    // Time for one too many to show up.
    await gate.untilHeld(TitlePageModel.similarSearchesAtOnce + 1, within: .milliseconds(200))
    #expect(gate.held == TitlePageModel.similarSearchesAtOnce)
    gate.open()
    #expect(await found.value.map(\.title) == ["Low Tide", "Quiet Orbit"])
    #expect(empty.requests.count > TitlePageModel.similarSearchesAtOnce)
}

/// A show on one server twice (a 4K copy Jellyfin didn't group), its page opened from a list that held one.
private func twiceHeldShow(failingEpisodes: Bool = false) -> FakeTransport {
    @Sendable func show(_ id: String) -> BaseItem {
        var item = BaseItem(id: id, name: "Harbour Lights", serverID: "s1", type: "Series"); item.providerIDs = ["Tmdb": "9"]
        return item
    }
    @Sendable func episode(_ id: String, show: String) -> BaseItem {
        var item = BaseItem(id: id, name: "Pilot", serverID: "s1", type: "Episode")
        item.seriesID = show; item.seriesName = "Harbour Lights"; item.parentIndexNumber = 1; item.indexNumber = 1
        item.providerIDs = ["Tvdb": "101"]
        return item
    }
    @Sendable func page(_ items: [BaseItem]) throws -> Data {
        let list = try items.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) }
        return try JSONSerialization.data(withJSONObject: ["Items": list, "TotalRecordCount": list.count] as [String: Any])
    }
    return FakeTransport { request in
        switch request.url?.path ?? "" {
        case "/Items/show": (200, try JSONEncoder().encode(show("show")))
        case "/Items/show-4k": (200, try JSONEncoder().encode(show("show-4k")))
        case "/Items": (200, try page([show("show"), show("show-4k")]))
        case "/Shows/show/Episodes": failingEpisodes ? (500, Data()) : (200, try page([episode("e1", show: "show")]))
        case "/Shows/show-4k/Episodes": failingEpisodes ? (500, Data()) : (200, try page([episode("e1-4k", show: "show-4k")]))
        default: (200, try page([]))
        }
    }
}

@MainActor @Test func aShowHeldTwiceOnOneServerIsFoundAndEachCopyKeepsItsOwnEpisodesOnce() async {
    let model = TitlePageModel(MergedItem(id: "tmdb:9", copies: [ItemCopy(serverID: "s1", item: {
        var item = BaseItem(id: "show", name: "Harbour Lights", serverID: "s1", type: "Series"); item.providerIDs = ["Tmdb": "9"]
        return item
    }())]))
    await model.load(servers: [pageServer("s1", transport: twiceHeldShow())], down: [])
    #expect(model.merged.copies.map(\.item.id) == ["show", "show-4k"])
    #expect(model.episodes.count == 1)
    #expect(model.episodes.first?.copies.map(\.item.id).sorted() == ["e1", "e1-4k"])
    #expect(!model.episodesFailed)
}

/// The Mac's lookup: the name search on a server that already holds the title came before the title's own request.
@MainActor @Test func aMovieHeldOnItsOnlyServerIsNotSearchedForWhenToldNotTo() async throws {
    let movie = pageMovie()
    let answer = try JSONEncoder().encode(movie.representative)
    let transport = FakeTransport { request in request.url?.path == "/Items/movie" ? (200, answer) : (404, Data()) }
    let model = TitlePageModel(movie)
    await model.load(servers: [pageServer("s1", transport: transport)], down: [], searchingHeld: false)
    #expect(model.loaded)
    #expect(!transport.requests.contains { $0.url?.query?.contains("searchTerm") == true })
}

@MainActor @Test func aShowWhoseEpisodesFailSaysSoAndAsksAgainNextTime() async {
    let transport = twiceHeldShow(failingEpisodes: true)
    let model = TitlePageModel(pageShow())
    await model.load(servers: [pageServer("s1", transport: transport)], down: [])
    #expect(model.loaded && model.episodes.isEmpty && model.episodesFailed)
    let asked = transport.requests.count
    await model.load(servers: [pageServer("s1", transport: transport)], down: [])
    #expect(transport.requests.count > asked)
    // A season that is really empty is not a failure.
    let empty = TitlePageModel(MergedItem(id: "bare", copies: [ItemCopy(serverID: "s1", item: BaseItem(id: "bare", name: "Bare", serverID: "s1", type: "Series"))]))
    await empty.load(servers: [pageServer("s1", transport: transport)], down: [])
    #expect(empty.loaded && empty.episodes.isEmpty && !empty.episodesFailed)
}

/// Play on a show without its page: the next episode, found as the page finds it. A request that failed leaves it
/// unknown, which is not "no episode left".
@MainActor @Test func aShowsNextEpisodeIsUnknownNotNoneWhenItsRequestFails() async {
    let failing = [pageServer("s1", transport: twiceHeldShow(failingEpisodes: true))]
    #expect(await PageBuilder.nextEpisode(of: pageShow(), servers: failing, down: []) == .unknown)
    let answering = [pageServer("s1", transport: twiceHeldShow())]
    #expect(await PageBuilder.nextEpisode(of: pageShow(), servers: answering, down: []).episode?.copies.map(\.item.id).sorted() == ["e1", "e1-4k"])
    let bare = MergedItem(id: "bare", copies: [ItemCopy(serverID: "s1", item: BaseItem(id: "bare", name: "Bare", serverID: "s1", type: "Series"))])
    #expect(await PageBuilder.nextEpisode(of: bare, servers: answering, down: []) == NextEpisode.none)
}

/// A server that is off, or whose disks are asleep, held up every Play for ten seconds, a film only another server has
/// included: once one has answered with something to play, the rest get a moment and are called off.
/// Nobody answers late here, so its 15.5 seconds of waits pass ten times as fast: the other 1,752 tests were done eight
/// seconds before it (2026-12-26).
@MainActor @Test func playGoesOnWithoutAServerThatDoesNotAnswer() async throws {
    let movie = pageMovie()
    let answer = try JSONEncoder().encode(movie.representative)
    let good = pageServer("s1", transport: FakeTransport { request in request.url?.path == "/Items/movie" ? (200, answer) : (404, Data()) })
    let asleep = SilentTransport()
    let playback = TouchPlayback()
    await Waits.$pace.withValue(0.1) {
        await playback.play(
            movie, explicit: nil, start: .resume(0), servers: [good, pageServer("s2", transport: asleep)], down: [],
            display: .init(supportsHDR: false, maxHeight: 1080))
    }
    #expect(playback.player?.copy.serverID == "s1" && asleep.calledOff > 0)
    await playback.close()

    // A show on both: its next episode comes from the one that answers, and its page still waits for the other.
    let shows = SilentTransport()
    let both = MergedItem(id: "show", copies: pageShow().copies + [ItemCopy(serverID: "s2", item: pageShow().representative)])
    let servers = [pageServer("s1", transport: twiceHeldShow()), pageServer("s2", transport: shows)]
    let next = await Waits.$pace.withValue(0.1) {
        await PageBuilder.nextEpisode(of: both, servers: servers, down: [])
    }
    #expect(next.episode?.copies.allSatisfy { $0.serverID == "s1" } == true)
    #expect(shows.calledOff > 0)
}

/// Where a show was left can be known to one server only. One that answers but takes its time over a long list is waited
/// for: going on without it, Play started the show over from the other server's first episode.
@MainActor @Test func aShowsNextEpisodeWaitsForAServerThatIsOnlySlowWithItsList() async throws {
    func server(_ id: String, played: Bool) throws -> (server: SignedInServer, gate: GatedTransport) {
        let show = try JSONEncoder().encode(pageShow().representative)
        let episodes = try [pageEpisode(1, 1, played: played), pageEpisode(1, 2)]
            .map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0.representative)) }
        let list = try JSONSerialization.data(withJSONObject: ["Items": episodes, "TotalRecordCount": 2] as [String: Any])
        let gate = GatedTransport(FakeTransport { ($0.url?.path == "/Items/show" ? (200, show) : (200, list)) })
        return (pageServer(id, transport: gate), gate)
    }
    let (quick, slow) = (try server("s1", played: false), try server("s2", played: true))
    slow.gate.hold { $0.url?.path.hasSuffix("/Episodes") == true }
    let both = MergedItem(id: "show", copies: pageShow().copies + [ItemCopy(serverID: "s2", item: pageShow().representative)])
    let next = Task { await PageBuilder.nextEpisode(of: both, servers: [quick.server, slow.server], down: []) }
    await slow.gate.untilHeld()
    try await Task.sleep(for: PageBuilder.patience + .milliseconds(500))
    slow.gate.open()
    #expect(await next.value.episode?.representative.id == "s1e2")
}

/// The same server slow to say anything about the show at all, as with disks that sleep: another's part watched copy is
/// waited past for a moment, and while nothing in hand was ever watched the wait is as long as disks take to wake. Off
/// the main actor: behind the rest of the suite there, this server answered later than Play waits.
@Test(arguments: [(true, 1.7), (false, 4.5)])
func aShowsNextEpisodeWaitsForAServerThatIsSlowToAnswer(begunHere: Bool, seconds: Double) async throws {
    func server(_ id: String, watched: Int) throws -> (server: SignedInServer, gate: GatedTransport) {
        let show = try JSONEncoder().encode(pageShow().representative)
        let episodes = try (1...3).map { pageEpisode(1, $0, played: $0 <= watched) }
            .map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0.representative)) }
        let list = try JSONSerialization.data(withJSONObject: ["Items": episodes, "TotalRecordCount": 3] as [String: Any])
        let gate = GatedTransport(FakeTransport { ($0.url?.path == "/Items/show" ? (200, show) : (200, list)) })
        return (pageServer(id, transport: gate), gate)
    }
    let (quick, slow) = (try server("s1", watched: begunHere ? 1 : 0), try server("s2", watched: 2))
    slow.gate.hold { $0.url?.path == "/Items/show" }
    let both = MergedItem(id: "show", copies: pageShow().copies + [ItemCopy(serverID: "s2", item: pageShow().representative)])
    let next = Task { await PageBuilder.nextEpisode(of: both, servers: [quick.server, slow.server], down: []) }
    await slow.gate.untilHeld()
    try await Task.sleep(for: .seconds(seconds))
    slow.gate.open()
    #expect(await next.value.episode?.representative.id == "s1e3")
}

/// A film half watched on the server that is off resumes where its tile says, from the copy that plays.
@MainActor @Test func playResumesWhereAServerThatDoesNotAnswerLeftIt() async throws {
    let answer = try JSONEncoder().encode(pageMovie().representative)
    let good = pageServer("s1", transport: FakeTransport { request in request.url?.path == "/Items/movie" ? (200, answer) : (404, Data()) })
    let tile = MergedItem(id: "tmdb:1", copies: pageMovie().copies + pageMovie(resume: true, server: "s2").copies)
    for down in [Set(["s2"]), []] {
        let playback = TouchPlayback()
        await playback.play(tile, explicit: nil, start: .resume(nil), servers: [good, pageServer("s2", transport: SilentTransport())],
            down: down, display: .init(supportsHDR: false, maxHeight: 1080))
        #expect(playback.player?.copy.serverID == "s1")
        #expect((playback.player?.time ?? 0) > 57 * 60, "\(down)")
        await playback.close()
    }
}

/// Settings › Play From names a server: its copy is waited for when the title has one there, however quick another is.
@MainActor @Test func theServerPickedInSettingsIsWaitedFor() async throws {
    let answer = try JSONEncoder().encode(pageMovie().representative)
    let film = FakeTransport { request in request.url?.path == "/Items/movie" ? (200, answer) : (404, Data()) }
    let slow = GatedTransport(film)
    let defaults = try #require(testDefaults(suiteName: "play-from-\(UUID().uuidString)"))
    defaults.set("s2", forKey: Preferences.Key.playFrom.rawValue)
    slow.hold { _ in true }
    let playback = TouchPlayback()
    let tile = MergedItem(id: "tmdb:1", copies: pageMovie().copies + pageMovie(server: "s2").copies)
    let play = Task {
        await playback.play(tile, explicit: nil, start: .resume(nil), servers: [pageServer("s1", transport: film), pageServer("s2", transport: slow)],
            down: [], display: .init(supportsHDR: false, maxHeight: 1080), prefs: Preferences(defaults: defaults))
    }
    await slow.untilHeld()
    try await Task.sleep(for: PageBuilder.patience + .milliseconds(500))
    slow.open()
    await play.value
    #expect(playback.player?.copy.serverID == "s2")
    await playback.close()
}

@Test func restartingAShowIgnoresProgressAndOrdersRegularSeasonsFirst() {
    let episodes = [pageEpisode(0, 1), pageEpisode(2, 1, resume: true), pageEpisode(1, 1, played: true)]
    #expect(PageRules.next(in: episodes)?.id == "s2e1")
    #expect(PageRules.next(in: episodes, fromBeginning: true)?.id == "s1e1")
    #expect(PageRules.next(in: [], fromBeginning: true) == nil)
    let page = PagePresentation(merged: pageShow(), copies: [], episodes: episodes)
    #expect(page.resumeItem?.id == "s2e1")
    #expect(page.resumeItem.flatMap { TouchItemMenu.resumeCopy(for: $0) }?.item.id == "s2e1")
}

@Test func aWatchedSpecialDoesNotMoveTheShowsNextEpisode() {
    let episodes = [pageEpisode(1, 1, played: true), pageEpisode(1, 2), pageEpisode(0, 1, played: true), pageEpisode(0, 2)]
    #expect(PageRules.next(in: episodes)?.id == "s1e2")
    // Specials alone are still offered.
    #expect(PageRules.next(in: [pageEpisode(0, 1, played: true), pageEpisode(0, 2)])?.id == "s0e2")
    // A show never watched starts at its first season, not its specials; a show of only specials starts there.
    #expect(PageRules.next(in: [pageEpisode(0, 1), pageEpisode(1, 1), pageEpisode(1, 2)])?.id == "s1e1")
    #expect(PageRules.next(in: [pageEpisode(0, 1), pageEpisode(0, 2)])?.id == "s0e1")
}

/// With the last episode watched and an earlier one missed, Play started the show over at one already seen.
@Test func playGoesToTheEpisodeMissedOnceTheLastIsWatched() {
    let missed = [pageEpisode(1, 1, played: true), pageEpisode(1, 2), pageEpisode(1, 3, played: true), pageEpisode(0, 1)]
    #expect(PageRules.next(in: missed)?.id == "s1e2")
    // All of it watched, it starts over.
    #expect(PageRules.next(in: [pageEpisode(1, 1, played: true), pageEpisode(1, 2, played: true)])?.id == "s1e1")
}

/// A hidden episode named the one Play was on, which needn't show it: S2 E1 waited for S1 E2, and a special for one
/// episode after another, the last of them already watched.
@Test func aHiddenEpisodeNamesTheOneThatShowsItAndShowsOnceThatIsWatched() {
    func first(_ season: Int, watched: Int, again: Bool = false) -> PageEpisode? {
        let one = (1...3).map { pageEpisode(1, $0, resume: again && $0 == 1, played: $0 <= watched && !(again && $0 == 1)) }
        return PagePresentation(merged: pageShow(), copies: [], episodes: one + [pageEpisode(2, 1), pageEpisode(0, 1)], season: season)
            .episodes.first
    }
    #expect(first(2, watched: 1)?.synopsis == "Synopsis hidden until you watch S1, E3")
    #expect(first(0, watched: 1)?.synopsis == "Synopsis hidden until you watch S2, E1")
    #expect(first(2, watched: 3)?.row.hidden == false && first(2, watched: 3)?.synopsis == "")
    // Watching the first one again doesn't hide what comes after the last one watched.
    #expect(first(2, watched: 3, again: true)?.row.hidden == false)
    // The whole show watched, its specials wait for nothing.
    let done = [pageEpisode(1, 1, played: true), pageEpisode(1, 2, played: true), pageEpisode(0, 1), pageEpisode(0, 2)]
    let specials = PagePresentation(merged: pageShow(), copies: [], episodes: done, season: 0).episodes
    #expect(specials.count == 2 && specials.allSatisfy { !$0.row.hidden && $0.synopsis.isEmpty })
}

@Test func aShowOpenedFromAnEpisodeCarriesItsArt() {
    var episode = pageEpisode(1, 1).representative
    episode.parentLogoItemID = "show"; episode.parentLogoImageTag = "logo"
    episode.parentBackdropItemID = "show"; episode.parentBackdropImageTags = ["backdrop"]; episode.seriesPrimaryImageTag = "poster"
    let merged = MergedItem(id: episode.id, copies: [ItemCopy(serverID: "s1", item: episode)])
    let show = PageRules.show(from: merged)?.representative
    #expect(show?.image(.logo, maxWidth: 100)?.tag == "logo" && show?.image(.backdrop, maxWidth: 100)?.tag == "backdrop")
    #expect(show?.image(.primary, maxWidth: 100)?.tag == "poster")
}

/// What a click opens is one answer for every device: an episode, or a season, opens its show on that season, and the
/// episode goes with it for the season's row to start there.
@Test func openingAnEpisodeGoesToItsSeason() {
    let episode = pageEpisode(3, 2)
    guard case .title(let show, let from) = LibraryDestination.item(episode) else { Issue.record("no page"); return }
    #expect(show.representative.type == .series && show.representative.id == "show" && from == episode && PageRules.season(episode) == 3)
    var base = BaseItem(id: "season2", name: "Season 2", serverID: "s1", type: "Season")
    base.seriesID = "show"; base.indexNumber = 2
    guard case .title(_, let second) = LibraryDestination.item(MergedItem(id: base.id, copies: [ItemCopy(serverID: "s1", item: base)]))
    else { Issue.record("no page"); return }
    #expect(second.map(PageRules.season) == 2)
    #expect(LibraryDestination.item(pageMovie()) == .title(pageMovie()))
    let list = ItemCopy(serverID: "s1", item: BaseItem(id: "p1", name: "Friday", serverID: "s1", type: "Playlist"))
    #expect(LibraryDestination.item(MergedItem(id: "p1", copies: [list])) == .playlist(list))
}

/// A title whose only copies are on servers that are down says which, under its disabled Play.
@Test func pageSaysWhy() {
    #expect(PageRules.downNote(servers: ["s2"], down: ["s2": "edinburgh"]) == "Can’t reach edinburgh")
    #expect(PageRules.downNote(servers: ["s1", "s2"], down: ["s1": "home", "s2": "edinburgh"]) == "Can’t reach home and edinburgh")
    #expect(PageRules.downNote(servers: ["s1", "s2"], down: ["s2": "edinburgh"]) == nil)
    // One that refused the session answered: "Can’t reach" is untrue of it.
    #expect(PageRules.downNote(servers: ["s1"], down: ["s1": "home"], signedOut: ["s1": "home"]) == "You’re signed out of home")
    #expect(PageRules.downNote(servers: ["s1", "s2"], down: ["s1": "home", "s2": "edinburgh"], signedOut: ["s1": "home"])
        == "Can’t reach edinburgh, and you’re signed out of home")
}

@Test func getInfoNamesTrackLanguagesAsTheTrackMenuDoes() {
    let copy = PlayableCopy(serverID: "s1", serverName: "Bristol", itemID: "movie", source: MediaSource(id: "m", container: "mkv",
        mediaStreams: [MediaStream(type: "Audio", index: 1, language: "eng"), MediaStream(type: "Audio", index: 2, language: "fre"),
            MediaStream(type: "Subtitle", index: 3, language: "")]))
    #expect(PageRules.languages(copy, type: "Audio", named: true) == TrackLabels.language("eng") + ", " + TrackLabels.language("fre"))
    #expect(PageRules.languages(copy, type: "Subtitle", named: true).isEmpty)
    #expect(PagePresentation.info(pageMovie().representative, copy: copy).first { $0.label == "Audio" }?.value
        == PageRules.languages(copy, type: "Audio", named: true))
    // Most files made at home say "und": no row, not "Audio: Unknown".
    let silent = PlayableCopy(
        serverID: "s1", serverName: "Bristol", itemID: "movie",
        source: MediaSource(
            id: "m", container: "mp4", mediaStreams: [MediaStream(type: "Audio", index: 1, language: "und")]))
    #expect(PageRules.languages(silent, type: "Audio", named: true).isEmpty)
    #expect(PageRules.languages(silent, type: "Audio").isEmpty)
    #expect(!PagePresentation.info(pageMovie().representative, copy: silent).contains { $0.label == "Audio" })
}

@Test func downloadedSubtitlesEndACueAtALineOfSpaces() {
    let srt = "1\n00:00:01,000 --> 00:00:02,000\nOne\n  \n2\n00:00:03,000 --> 00:00:04,000\nTwo\n"
    #expect(OfflineSubtitle.parse(srt, format: "srt").map(\.text) == ["One", "Two"])
    let ass = OfflineSubtitle.parse("Dialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,One\\hTwo", format: "ass")
    #expect(ass.first?.text == "One Two")
}

@Test func anEpisodeOnTheTitlePageIsAnnouncedWithItsTimeLeftNotNowPlaying() {
    let next = pageEpisode(4, 7, resume: true)
    let episode = PageEpisode(next, next: next, servers: [])
    #expect(episode.accessibilityLabel == "Episode 7, Don't Do Anything Rash, 21 min left")
    #expect(!episode.accessibilityLabel.contains("Now Playing"))
}

@Test func theTouchMenusDeleteADownloadAsDownloadsDoes() {
    #expect(TouchItemMenu.title(.removeDownload) == "Delete Download")
    #expect(ItemMenuRule.title(.removeDownload) == "Remove Download")
}

@Test func threeUnreachableServersAreNamedAsAList() {
    let down = ["a": "Bristol", "b": "Edinburgh", "c": "York"]
    #expect(PageRules.downNote(servers: ["a", "b", "c"], down: down)
        == "Can’t reach \(["Bristol", "Edinburgh", "York"].formatted(.list(type: .and)))")
    #expect(PageRules.downNote(servers: ["a", "b"], down: down) == "Can’t reach Bristol and Edinburgh")
}

@Test func anOldHalfWatchedEpisodeDoesNotHoldPlayBack() {
    func dated(_ episode: MergedItem, _ day: Double) -> MergedItem {
        episode.updatingUserData { $0.lastPlayedDate = Date(timeIntervalSince1970: day * 86_400) }
    }
    let episodes = [dated(pageEpisode(1, 1, resume: true), 1), dated(pageEpisode(1, 2, played: true), 5), pageEpisode(1, 3)]
    #expect(PageRules.next(in: episodes)?.id == "s1e3")
    // Left after the last one finished, it still resumes.
    let later = [dated(pageEpisode(1, 1, resume: true), 9), dated(pageEpisode(1, 2, played: true), 5), pageEpisode(1, 3)]
    #expect(PageRules.next(in: later)?.id == "s1e1")
    // So does one with a place and no date.
    #expect(PageRules.next(in: [pageEpisode(1, 1, resume: true)] + episodes.dropFirst())?.id == "s1e1")
}

@Test func someoneInTwoPartsShowsBothRolesOnTheTitlePage() {
    var movie = pageMovie().representative
    movie.people = [Person(id: "p1", name: "Ana Lima", role: "Mara", type: "Actor"),
                    Person(id: "p1", name: "Ana Lima", role: "Young Mara", type: "Actor"),
                    Person(id: "p2", name: "Rui Costa", role: "Captain", type: "Actor")]
    let values = PagePresentation(merged: MergedItem(id: "tmdb:1", copies: [ItemCopy(serverID: "s1", item: movie)]), copies: [])
    #expect(values.cast.map(\.role) == ["Mara, Young Mara", "Captain"])
}

/// Jellyfin lists them apart from the actors, and the cast left them out.
@Test func guestStarsFollowTheActorsInTheCast() {
    var show = pageShow().representative
    show.people = [Person(id: "p1", name: "Ines Varga", role: "The Stranger", type: "GuestStar"),
                   Person(id: "p2", name: "Mara Ilves", type: "Director"),
                   Person(id: "p3", name: "Rui Costa", role: "Captain", type: "Actor")]
    let values = PagePresentation(merged: MergedItem(id: "tmdb:2", copies: [ItemCopy(serverID: "s1", item: show)]), copies: [])
    #expect(values.cast.map(\.role) == ["Captain", "The Stranger"])
}

@Test func getInfoDescribesTheFileAndEachTrack() async throws {
    let server = pageServer("s1", transport: FakeTransport { _ in (200, Fixture.data("item-movie.json")) })
    let item = try await server.client.item(id: "m1")
    let copies = PageRules.copies([("s1", item)], names: [server].names)
    let page = PagePresentation(merged: MergedItem(serverID: "s1", item: item), copies: copies)
    let sections = page.infoSections(copyID: nil)
    #expect(sections.map(\.title) == ["File", "Video", "Audio", "Subtitles"])
    let file = try #require(sections.first)
    #expect(file.location == "/media/movies/The Long Voyage (2026)/The Long Voyage (2026) 2160p.mkv")
    let added = try #require(item.dateCreated)
    #expect(file.rows == [
        PageFact("Container", "MKV"), PageFact("Size", "4.4 GB"), PageFact("Duration", "2 hr 53 min"),
        PageFact("Bit Rate", "20.8 Mbps"),
        PageFact("Date Added", RequestsRules.releaseDay(added, month: .wide, year: true, timeZone: .current)),
    ])
    #expect(sections.first { $0.title == "Video" }?.rows == [
        PageFact("Codec", "HEVC, Main 10"), PageFact("Resolution", "3840 × 2160"), PageFact("Aspect Ratio", "16:9"),
        PageFact("Frame Rate", "23.976 fps"), PageFact("Dynamic Range", "Dolby Vision, HDR10"),
        PageFact("Bit Depth", "10-bit"), PageFact("Color Space", "BT.2020"), PageFact("Bit Rate", "20 Mbps"),
    ])
    #expect(sections.first { $0.title == "Audio" }?.rows == [
        PageFact("English 7.1", "Dolby TrueHD 7.1, 4.1 Mbps, Default"), PageFact("English 5.1", "Dolby Digital Plus 5.1, 640 kbps"),
    ])
    #expect(sections.last?.rows == [PageFact("English", "PGS")])
    #expect(page.facts.first { $0.label == "Audio" }?.value == "English")
}

@Test func inspectingAnotherCopyKeepsTheLanguagesOfTheMovieThatPlays() {
    let movie = pageMovie()
    var subtitle = MediaStream(type: .subtitle, index: 1, codec: "subrip", language: "fra")
    subtitle.isExternal = true
    let first = PlayableCopy(serverID: "s1", serverName: "Bristol", itemID: "movie",
        source: MediaSource(id: "one", container: nil, mediaStreams: [subtitle], path: "/films/one.mkv", bitrate: 0))
    let second = PlayableCopy(serverID: "s1", serverName: "Bristol", itemID: "movie",
        source: MediaSource(id: "two", container: nil, mediaStreams: [MediaStream(type: .audio, index: 1, language: "eng")],
            path: "/films/two.mp4", runTimeTicks: 60 * 600_000_000))
    let page = PagePresentation(merged: movie, copies: [first, second], automaticCopy: second)
    #expect(page.infoSections(copyID: nil).first?.location == "/films/two.mp4")
    #expect(page.infoSections(copyID: nil).first?.rows == [PageFact("Duration", "1 hr")])
    let inspected = page.infoSections(copyID: first.id)
    #expect(inspected.map(\.title) == ["File", "Subtitles"])
    #expect(inspected.first?.location == "/films/one.mkv")
    #expect(inspected.first?.rows == [PageFact("Duration", "1 hr 40 min")])
    #expect(inspected.last?.rows == [PageFact("French", "SRT, External")])
    #expect(page.facts == [PageFact("Audio", "English")])
    let picked = PagePresentation(merged: movie, copies: [first, second], selected: first, automaticCopy: second)
    #expect(picked.facts == [PageFact("Subtitles", "French")])
}

@Test func getInfoCountsTheWholeShowAndNamesItsServersOnce() {
    var show = pageShow()
    var other = show.representative
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    other.dateCreated = date
    show.copies.append(ItemCopy(serverID: "s2", item: other))
    other.dateCreated = date.addingTimeInterval(86_400)
    show.copies.append(ItemCopy(serverID: "s3", item: other))
    let servers = ["s1", "s2", "s3"].map { pageServer($0, transport: FakeTransport { _ in (404, Data()) }) }
    let page = PagePresentation(merged: show, copies: [], episodes: [pageEpisode(0, 1), pageEpisode(1, 1), pageEpisode(2, 1)],
        season: 1, servers: servers)
    #expect(page.episodes.count == 1 && page.infoSections(copyID: nil).isEmpty)
    #expect(page.info == [
        PageFact("Title", show.title), PageFact("Servers", ["Bristol", "Edinburgh"].formatted(.list(type: .and))),
        PageFact("Seasons", "2"), PageFact("Episodes", "3"),
        PageFact("Date Added", RequestsRules.releaseDay(date, month: .wide, year: true, timeZone: .current)),
    ])
    let empty = PagePresentation(merged: pageShow(), copies: [], servers: [servers[0]])
    #expect(empty.info == [PageFact("Title", show.title), PageFact("Server", "Bristol")])
}

@Test func getInfosCopyPickerIsNotRepeatedInTheRowsUnderIt() {
    let movie = pageMovie().representative
    let copies = [PlayableCopy(serverID: "s1", serverName: "Bristol", itemID: "movie", source: movie.mediaSources![0]),
                  PlayableCopy(serverID: "s2", serverName: "Edinburgh", itemID: "movie", source: movie.mediaSources![0])]
    let values = PagePresentation(merged: pageMovie(), copies: copies)
    #expect(values.infoCopies.count == 2)
    #expect(values.infoCopies.allSatisfy { copy in !copy.info.contains { ["Version", "Server"].contains($0.label) } })
    #expect(values.info.contains { $0.label == "Server" })
    #expect(values.infoCopies.map(\.title) == ["1080p, Bristol", "1080p, Edinburgh"])
    // Two copies one server holds at one quality: the size tells them apart.
    var encode = movie.mediaSources![0]; encode.id = "encode"; encode.size = 4_370_000_000
    let twice = PagePresentation(merged: pageMovie(), copies: [copies[0], PlayableCopy(serverID: "s1", serverName: "Bristol", itemID: "movie", source: encode)])
    #expect(twice.infoCopies.map(\.title) == ["1080p, Bristol, 9.4 GB", "1080p, Bristol, 4.4 GB"])
    // A Dolby Vision copy has one name on every iOS screen.
    var video = MediaStream(type: "Video", index: 0); video.width = 3840; video.videoRangeType = "DOVI"
    let vision = PlayableCopy(serverID: "s2", serverName: "Edinburgh", itemID: "movie", source: MediaSource(id: "vision", container: "mkv", mediaStreams: [video]))
    let dv = PagePresentation(merged: pageMovie(), copies: [copies[0], vision], selected: vision)
    #expect(dv.infoCopies[1].title == "4K Dolby Vision, Edinburgh" && dv.info.first { $0.label == "Version" }?.value == "4K Dolby Vision")
}

@Test func aTitleEveryServerAnsweredForWithNothingToPlaySaysSoWithoutTryAgain() {
    var bare = pageMovie().representative; bare.mediaSources = []
    let movie = MergedItem(id: "tmdb:1", copies: [ItemCopy(serverID: "s1", item: bare)])
    let empty = PagePresentation(merged: movie, copies: [], loaded: true)
    #expect(!empty.canPlay && empty.downNote == nil && empty.emptyNote == "No playable file")
    // A request that failed can still be tried again.
    let failed = PagePresentation(merged: movie, copies: [], loaded: true, unavailable: ["s1"])
    #expect(failed.downNote == "Couldn’t load this title" && failed.emptyNote == nil)
    let show = PagePresentation(merged: pageShow(), copies: [], loaded: true)
    #expect(show.downNote == nil && show.emptyNote == "No episodes yet")
    // Episodes that failed say so under their heading, with its Try Again.
    let noEpisodes = PagePresentation(merged: pageShow(), copies: [], loaded: true, episodesFailed: true)
    #expect(noEpisodes.downNote == nil && noEpisodes.emptyNote == nil && !noEpisodes.canPlay)
    // Still loading: nothing said yet.
    #expect(PagePresentation(merged: pageShow(), copies: [], loaded: false).emptyNote == nil)
}

@MainActor @Suite struct TitlePageCacheTests {
    @Test func prefetchAndOpenReuseDetailsUntilFreshnessExpires() async throws {
        let clock = Mutex(Date(timeIntervalSinceReferenceDate: 0))
        let cache = TitlePageCache(now: { clock.withLock { $0 } })
        let listed = pageMovie()
        let transport = PageItemGate()
        let servers = [pageServer("s1", transport: transport)]
        let partial = cache.page(listed, home: nil, opening: false)
        let prefetch = Task { await partial.prefetch(servers: servers, down: []) }
        await transport.waitForItem()
        #expect(cache.page(listed, home: nil) === partial)
        try await transport.answer()
        await prefetch.value

        let anotherList = MergedItem(id: "another-list-id", copies: listed.copies)
        let opened = cache.page(anotherList, home: nil)
        #expect(opened === partial && opened.loaded)
        await opened.load(servers: servers, down: [])
        #expect(await transport.itemRequests == 1)
        clock.withLock { $0 += PageBuilder.freshFor }
        let expired = cache.page(listed, home: nil)
        #expect(expired !== opened && !expired.loaded)
    }

    @Test func openingFromHomeSeedsTheModelWithAllKnownTitleFields() {
        let cache = TitlePageCache()
        let sparse = pageShow()
        let model = cache.page(sparse, home: nil, opening: false)
        var item = sparse.representative
        item.genres = ["Drama"]; item.productionYear = 2024; item.officialRating = "TV-14"
        item.criticRating = 92; item.communityRating = 7.5; item.childCount = 4
        item.imageTags = ["Logo": "logo"]; item.backdropImageTags = ["backdrop"]
        let listed = MergedItem(id: sparse.id, copies: [ItemCopy(serverID: "s1", item: item)])
        let home = HomeSnapshot(hero: [listed], continueWatching: [], nextUp: [],
            recentMovies: [], recentShows: [listed], savedAt: .now)
        let servers = [pageServer("s1", transport: FakeTransport { _ in (404, Data()) })]
        let values = HomePresentation(snapshot: home, watchlist: [], servers: servers, allServersDown: false, targets: [])
        let opened = cache.page(values.hero!.first!.item, home: home)
        #expect(opened === model && opened.item == item && !opened.loaded)
        let page = opened.presentation(servers: servers, destination: nil, down: [], display: .current(), hideSpoilers: false)
        #expect(page.metadata.line.parts == ["Drama", "2024", "4 Seasons"])
        #expect(page.metadata.line.rating == "TV-14" && page.metadata.line.badges.count == 2)
        #expect(page.backdrop?.url == values.hero?.first?.picture?.url)
        #expect(page.logo?.url == values.hero?.first?.logo?.url)
    }

    @Test func holdsThirtyPagesAndKeepsAStaleOneOnlyWhereItIsAskedTo() {
        func movie(_ n: Int) -> MergedItem {
            MergedItem(id: "m\(n)", copies: [ItemCopy(serverID: "s1", item: BaseItem(id: "m\(n)", name: "M", serverID: "s1", type: "Movie"))])
        }
        let cache = TitlePageCache()
        let first = cache.page(movie(0), home: nil)
        for n in 1..<30 { _ = cache.page(movie(n), home: nil) }
        #expect(cache.held(movie(0)) === first)
        _ = cache.page(movie(30), home: nil)
        #expect(cache.held(movie(0)) == nil && cache.held(movie(1)) != nil)
        // The Mac's: a page past its minute stays, and is asked for again in place.
        let clock = Mutex(Date(timeIntervalSinceReferenceDate: 0))
        let kept = TitlePageCache(droppingStale: false, now: { clock.withLock { $0 } })
        let page = kept.page(movie(0), home: nil)
        clock.withLock { $0 += PageBuilder.freshFor * 2 }
        #expect(kept.page(movie(0), home: nil) === page)
    }

    /// One server has the logo and the other not: opened by way of the other, the page wrote its name in plain letters.
    @Test func aPictureComesFromWhicheverCopyHasIt() {
        let servers = ["s1", "s2"].map { pageServer($0, transport: FakeTransport { _ in (404, Data()) }) }
        var full = BaseItem(id: "b", name: "Spring", serverID: "s2", type: "Movie")
        full.imageTags = ["Logo": "logo", "Primary": "poster"]
        let bare = BaseItem(id: "a", name: "Spring", serverID: "s1", type: "Movie")
        let copies = [bare, full].map { ItemCopy(serverID: $0.serverID, item: $0) }
        for order in [copies, copies.reversed()] {
            for down: Set<String> in [[], ["s1"], ["s2"]] {
                let item = MergedItem(id: "m", copies: order)
                #expect(HomeWords.picture(item: item, kind: .logo, servers: servers, width: 720, down: down)?.url?.path == "/Items/b/Images/Logo")
                #expect(LibraryPoster(item, servers: servers, down: down).picture?.url?.path == "/Items/b/Images/Primary")
            }
        }
        #expect(HomeWords.picture(item: MergedItem(id: "m", copies: copies), kind: .backdrop, servers: servers, width: 720) == nil)
    }

    /// With both servers away only the one it was downloaded from has its picture here: a film, or a show by its episodes.
    @Test func aDownloadedTitleShowsTheDownloadsOwnPicture() {
        let servers = ["s1", "s2"].map { pageServer($0, transport: FakeTransport { _ in (404, Data()) }) }
        func title(_ id: String, _ type: ItemKind) -> MergedItem {
            MergedItem(id: id, copies: ["s1", "s2"].map { server in
                var item = BaseItem(id: "\(id)-\(server)", name: "Spring", serverID: server, type: type)
                item.backdropImageTags = ["t"]
                return ItemCopy(serverID: server, item: item)
            })
        }
        for (title, episodes, saved) in [(title("m", .movie), [], "m-s2"), (title("show", .series), [title("e", .episode)], "e-s2")] {
            let id = Download.id(serverID: "s2", itemID: saved)
            func picture(down: Set<String>) -> String? {
                PagePresentation(merged: title, copies: [], episodes: episodes, servers: servers, down: down, saved: [id]).backdrop?.url?.path
            }
            #expect(picture(down: ["s1", "s2"]) == "/Items/\(title.id)-s2/Images/Backdrop")
            #expect(picture(down: ["s2"]) == "/Items/\(title.id)-s1/Images/Backdrop")
        }
    }

    /// Something played expires every page a view still shows, also one the cache let go of meanwhile: under a player
    /// for the length of a film, a page said Resume of what had just ended.
    @Test func whatPlayedExpiresAPageTheCacheLetGoOf() async throws {
        let answer = try JSONEncoder().encode(pageMovie().representative)
        let servers = [pageServer("s1", transport: FakeTransport { $0.url?.path == "/Items/movie" ? (200, answer) : (404, Data()) })]
        let cache = TitlePageCache(capacity: 1)
        let open = cache.page(pageMovie(), home: nil)
        await open.load(servers: servers, down: [])
        _ = cache.page(pageShow(), home: nil)
        #expect(open.isFresh && cache.held(pageMovie()) == nil)
        cache.expire()
        #expect(!open.isFresh)
    }

    /// Played while the page was still being asked for: that answer may be from before, and isn't kept as the new one.
    @Test func anAnswerFromBeforeThePlayIsAskedForAgain() async throws {
        let asked = Mutex(0)
        let servers = [pageServer("s1", transport: FakeTransport { request in
            guard request.url?.path == "/Items/movie" else { return (404, Data()) }
            let first = asked.withLock { $0 += 1; return $0 == 1 }
            return (200, try JSONEncoder().encode(pageMovie(resume: !first).representative))
        })]
        let cache = TitlePageCache()
        let page = cache.page(pageMovie(), home: nil)
        let opening = Task { await page.load(servers: servers, down: []) }
        while !page.loading { await Task.yield() }
        cache.expire()
        await page.load(servers: servers, down: [])
        await opening.value
        #expect(page.isFresh && page.merged.resumeTicks != nil && asked.withLock { $0 } == 2)
    }

    /// The season's last episode watched, the page stands at the season Play goes on with; one picked by hand stays.
    @Test func thePageFollowsPlayIntoTheNextSeason() async throws {
        let finished = Mutex(false)
        let servers = [pageServer("s1", transport: FakeTransport { request in
            guard request.url?.path == "/Shows/show/Episodes" else { return (200, try JSONEncoder().encode(pageShow().representative)) }
            let episodes = try [pageEpisode(1, 1, played: true), pageEpisode(1, 2, played: finished.withLock { $0 }), pageEpisode(2, 1)]
                .map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0.representative)) }
            return (200, try JSONSerialization.data(withJSONObject: ["Items": episodes, "TotalRecordCount": 3] as [String: Any]))
        })]
        let cache = TitlePageCache()
        let page = cache.page(pageShow(), home: nil)
        await page.load(servers: servers, down: [])
        #expect(page.season == 1)
        finished.withLock { $0 = true }
        cache.expire()
        await page.load(servers: servers, down: [])
        #expect(page.next?.representative.id == "s2e1" && page.season == 2)
        page.season = 1
        cache.expire()
        await page.load(servers: servers, down: [])
        #expect(page.season == 1)
    }

    /// Found by the title's id and a copy it shares. The id alone isn't enough: two titles without provider IDs can
    /// carry the same guessed id in two lists, and the second played the first's episode.
    @Test func aPageIsFoundByItsTitlesIdAndACopy() {
        let cache = TitlePageCache()
        let page = cache.page(pageMovie(), home: nil, opening: false)
        #expect(cache.held(pageMovie()) === page)
        #expect(cache.held(pageMovie(server: "s2")) == nil)
    }

    @Test func replacesTheLeastRecentlyUsedModelAndClearsTheAccount() {
        let cache = TitlePageCache(capacity: 2)
        let movie = cache.page(pageMovie(), home: nil)
        let show = cache.page(pageShow(), home: nil)
        #expect(cache.page(pageMovie(), home: nil) === movie)
        _ = cache.page(pageEpisode(1, 1), home: nil)
        #expect(cache.page(pageMovie(), home: nil) === movie)
        #expect(cache.page(pageShow(), home: nil) !== show)
        cache.reset()
        #expect(cache.page(pageMovie(), home: nil) !== movie)
    }

    @Test func titlePageReservesOneRatingsRowForMoviesAndShowsBeforeDetails() {
        for loaded in [false, true] {
            #expect(PagePresentation(merged: pageMovie(), copies: [], loaded: loaded).reservesRatingsRow)
            #expect(PagePresentation(merged: pageShow(), copies: [], loaded: loaded).reservesRatingsRow)
            #expect(!PagePresentation(merged: pageEpisode(1, 1), copies: [], loaded: loaded).reservesRatingsRow)
        }
    }
}

@Test func titlePrefetchGateHonorsNetworkAndPower() {
    #expect(TitlePrefetchRules.allows(lowPower: false, constrained: false, connected: true))
    #expect(!TitlePrefetchRules.allows(lowPower: true, constrained: false, connected: true))
    #expect(!TitlePrefetchRules.allows(lowPower: false, constrained: true, connected: true))
    #expect(!TitlePrefetchRules.allows(lowPower: false, constrained: false, connected: false))
    #expect(TitlePrefetchRules.maxConcurrent == 2)
}
