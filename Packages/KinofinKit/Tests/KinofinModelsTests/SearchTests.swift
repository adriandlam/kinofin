import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

private func searchItem(_ name: String, type: String = "Movie", server: String = "s1", year: Int? = nil, played: Bool = false) -> MergedItem {
    var item = BaseItem(id: "\(server)-\(name)", name: name, serverID: server, type: ItemKind(rawValue: type))
    item.productionYear = year
    item.providerIDs = ["Tmdb": name]
    item.userData = UserData(played: played)
    return MergedItem(id: name, copies: [ItemCopy(serverID: server, item: item)])
}
private func searchDefaults() -> UserDefaults {
    let name = "search-\(UUID().uuidString)"
    let defaults = testDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}
private func items(_ list: [BaseItem]) throws -> Data {
    let json: [String: Any] = ["Items": try list.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) }, "TotalRecordCount": list.count]
    return try JSONSerialization.data(withJSONObject: json)
}
/// A server answering its search with `titles` and its people search with `people`; nil answers nothing.
private func searchServer(_ id: String, titles: [BaseItem]? = nil, people: [BaseItem] = []) -> SignedInServer {
    let transport = FakeTransport { request in
        guard let titles else { return (500, Data()) }
        return (200, try items(request.url?.path == "/Persons" ? people : titles))
    }
    return SignedInServer(id: id, name: id, client: JellyfinClient(baseURL: URL(string: "https://\(id).example.com")!,
        identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "token", userID: "alex", transport: transport))
}
private func seerrTitle(_ name: String, type: SeerrMediaType = .movie, status: SeerrStatus = .notRequested) -> SeerrTitle {
    SeerrTitle(tmdbID: name.count, mediaType: type, title: name, year: 2025, posterPath: nil, backdropPath: nil, overview: nil,
        status: status, download: nil)
}

@Suite struct SearchGroupingTests {
    @Test func theGroupsComeInTheMacsOrderWithNoActions() {
        var results = SearchResults()
        results.top = [searchItem("Harbour Lights", type: "Series"), searchItem("Second Harbour")]
        results.episodes = [searchItem("The Harbour Master", type: "Episode")]
        results.collections = [searchItem("Harbour Collection", type: "BoxSet")]
        results.playlists = [searchItem("Harbour Nights", type: "Playlist")]
        results.people = [searchItem("Ines Harborough", type: "Person")]
        let values = SearchPresentation(term: "har", results: results, nothingFound: false, recent: [],
            seerr: [seerrTitle("Safe Harbour")], hasSeerr: true, seerrSettled: true, servers: [])
        guard case .results(let sections) = values.content else { Issue.record("no results"); return }
        #expect(sections.map(\.title) == ["TV Shows", "Movies", "Episodes", "Collections", "Playlists", "People", "Not in Your Library"])
    }

    @Test func moviesAndShowsAreSplitEachOnceBestMatchFirst() {
        var results = SearchResults()
        results.top = [searchItem("Harbour Show 1", type: "Series")] + (1...5).map { searchItem("Harbour \($0)") }
            + [searchItem("Harbour Show 2", type: "Series")]
        let values = SearchPresentation(term: "har", results: results, nothingFound: false, recent: [],
            seerr: nil, hasSeerr: false, seerrSettled: true, servers: [])
        guard case .results(let sections) = values.content, case .titles(let shows) = sections.first?.rows,
              case .titles(let movies) = sections.last?.rows else { Issue.record("no results"); return }
        #expect(sections.map(\.title) == ["TV Shows", "Movies"] && shows.count == 2 && movies.count == 5)
        results.top = [searchItem("Harbour 1")]
        let one = SearchPresentation(term: "har", results: results, nothingFound: false, recent: [],
            seerr: nil, hasSeerr: false, seerrSettled: true, servers: [])
        guard case .results(let only) = one.content else { Issue.record("no results"); return }
        #expect(only.map(\.title) == ["Movies"])
    }

    @Test func seerrsMatchesComeLastOnceEach() {
        var results = SearchResults()
        results.top = [searchItem("Harbour Lights", type: "Series")]
        let values = SearchPresentation(term: "har", results: results, nothingFound: false, recent: [],
            seerr: [seerrTitle("Safe Harbour"), seerrTitle("Safe Harbour")], hasSeerr: true, seerrSettled: true, servers: [])
        guard case .results(let sections) = values.content, case .seerr(let rows) = sections.last?.rows else { Issue.record("no Seerr group"); return }
        #expect(sections.last?.title == "Not in Your Library" && rows.map(\.name) == ["Safe Harbour"])
    }

    @Test func withoutSeerrThereIsNoGroupToRequestFrom() {
        var results = SearchResults()
        results.top = [searchItem("Harbour Lights", type: "Series")]
        let values = SearchPresentation(term: "har", results: results, nothingFound: false, recent: [],
            seerr: nil, hasSeerr: false, seerrSettled: true, servers: [])
        guard case .results(let sections) = values.content else { Issue.record("no results"); return }
        #expect(!sections.contains { if case .seerr = $0.rows { true } else { false } })
        #expect(!sections.contains { $0.title.contains("Seerr") || $0.title == SearchPresentation.requestTitle })
    }

    @Test func nothingTypedShowsOnlyTheFiveNewestRecentSearches() {
        let values = SearchPresentation(term: "  ", results: nil, nothingFound: false, recent: ["harbour"],
            seerr: nil, hasSeerr: false, seerrSettled: false, servers: [])
        #expect(values.content == .start(recent: ["harbour"]))
        let kept = (1...8).map { "term \($0)" }
        let older = SearchPresentation(term: "", results: nil, nothingFound: false, recent: kept,
            seerr: nil, hasSeerr: false, seerrSettled: false, servers: [])
        #expect(RecentSearches.limit == 5 && older.content == .start(recent: Array(kept.prefix(5))))
    }

