import Foundation

/// `GET /System/Info/Public`: answers without a sign-in, so it identifies a server before anything else.
public struct PublicSystemInfo: Codable, Hashable, Sendable {
    public let id: String
    public let serverName: String
    public let version: String

    public init(id: String, serverName: String, version: String) {
        self.id = id
        self.serverName = serverName
        self.version = version
    }

    enum CodingKeys: String, CodingKey {
        case id = "Id", serverName = "ServerName", version = "Version"
    }
}

/// A user shown on the server's sign-in page (`GET /Users/Public`).
public struct PublicUser: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let primaryImageTag: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id", name = "Name", primaryImageTag = "PrimaryImageTag"
    }
}

/// A signed-in user on one server.
public struct Session: Codable, Hashable, Sendable {
    public let serverID: String
    public let userID: String
    public let userName: String
    public let token: String
    /// The user's picture, when they have one.
    public var primaryImageTag: String?

    public init(serverID: String, userID: String, userName: String, token: String, primaryImageTag: String? = nil) {
        self.serverID = serverID
        self.userID = userID
        self.userName = userName
        self.token = token
        self.primaryImageTag = primaryImageTag
    }
}

/// `AuthenticationResult`, read only for what a `Session` needs.
struct AuthenticationResult: Decodable {
    struct User: Decodable {
        let id: String
        let name: String
        let primaryImageTag: String?
        enum CodingKeys: String, CodingKey { case id = "Id", name = "Name", primaryImageTag = "PrimaryImageTag" }
    }
    let user: User
    let accessToken: String
    let serverID: String

    enum CodingKeys: String, CodingKey { case user = "User", accessToken = "AccessToken", serverID = "ServerId" }

    var session: Session { Session(serverID: serverID, userID: user.id, userName: user.name, token: accessToken, primaryImageTag: user.primaryImageTag) }
}

public struct QuickConnectCode: Hashable, Sendable {
    public let secret: String
    /// The six digits the person types on a signed-in device.
    public let code: String

    public init(secret: String, code: String) {
        self.secret = secret
        self.code = code
    }
}

struct QuickConnectResult: Decodable {
    let authenticated: Bool
    let secret: String
    let code: String
    enum CodingKeys: String, CodingKey { case authenticated = "Authenticated", secret = "Secret", code = "Code" }
}

// MARK: Browsing

