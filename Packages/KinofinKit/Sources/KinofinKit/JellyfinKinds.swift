// RawRepresentable's Codable implementation keeps these as bare strings, including unknown server values.
public struct ItemKind: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.init(rawValue: value) }

    public static let movie: Self = "Movie"
    public static let series: Self = "Series"
    public static let episode: Self = "Episode"
    public static let season: Self = "Season"
    public static let video: Self = "Video"
    public static let musicVideo: Self = "MusicVideo"
    public static let boxSet: Self = "BoxSet"
    public static let playlist: Self = "Playlist"
    public static let person: Self = "Person"
    public static let trailer: Self = "Trailer"
    public static let folder: Self = "Folder"
    /// A folder with a picture in it, in a home video library: it can hold videos too.
    public static let photoAlbum: Self = "PhotoAlbum"
    public static let collectionFolder: Self = "CollectionFolder"
    /// Libraries of one kind that someone has their server show as one.
    public static let userView: Self = "UserView"
    /// Live TV. In none of the sets below: resuming, downloads and watched marks hang on `playable`.
    public static let channel: Self = "TvChannel"

    public static let moviesAndSeries: [Self] = [.movie, .series]
    public static let titlesAndEpisodes: [Self] = [.movie, .series, .episode]
    /// Items with a file of their own to play or download.
    public static let playable: Set<Self> = [.movie, .episode, .video, .musicVideo]
    /// Home and music videos, whose picture is a frame of themselves, wide.
    public static let clips: Set<Self> = [.video, .musicVideo]
    /// Played as a set: a collection's films, a playlist's entries.
    public static let playableLists: Set<Self> = [.playlist, .boxSet]
    public static let folders: Set<Self> = [.folder, .photoAlbum, .collectionFolder]
    /// What a whole library's page and its row on Home ask for, whatever its kind. Collections too: the Collections
    /// library holds nothing else.
    public static let libraryTitles: [Self] = [.movie, .series, .video, .musicVideo, .boxSet]
    /// What a folder's page asks for: folders and what Kinofin plays, so photos and songs stay out.
    public static let folderContents: [Self] = [
        .folder, .photoAlbum, .movie, .series, .season, .episode, .video, .musicVideo, .boxSet,
    ]
    public static let seriesChildren: Set<Self> = [.episode, .season]
}

/// A library's kind, as its server says it (`CollectionType`). A library of films and shows together has none.
public struct CollectionKind: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.init(rawValue: value) }

    public static let movies: Self = "movies"
    public static let tvShows: Self = "tvshows"
    /// Home Videos and Photos: Kinofin shows its videos.
    public static let homeVideos: Self = "homevideos"
    public static let musicVideos: Self = "musicvideos"
    public static let boxSets: Self = "boxsets"
    public static let playlists: Self = "playlists"
    public static let music: Self = "music"
    public static let books: Self = "books"
    public static let photos: Self = "photos"
    /// Listed only for someone who may watch live TV, on a server with a tuner.
    public static let liveTV: Self = "livetv"
}

public struct StreamKind: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.init(rawValue: value) }

    public static let video: Self = "Video"
    public static let audio: Self = "Audio"
    public static let subtitle: Self = "Subtitle"
}

public struct PersonKind: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.init(rawValue: value) }

    public static let actor: Self = "Actor"
    public static let guestStar: Self = "GuestStar"
    public static let director: Self = "Director"
}