    @Test func eachRowReadsItsTitleAndKind() {
        #expect(SearchTitleRow(searchItem("Harbour Lights", type: "Series", year: 2024), servers: []).accessibilityLabel == "Harbour Lights, TV Show, 2024")
        #expect(SearchTitleRow(searchItem("Harbour Lights", type: "Series", year: 2024), servers: []).detail == "TV Show, 2024")
        // Under a Movies or TV Shows heading the tile shows the year alone; VoiceOver still hears the kind.
        let underHeading = SearchTitleRow(searchItem("Harbour Lights", type: "Series", year: 2024), servers: [], showsKind: false)
        #expect(underHeading.detail == "2024" && underHeading.accessibilityLabel == "Harbour Lights, TV Show, 2024")
        var episode = BaseItem(id: "e", name: "Harbour Day", serverID: "s1", type: "Episode")
        (episode.seriesName, episode.parentIndexNumber, episode.indexNumber) = ("Harbour Lights", 1, 9)
        let row = SearchTitleRow(MergedItem(id: "e", copies: [ItemCopy(serverID: "s1", item: episode)]), servers: [])
        // VoiceOver hears the show and number the tile shows, so two "Pilot"s differ.
        #expect(row.title == "Harbour Day")
        #expect(row.detail == "Harbour Lights, S1, E9" && row.accessibilityLabel == "Harbour Day, Harbour Lights, S1, E9")
        #expect(SearchTitleRow(searchItem("Harbour Collection", type: "BoxSet"), servers: []).accessibilityLabel == "Harbour Collection, Collection")
        // Two servers' playlists can share a name: with several servers, each says whose it is.
        let list = searchItem("Harbour Nights", type: "Playlist"), servers = [searchServer("s1"), searchServer("s2")]
        #expect(SearchTitleRow(list, servers: servers, showsKind: false).detail == "s1")
        #expect(SearchTitleRow(list, servers: servers).accessibilityLabel == "Harbour Nights, Playlist, s1")
        #expect(SearchTitleRow(list, servers: [servers[0]], showsKind: false).detail == "")
        let seerr = SearchSeerrRow(seerrTitle("Safe Harbour"), sending: false, sent: false)
        #expect(seerr.accessibilityLabel == "Safe Harbour, Movie" && seerr.requestLabel == "Request Safe Harbour" && seerr.request == .offer)
        let asked = SearchSeerrRow(seerrTitle("Safe Harbour"), sending: false, sent: true)
        // Once asked for, the tile says so where its kind was, and keeps its year.
        #expect(asked.request == .sent("Requested") && asked.detail == "2025, Requested"
            && asked.accessibilityLabel == "Safe Harbour, Movie, 2025, Requested")
    }

    @Test func hideSpoilersBlursAnEpisodeAfterTheOneYoureOn() {
        func episode(_ number: Int) -> MergedItem {
            var item = BaseItem(id: "e\(number)", name: "Episode \(number)", serverID: "s1", type: "Episode")
            (item.seriesID, item.parentIndexNumber, item.indexNumber) = ("show", 1, number)
            return MergedItem(id: item.id, copies: [ItemCopy(serverID: "s1", item: item)])
        }
        var results = SearchResults()
        results.episodes = [episode(4)]
        func hidden(on: Bool, known: [MergedItem]) -> [Bool] {
            let values = SearchPresentation(term: "ep", results: results, nothingFound: false, recent: [], seerr: nil, hasSeerr: false,
                seerrSettled: true, servers: [], hideSpoilers: on, known: known)
            guard case .results(let sections) = values.content, case .episodes(let rows) = sections.first?.rows else { return [] }
            return rows.map(\.hidden)
        }
        #expect(hidden(on: true, known: [episode(2)]) == [true])
        #expect(hidden(on: false, known: [episode(2)]) == [false])
        // Nothing earlier known: it's where you are.
        #expect(hidden(on: true, known: []) == [false])
        results.episodes.append(episode(2))
        #expect(hidden(on: true, known: []) == [true, false])
    }

    @MainActor @Test func everyServersHitsMergeIntoOneTilePerTitleWithOneServerDown() async {
        var a = BaseItem(id: "a", name: "Harbour Lights", serverID: "s1", type: "Series"); a.providerIDs = ["Tmdb": "1"]
        var b = BaseItem(id: "b", name: "Harbour Lights", serverID: "s2", type: "Series"); b.providerIDs = ["Tmdb": "1"]
        let episode = BaseItem(id: "e", name: "Harbour Day", serverID: "s2", type: "Episode")
        let person = BaseItem(id: "p", name: "Ines Harborough", serverID: "s1", type: "Person")
        let servers = [searchServer("s1", titles: [a], people: [person]), searchServer("s2", titles: [b, episode]), searchServer("s3")]
        let results = await SearchBuilder.library("har", servers: servers, failing: ["s3"]) { [searchItem("Harbourside")] }
        #expect(results.top.map(\.title) == ["Harbour Lights", "Harbourside"])
        #expect(results.top[0].copies.map(\.serverID) == ["s1", "s2"])
        #expect(results.episodes.map(\.title) == ["Harbour Day"] && results.people.map(\.title) == ["Ines Harborough"])
        #expect(results.groups == [.top, .episodes, .people])
    }
}