/// A movie, show, season, episode, collection or library, read only for what the app shows.
public struct BaseItem: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    /// A var so a rename (a playlist's) shows at once, before the server's next answer.
    public var name: String
    /// What the server sorts it by: lowercased, without accents or a leading article, or as someone set it in Jellyfin.
    public var sortName: String?
    /// Set from the account an item was fetched with (`ItemCopy`), never trusted from the server's JSON.
    public var serverID: String
    /// `Movie`, `Series`, `Season`, `Episode`, `BoxSet`, `CollectionFolder`.
    public let type: ItemKind
    public var productionYear: Int?
    public var runTimeTicks: Int64?
    public var officialRating: String?
    public var communityRating: Double?
    public var criticRating: Float?
    public var genres: [String]?
    /// Who a music video is by.
    public var artists: [String]?
    public var studios: [Studio]?
    public struct Studio: Codable, Hashable, Sendable {
        public let name: String
        public init(name: String) { self.name = name }
        enum CodingKeys: String, CodingKey { case name = "Name" }
    }
    public var overview: String?
    public var providerIDs: [String: String]?
    public var imageTags: [String: String]?
    /// How wide its own picture is for its height: 0.67 for a poster, 1.78 for a frame of the film.
    public var primaryImageAspectRatio: Double?
    public var backdropImageTags: [String]?
    public var userData: UserData?
    public var seriesID: String?
    public var seriesName: String?
    public var seasonID: String?
    public var indexNumber: Int?
    /// The last number of a file that holds more than one episode.
    public var indexNumberEnd: Int?
    public var parentIndexNumber: Int?
    public var dateCreated: Date?
    /// When a show's newest episode came; its `dateCreated` is only when the server first saw the show. A season has
    /// none: the server says the year 1.
    public var dateLastMediaAdded: Date?
    public var parentBackdropItemID: String?
    public var parentBackdropImageTags: [String]?
    public var parentLogoItemID: String?
    public var parentLogoImageTag: String?
    public var seriesPrimaryImageTag: String?
    public var mediaSources: [MediaSource]?
    public var people: [Person]?
    public var collectionType: CollectionKind?
    /// "Mixed Movies and Shows" comes with no type.
    public var isMixedLibrary: Bool { type == .collectionFolder && collectionType == nil }
    public var childCount: Int?
    public var recursiveItemCount: Int?
    /// Where chapters start, for the player's timeline ticks; only `/Items/{id}` sends them.
    public var chapters: [Chapter]?
    /// Its scene thumbnails; only `/Items/{id}` sends them (`WholeItem`). Nil where nobody has said whether it has any,
    /// as in a list. Never kept on disk: a server makes them long after the title came.
    public var previews: ScenePreviews?
    /// Trailers on the web (YouTube and the like), for Watch Trailer.
    public var remoteTrailers: [RemoteTrailer]?
    /// How many trailers of its own and special features the server has for it; only `/Items/{id}` says.
    public var localTrailerCount: Int?
    public var specialFeatureCount: Int?
    /// Whether there are extras to ask for. Without a count nobody has said there are none.
    public var mayHaveExtras: Bool { localTrailerCount != 0 || specialFeatureCount != 0 }
    /// `Video` or `Audio` for a playlist.
    public var mediaType: String?
    /// The item's place in a playlist, which removing it from there takes; only a playlist's items have one.
    public var playlistItemID: String?
    /// A person's birth and death; their birthplace is the first location.
    public var premiereDate: Date?
    public var endDate: Date?
    public var productionLocations: [String]?

    public init(id: String, name: String, serverID: String, type: ItemKind) {
        self.id = id
        self.name = name
        self.serverID = serverID
        self.type = type
    }

    enum CodingKeys: String, CodingKey {
        case id = "Id", name = "Name", sortName = "SortName", serverID = "ServerId", type = "Type", productionYear = "ProductionYear"
        case criticRating = "CriticRating"
        case runTimeTicks = "RunTimeTicks", officialRating = "OfficialRating", communityRating = "CommunityRating"
        case studios = "Studios"
        case genres = "Genres", artists = "Artists"
        case overview = "Overview", providerIDs = "ProviderIds", imageTags = "ImageTags"
        case primaryImageAspectRatio = "PrimaryImageAspectRatio"
        case backdropImageTags = "BackdropImageTags", userData = "UserData", seriesID = "SeriesId"
        case seriesName = "SeriesName", seasonID = "SeasonId", indexNumber = "IndexNumber"
        case indexNumberEnd = "IndexNumberEnd"
        case parentIndexNumber = "ParentIndexNumber", dateCreated = "DateCreated"
        case dateLastMediaAdded = "DateLastMediaAdded"
        case parentBackdropItemID = "ParentBackdropItemId", parentBackdropImageTags = "ParentBackdropImageTags"
        case parentLogoItemID = "ParentLogoItemId", parentLogoImageTag = "ParentLogoImageTag"
        case seriesPrimaryImageTag = "SeriesPrimaryImageTag", mediaSources = "MediaSources", people = "People"
        case childCount = "ChildCount", recursiveItemCount = "RecursiveItemCount"
        case collectionType = "CollectionType", chapters = "Chapters", remoteTrailers = "RemoteTrailers"
        case localTrailerCount = "LocalTrailerCount", specialFeatureCount = "SpecialFeatureCount"
        case mediaType = "MediaType", playlistItemID = "PlaylistItemId"
        case premiereDate = "PremiereDate", endDate = "EndDate", productionLocations = "ProductionLocations"
    }
}

public struct RemoteTrailer: Codable, Hashable, Sendable {
    public var url: String?
    enum CodingKeys: String, CodingKey { case url = "Url" }
    public init(url: String?) { self.url = url }
}

public struct Chapter: Codable, Hashable, Sendable {
    public var startPositionTicks: Int64
    public var name: String?

    public init(startPositionTicks: Int64, name: String? = nil) {
        self.startPositionTicks = startPositionTicks
        self.name = name
    }

    enum CodingKeys: String, CodingKey {
        case startPositionTicks = "StartPositionTicks", name = "Name"
    }
}

public struct UserData: Codable, Hashable, Sendable {
    public var playbackPositionTicks: Int64
    /// As the server says it. Jellyfin 12 leaves this on while a watched title is seen again; the ones before took it
    /// off as that began.
    private(set) var marked: Bool
    /// Watched, and not started again since: a title with a place in it is under way.
    public var played: Bool {
        get { marked && playbackPositionTicks <= 0 }
        set {
            marked = newValue
            // Marked watched, a title loses its place, as on the server.
            if newValue { playbackPositionTicks = 0 }
        }
    }
    public var isFavorite: Bool
    public var lastPlayedDate: Date?
    public var unplayedItemCount: Int?

