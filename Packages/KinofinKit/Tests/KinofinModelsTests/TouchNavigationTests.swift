import KinofinModels
import Testing

@Test func touchGoMenuFollowsVisibleLibraryOrder() {
    let links: [LibraryLink.Kind] = [.discover, .genres, .movies, .collections, .watchlist, .playlists]
    let destinations = links.map(TouchNavigation.Destination.libraryRow)
    #expect(
        TouchNavigation.goDestinations(library: links) == [.tab(.home), .tab(.library)] + destinations + [.tab(.downloads)]
    )
}

/// The Go menu lists Live TV where Library does, and not without it.
@Test func touchGoMenuHasLiveTVWhereThereIsSome() {
    func rows(_ hasLiveTV: Bool) -> [TouchNavigation.Destination] {
        TouchNavigation.goDestinations(
            library: LibraryLink.Group.allCases.flatMap {
                $0.rows(hasSeerr: false, hasTrakt: false, hasLiveTV: hasLiveTV)
            })
    }
    let shows = rows(true).firstIndex(of: .libraryRow(.shows))
    #expect(rows(true).firstIndex(of: .libraryRow(.liveTV)) == shows.map { $0 + 1 })
    #expect(rows(true).filter { $0 != .libraryRow(.liveTV) } == rows(false))
}

@Test func nowPlayingInspectorRequiresEnoughWindowWidthAndRegularLayout() {
    #expect(!TouchWindowLayout.showsNowPlayingInspector(regular: true, width: 834))
    #expect(!TouchWindowLayout.showsNowPlayingInspector(regular: true, width: 999))
    #expect(TouchWindowLayout.showsNowPlayingInspector(regular: true, width: 1_000))
    #expect(!TouchWindowLayout.showsNowPlayingInspector(regular: false, width: 1_200))
}

@Test func homeHeroHeightAdaptsToColumnWidthAndScaledText() {
    #expect(TouchWindowLayout.homeHeroHeight(width: 500, scaledHeight: 600) == 432)
    #expect(TouchWindowLayout.homeHeroHeight(width: 700, scaledHeight: 600)  .rounded() == 490)
    #expect(TouchWindowLayout.homeHeroHeight(width: 1_100, scaledHeight: 600) == 540)
    #expect(TouchWindowLayout.homeHeroHeight(width: 500, scaledHeight: 1_000) == 720)
}