@Suite struct RecentSearchesTests {
    @Test func keptNewestFirstOnceEachAndCleared() {
        let defaults = searchDefaults()
        let recent = RecentSearches(defaults: defaults)
        recent.add("harbour")
        recent.add("night ferry")
        recent.add("  ")
        #expect(recent.add("Harbour ") == ["Harbour", "night ferry"])
        for index in 0..<20 { recent.add("term \(index)") }
        #expect(recent.read().count == RecentSearches.limit && recent.read().first == "term 19")
        #expect(RecentSearches(defaults: defaults).read() == recent.read())
        recent.clear()
        #expect(recent.read().isEmpty)
    }

    @Test func oneTermSwipedAwayLeavesTheRest() {
        let recent = RecentSearches(defaults: searchDefaults())
        recent.add("harbour")
        recent.add("night ferry")
        #expect(recent.remove("HARBOUR") == ["night ferry"])
        #expect(recent.read() == ["night ferry"])
    }
}

@Suite struct RequestRulesTests {
    private let hd = SeerrQualityServer(serverID: 1, profileID: 4, profiles: [SeerrProfile(id: 4, name: "HD-1080p")])
    private let uhd = SeerrQualityServer(serverID: 2, profileID: 7, profiles: [SeerrProfile(id: 7, name: "UHD")])