    public init(
        playbackPositionTicks: Int64 = 0, played: Bool = false, isFavorite: Bool = false, lastPlayedDate: Date? = nil,
        unplayedItemCount: Int? = nil
    ) {
        self.playbackPositionTicks = playbackPositionTicks
        marked = played
        self.isFavorite = isFavorite
        self.lastPlayedDate = lastPlayedDate
        self.unplayedItemCount = unplayedItemCount
    }

    enum CodingKeys: String, CodingKey {
        case playbackPositionTicks = "PlaybackPositionTicks", marked = "Played", isFavorite = "IsFavorite"
        case lastPlayedDate = "LastPlayedDate", unplayedItemCount = "UnplayedItemCount"
    }
}

public struct MediaSource: Codable, Hashable, Sendable {
    public var id: String?
    public var container: String?
    public var supportsDirectPlay: Bool
    public var supportsDirectStream: Bool
    /// In a title's own listing: whether this account may have the picture converted. PlaybackInfo's answer says less by
    /// the same name: false only for an account that may not have the sound converted or the file repackaged either.
    public var supportsTranscoding: Bool
    public var transcodingURL: String?
    public var mediaStreams: [MediaStream]
    public var size: Int64?
    /// Where the file is on the server, its bits a second and its length: Get Info's.
    public var path: String?
    public var bitrate: Int?
    public var runTimeTicks: Int64?
    /// A channel's opening on the server, which holds a tuner until it is closed.
    public var liveStreamID: String?
    /// The server keeps a copy of the channel while somebody watches, and every stream of it is read from there. Of any
    /// other (with sharing off in the tuner's settings, and all that come as HLS) each reads from the provider itself.
    package var isShared: Bool { path?.contains("/LiveTv/LiveStreamFiles/") == true }

    public init(
        id: String?, container: String?, supportsDirectPlay: Bool = false, supportsDirectStream: Bool = false,
        supportsTranscoding: Bool = true, transcodingURL: String? = nil, mediaStreams: [MediaStream] = [],
        size: Int64? = nil, path: String? = nil, bitrate: Int? = nil, runTimeTicks: Int64? = nil,
        liveStreamID: String? = nil
    ) {
        self.liveStreamID = liveStreamID
        self.path = path
        self.bitrate = bitrate
        self.runTimeTicks = runTimeTicks
        self.id = id
        self.container = container
        self.supportsDirectPlay = supportsDirectPlay
        self.supportsDirectStream = supportsDirectStream
        self.supportsTranscoding = supportsTranscoding
        self.transcodingURL = transcodingURL
        self.mediaStreams = mediaStreams
        self.size = size
    }

    enum CodingKeys: String, CodingKey {
        case id = "Id", container = "Container", supportsDirectPlay = "SupportsDirectPlay"
        case supportsDirectStream = "SupportsDirectStream", supportsTranscoding = "SupportsTranscoding"
        case transcodingURL = "TranscodingUrl", mediaStreams = "MediaStreams", size = "Size"
        case path = "Path", bitrate = "Bitrate", runTimeTicks = "RunTimeTicks"
        case liveStreamID = "LiveStreamId"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id)
        container = try c.decodeIfPresent(String.self, forKey: .container)
        supportsDirectPlay = try c.decodeIfPresent(Bool.self, forKey: .supportsDirectPlay) ?? false
        supportsDirectStream = try c.decodeIfPresent(Bool.self, forKey: .supportsDirectStream) ?? false
        // Not said, it may: a quality that would work must never be missing.
        supportsTranscoding = try c.decodeIfPresent(Bool.self, forKey: .supportsTranscoding) ?? true
        transcodingURL = try c.decodeIfPresent(String.self, forKey: .transcodingURL)
        mediaStreams = try c.decodeIfPresent([MediaStream].self, forKey: .mediaStreams) ?? []
        size = try c.decodeIfPresent(Int64.self, forKey: .size)
        path = try c.decodeIfPresent(String.self, forKey: .path)
        bitrate = try c.decodeIfPresent(Int.self, forKey: .bitrate)
        runTimeTicks = try c.decodeIfPresent(Int64.self, forKey: .runTimeTicks)
        liveStreamID = try c.decodeIfPresent(String.self, forKey: .liveStreamID)
    }

    /// Jellyfin names an MP4's container as the demuxer does: "mov,mp4,m4a,3gp,3g2,mj2".
    public var isMP4: Bool {
        (container ?? "").lowercased().split(separator: ",").contains { DeviceProfile.containers.contains(String($0)) }
    }
}

