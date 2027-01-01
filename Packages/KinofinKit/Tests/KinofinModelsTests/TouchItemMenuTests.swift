import Foundation
import KinofinKit
import KinofinModels
import Testing

/// The phone's title menu (`TouchItemMenu`): the Mac's entries under the Mac's conditions, grouped for touch.
@Suite struct TouchItemMenuTests {
    private func item(_ type: String, position: Int64 = 0, played: Bool = false, favorite: Bool = false, server: String = "s1") -> MergedItem {
        var base = BaseItem(id: type.lowercased(), name: type, serverID: server, type: ItemKind(rawValue: type))
        base.userData = UserData(playbackPositionTicks: position, played: played, isFavorite: favorite)
        base.runTimeTicks = 100 * 600_000_000
        return MergedItem(id: base.id, copies: [ItemCopy(serverID: server, item: base)])
    }
    private let started: Int64 = 30 * 600_000_000

    private func tile(_ item: MergedItem, _ facts: TouchItemMenu.Facts = .init()) -> [[ItemMenuEntry]] {
        TouchItemMenu.entries(for: item, place: .tile, facts: facts)
    }

    @Test func aMovieOffersPlayOrResumeAndPlayFromBeginningOnlyWithProgress() {
        #expect(tile(item("Movie")) == [[.play], [.markWatched, .addFavorite, .addToPlaylist]])
        #expect(tile(item("Movie", position: started)) == [[.resume, .playFromBeginning], [.markWatched, .addFavorite, .addToPlaylist]])
    }

    /// No Shuffle on the phone or iPad (the owner's call); the Mac's own rule still has it (below).
    @Test func aShowACollectionAndAPlaylistPlayWithoutShuffle() {
        #expect(tile(item("Series")).first == [.play])
        #expect(tile(item("BoxSet")).first == [.play])
        #expect(tile(item("Playlist")).first == [.play])
        // A show started is still played from where it's up to: its page's More starts it over.
        #expect(tile(item("Series", position: started)).first == [.play])
        #expect(!tile(item("Series")).joined().contains(.shuffle))
        // What a playlist can't hold isn't offered for one.
        #expect(!tile(item("BoxSet")).joined().contains(.addToPlaylist))
    }