    /// The owner's Seerr: one profile per quality, named like it. Plain rows, no headers, no "Default".
    @Test func oneProfileEachIsAPlainRow() {
        let named = SeerrRequestOptions(
            hd: SeerrQualityServer(serverID: 1, profileID: 4, profiles: [SeerrProfile(id: 4, name: "1080p")]),
            uhd: SeerrQualityServer(serverID: 2, profileID: 7, profiles: [SeerrProfile(id: 7, name: "4K")]), choosesProfile: true)
        #expect(RequestRules.menuLines(seerrTitle("Safe Harbour"), options: named) == [
            .quality(.hd, detail: nil, open: true), .quality(.uhd, detail: nil, open: true),
            .quality(.both, detail: nil, open: true),
        ])
        // A profile named otherwise still says which it is.
        #expect(RequestRules.menuLines(seerrTitle("Safe Harbour"), options: SeerrRequestOptions(hd: hd, uhd: nil, choosesProfile: true))
            == [.quality(.hd, detail: "HD-1080p", open: true)])
    }

    @Test func severalProfilesKeepTheirHeader() {
        let choosing = SeerrQualityServer(serverID: 1, profileID: 4, profiles: [SeerrProfile(id: 4, name: "1080p"), SeerrProfile(id: 5, name: "Remux")])
        let lines = RequestRules.menuLines(seerrTitle("Safe Harbour"), options: SeerrRequestOptions(hd: choosing, uhd: uhd, choosesProfile: true))
        #expect(lines.map(\.quality) == [.hd, .uhd, .both])
        #expect(lines[0] == .profiles(.hd, title: "1080p", [
            RequestMenuProfile(id: 4, name: "1080p", note: "Default"), RequestMenuProfile(id: 5, name: "Remux", note: nil),
        ], open: true))
        #expect(lines[1] == .quality(.uhd, detail: "UHD", open: true))
        // Not allowed to choose: plain rows whatever Seerr has.
        let plain = RequestRules.menuLines(seerrTitle("Safe Harbour"), options: SeerrRequestOptions(hd: choosing, uhd: nil, choosesProfile: false))
        #expect(plain == [.quality(.hd, detail: nil, open: true)])
    }

    private func named(_ id: Int, _ name: String?, profiles: [String] = ["HD-1080p"], loaded: Bool = true) -> SeerrQualityServer {
        SeerrQualityServer(serverID: id, profileID: id * 10, profiles: profiles.enumerated().map { SeerrProfile(id: id * 10 + $0.offset, name: $0.element) },
            name: name, profilesLoaded: loaded)
    }

    /// The owner's "Pressing request doesn't show which server?": a one-row quality says its server under it, a
    /// quality listing its profiles says it in the header.
    @Test func theServerIsNamedWhereverSeerrGaveOne() {
        let title = seerrTitle("Safe Harbour")
        let plain = SeerrRequestOptions(hd: named(1, "Bristol"), uhd: named(2, "4K"), choosesProfile: false)
        #expect(RequestRules.menuLines(title, options: plain) == [
            .quality(.hd, detail: "Bristol", open: true),
            // A name that only repeats the quality is left off; the profile says which it is, as before.
            .quality(.uhd, detail: "HD-1080p", open: true),
            .quality(.both, detail: "HD-1080p and HD-1080p", open: true),
        ])
        let choosing = SeerrRequestOptions(hd: named(1, "Bristol", profiles: ["HD-1080p", "Remux"]), uhd: nil, choosesProfile: true)
        #expect(RequestRules.menuLines(title, options: choosing) == [
            .profiles(.hd, title: "Bristol", [
                RequestMenuProfile(id: 10, name: "HD-1080p", note: "Default"), RequestMenuProfile(id: 11, name: "Remux", note: nil),
            ], open: true),
        ])
    }

    /// The owner's servers, 2026-12-21: 1080p on one, 4K and 1080p on the other. Each is a header over its own, neither
    /// with a quality beside it that a profile under it contradicts, and both at once says where it goes.
    @MainActor @Test func oneServerWithSeveralProfilesPutsEveryServerInAHeader() {
        let title = seerrTitle("Safe Harbour")
        var options = SeerrRequestOptions(hd: named(1, "Bristol", profiles: ["1080p"]), uhd: named(2, "Edinburgh", profiles: ["4K", "1080p"]),
            choosesProfile: true)
        #expect(RequestRules.menuLines(title, options: options) == [
            .profiles(.hd, title: "Bristol", [RequestMenuProfile(id: 10, name: "1080p", note: nil)], open: true),
            .profiles(.uhd, title: "Edinburgh", [
                RequestMenuProfile(id: 20, name: "4K", note: "Default"), RequestMenuProfile(id: 21, name: "1080p", note: nil),
            ], open: true),
            .quality(.both, detail: "Bristol and Edinburgh", open: true),
        ])
        #expect(WatchlistRequests.rows(for: .movie, options: options).map(\.title)
            == ["Automatic", "4K", "Bristol, 1080p", "Edinburgh, 4K", "Edinburgh, 1080p"])
        // Two servers of one name are told apart by their quality.
        options.uhd?.name = "Bristol"
        #expect(RequestRules.menuLines(title, options: options).compactMap { line -> String? in
            if case .profiles(_, _, let header, _, _) = line { header } else { nil }
        } == ["Bristol, 1080p", "Bristol, 4K"])
        // Nobody to choose: a row each, its server under it.
        options = SeerrRequestOptions(hd: options.hd, uhd: named(2, "Edinburgh", profiles: ["4K", "1080p"]), choosesProfile: false)
        #expect(RequestRules.menuLines(title, options: options) == [
            .quality(.hd, detail: "Bristol", open: true), .quality(.uhd, detail: "Edinburgh", open: true),
            .quality(.both, detail: "Bristol and Edinburgh", open: true),
        ])
    }

    /// Seerr's other servers are destinations too, for someone who may choose where a request goes, once their
    /// profiles loaded; an unnamed one goes by its kind and number.
    @Test func seerrsOtherServersAreOfferedOnlyToSomeoneWhoMayChoose() {
        let title = seerrTitle("Safe Harbour")
        var options = SeerrRequestOptions(hd: named(1, "Bristol"), uhd: nil, choosesProfile: true,
            additionalHD: [named(3, "Cardiff", profiles: ["HD-1080p", "Remux"]), named(4, nil), named(5, "Bath", loaded: false)])
        let lines = RequestRules.menuLines(title, options: options)
        #expect(lines == [
            .profiles(.hd, title: "Bristol", [RequestMenuProfile(id: 10, name: "HD-1080p", note: nil)], open: true),
            .profiles(.hd, server: 3, title: "Cardiff", [
                RequestMenuProfile(id: 30, name: "HD-1080p", note: "Default"), RequestMenuProfile(id: 31, name: "Remux", note: nil),
            ], open: true),
            .profiles(.hd, server: 4, title: "Radarr 4", [RequestMenuProfile(id: 40, name: "HD-1080p", note: nil)], open: true),
        ])
        #expect(Set(lines.map(\.id)).count == 3)
        // More than one open destination is a choice: no one click.
        #expect(RequestRules.oneClick(title, options: options) == nil)
        #expect(RequestRules.servers(.hd, options: options).map(\.serverID) == [1, 3, 4])
        options.choosesProfile = false
        #expect(RequestRules.menuLines(title, options: options) == [.quality(.hd, detail: "Bristol", open: true)])
        #expect(RequestRules.oneClick(title, options: options) == .hd)
        #expect(RequestRules.servers(.hd, options: options).map(\.serverID) == [1])
    }

    /// A quality asked for already is one closed row with its reason, whatever servers and profiles it has.
    @Test func aTakenQualityOffersNoServers() {
        var asked = seerrTitle("Safe Harbour", status: .requested)
        asked.hdStatus = .requested
        let options = SeerrRequestOptions(hd: named(1, "Bristol", profiles: ["HD-1080p", "Remux"]), uhd: named(2, "Edinburgh"), choosesProfile: true,
            additionalHD: [named(3, "Cardiff")], additionalUHD: [named(6, "Leeds")])
        #expect(RequestRules.menuLines(asked, options: options) == [
            .quality(.hd, detail: "Requested", open: false),
            .quality(.uhd, detail: "Edinburgh", open: true),
            .quality(.uhd, server: 6, detail: "Leeds", open: true),
        ])
        var inLibrary = asked
        inLibrary.hdStatus = .available
        #expect(RequestRules.menuLines(inLibrary, options: options).first == .quality(.hd, detail: "In Library", open: false))
        let rows = RequestPagePresentation(title: asked, choices: RequestRules.choices(asked, options: options, profiles: [:]),
            options: options, canRequest: true).choices
        #expect(rows.map { $0.servers.map(\.serverID) } == [[], [2, 6]])
    }

    /// What a pick sends: nothing for Seerr's default left as it is; a changed profile with its server; one of
    /// Seerr's other servers always with a profile, the picked one or its own. Both goes to the defaults.
    @Test func aPickSendsItsServerAndProfile() {
        let title = seerrTitle("Safe Harbour")
        let options = SeerrRequestOptions(hd: named(1, "Bristol", profiles: ["HD-1080p", "Remux"]), uhd: named(2, "Edinburgh"), choosesProfile: true,
            additionalHD: [named(3, "Cardiff", profiles: ["HD-1080p", "Remux"])])
        func sent(_ quality: RequestQuality, profiles: [Bool: Int] = [:], target: RequestTarget? = nil) -> [[Int?]] {
            RequestRules.requests(title, quality: quality, seasons: nil, options: options, profiles: profiles, target: target)
                .map { [$0.request.serverID, $0.request.profileID] }
        }
        #expect(sent(.hd) == [[nil, nil]])
        #expect(sent(.hd, profiles: [false: 10]) == [[nil, nil]])
        #expect(sent(.hd, profiles: [false: 11]) == [[1, 11]])
        #expect(sent(.hd, target: RequestTarget(server: 3, profile: 31)) == [[3, 31]])
        #expect(sent(.hd, target: RequestTarget(server: 3)) == [[3, 30]])
        // A profile that server doesn't have is not sent in its name.
        #expect(sent(.hd, target: RequestTarget(server: 3, profile: 99)) == [[3, 30]])
        // A server Seerr doesn't list for the quality is no pick at all.
        #expect(sent(.uhd, target: RequestTarget(server: 3, profile: 31)) == [[nil, nil]])
        #expect(sent(.both, profiles: [false: 11], target: RequestTarget(server: 3, profile: 31)) == [[1, 11], [nil, nil]])
        var plain = options
        plain.choosesProfile = false
        #expect(RequestRules.requests(title, quality: .hd, seasons: nil, options: plain, profiles: [false: 11], target: RequestTarget(server: 3))
            .allSatisfy { $0.request.serverID == nil && $0.request.profileID == nil })
        #expect(RequestRules.server(.hd, options: options, target: RequestTarget(server: 3))?.name == "Cardiff")
        #expect(RequestRules.server(.hd, options: options, target: nil)?.name == "Bristol")
    }

    /// The Request page's "…" offers Trakt's watchlist and rating, as a library title's menu does, by TMDB number.
    @Test func aRequestPageOffersTrakt() {
        #expect(TraktRules.requestEntries(watchlisted: nil).isEmpty)
        #expect(TraktRules.requestEntries(watchlisted: false) == [.addToWatchlist, .rateOnTrakt])
        #expect(TraktRules.requestEntries(watchlisted: true) == [.removeFromWatchlist, .rateOnTrakt])
        let show = TraktRules.title(seerrTitle("Tidewater", type: .tv))
        #expect(show.kind == .show && show.ids.tmdb == "Tidewater".count && show.title == "Tidewater")
        #expect(TraktRules.title(seerrTitle("Safe Harbour")).kind == .movie)
    }

    @Test func oneClickAsksAsTheMacsTileDoes() {
        let title = seerrTitle("Safe Harbour")
        #expect(RequestRules.oneClick(title, options: nil) == .hd)
        #expect(RequestRules.oneClick(title, options: SeerrRequestOptions(hd: nil, uhd: uhd, choosesProfile: false)) == .uhd)
        #expect(RequestRules.oneClick(title, options: SeerrRequestOptions(hd: hd, uhd: uhd, choosesProfile: false)) == nil)
        let choosing = SeerrQualityServer(serverID: 1, profileID: 4, profiles: [SeerrProfile(id: 4, name: "A"), SeerrProfile(id: 5, name: "B")])
        #expect(RequestRules.oneClick(title, options: SeerrRequestOptions(hd: choosing, uhd: nil, choosesProfile: true)) == nil)
        let open = RequestRules.choices(title, options: SeerrRequestOptions(hd: hd, uhd: uhd, choosesProfile: false), profiles: [:])
        #expect(open.map(\.quality) == [.hd, .uhd, .both])
        #expect(RequestRules.defaultQuality(open, last: .uhd) == .uhd && RequestRules.defaultQuality(open, last: nil) == .hd)
    }

    @Test func bothQualitiesAskOncePerCopyAndAShowForItsSeasons() {
        var show = seerrTitle("Night Ferry", type: .tv)
        show.seasons = [1, 2]
        let requests = RequestRules.requests(show, quality: .both, seasons: nil, options: nil, profiles: [:])
        #expect(requests.map(\.is4k) == [false, true])
        #expect(requests.allSatisfy { $0.request.seasons == [1, 2] && $0.request.mediaType == .tv })
    }
}