public struct MediaStream: Codable, Hashable, Sendable {
    /// `Video`, `Audio`, `Subtitle`.
    public var type: StreamKind
    public var index: Int
    public var codec: String?
    /// The file's own name for its codec: HEVC is "hvc1" or "hev1" (`DeviceProfile.hevcTags`).
    public var codecTag: String?
    public var language: String?
    public var displayTitle: String?
    public var videoRange: String?
    public var videoRangeType: String?
    public var width: Int?
    public var height: Int?
    public var channels: Int?
    public var isDefault: Bool?
    public var isForced: Bool?
    public var isHearingImpaired: Bool?
    /// The track's own name in the file, such as "Director's Commentary".
    public var title: String?
    public var isExternal: Bool?
    public var isTextSubtitleStream: Bool?
    /// A track's own facts, for Get Info.
    public var profile: String?
    public var bitRate: Int?
    public var averageFrameRate: Double?
    public var realFrameRate: Double?
    public var bitDepth: Int?
    public var colorSpace: String?
    public var aspectRatio: String?
    public var sampleRate: Int?
    public var channelLayout: String?
    /// Where the server serves an external subtitle, as a path on the server.
    public var deliveryURL: String?

    public init(
        type: StreamKind, index: Int, codec: String? = nil, language: String? = nil, displayTitle: String? = nil,
        videoRange: String? = nil, videoRangeType: String? = nil, width: Int? = nil, height: Int? = nil,
        channels: Int? = nil, isDefault: Bool? = nil, isForced: Bool? = nil
    ) {
        self.type = type
        self.index = index
        self.codec = codec
        self.language = language
        self.displayTitle = displayTitle
        self.videoRange = videoRange
        self.videoRangeType = videoRangeType
        self.width = width
        self.height = height
        self.channels = channels
        self.isDefault = isDefault
        self.isForced = isForced
    }

    enum CodingKeys: String, CodingKey {
        case type = "Type", index = "Index", codec = "Codec", language = "Language", displayTitle = "DisplayTitle"
        case videoRange = "VideoRange", videoRangeType = "VideoRangeType", width = "Width", height = "Height"
        case channels = "Channels", isDefault = "IsDefault", isForced = "IsForced"
        case isHearingImpaired = "IsHearingImpaired", title = "Title", isExternal = "IsExternal"
        case isTextSubtitleStream = "IsTextSubtitleStream"
        case profile = "Profile", bitRate = "BitRate", averageFrameRate = "AverageFrameRate"
        case realFrameRate = "RealFrameRate", bitDepth = "BitDepth", colorSpace = "ColorSpace"
        case aspectRatio = "AspectRatio", sampleRate = "SampleRate", channelLayout = "ChannelLayout"
        case deliveryURL = "DeliveryUrl", codecTag = "CodecTag"
    }
}

public struct Person: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public var role: String?
    /// `Actor`, `Director`, `Writer`, …
    public var type: PersonKind?
    public var primaryImageTag: String?

    public init(id: String, name: String, role: String? = nil, type: PersonKind? = nil, primaryImageTag: String? = nil) {
        self.id = id
        self.name = name
        self.role = role
        self.type = type
        self.primaryImageTag = primaryImageTag
    }

    enum CodingKeys: String, CodingKey {
        case id = "Id", name = "Name", role = "Role", type = "Type", primaryImageTag = "PrimaryImageTag"
    }
}

public struct ItemPage: Decodable, Sendable {
    public let items: [BaseItem]
    /// Entries the server sent, those that can't be read too: where its next page starts.
    public let sent: Int
    public let totalRecordCount: Int
    enum CodingKeys: String, CodingKey { case items = "Items", totalRecordCount = "TotalRecordCount" }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let list = try c.decode(ItemList.self, forKey: .items)
        (items, sent) = (list.items, list.sent)
        totalRecordCount = try c.decode(Int.self, forKey: .totalRecordCount)
    }
}

/// A list read entry by entry. Jellyfin leaves an empty value out, so one item without a name can't be read, and it hid
/// the 200 titles of its page. None of them readable is an answer that isn't a list of items.
struct ItemList: Decodable {
    private struct Entry: Decodable {
        let item: BaseItem?
        init(from decoder: any Decoder) { item = try? BaseItem(from: decoder) }
    }
    let items: [BaseItem]
    let sent: Int

    init(from decoder: any Decoder) throws {
        let entries = try [Entry](from: decoder)
        (items, sent) = (entries.compactMap(\.item), entries.count)
        guard !items.isEmpty || entries.isEmpty else { throw JellyfinError.decoding }
    }
}
