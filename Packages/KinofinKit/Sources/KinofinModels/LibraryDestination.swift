import KinofinKit

public enum LibraryDestination: Hashable, Sendable {
    case grid(GridKind), favorites(FavoriteFilter), playlists, playlist(ItemCopy), watchlist, traktList(TraktList)
    /// `from`: the episode or season that led to its show, which its page opens on.
    case title(MergedItem, from: MergedItem? = nil)
    case liveTV
    /// Seerr's: its browsing shelves, the requests, and a title not in the library.
    case genres, libraries, downloads, discover, requests, request(SeerrTitle)
    public static func item(_ item: MergedItem) -> Self {
        if GridRules.isFolder(item) { return .grid(.folder(item)) }
        if item.representative.type == .boxSet { return .grid(.collection(item)) }
        if item.representative.type == .playlist { return .playlist(item.copies[0]) }
        // A channel plays where it is listed: it has no page.
        if item.representative.type == .channel { return .liveTV }
        // A face (a cast member, Search's People) opens what they're in.
        if item.representative.type == .person { return .grid(.person(item)) }
        if let show = PageRules.show(from: item) { return .title(show, from: item) }
        return .title(item)
    }
    public static func link(_ link: LibraryLink.Kind) -> Self {
        switch link {
        case .movies: .grid(.movies)
        case .shows: .grid(.shows)
        case .collections: .grid(.collections)
        case .favorites: .grid(.favorites)
        case .liveTV: .liveTV
        case .genres: .genres
        case .libraries: .libraries
        case .downloads: .downloads
        case .discover: .discover
        case .watchlist: .watchlist
        case .playlists: .playlists
        }
    }
}