@MainActor @Suite struct LibrarySearchModelTests {
    private func model(seerr: SeerrClient?, defaults: UserDefaults = searchDefaults()) -> LibrarySearchModel {
        LibrarySearchModel(defaults: defaults, servers: { ([searchServer("s1", titles: [])], []) }, seerr: { seerr })
    }
    private func seerr(_ answer: @escaping @Sendable (URLRequest) throws -> (Int, Data)) -> SeerrClient {
        SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("key"), transport: FakeTransport(answer))
    }
    private func settle(_ model: LibrarySearchModel, _ term: String) async {
        model.search.text = term
        await model.search.settled()
        await waitUntil { model.seerrHasSettled }
    }

    @Test func withoutSeerrTheGroupIsAbsentAndNoResultsSaysTheLibrary() async {
        let model = model(seerr: nil)
        await settle(model, "harbr")
        let values = model.presentation(servers: [])
        #expect(!model.hasSeerr && model.notInLibrary == nil)
        #expect(values.content == .noResults("Nothing in your library matches “harbr”."))
    }

    @Test func seerrDownLeavesTheGroupOutWithoutAnError() async {
        let model = model(seerr: seerr { _ in (503, Data()) })
        await settle(model, "harbr")
        // Seerr wasn't searched, so No Results doesn't say it was.
        #expect(model.hasSeerr && model.notInLibrary == nil)
        #expect(model.presentation(servers: []).content == .noResults("Nothing in your library matches “harbr”."))
    }

    /// Seerr slow or dropping packets: the library's own results are there without it, and its group joins when it
    /// answers.
    @Test func theLibrarysResultsNeverWaitOnSeerr() async {
        let gate = GatedTransport(FakeTransport { _ in (200, Fixture.data("seerr-search.json")) })
        gate.hold { _ in true }
        let client = SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("key"), transport: gate)
        let server = searchServer("s1", titles: [searchItem("The Paper Fleet").representative])
        let model = LibrarySearchModel(defaults: searchDefaults(), servers: { ([server], []) }, seerr: { client })
        model.search.text = "fleet"
        await model.search.settled()
        #expect(model.results?.top.map(\.title) == ["The Paper Fleet"] && model.notInLibrary == nil && !model.nothingFound)
        gate.open()
        await waitUntil { model.notInLibrary != nil }
        #expect(model.notInLibrary?.isEmpty == false)
    }

    /// A server that is slow, or off and not known to be yet, held every result back for ten seconds. What the others
    /// found shows without it; what it adds comes after what is shown, a better match too, so nothing moves.
    @Test func aSlowServersTitlesJoinAfterTheOnesAlreadyShown() async {
        let gate = GatedTransport(FakeTransport { request in
            (200, try items(request.url?.path == "/Persons" ? [] : [searchItem("Harbour", server: "s1").representative]))
        })
        gate.hold { _ in true }
        let slow = SignedInServer(id: "s1", name: "s1", client: JellyfinClient(baseURL: URL(string: "https://s1.example.com")!,
            identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "token", userID: "alex", transport: gate))
        let quick = searchServer("s2", titles: [searchItem("Harbour Lights", type: "Series", server: "s2").representative])
        let model = LibrarySearchModel(defaults: searchDefaults(), servers: { ([slow, quick], []) })
        model.search.text = "harbour"
        await waitUntil { model.results?.top.isEmpty == false }
        #expect(model.results?.top.map(\.title) == ["Harbour Lights"] && model.search.searching)
        // One still being asked is not one that didn't answer: no note comes and goes.
        #expect(model.presentation(servers: []).note == nil)
        gate.open()
        await model.search.settled()
        #expect(model.results?.top.map(\.title) == ["Harbour Lights", "Harbour"] && !model.search.searching)
    }

    /// The Mac's launch goes by the lists it saved, and a film deleted since was found all day, also once its server had
    /// answered without it. The first letter typed asks for those lists: shown meanwhile, the film goes as they come in. A name
    /// only Kinofin's own look at them finds stays.
    @Test func aFilmGoneSinceItsListWasSavedLeavesTheResults() async {
        let (gone, kept) = (searchItem("Spider Island"), searchItem("Spider-Man"))
        var held = [gone, kept], asks = 0
        let (list, comes) = AsyncStream.makeStream(of: Void.self)
        let renewal = Task { @MainActor in
            for await _ in list {}
            held = [kept]
        }
        let server = searchServer("s1", titles: [], people: [searchItem("Spider Robinson", type: "Person").representative])
        let model = LibrarySearchModel(defaults: searchDefaults(), held: { held }, renewing: { asks += 1; return renewal }, servers: { ([server], []) })
        model.search.text = "s"
        #expect(asks == 1)
        model.search.text = "spider"
        await waitUntil { model.results?.people.isEmpty == false }
        #expect(model.results?.top.map(\.title) == ["Spider Island", "Spider-Man"] && model.search.searching)
        comes.finish()
        await model.search.settled()
        #expect(model.results?.top.map(\.title) == ["Spider-Man"] && model.results?.people.count == 1 && !model.search.searching)
    }

    /// What the server found too, and a search no server answered, wait for no list.
    @Test(arguments: [true, false]) func aSearchWaitsForNoListItDoesNotNeed(answers: Bool) async {
        let fleet = searchItem("The Paper Fleet"), never = Task { _ = try? await Task.sleep(for: .seconds(3_600)) }
        defer { never.cancel() }
        let server = searchServer("s1", titles: answers ? [fleet.representative] : nil)
        let model = LibrarySearchModel(defaults: searchDefaults(), held: { [fleet] }, renewing: { never }, servers: { ([server], []) })
        model.search.text = "fleet"
        await waitUntil { !model.search.searching }
        #expect(model.results?.top.map(\.title) == ["The Paper Fleet"] && model.results?.answered == answers)
    }

    /// The one search every platform shares finds a collection and a playlist, which open the pages Library's do.
    @Test func aSearchFindsCollectionsAndPlaylists() async throws {
        let server = SignedInServer(id: "s1", name: "s1", client: JellyfinClient(baseURL: URL(string: "https://s1.example.com")!,
            identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "token", userID: "alex", transport: FakeTransport { request in
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
                let asked = query?.first { $0.name == "includeItemTypes" }?.value
                let counts = query?.first { $0.name == "fields" }?.value?.contains("ChildCount") == true
                let found = [("BoxSet", "Harbour Collection"), ("Playlist", "Harbour Nights")].filter { $0.0 == asked }
                return (200, try items(found.map {
                    var item = searchItem($1, type: $0).representative
                    item.childCount = counts ? 0 : nil
                    return item
                }))
            }))
        let model = LibrarySearchModel(defaults: searchDefaults(), servers: { ([server], []) })
        model.search.text = "harbour"
        await model.search.settled()
        let results = try #require(model.results)
        #expect(results.groups == [.collections, .playlists] && results.complete && !model.nothingFound)
        let (collection, playlist) = (results.collections[0], results.playlists[0])
        #expect(LibraryDestination.item(collection) == .grid(.collection(collection)))
        // Known to be empty: no tick, and the playlist no Play.
        #expect([collection, playlist].allSatisfy { $0.representative.childCount == 0 })
        #expect(LibraryDestination.item(playlist) == .playlist(playlist.copies[0]))
        #expect(model.search.best == collection, "Return opens something")
        let hidden = LibraryID(server: "s1", item: "hidden")
        #expect(LibraryVisibility(hidden: [hidden], members: [hidden: [collection.copies[0].item.id]]).search(results).groups == [.playlists])
    }

    /// A server whose people search failed may have missed someone: the results say so, as when its titles failed.
    @Test func aFailedPeopleSearchMarksTheResultsIncomplete() async {
        func server(peopleFail: Bool) -> SignedInServer {
            let transport = FakeTransport { request in
                if request.url?.path == "/Persons" { return peopleFail ? (500, Data()) : (200, try items([])) }
                return (200, try items([searchItem("Dune").representative]))
            }
            return SignedInServer(id: "s1", name: "s1", client: JellyfinClient(baseURL: URL(string: "https://s1.example.com")!,
                identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "token", userID: "alex", transport: transport))
        }
        let whole = await SearchBuilder.library("dune", servers: [server(peopleFail: false)], failing: []) { [] }
        let short = await SearchBuilder.library("dune", servers: [server(peopleFail: true)], failing: []) { [] }
        #expect(whole.complete && whole.answered && !whole.top.isEmpty)
        #expect(!short.complete && short.answered && short.top == whole.top)
    }

    @Test func seerrsTitlesJoinWithoutWhatTheLibraryHas() async {
        let model = model(seerr: seerr { _ in (200, Fixture.data("seerr-search.json")) })
        await settle(model, "fleet")
        #expect(model.notInLibrary?.map(\.title) == ["The Paper Fleet", "Low Tide", "Quiet Orbit"])
        guard case .results(let sections) = model.presentation(servers: []).content else {
            Issue.record("no results"); return
        }
        #expect(sections.map(\.title) == ["Not in Your Library"])
    }

    @Test func requestSendsTheSelectedProfileOnceAndIsRemembered() async throws {
        let sent = Sent()
        let defaults = searchDefaults()
        let client = seerr { request in
            if request.httpMethod == "POST" { sent.add(request.httpBody ?? Data()); return (201, Data("{}".utf8)) }
            return Fixture.seerrServices(request) ?? (500, Data())
        }
        let model = model(seerr: client, defaults: defaults)
        let requests = SeerrModel(client: { client })
        await requests.loadRequestOptions()
        model.search.text = "safe"
        let title = seerrTitle("Safe Harbour")
        #expect(await model.request(title) { await requests.page(title).request(.hd, to: RequestTarget(profile: 6)) })
        #expect(!(await model.request(title) { await requests.page(title).request(.hd, to: RequestTarget(profile: 6)) }))
        let body = try #require(sent.all.first)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(sent.all.count == 1 && json["mediaType"] as? String == "movie" && json["is4k"] as? Bool == false)
        #expect(json["serverId"] as? Int == 0 && json["profileId"] as? Int == 6)
        #expect(model.sent.contains(title.id) && RecentSearches(defaults: defaults).read() == ["safe"])
    }

    /// Requested here, then cancelled: Seerr's word, open again, wins over the Request remembered.
    @Test func aCancelledRequestOffersRequestAgain() {
        let title = seerrTitle("Safe Harbour")
        let requested = LibrarySearchModel.stillSent(title.id, in: [title]) { $0.with(status: .requested) }
        let cancelled = LibrarySearchModel.stillSent(title.id, in: [title]) { $0 }
        let unseen = LibrarySearchModel.stillSent(title.id, in: nil) { $0 }
        #expect(requested && !cancelled && unseen)
    }

    @Test func aFailedRequestCanBeAskedAgain() async {
        let client = seerr { _ in (500, Data()) }
        let model = model(seerr: client)
        let requests = SeerrModel(client: { client })
        let title = seerrTitle("Safe Harbour")
        #expect(!(await model.request(title) { await requests.page(title).request(.hd) }))
        #expect(model.sent.isEmpty && model.sending.isEmpty)
    }
}

