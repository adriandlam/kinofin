import KinofinKit

public enum LibraryDestination: Hashable, Sendable {
    case grid(GridKind), favorites(FavoriteFilter), playlists, playlist(ItemCopy), watchlist, traktList(TraktList)
    /// `from`: the episode or season that led to its show, which its page opens on.
    case title(MergedItem, from: MergedItem? = nil)
    /// Seerr's: its browsing shelves, the requests, and a title not in the library.
    case genres, libraries, downloads, discover, requests, request(SeerrTitle)
    public static func item(_ item: MergedItem) -> Self {
        if GridRules.isFolder(item) { return .grid(.folder(item)) }
        if item.representative.type == .boxSet { return .grid(.collection(item)) }
        if item.representative.type == .playlist { return .playlist(item.copies[0]) }
        // A face (a cast member, Search's People) opens what they're in.
        if item.representative.type == .person { return .grid(.person(item)) }
        if let show = PageRules.show(from: item) { return .title(show, from: item) }
        return .title(item)
    }
    public static func link(_ link: LibraryLink.Kind) -> Self {
        if let grid = LibraryLink(link).grid { return .grid(grid) }
        return switch link {
        case .genres: .genres
        case .libraries: .libraries
        case .downloads: .downloads
        case .discover: .discover
        case .watchlist: .watchlist
        default: .playlists
        }
    }
}
