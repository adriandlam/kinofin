import Foundation
import KinofinKit
import KinofinTestSupport
import Synchronization
import Testing

@testable import KinofinModels

@MainActor @Suite struct WatchlistRequestsTests {
    /// Home's Watchlist row said "Not in Library" where its own page said "Requested".
    @Test func aMissingTitleSaysWhatSeerrIsDoingWithIt() {
        #expect(WatchlistRequests.missingLabel(.requested) == "Requested")
        #expect(WatchlistRequests.missingLabel(.needsApproval) == RequestRules.statusLabel(.needsApproval))
        // Seerr's word against the servers', and nothing asked for yet.
        #expect(WatchlistRequests.missingLabel(.available) == nil)
        #expect(WatchlistRequests.missingLabel(.notRequested) == nil && WatchlistRequests.missingLabel(nil) == nil)
    }

    @Test func startsOffAndKeepsSettingsForEachPairOfAccounts() async throws {
        let f = Fixture()
        await f.connect()
        f.update([movie(1)])
        #expect(!f.model.enabled && f.model.backlogCount == 1)
        f.model.setEnabled(true, onlyNew: true)
        #expect(f.model.enabled)

        let otherTrakt = Fixture(defaults: f.defaults, username: "another-person")
        let otherSeerr = Fixture(defaults: f.defaults, userID: 2)
        let otherAddress = Fixture(defaults: f.defaults, address: "https://other.example.com")
        for other in [otherTrakt, otherSeerr, otherAddress] {
            await other.connect()
            other.update([movie(1)])
            #expect(!other.model.enabled)
        }
        await f.finish()
        #expect(f.posts.isEmpty)
        #expect(
            f.defaults.persistentDomain(forName: f.suiteName)?.keys.allSatisfy {
                !$0.contains("a-trakt-person") && !$0.contains("seerr.example.com")
            } == true)
    }

    @Test func onlyNewRemembersBacklogThenRequestsAnAddition() async {
        let f = Fixture()
        await f.connect()
        f.update([movie(1), movie(2)])
        f.model.setEnabled(true, onlyNew: true)
        await f.finish()
        #expect(f.posts.isEmpty)
        f.update([movie(1), movie(2), movie(3)])
        await f.finish()
        #expect(f.posts.map(\.mediaId) == [3])
    }

    @Test func onlyNewKeepsLaterPageTitlesHandledWhenTheyMove() async {
        let phase = Mutex(0)
        let transport = FakeTransport(headers: ["X-Pagination-Page-Count": "2"]) { request in
            guard request.url?.path == "/sync/watchlist" else { return (200, Data("[]".utf8)) }
            let first = request.url?.query?.contains("page=1") == true
            let step = phase.withLock { $0 }
            if step == 1, !first { return (503, Data()) }
            let id = step == 0 ? (first ? 1 : 2) : (first && step == 2 ? 2 : 3)
            return (200, Data(traktMovie(id).utf8))
        }
        let f = Fixture()
        let trakt = traktModel(transport)
        await f.connect()
        await trakt.load()
        trakt.onConfirmedWatchlist = f.model.observeWatchlist
        await trakt.refresh()
        #expect(trakt.confirmedWatchlist?.map(\.ids.tmdb) == [1, 2])
        f.update(trakt.confirmedWatchlist ?? [])
        f.model.setEnabled(true, onlyNew: true)
        phase.withLock { $0 = 1 }
        await trakt.refresh()
        #expect(!trakt.watchlistEligible && trakt.confirmedWatchlist?.map(\.ids.tmdb) == [1, 2])
        phase.withLock { $0 = 2 }
        await trakt.refresh()
        f.update(trakt.confirmedWatchlist ?? [])
        await f.finish()
        #expect(f.posts.map(\.mediaId) == [3])
    }

    @Test(arguments: [true, false]) func anOptimisticTraktAdditionBecomesEligibleOnlyAfterTraktAcceptsIt(accepted: Bool)
        async
    {
        let transport = FakeTransport { request in
            let reply =
                accepted
                ? #"{"added":{"movies":1},"existing":{"movies":0},"not_found":{"movies":[]}}"#
                : #"{"added":{"movies":0,"shows":1},"existing":{"movies":0},"not_found":{"movies":[{"ids":{"tmdb":1}}]}}"#
            return request.httpMethod == "POST" ? (201, Data(reply.utf8)) : (200, Data("[]".utf8))
        }
        let paused = PausedTransport(base: transport, path: "/sync/watchlist", method: "POST")
        let trakt = traktModel(paused)
        await trakt.load()
        await trakt.refresh()
        let title = movie(1)
        let adding = Task { await trakt.setWatchlist(title, true) }
        await paused.waitForRequest()
        #expect(trakt.watchlist == [title] && trakt.confirmedWatchlist == [])
        await paused.resume()
        #expect(await adding.value == (accepted ? nil : .refused))
        #expect(trakt.confirmedWatchlist == (accepted ? [title] : []))
        #expect(trakt.watchlist == trakt.confirmedWatchlist)
    }

    @Test(arguments: [true, false]) func pendingRemovalOrFailedRefreshSuspendsRequests(removing: Bool) async {
        let fails = Mutex(false)
        let transport = GatedTransport(
            FakeTransport { request in
                switch request.url?.path {
                case "/sync/watchlist": return fails.withLock { $0 } ? (503, Data()) : (200, Data(traktMovie(1).utf8))
                case "/sync/watchlist/remove": return (200, Data("{}".utf8))
                default: return (200, Data("[]".utf8))
                }
            })
        let trakt = traktModel(transport)
        await trakt.load()
        await trakt.refresh()
        let f = Fixture(pauseOn: "/api/v1/movie/1")
        await f.connect()
        let revision = trakt.watchlistRevision
        f.update(
            trakt.confirmedWatchlist ?? [],
            isCurrent: {
                trakt.watchlistEligible && trakt.watchlistRevision == revision
            })
        f.model.setEnabled(true)
        await f.pause?.waitForRequest()
        fails.withLock { $0 = true }
        transport.hold { $0.url?.path == (removing ? "/sync/watchlist/remove" : "/sync/ratings/shows") }
        let change = Task {
            if removing { await trakt.setWatchlist(movie(1), false) } else { await trakt.refresh() }
        }
        await transport.untilHeld()
        #expect(transport.held == 1)
        if !removing { await waitUntil { trakt.watchlistFailed } }
        #expect(!trakt.watchlistEligible)
        #expect(removing || trakt.watchlistFailed)
        await f.pause?.resume()
        await f.finish()
        #expect(f.posts.isEmpty)
        transport.open()
        await change.value
    }

    @Test func backlogRequestUpdatesAnOpenPageAndEnablesCancel() async throws {
        let lookups = Mutex(0)
        let f = Fixture(read: { path in
            guard path == "/api/v1/movie/1",
                lookups.withLock({
                    $0 += 1
                    return $0
                }) > 2
            else { return nil }
            return (
                200,
                #"{"id":1,"title":"Movie","mediaInfo":{"status":2,"requests":[{"id":41,"status":1,"requestedBy":{"id":1}}]}}"#
            )
        })
        await f.connect()
        f.update([movie(1), movie(2)])
        let title = try #require(movie(1).seerrTitle)
        let page = f.seerr.page(title)
        f.model.setEnabled(true)
        await f.finish()
        #expect(f.posts.map(\.mediaId) == [1, 2])
        #expect([.requested, .needsApproval].contains(f.seerr.shown(title).status))
        #expect([.requested, .needsApproval].contains(page.title.hdStatus))
        #expect(Set(f.seerr.requests?.map(\.tmdbID) ?? []) == [1, 2])
        #expect(f.seerr.lastQuality == nil)
        await waitUntil { page.canCancel }
        #expect(page.cancellable == [41])
        #expect(page.title.hdStatus == .needsApproval)
    }

    @Test func ownedRequestedDeclinedPartialAndMissingTMDBAreSkipped() async {
        let f = Fixture(responses: [
            "/api/v1/movie/2": #"{"id":2,"title":"Pending 4K","mediaInfo":{"status":1,"status4k":2}}"#,
            "/api/v1/movie/3":
                #"{"id":3,"title":"Declined","mediaInfo":{"status":2,"requests":[{"id":1,"status":3}]}}"#,
            "/api/v1/tv/4": #"{"id":4,"name":"Partial","mediaInfo":{"status":4},"seasons":[{"seasonNumber":1}]}"#,
        ])
        await f.connect()
        var item = BaseItem(id: "owned", name: "Owned", serverID: "one", type: "Movie")
        item.providerIDs = ["Tmdb": "1"]
        let held = LibraryMerger.merge([[ItemCopy(serverID: "one", item: item)]])
        let list = [movie(1), movie(2), movie(3), show(4), movie(5, hasTMDB: false)]
        f.update(list, held: held)
        #expect(f.model.backlogCount == 4)
        f.model.setEnabled(true)
        await f.finish()
        f.update(list, held: held)
        await f.finish()
        #expect(f.posts.isEmpty)
        #expect(f.lookups == ["/api/v1/movie/2", "/api/v1/movie/3", "/api/v1/tv/4"])
        f.update(list.dropLast() + [movie(5)], held: held)
        await f.finish()
        #expect(f.posts.map(\.mediaId) == [5])
    }

    /// Each save writes the whole list again: one for each of 1,000 titles held the app up for a second.
    @Test func aLongListInTheLibraryIsRememberedWithOneSave() async {
        final class Counted: UserDefaults {
            var saves = 0
            override func set(_ value: Any?, forKey key: String) {
                if key.hasPrefix(Preferences.Key.watchlistRequestsPrefix.rawValue) { saves += 1 }
                super.set(value, forKey: key)
            }
        }
        let name = "kinofin-tests-watchlist-\(UUID())"
        let defaults = Counted(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let f = Fixture(defaults: defaults)
        await f.connect()
        let held = LibraryMerger.merge([
            (1...50).map { id in
                var item = BaseItem(id: "\(id)", name: "Movie \(id)", serverID: "one", type: "Movie")
                item.providerIDs = ["Tmdb": "\(id)"]
                return ItemCopy(serverID: "one", item: item)
            }
        ])
        f.update((1...50).map { movie($0) }, held: held)
        f.model.setEnabled(true)
        await f.finish()
        // The switch, and the titles.
        #expect(defaults.saves == 2)
        // All of them stay handled when they leave the library: none is asked for.
        f.update((1...51).map { movie($0) })
        await f.finish()
        #expect(f.posts.map(\.mediaId) == [51])
    }

    @Test(arguments: [
        #"{"status4k":2}"#, #"{"status":5}"#,
        #"{"status4k":2,"requests":[{"id":5,"status":3,"is4k":true}]}"#,
    ]) func finalSeerrReadSkipsARequestMadeSinceTheFirstRead(mediaInfo: String) async {
        let reads = Mutex(0)
        let f = Fixture(read: { path in
            guard path == "/api/v1/movie/1",
                reads.withLock({
                    $0 += 1
                    return $0
                }) > 1
            else { return nil }
            return (200, #"{"id":1,"title":"Movie","mediaInfo":\#(mediaInfo)}"#)
        })
        await f.connect()
        f.update([movie(1)])
        f.model.setEnabled(true)
        await f.finish()
        f.update([movie(1)])
        await f.finish()
        #expect(f.posts.isEmpty && f.lookups.count == 2)
    }

    @Test(arguments: [502, 503, 504]) func permissionAndBlocklistSkipsReachHealthyTitlesUntilAGatewayFailure(
        status: Int
    ) async {
        let f = Fixture(
            responses: ["/api/v1/auth/me": #"{"id":1,"permissions":524288}"#],
            refuse: { request, _ in
                switch request.mediaId {
                case 2: (403, #"{"message":"This media is blocklisted."}"#)
                case 4: (status, "")
                default: (201, "{}")
                }
            })
        await f.connect()
        #expect(f.seerr.requestOptions?[.movie]?.hd == nil && f.seerr.requestOptions?[.tv]?.hd != nil)
        f.update([movie(1), show(2), show(3), show(4), show(5)])
        f.model.setEnabled(true)
        await f.finish()
        #expect(f.posts.map(\.mediaId) == [2, 3, 4])
        #expect(!f.lookups.contains("/api/v1/movie/1") && !f.lookups.contains("/api/v1/tv/5"))
        #expect(f.seerr.requests?.map(\.tmdbID) == [3])
    }

    @Test func noSeasonsResponsePublishesOnlyAnExistingRequestByThisUser() async {
        let reads = Mutex<[Int: Int]>([:])
        let f = Fixture(
            read: { path in
                guard path.contains("/tv/"), let id = Int(path.suffix(1)),
                    reads.withLock({
                        $0[id, default: 0] += 1
                        return $0[id, default: 0]
                    }) > 2
                else { return nil }
                return (
                    200,
                    #"{"id":\#(id),"name":"Show","mediaInfo":{"status":2,"requests":[{"id":\#(id),"status":1,"requestedBy":{"id":\#(id)}}]}}"#
                )
            }, refuse: { _, _ in (202, #"{"message":"No seasons available to request"}"#) })
        await f.connect()
        f.update([show(1), show(2)])
        f.model.setEnabled(true)
        await f.finish()
        #expect(f.posts.map(\.mediaId) == [1, 2])
        #expect(f.lookups.count == 6)
        #expect(f.seerr.requests?.map(\.tmdbID) == [1])
        #expect(f.seerr.requests?.first?.requestIDs == [1])
    }

    /// Somebody who only scrobbles has an empty Watchlist and no list. At every start, and at each return after five
    /// minutes, all their films and shows were read to be matched with nothing.
    @Test(arguments: ["", "watchlist", "lists"]) func anEmptyWatchlistReadsNoLibrary(has: String) async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let jellyfin = FakeTransport { request in
            let film = #"{"Id":"f","Name":"Movie 1","ServerId":"s1","Type":"Movie","ProviderIds":{"Tmdb":"1"}}"#
            let isFilms = request.url?.query()?.contains("includeItemTypes=Movie") == true
            let items = request.url?.path == "/Items" && isFilms ? film : ""
            return (200, Data(#"{"Items":[\#(items)],"TotalRecordCount":\#(isFilms ? 1 : 0)}"#.utf8))
        }
        let trakt = traktModel(
            FakeTransport { request in
                let list = #"[{"name":"Rainy days","ids":{"trakt":7},"item_count":1}]"#
                return switch request.url?.path {
                case "/sync/watchlist" where has == "watchlist": (200, Data(traktMovie(1).utf8))
                case "/users/me/lists" where has == "lists": (200, Data(list.utf8))
                default: (200, Data("[]".utf8))
                }
            })
        let app = makeApp(jellyfin, folder: folder)
        let address = try #require(URL(string: "https://bristol.example.com"))
        await app.accounts.add(
            Account(
                serverID: "s1", serverName: "Bristol", baseURL: address, userID: "u", userName: "Alex",
                primaryImageTag: nil), token: "T")
        await app.session.start()
        let f = Fixture()
        let cache = HomeCache(file: folder.appending(path: "home.json"))
        let library = LibraryBrowseModel(defaults: f.defaults, cache: cache)
        let home = HomeModel(cache: cache, fetch: { _ in [] })
        library.replaceServers(app.session.servers)
        home.setWatchlist([WatchlistEntry(title: movie(9), owned: nil)], saved: true)
        await trakt.load()
        await trakt.refresh()
        await trakt.refreshLists()
        #expect(app.session.servers.count == 1 && trakt.watchlist?.count == (has == "watchlist" ? 1 : 0))
        await WatchlistShelf.update(
            trakt: trakt, library: library, home: home, accounts: app.session, requests: f.model,
            prepareRequestOptions: {})
        #expect(jellyfin.requests.contains { $0.url?.path == "/Items" } == !has.isEmpty)
        // What was taken off the list elsewhere leaves Home all the same.
        #expect(home.watchlist.map(\.owned?.title) == (has == "watchlist" ? ["Movie 1"] : []))
    }

    @Test func anIncompleteLibraryCannotEnableOrRunRequests() async {
        let f = Fixture()
        await f.connect()
        let failing = FakeTransport { _ in (503, Data()) }
        let client = JellyfinClient(
            baseURL: URL(string: "https://unavailable.example.com")!,
            identity: ClientIdentity(deviceID: "test", deviceName: "Test"), token: "fake", userID: "user",
            transport: failing)
        let library = LibraryBrowseModel(defaults: f.defaults)
        library.replaceServers([SignedInServer(id: "down", name: "Down", client: client)])
        await library.loadTraktLibrary(failing: [])
        #expect(library.traktHeld != nil && !library.traktHeldComplete)
        f.update([movie(1)], held: library.traktHeldComplete ? library.traktHeld : nil)
        #expect(f.model.backlogCount == nil)
        f.model.setEnabled(true)
        #expect(!f.model.enabled)

        f.update([])
        f.model.setEnabled(true)
        f.update([movie(1)], held: nil)
        await f.finish()
        #expect(f.posts.isEmpty && f.lookups.isEmpty)
        f.update([movie(1)])
        await f.finish()
        #expect(f.posts.map(\.mediaId) == [1])
    }

    @Test(arguments: [true, false]) func homeReusesFreshGridsUntilEnablingOrRunningRequests(showsFolders: Bool) async {
        let f = Fixture()
        await f.connect()
        let jellyfin = FakeTransport { request in
            let json =
                request.url?.path == "/UserViews"
                ? #"{"Items":[{"Id":"m","Name":"Movies","Type":"CollectionFolder","CollectionType":"movies"},{"Id":"t","Name":"TV","Type":"CollectionFolder","CollectionType":"tvshows"}],"TotalRecordCount":2}"#
                : #"{"Items":[],"TotalRecordCount":0}"#
            return (200, Data(json.utf8))
        }
        let client = JellyfinClient(
            baseURL: URL(string: "https://library.example.com")!,
            identity: ClientIdentity(deviceID: "test", deviceName: "Test"), token: "fake", userID: "user",
            transport: jellyfin)
        let folder = FileManager.default.temporaryDirectory.appending(path: "kinofin-tests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = LibraryBrowseModel(
            defaults: f.defaults, cache: HomeCache(file: folder.appending(path: "home.json")))
        library.replaceServers([SignedInServer(id: "library", name: "Library", client: client)])
        library.grid(.movies).showsFolders = showsFolders
        library.grid(.shows).showsFolders = showsFolders
        let loads = { jellyfin.requests.count { $0.url?.path == "/Items" } }
        await library.loadTraktLibrary(failing: [], force: f.model.needsFreshMatch(preparingEnable: false))
        let initial = loads()
        #expect(initial == 2)
        await library.loadTraktLibrary(failing: [], force: f.model.needsFreshMatch(preparingEnable: false))
        #expect(loads() == initial)
        await library.loadTraktLibrary(failing: [], force: f.model.needsFreshMatch(preparingEnable: true))
        #expect(loads() == initial * 2)
        f.update([])
        f.model.setEnabled(true)
        await f.finish()
        await library.loadTraktLibrary(failing: [], force: f.model.needsFreshMatch(preparingEnable: false))
        #expect(loads() == initial * 3)
    }

    @Test func quotaStopsThePassAndTheNextPassRetriesFromTheRefusedTitle() async {
        let f = Fixture(refuse: { request, attempt in
            if request.mediaId == 2 && attempt == 2 { return (403, #"{"message":"Quota reached"}"#) }
            return (201, "{}")
        })
        await f.connect()
        let list = [movie(1), movie(2), movie(3)]
        f.update(list)
        f.model.setEnabled(true)
        await f.finish()
        #expect(f.posts.map(\.mediaId) == [1, 2])
        #expect(f.lookups == ["/api/v1/movie/1", "/api/v1/movie/1", "/api/v1/movie/2", "/api/v1/movie/2"])
        f.update(list)
        await f.finish()
        #expect(f.posts.map(\.mediaId) == [1, 2, 2, 3])
    }

    @Test func titleRefusalDoesNotStopTheNextTitleAndRemovalForgetsItsHistory() async {
        let f = Fixture(refuse: { request, attempt in
            request.mediaId == 1 && attempt == 1 ? (404, "{}") : (201, "{}")
        })
        await f.connect()
        f.update([movie(1), movie(2)])
        f.model.setEnabled(true)
        await f.finish()
        f.update([movie(1)])
        await f.finish()
        f.update([movie(1), movie(2)])
        await f.finish()
        #expect(f.posts.map(\.mediaId) == [1, 2, 1, 2])
        #expect(f.transport.requests.allSatisfy { $0.httpMethod != "DELETE" })
    }

    @Test func removalIsRememberedEvenIfReaddingBeatsTheNextLibraryMatch() async {
        let f = Fixture()
        await f.connect()
        f.update([movie(1)])
        f.model.setEnabled(true)
        await f.finish()
        f.model.observeWatchlist([])
        f.update([movie(1)])
        await f.finish()
        #expect(f.posts.map(\.mediaId) == [1, 1])
    }

    enum AccountChange: CaseIterable { case trakt, disconnect, replacement }

    @Test(arguments: AccountChange.allCases) func accountChangeWhileLookingUpATitleStopsRequests(change: AccountChange)
        async
    {
        let f = Fixture(pauseOn: "/api/v1/movie/2")
        await f.connect()
        f.update([movie(1), movie(2), movie(3)])
        f.model.setEnabled(true)
        await f.pause?.waitForRequest()
        let (resolving, started) = AsyncStream<Void>.makeStream()
        let (resolvingReply, reply) = AsyncStream<Void>.makeStream()
        var replacing: Task<String?, Never>?
        switch change {
        case .trakt: f.identity.session += 1
        case .disconnect: await f.seerr.disconnectSeerr()
        case .replacement:
            let transport = f.transport
            replacing = Task {
                await f.seerr.replaceAccount {
                    f.source.read = {
                        started.finish()
                        for await _ in resolvingReply {}
                        return SeerrClient(
                            baseURL: URL(string: "https://replacement.example.com")!,
                            credential: .apiKey("replacement"), transport: transport)
                    }
                    return nil
                }
            }
            for await _ in resolving {}
            #expect(f.seerr.changingAccount && f.seerr.baseURL?.host() == "seerr.example.com")
        }
        await f.pause?.resume()
        await f.finish()
        #expect(f.posts.map(\.mediaId) == [1])
        #expect(f.lookups == ["/api/v1/movie/1", "/api/v1/movie/1", "/api/v1/movie/2"])
        reply.finish()
        if let replacing {
            #expect(await replacing.value == nil)
            #expect(!f.seerr.changingAccount && f.seerr.baseURL?.host() == "replacement.example.com")
        }
    }

    @Test func addingDuringAPassQueuesAnotherPassWithoutOverlappingRequests() async {
        let f = Fixture(pauseOn: "/api/v1/request")
        await f.connect()
        f.update([movie(1)])
        f.model.setEnabled(true)
        await f.pause?.waitForRequest()
        f.update([movie(1), movie(2)])
        #expect(f.lookups == ["/api/v1/movie/1", "/api/v1/movie/1"])
        await f.pause?.resume()
        await f.finish()
        #expect(f.posts.map(\.mediaId) == [1, 2])
    }

    @Test func sendsMovieAndShowProfilesToTheirOwnServersAndSkipsSpecials() async throws {
        let f = Fixture(responses: [
            "/api/v1/tv/3": #"{"id":3,"name":"Specials only","seasons":[{"seasonNumber":0}]}"#
        ])
        await f.connect()
        f.update([movie(1), show(2), show(3)])
        f.model.setDestination(try f.destination(.movie, quality: .hd, profile: 11), for: .movie)
        f.model.setDestination(try f.destination(.tv, quality: .uhd, profile: 41), for: .tv)
        f.model.setEnabled(true)
        await f.finish()
        #expect(
            f.posts == [
                Posted(mediaId: 1, mediaType: .movie, is4k: false, serverId: 1, profileId: 11),
                Posted(mediaId: 2, mediaType: .tv, is4k: true, seasons: [1, 3], serverId: 4, profileId: 41),
            ])
    }

    @Test func staleDestinationFallsBackManuallyAndPausesAutomaticRequests() async throws {
        let f = Fixture()
        await f.connect()
        f.update([])
        f.model.setDestination(try f.destination(.movie, quality: .uhd, profile: 21), for: .movie)
        f.model.setEnabled(true)

        let timedOut = Fixture(
            defaults: f.defaults,
            read: { path in
                path == "/api/v1/service/radarr/2" ? (504, "") : nil
            })
        await timedOut.connect()
        timedOut.update([movie(1)])
        await timedOut.finish()
        #expect(timedOut.seerr.requestOptions?[.movie]?.uhd?.profilesLoaded == false)
        #expect(timedOut.posts.isEmpty)

        let removed = Fixture(defaults: f.defaults, responses: ["/api/v1/service/radarr/2": #"{"profiles":[]}"#])
        await removed.connect()
        removed.update([movie(1)])
        await removed.finish()
        #expect(removed.posts.isEmpty && removed.model.destination(for: .movie) == nil)
        #expect(removed.model.destination(for: .movie, manual: true) == .automatic)
        #expect(await removed.model.requestManually([movie(1)]).isEmpty)
        #expect(removed.posts == [Posted(mediaId: 1, mediaType: .movie, is4k: false)])

        let noHD = Fixture(defaults: f.defaults, responses: ["/api/v1/service/radarr": "[]"])
        await noHD.connect()
        noHD.update([movie(2)])
        await noHD.finish()
        #expect(noHD.posts.isEmpty)

        let onlyHD = Fixture(defaults: f.defaults, responses: ["/api/v1/service/radarr": serverList(hd: 1, uhd: nil)])
        await onlyHD.connect()
        onlyHD.update([movie(2)])
        await onlyHD.finish()
        #expect(onlyHD.posts.isEmpty)
        onlyHD.model.setDestination(.automatic, for: .movie)
        await onlyHD.finish()
        #expect(onlyHD.posts == [Posted(mediaId: 2, mediaType: .movie, is4k: false)])
    }

    @Test func automaticDestinationUsesSeerrsDefaults() async {
        let f = Fixture()
        await f.connect()
        #expect(f.model.destination(for: .movie) == .automatic)
        #expect(await f.model.requestManually([movie(1), show(2)]).isEmpty)
        #expect(f.posts == [
            Posted(mediaId: 1, mediaType: .movie, is4k: false),
            Posted(mediaId: 2, mediaType: .tv, is4k: false, seasons: [1, 3]),
        ])
    }

    @Test func nonDefaultServerSendsBothIDsEvenForItsDefaultProfile() async throws {
        let f = Fixture(responses: ["/api/v1/service/radarr":
            #" [{"id":1,"name":"Radarr Bristol","isDefault":true,"is4k":false,"activeProfileId":10},{"id":5,"name":"Radarr Edinburgh","isDefault":false,"is4k":false,"activeProfileId":50}] "#
        ])
        await f.connect()
        let choice = try f.destination(.movie, quality: .hd, profile: 50)
        f.model.setDestination(choice, for: .movie)
        #expect(await f.model.requestManually([movie(1)]).isEmpty)
        #expect(f.posts == [Posted(mediaId: 1, mediaType: .movie, is4k: false, serverId: 5, profileId: 50)])
    }

    @Test func onlyAutomaticAndPermitted4KWithoutAdvancedPermission() {
        let server = SeerrQualityServer(serverID: 1, profileID: 10, profiles: [.init(id: 10, name: "HD-1080p")])
        let options = SeerrRequestOptions(hd: server, uhd: server, choosesProfile: false, additionalHD: [server])
        let rows = WatchlistRequests.rows(for: .movie, options: options)
        #expect(rows.map(\.title) == ["Automatic", "4K"])
        #expect(rows.allSatisfy { $0.id.server == nil && $0.id.profile == nil })
    }

    @Test func oldDestinationsDecodeAsTheSameChoices() throws {
        let decoder = JSONDecoder()
        let hd = try decoder.decode(WatchlistRequests.Destination.self, from: Data(#"{"quality":"hd"}"#.utf8))
        let uhd = try decoder.decode(WatchlistRequests.Destination.self, from: Data(#"{"quality":"uhd"}"#.utf8))
        let explicit = try decoder.decode(
            WatchlistRequests.Destination.self, from: Data(#"{"quality":"hd","server":1,"profile":11}"#.utf8))
        #expect(hd == .automatic)
        #expect(uhd.quality == .uhd && uhd.server == nil && uhd.profile == nil)
        #expect(explicit.quality == .hd && explicit.server == 1 && explicit.profile == 11)
    }

    @Test func manualConfirmationTreatsANewlyRequestedTitleAsTaken() async {
        let reads = Mutex(0)
        let f = Fixture(read: { path in
            guard path == "/api/v1/movie/1", reads.withLock({ $0 += 1; return $0 }) == 2 else { return nil }
            return (200, #"{"id":1,"title":"Movie","mediaInfo":{"status":2,"requests":[{"id":41,"status":2,"requestedBy":{"id":99}}]}}"#)
        })
        await f.connect()
        #expect(f.seerr.watchlistStatuses["movie/1"] == nil)
        #expect(await f.model.requestManually([movie(1)]).isEmpty)
        #expect(f.posts.isEmpty)
        #expect(f.seerr.watchlistStatuses["movie/1"] == .requested)
        #expect(f.seerr.requests == nil)
    }

    @Test func partialFailureReturnsOnlyTheFailedTitlesForRetry() async {
        let f = Fixture(refuse: { title, attempt in
            title.mediaId == 2 && attempt == 2 ? (403, #"{"message":"Quota reached"}"#) : (201, "{}")
        })
        await f.connect()
        let titles = [movie(1), movie(2), show(3)]
        let failures = await f.model.requestManually(titles)
        #expect(failures == [titles[1].id: .quotaReached])
        #expect(f.seerr.watchlistStatuses == ["movie/1": .requested, "tv/3": .requested])
        #expect(await f.model.requestManually(titles.filter { failures[$0.id] != nil }).isEmpty)
        #expect(f.posts.map(\.mediaId) == [1, 2, 3, 2])
    }

    /// Asked for one after another, thirty titles held the sheet for five minutes once Seerr had gone silent.
    @Test func aSilentSeerrEndsTheRequestsAtOnce() async {
        let f = Fixture(read: { if $0.hasSuffix("/movie/2") { throw SeerrError.unreachable }; return nil })
        await f.connect()
        let titles = [movie(1), movie(2), show(3), movie(4)]
        let failures = await f.model.requestManually(titles)
        #expect(failures == [titles[1].id: .unreachable, titles[2].id: .unreachable, titles[3].id: .unreachable])
        #expect(f.posts.map(\.mediaId) == [1] && !f.lookups.contains("/api/v1/tv/3"))
    }

    @Test func aHandRequestedTitleIsHandledWhenAutomaticRequestsRun() async {
        let f = Fixture()
        await f.connect()
        let title = movie(1)
        #expect(await f.model.requestManually([title]).isEmpty)
        f.update([title, movie(2)])
        f.model.setEnabled(true)
        await f.finish()
        #expect(f.posts.map(\.mediaId) == [1, 2])
        #expect(f.lookups.filter { $0 == "/api/v1/movie/1" }.count == 2)
    }

    @Test func manualConfirmationWaitsForAnAutomaticPostAlreadyInFlight() async {
        let f = Fixture(pauseOn: "/api/v1/request")
        await f.connect()
        let title = movie(1)
        f.update([title])
        f.model.setEnabled(true)
        await f.pause?.waitForRequest()
        let manual = Task { await f.model.requestManually([title]) }
        await f.pause?.resume()
        #expect(await manual.value.isEmpty)
        #expect(f.posts.map(\.mediaId) == [1])
    }

    @Test func relaunchKeepsChoicesAndDoesNotRepeatRequests() async throws {
        let f = Fixture()
        await f.connect()
        f.update([movie(1)])
        let choice = try f.destination(.movie, quality: .uhd, profile: 21)
        f.model.setDestination(choice, for: .movie)
        f.model.setEnabled(true)
        await f.finish()
        #expect(f.posts.map(\.mediaId) == [1])

        let relaunched = Fixture(defaults: f.defaults)
        await relaunched.connect()
        relaunched.update([movie(1)])
        await relaunched.finish()
        #expect(relaunched.model.enabled)
        #expect(relaunched.model.destination(for: .movie) == choice)
        #expect(relaunched.posts.isEmpty && relaunched.lookups.isEmpty)
    }
}

@MainActor private func traktModel(_ transport: any HTTPTransport) -> TraktModel {
    let token = TraktToken(accessToken: "fake", refreshToken: "fake", expiresAt: .distantFuture, username: "person")
    let secret = String(decoding: try! JSONEncoder().encode(token), as: UTF8.self)
    return TraktModel(
        app: TraktApp(clientID: "client", redirectURI: "kinofin://trakt"), secret: { secret },
        setSecret: { _ in }, transport: transport, servers: { [] },
        defaults: testDefaults(suiteName: "kinofin-tests-trakt-\(UUID())")!,
        queueFolder: FileManager.default.temporaryDirectory.appending(path: "kinofin-tests-\(UUID())"))
}

private func traktMovie(_ id: Int) -> String {
    #"[{"type":"movie","movie":{"title":"Movie \#(id)","ids":{"trakt":\#(id),"tmdb":\#(id)}}}]"#
}

private func movie(_ id: Int, hasTMDB: Bool = true) -> TraktTitle {
    TraktTitle(kind: .movie, title: "Movie \(id)", year: nil, ids: TraktIDs(trakt: id, tmdb: hasTMDB ? id : nil))
}

private func show(_ id: Int) -> TraktTitle {
    TraktTitle(kind: .show, title: "Show \(id)", year: nil, ids: TraktIDs(trakt: id, tmdb: id))
}

private struct Posted: Decodable, Equatable {
    let mediaId: Int
    let mediaType: SeerrMediaType
    let is4k: Bool
    var seasons: [Int]?
    var serverId: Int?
    var profileId: Int?
}

private func serverList(hd: Int, uhd: Int?) -> String {
    let hd = #"{"id":\#(hd),"isDefault":true,"is4k":false,"activeProfileId":\#(hd * 10)}"#
    let uhd = uhd.map { #"{"id":\#($0),"isDefault":true,"is4k":true,"activeProfileId":\#($0 * 10)}"# }
    return "[" + [hd, uhd].compactMap { $0 }.joined(separator: ",") + "]"
}

@MainActor private final class Fixture {
    final class ClientSource {
        var read: @MainActor () async -> SeerrClient?
        init(_ client: SeerrClient) { read = { client } }
    }

    final class Identity {
        let username: String
        var session = 0
        init(_ username: String) { self.username = username }
    }

    let suiteName = "kinofin-tests-watchlist-\(UUID())"
    let defaults: UserDefaults
    let transport: FakeTransport
    let pause: PausedTransport?
    let identity: Identity
    let source: ClientSource
    let seerr: SeerrModel
    let model: WatchlistRequests

    init(
        defaults: UserDefaults? = nil, username: String = "a-trakt-person", userID: Int = 1,
        address: String = "https://seerr.example.com",
        responses: [String: String] = [:], pauseOn: String? = nil,
        read: @escaping @Sendable (String) throws -> (Int, String)? = { _ in nil },
        refuse: @escaping @Sendable (Posted, Int) -> (Int, String) = { _, _ in (201, "{}") }
    ) {
        let attempts = Mutex(0)
        let transport = FakeTransport { request in
            let path = request.url!.path
            if path == "/api/v1/request", request.httpMethod == "POST", let body = request.httpBody {
                let posted = try JSONDecoder().decode(Posted.self, from: body)
                let attempt = attempts.withLock {
                    $0 += 1
                    return $0
                }
                let (status, reply) = refuse(posted, attempt)
                return (status, Data(reply.utf8))
            }
            if let (status, reply) = try read(path) { return (status, Data(reply.utf8)) }
            let id = Int(request.url!.lastPathComponent) ?? 0
            let reply =
                responses[path]
                ?? {
                    switch path {
                    case "/api/v1/auth/me": #"{"id":\#(userID),"permissions":2}"#
                    case "/api/v1/service/radarr": serverList(hd: 1, uhd: 2)
                    case "/api/v1/service/sonarr": serverList(hd: 3, uhd: 4)
                    case let path where path.contains("/service/"):
                        #"{"profiles":[{"id":\#(id * 10),"name":"Default Profile"},{"id":\#(id * 10 + 1),"name":"Alternate"}]}"#
                    case let path where path.contains("/movie/"): #"{"id":\#(id),"title":"Movie"}"#
                    case let path where path.contains("/tv/"):
                        #"{"id":\#(id),"name":"Show","seasons":[{"seasonNumber":0},{"seasonNumber":1},{"seasonNumber":3}]}"#
                    default: "{}"
                    }
                }()
            return (200, Data(reply.utf8))
        }
        let pause = pauseOn.map { PausedTransport(base: transport, path: $0) }
        let client = SeerrClient(
            baseURL: URL(string: address)!, credential: .apiKey("fake-key"), transport: pause as (any HTTPTransport)? ?? transport)
        let source = ClientSource(client)
        let seerr = SeerrModel { await source.read() }
        let identity = Identity(username)
        let defaults = defaults ?? testDefaults(suiteName: suiteName)!
        self.defaults = defaults
        self.transport = transport
        self.pause = pause
        self.identity = identity
        self.source = source
        self.seerr = seerr
        model = WatchlistRequests(seerr: seerr, defaults: defaults) { (identity.username, identity.session) }
    }

    var posts: [Posted] {
        transport.requests.filter { $0.httpMethod == "POST" }.compactMap(\.httpBody).compactMap {
            try? JSONDecoder().decode(Posted.self, from: $0)
        }
    }
    var lookups: [String] {
        transport.requests.compactMap { $0.url?.path }.filter { $0.contains("/movie/") || $0.contains("/tv/") }
    }

    func connect() async { await seerr.loadRequestOptions() }
    func finish() async { await model.running?.value }
    func update(
        _ titles: [TraktTitle], held: [MergedItem]? = [], isCurrent: @escaping @MainActor () -> Bool = { true }
    ) {
        model.update(watchlist: titles, library: held.map(WatchlistShelf.Index.init), isCurrent: isCurrent)
    }

    func destination(_ type: SeerrMediaType, quality: RequestQuality, profile: Int) throws
        -> WatchlistRequests.Destination
    {
        let options = try #require(seerr.requestOptions?[type])
        return try #require(
            WatchlistRequests.rows(for: type, options: options).first {
                $0.id.quality == quality && $0.id.profile == profile
            }?.id)
    }
}

actor PausedTransport: HTTPTransport {
    let base: FakeTransport
    let path: String
    let method: String?
    private var reached: CheckedContinuation<Void, Never>?
    private var paused: CheckedContinuation<Void, Never>?
    private var used = false

    init(base: FakeTransport, path: String, method: String? = nil) {
        self.base = base
        self.path = path
        self.method = method
    }

    func waitForRequest() async {
        if !used { await withCheckedContinuation { reached = $0 } }
    }

    func resume() {
        paused?.resume()
        paused = nil
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if !used, request.url?.path == path, method == nil || request.httpMethod == method {
            used = true
            await withCheckedContinuation {
                paused = $0
                reached?.resume()
                reached = nil
            }
        }
        return try await base.send(request)
    }
}