@MainActor @Suite struct SearchAuditTests {
    /// Offline or with every server down, nothing found isn't "No Results": nothing was searched.
    @Test func noServerAnsweringSaysItCantReachThemNotNoResults() async {
        let down = await SearchBuilder.library("dune", servers: [searchServer("s1")], failing: []) { [] }
        let skipped = await SearchBuilder.library("dune", servers: [searchServer("s1", titles: [])], failing: ["s1"]) { [] }
        let answered = await SearchBuilder.library("dune", servers: [searchServer("s1"), searchServer("s2", titles: [])], failing: []) { [] }
        #expect(!down.answered && !skipped.answered && answered.answered)
        func content(_ results: SearchResults, hasSeerr: Bool = false) -> SearchPresentation.Content {
            SearchPresentation(term: "dune", results: results, nothingFound: true, recent: [], seerr: nil, hasSeerr: hasSeerr,
                seerrSettled: true, servers: []).content
        }
        #expect(content(down) == .unreachable && content(down, hasSeerr: true) == .unreachable)
        // One of two servers failed: not "nothing in your library", and the page says some may be missing.
        #expect(!answered.complete)
        #expect(content(answered) == .noResults("Nothing found for “dune” on the servers that answered."))
        let all = await SearchBuilder.library("dune", servers: [searchServer("s2", titles: [])], failing: []) { [] }
        #expect(all.complete && content(all) == .noResults("Nothing in your library matches “dune”."))
        let skipping = await SearchBuilder.library("dune", servers: [searchServer("s1", titles: []), searchServer("s2", titles: [])], failing: ["s1"]) { [] }
        #expect(!skipping.complete)
        func note(_ results: SearchResults) -> String? {
            SearchPresentation(term: "dune", results: results, nothingFound: true, recent: [], seerr: nil, hasSeerr: false,
                seerrSettled: true, servers: []).note
        }
        #expect(note(answered) == EmptyStateWords.incomplete && note(all) == nil && note(down) == nil)
        // A held title still found shows, down or not.
        var held = down
        held.top = [searchItem("Dune")]
        guard case .results = content(held) else { Issue.record("held title hidden"); return }
    }