    @Test func aChannelsMenu() {
        #expect(tile(item("TvChannel")) == [[.play], [.addFavorite]])
        #expect(
            tile(item("TvChannel", favorite: true), .init(watchlisted: false, download: .available))
                == [[.play], [.removeFavorite]])
        var away = TouchItemMenu.Facts()
        away.away = true
        #expect(tile(item("TvChannel"), away) == [[], [.addFavorite]])
    }

    @Test func anEpisodeHasItsOwnMenuAndGoesToItsShowOnlyWhereAsked() {
        let episode = item("Episode", position: started, played: false)
        #expect(tile(episode) == [[.resume, .playFromBeginning], [.markWatched, .addFavorite, .addToPlaylist]])
        #expect(tile(episode, .init(opensShow: true)).first == [.resume, .playFromBeginning, .goToShow])
        // Its show's page, or the player: no Go to Show even when asked of a movie.
        #expect(tile(item("Movie"), .init(opensShow: true)).first == [.play])
    }

    /// A tile's menu is a page's More with the rarer entries left out, never the same ones in another order.
    @Test func whatBothMenusHaveComesInOneOrder() {
        for type in ["Movie", "Series", "Episode"] {
            let facts = TouchItemMenu.Facts(watchlisted: true, download: .available)
            let hold = tile(item(type), facts).joined().filter { $0 != .play }
            let more = TouchItemMenu.entries(for: item(type), place: .page, facts: facts).joined()
            #expect(more.filter(hold.contains) == Array(hold))
        }
    }

    @Test func theStateEntriesSayTheOtherWay() {
        #expect(tile(item("Movie", played: true, favorite: true))[1].prefix(2) == [.markUnwatched, .removeFavorite])
    }

    @Test func traktOnlyWhenSignedInAndTheTitleCanGoOnIt() {
        #expect(!tile(item("Movie")).joined().contains { [.addToWatchlist, .removeFromWatchlist, .rateOnTrakt].contains($0) })
        #expect(tile(item("Movie"), .init(watchlisted: false))[1] == [.markWatched, .addFavorite, .addToWatchlist, .addToPlaylist])
        #expect(tile(item("Series"), .init(watchlisted: true))[1].contains(.removeFromWatchlist))
        // Rating is a page's: rare, so not in a touch-and-hold menu.
        #expect(!tile(item("Movie"), .init(watchlisted: true)).joined().contains(.rateOnTrakt))
    }

    @Test func downloadOnlyWhenOfferedAndRemoveDownloadIsDestructive() {
        #expect(!tile(item("Movie")).joined().contains(.download([])))
        #expect(tile(item("Movie"), .init(download: .available))[1].last == .download([]))
        let done = TouchItemMenu.groups(for: item("Movie"), place: .tile, facts: .init(download: .existing(.done)))
        #expect(done.last == ItemMenuGroup(.destructive, [.removeDownload]))
        #expect(!done.flatMap(\.entries).contains(.download([])))
        // One coming in can be stopped from its tile too, as a failed one can be deleted.
        #expect(tile(item("Movie"), .init(download: .existing(.downloading))).last == [.stopDownload])
    }

    @Test func inAPlaylistRemoveComesLastAndRed() {
        let groups = TouchItemMenu.groups(for: item("Episode"), place: .tile, facts: .init(inPlaylist: true, download: .existing(.done)))
        #expect(groups.last == ItemMenuGroup(.destructive, [.removeFromPlaylist, .removeDownload]))
        #expect(groups.last!.entries.allSatisfy { $0.isDestructive })
        #expect(groups.dropLast().allSatisfy { !$0.entries.contains { $0.isDestructive } })
    }

    @Test func atMostThreeGroupsOnATileNoneEmptyAndAFolderHasNone() {
        let all = TouchItemMenu.Facts(inPlaylist: true, watchlisted: true, download: .existing(.done), remembersTracks: true, hasTrailer: true, opensShow: true)
        for type in ["Movie", "Series", "Episode", "BoxSet", "Playlist", "Video"] {
            for position in [0, started] {
                for facts in [TouchItemMenu.Facts(), all] {
                    let groups = TouchItemMenu.groups(for: item(type, position: position), place: .tile, facts: facts)
                    #expect(groups.count <= 3 && groups.allSatisfy { !$0.entries.isEmpty })
                    let destructive = groups.flatMap(\.entries).contains { $0.isDestructive }
                    #expect(groups.last?.kind == .destructive || !destructive)
                    let page = TouchItemMenu.groups(for: item(type, position: position), place: .page, facts: facts)
                    #expect(page.allSatisfy { !$0.entries.isEmpty })
                }
            }
        }
        #expect(TouchItemMenu.groups(for: item("Folder"), place: .tile).isEmpty)
    }

    @Test func thePageCarriesDownloadAndItsOtherMenuActions() {
        let facts = TouchItemMenu.Facts(watchlisted: false, download: .available, remembersTracks: true, hasTrailer: true)
        let movie = TouchItemMenu.entries(for: item("Movie", position: started), place: .page, facts: facts)
        #expect(movie == [[.playFromBeginning, .trailer], [.markWatched, .rateOnTrakt],
            [.addFavorite, .addToWatchlist, .addToPlaylist, .download([])], [.getInfo, .openInJellyfin]])
        // Resume is the page’s primary action.
        let tile = Set(self.tile(item("Movie", position: started), facts).joined())
        #expect(tile.subtracting(movie.joined()) == [.resume])
        let show = TouchItemMenu.entries(for: item("Series"), place: .page, facts: facts)
        #expect(show.first == [.playFromBeginning, .trailer] && show.last == [.getInfo, .openInJellyfin, .forgetTracks])
    }

    @Test func aPageOmitsOnlyActionsItsButtonsAlreadyOffer() {
        let facts = TouchItemMenu.Facts(download: .available, showsFavoriteButton: true, showsDownloadButton: true)
        for favorite in [false, true] {
            let movie = item("Movie", favorite: favorite)
            let favoriteAction: ItemMenuEntry = favorite ? .removeFavorite : .addFavorite
            let pageEntries = TouchItemMenu.entries(for: movie, place: .page, facts: facts).joined()
            #expect(!pageEntries.contains(favoriteAction))
            #expect(!pageEntries.contains(.download([])))
            #expect(pageEntries.contains(.markWatched))
            #expect(tile(movie, facts).joined().contains(favoriteAction))
            #expect(tile(movie, facts).joined().contains(.download([])))
        }
    }

    @Test func theOfferFollowsTheDownloadsAndAServersRefusal() {
        let movie = item("Movie")
        func offer(_ item: MergedItem, downloads: [Download]) -> DownloadOffer? {
            DownloadRules.offer(item, downloads: downloads, forbiddenServers: Download.forbiddenServers(in: downloads))
        }
        #expect(offer(movie, downloads: []) == .available)
        #expect(offer(item("Series"), downloads: []) == nil)
        func download(_ id: String, server: String = "s1", state: DownloadState) -> Download {
            Download(manifest: DownloadManifest(itemID: id, serverID: server, sourceID: id, container: "mkv", total: 1), bytes: 0, state: state)
        }
        #expect(offer(movie, downloads: [download("movie", state: .done)]) == .existing(.done))
        #expect(offer(movie, downloads: [download("other", state: .stopped(.forbidden))]) == nil)
        #expect(offer(movie, downloads: [download("other", server: "s2", state: .stopped(.forbidden))]) == .available)
    }

    @Test func theMacsRuleIsUnchanged() {
        // The Mac's own grouping, as its tests pin it, now read from KinofinModels.
        let menu = ItemMenuRule.entries(for: item("Movie", position: started), copies: [], hasTrailer: true, omit: [], watchlisted: false)
        #expect(menu == [[.resume, .playFromBeginning, .trailer, .openWith], [.markWatched, .addFavorite, .addToPlaylist],
            [.addToWatchlist, .rateOnTrakt], [.getInfo, .openInJellyfin]])
        #expect(ItemMenuRule.entries(for: item("BoxSet"), copies: [], hasTrailer: false, omit: []).first == [.play, .shuffle])
    }

    @Test func aFaceSaysWhoAndAsWhom() {
        #expect(PersonPresentation.faceLabel(name: "Ines Varga", role: "Ada") == "Ines Varga, Ada")
        #expect(PersonPresentation.faceLabel(name: "Ines Varga", role: "") == "Ines Varga")
        #expect(LibraryDestination.item(MergedItem(id: "p", copies: [ItemCopy(serverID: "s1", item: BaseItem(id: "p", name: "Ines", serverID: "s1", type: "Person"))]))
            == .grid(.person(MergedItem(id: "p", copies: [ItemCopy(serverID: "s1", item: BaseItem(id: "p", name: "Ines", serverID: "s1", type: "Person"))]))))
    }

    @Test func aPersonsHeaderWaitsForTheFullItem() {
        let face = MergedItem(id: "p", copies: [ItemCopy(serverID: "s1", item: BaseItem(id: "p", name: "Ines Varga", serverID: "s1", type: "Person"))])
        let opening = PersonPresentation(person: face, full: nil, loaded: false, servers: [])
        #expect(!opening.loaded && opening.facts.isEmpty && opening.name == "Ines Varga")
        var full = face.representative
        full.premiereDate = Date(timeIntervalSince1970: 296_438_400); full.productionLocations = ["Lisbon, Portugal"]; full.overview = " A life. "
        let loaded = PersonPresentation(person: face, full: full, loaded: true, servers: [])
        #expect(loaded.loaded && loaded.facts == ["Born May 25, 1979, in Lisbon, Portugal"] && loaded.biography == "A life.")
    }

    @Test func theWatchlistShelfMatchesTheLibraryByOutsideIDs() {
        var movie = BaseItem(id: "m", name: "Low Tide", serverID: "s1", type: "Movie"); movie.providerIDs = ["Tmdb": "7"]
        let owned = MergedItem(id: "m", copies: [ItemCopy(serverID: "s1", item: movie)])
        let titles = [TraktTitle(kind: .movie, title: "Low Tide", year: 2025, ids: TraktIDs(tmdb: 7)),
            TraktTitle(kind: .show, title: "Low Tide", year: 2025, ids: TraktIDs(tmdb: 7)), TraktTitle(kind: .movie, title: "Far Shore", year: 2027, ids: TraktIDs(tmdb: 9))]
        let entries = WatchlistShelf.entries(titles, held: [owned])
        #expect(entries.map { $0.owned?.id } == ["m", nil, nil])
    }
}
