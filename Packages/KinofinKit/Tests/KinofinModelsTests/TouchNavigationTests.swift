import KinofinModels
import Testing

@Test func touchGoMenuFollowsVisibleLibraryOrder() {
    let links: [LibraryLink.Kind] = [.discover, .genres, .movies, .collections, .watchlist, .playlists]
    let destinations = links.map(TouchNavigation.Destination.libraryRow)
    #expect(
        TouchNavigation.goDestinations(library: links) == [.tab(.home), .tab(.library)] + destinations + [.tab(.downloads)]
    )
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