    /// The Mac's page asks the model: it said No Results, and to check the spelling, with every server off.
    @Test func aSearchNoServerAnsweredIsUnreachableOnTheMacToo() async {
        func model(_ servers: [SignedInServer]) async -> LibrarySearchModel {
            let model = LibrarySearchModel(defaults: searchDefaults(), servers: { (servers, []) })
            model.search.text = "dune"
            await model.search.settled()
            return model
        }
        #expect(await model([searchServer("s1")]).unreachable)
        let answered = await model([searchServer("s1"), searchServer("s2", titles: [])])
        #expect(answered.nothingFound && !answered.unreachable && answered.results?.complete == false)
    }

    @Test func aTitleOnlyOnADownServerDimsAndSaysSo() {
        let row = SearchTitleRow(searchItem("Dune", year: 2021), servers: [], down: ["s1"])
        #expect(row.dimmed && row.accessibilityLabel == "Dune, Movie, 2021, Server Unavailable")
        #expect(!SearchTitleRow(searchItem("Dune", year: 2021), servers: [], down: ["s2"]).dimmed)
    }

    @Test func aMoviesHeadingsTilesShowTheYearAlone() {
        var results = SearchResults()
        results.top = [searchItem("Dune", year: 2021), searchItem("Dune Part Two", year: 2024)]
        let values = SearchPresentation(term: "dune", results: results, nothingFound: false, recent: [], seerr: nil, hasSeerr: false,
            seerrSettled: true, servers: [])
        guard case .results(let sections) = values.content, case .titles(let rows) = sections.first?.rows else { Issue.record("no results"); return }
        #expect(sections.first?.title == "Movies" && rows.map(\.detail) == ["2021", "2024"])
    }

