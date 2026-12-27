import Foundation
import KinofinKit
import KinofinModels
import Testing

private func copy(_ server: String, _ height: Int) -> PlayableCopy {
    PlayableCopy(
        serverID: server, serverName: server == "s1" ? "home" : "edinburgh", itemID: "m-\(server)",
        source: MediaSource(id: "ms-\(server)", container: "mkv", supportsDirectPlay: true, mediaStreams: [MediaStream(type: "Video", index: 0, width: height * 16 / 9, height: height)]))
}

private func merged(_ type: String, position: Int64 = 0) -> MergedItem {
    var item = BaseItem(id: "m1", name: "The Long Voyage", serverID: "s1", type: ItemKind(rawValue: type))
    item.userData = UserData(playbackPositionTicks: position)
    return MergedItem(id: "m1", copies: [ItemCopy(serverID: "s1", item: item)])
}

/// A started movie on two servers: every way to play it, then its state, Get Info, then the ways out.
@Test func startedMovieMenu() {
    let copies = [copy("s1", 1080), copy("s2", 2160)]
    let menu = ItemMenuRule.entries(
        for: merged("Movie", position: 600_000_000), copies: copies, hasTrailer: true, omit: [])
    #expect(menu == [
        [.resume, .playFromBeginning, .playFrom(copies), .trailer, .openWith],
        [.markWatched, .addFavorite, .addToPlaylist],
        [.getInfo, .openInJellyfin],
    ])
}

/// Signed in to Trakt, a movie or show gets its watchlist entry after its own state.
@Test func traktWatchlistEntry() {
    let menu = ItemMenuRule.entries(for: merged("Movie"), copies: [], hasTrailer: false, omit: [], watchlisted: false)
    #expect(menu == [[.play, .openWith], [.markWatched, .addFavorite, .addToPlaylist], [.addToWatchlist, .rateOnTrakt], [.getInfo, .openInJellyfin]])
    let on = ItemMenuRule.entries(for: merged("Series"), copies: [], hasTrailer: false, omit: [], watchlisted: true)
    #expect(on[2] == [.removeFromWatchlist, .rateOnTrakt])
}

/// The circled i opened a title from its tile and showed its file's facts on the page: one symbol, one thing.
@Test func openHasASymbolOfItsOwn() {
    let facts = TouchItemMenu.Facts(watchlisted: false, remembersTracks: true, hasTrailer: true, opensShow: true)
    let entries = ["Movie", "Series", "Episode"].flatMap { type in
        [TouchItemMenu.Place.tile, .page].flatMap { TouchItemMenu.groups(for: merged(type), place: $0, facts: facts).flatMap(\.entries) }
    }
    #expect(entries.contains(.getInfo) && !entries.map(TouchItemMenu.symbol).contains(TouchItemMenu.openSymbol))
}

@Test func episodeMenu() {
    let menu = ItemMenuRule.entries(for: merged("Episode"), copies: [], hasTrailer: false, omit: [])
    #expect(menu == [[.play, .openWith], [.markWatched, .addFavorite, .addToPlaylist], [.goToShow, .getInfo, .openInJellyfin]])
}

/// A show whose episodes had tracks picked offers to forget them, beside its other saved state; one without doesn't.
@Test func showMenuForgetsTracksOnlyWhenRemembered() {
    let remembered = ItemMenuRule.entries(for: merged("Series"), copies: [], hasTrailer: false, omit: [], remembersTracks: true)
    #expect(remembered == [[.play, .shuffle], [.markWatched, .addFavorite, .addToPlaylist, .forgetTracks], [.getInfo, .openInJellyfin]])
    #expect(!ItemMenuRule.entries(for: merged("Series"), copies: [], hasTrailer: false, omit: []).joined().contains(.forgetTracks))
}

/// A playlist plays in its order, or shuffled, and is marked and kept like a collection: its row on the iPhone was.
@Test func playlistMenu() {
    #expect(ItemMenuRule.entries(for: merged("Playlist"), copies: [], hasTrailer: false, omit: [])
        == [[.play, .shuffle], [.markWatched, .addFavorite], [.getInfo, .openInJellyfin]])
    #expect(TouchItemMenu.entries(for: merged("Playlist"), place: .tile) == [[.play], [.markWatched, .addFavorite]])
}

/// With nothing in it there is nothing to play, and it isn't watched either, though the server says it is.
@Test func anEmptyPlaylistOffersNoPlayAndNoTick() {
    var base = merged("Playlist").representative
    base.childCount = 0; base.userData = UserData(played: true)
    let empty = MergedItem(serverID: "s1", item: base)
    #expect(!ItemMenuRule.entries(for: empty, copies: [], hasTrailer: false, omit: []).joined().contains { [.play, .shuffle].contains($0) })
    #expect(!TouchItemMenu.entries(for: empty, place: .tile).joined().contains(.play))
    // Open is listed with the plays, and stays.
    #expect(TouchItemMenu.groups(for: empty, place: .tile).first == ItemMenuGroup(.play, []))
    #expect(!PageRules.tileIsWatched(empty) && !SearchTitleRow(empty, servers: []).watched)
    var set = merged("BoxSet").representative
    set.childCount = 0; set.userData = UserData(played: true)
    #expect(!PageRules.tileIsWatched(MergedItem(serverID: "s1", item: set)))
}

@Test func jellyfinLinks() {
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com/jf")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: URLSessionTransport())
    #expect(client.webURL(itemID: "m1", serverID: "s1").absoluteString == "https://jellyfin.example.com/jf/web/#/details?id=m1&serverId=s1")
    #expect(client.streamURL(itemID: "m1", sourceID: "ms1")?.absoluteString == "https://jellyfin.example.com/jf/Videos/m1/stream?static=true&mediaSourceId=ms1&ApiKey=T")
}

@Test func aShowRestartsFromItsPageAndKeepsShuffleOnItsTile() {
    let show = merged("Series")
    #expect(ItemMenuRule.entries(for: show, copies: [], hasTrailer: false, omit: [], onPage: true).first
        == [.play, .playFromBeginning, .shuffle])
    #expect(ItemMenuRule.entries(for: show, copies: [], hasTrailer: false, omit: []).first == [.play, .shuffle])
}

/// Only a web page can be opened outside Kinofin: a server's metadata can't make it launch a file or another app's scheme.
@Test func trailerOnlyOnTheWeb() {
    func item(_ url: String) -> MergedItem {
        var m = BaseItem(id: "m1", name: "The Long Voyage", serverID: "s1", type: "Movie")
        m.remoteTrailers = [RemoteTrailer(url: url)]
        return MergedItem(id: "m1", copies: [ItemCopy(serverID: "s1", item: m)])
    }
    let movie = item("https://www.youtube.com/watch?v=abc")
    let local = merged("Trailer")
    #expect(ItemMenuRule.trailer(for: movie, extras: [merged("Video"), local]) == .local(local))
    #expect(ItemMenuRule.trailer(for: movie, extras: []) == .web(URL(string: "https://www.youtube.com/watch?v=abc")!))
    #expect(ItemMenuRule.trailer(for: merged("Movie"), extras: [local]) == .local(local))
    #expect(ItemMenuRule.trailerURL(movie)?.host() == "www.youtube.com")
    #expect(ItemMenuRule.trailerURL(item("file:///Applications/Calculator.app")) == nil)
    #expect(ItemMenuRule.trailerURL(item("x-man-page://ls")) == nil)
}