    @Test func aStartedTitleSaysItsTimeLeft() {
        var item = BaseItem(id: "s1-Dune", name: "Dune", serverID: "s1", type: "Movie")
        item.runTimeTicks = 60 * 600_000_000
        item.userData = UserData(playbackPositionTicks: 15 * 600_000_000)
        let merged = MergedItem(id: "Dune", copies: [ItemCopy(serverID: "s1", item: item)])
        let row = SearchTitleRow(merged, servers: [])
        let left = PageRules.watchBar(started: merged, isShow: false)?.timeLeft
        #expect(row.progress > 0 && left != nil && row.accessibilityLabel == "Dune, Movie, \(left ?? "")")
    }

    /// Requested on its page, then back to Search: the tile says so and its menu offers Request no more.
    @Test func aTitleRequestedElsewhereShowsAsRequested() async {
        let client = SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("key"),
            transport: FakeTransport { _ in (200, Fixture.data("seerr-search.json")) })
        let model = LibrarySearchModel(defaults: searchDefaults(), servers: { ([searchServer("s1", titles: [])], []) }, seerr: { client })
        model.search.text = "fleet"
        await model.search.settled()
        await waitUntil { model.seerrHasSettled }
        let values = model.presentation(servers: []) { title in
            var title = title
            title.status = .requested
            return title
        }
        guard case .results(let sections) = values.content, case .seerr(let rows) = sections.last?.rows else { Issue.record("no Seerr group"); return }
        #expect(!rows.isEmpty && rows.allSatisfy { if case .sent = $0.request { true } else { false } })
    }

    @Test func eachPersonKeepsTheirOwnRecentSearches() {
        let defaults = searchDefaults()
        RecentSearches(defaults: defaults).add("harbour")
        // The list kept before goes to the first person, once.
        #expect(RecentSearches(defaults: defaults, person: "alex").read() == ["harbour"])
        #expect(RecentSearches(defaults: defaults).read().isEmpty)
        #expect(RecentSearches(defaults: defaults, person: "sam").read().isEmpty)
        RecentSearches(defaults: defaults, person: "sam").add("night ferry")
        #expect(RecentSearches(defaults: defaults, person: "alex").read() == ["harbour"])
        let model = LibrarySearchModel(defaults: defaults, servers: { ([], []) })
        model.switchPerson("sam")
        #expect(model.recent == ["night ferry"])
        model.switchPerson("alex")
        #expect(model.recent == ["harbour"])
    }

    /// An episode found opens its show on the episode's season, not the one Play would pick.
    @Test func anEpisodeOpensItsShowOnItsSeason() {
        var episode = BaseItem(id: "e", name: "Pine Barrens", serverID: "s1", type: "Episode")
        (episode.seriesID, episode.seriesName, episode.parentIndexNumber, episode.indexNumber) = ("show", "Harbour Lights", 3, 11)
        guard case .title(let show, let from) = LibraryDestination.item(MergedItem(id: "e", copies: [ItemCopy(serverID: "s1", item: episode)])) else {
            Issue.record("not a title"); return
        }
        #expect(show.representative.type == "Series" && from.map(PageRules.season) == 3)
        guard case .title(_, let none) = LibraryDestination.item(searchItem("Dune")) else { Issue.record("not a title"); return }
        #expect(none == nil)
    }
}

private final class Sent: @unchecked Sendable {
    private let lock = NSLock()
    private var bodies: [Data] = []
    func add(_ body: Data) { lock.withLock { bodies.append(body) } }
    var all: [Data] { lock.withLock { bodies } }
}
