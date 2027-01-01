import Foundation

public enum SeerrMediaType: String, Codable, Hashable, Sendable { case movie, tv }

/// Where a title stands with Seerr, as the Requests page and the tiles name it.
public enum SeerrStatus: Codable, Hashable, Sendable {
    case notRequested, requested, searching, needsApproval, declined
    /// Approved, but not out yet: the date it comes out, when Seerr knows it.
    case comingSoon(Date?)
    case downloading, available
}

public struct SeerrDownload: Codable, Hashable, Sendable {
    /// When the download should finish, by the downloader's guess.
    public let finishes: Date?
    /// How much is down, 0 to 1.
    public let fraction: Double
    /// In bytes, where the downloader knows it. Optional, as `paused` is: titles saved before the two still decode.
    public var size: Double?
    /// Nothing of it moves: whatever is still to come is paused.
    public var paused: Bool?

    public init(finishes: Date?, fraction: Double, size: Double? = nil, paused: Bool? = nil) {
        self.finishes = finishes
        self.fraction = fraction
        self.size = size
        self.paused = paused
    }
}

/// Someone in a title's cast, from TMDB through Seerr.
public struct SeerrPerson: Codable, Hashable, Sendable, Identifiable {
    public let name: String
    public let role: String?
    public let photoPath: String?
    public var id: String { name + (role ?? "") }
    public var photoURL: URL? { SeerrTitle.image(photoPath, width: "w185") }

    public init(name: String, role: String?, photoPath: String?) {
        self.name = name; self.role = role; self.photoPath = photoPath
    }
}

/// A movie or show as Seerr knows it: TMDB's facts and its own request state.
public struct SeerrTitle: Codable, Identifiable, Hashable, Sendable {
    public let tmdbID: Int
    public let mediaType: SeerrMediaType
    public let title: String
    public let year: Int?
    public let posterPath: String?
    public let backdropPath: String?
    public let overview: String?
    public var status: SeerrStatus
    public var download: SeerrDownload?
    /// Minutes; only a title's own page sends it.
    public var runtime: Int?
    /// A show's season numbers, specials left out; only its own page sends them.
    public var seasons: [Int] = []
    /// Each season's episode count, by number, for the seasons sheet's footer; optional so titles saved before it still decode.
    public var seasonEpisodes: [Int: Int]?
    /// The rest of a title's own page: what the movie page shows for a library title.
    public var tagline: String?
    public var genres: [String] = []
    /// ISO 639-1, as TMDB gives it ("en").
    public var language: String?
    public var released: Date?
    public var cast: [SeerrPerson] = []
    public var directors: [String] = []
    public var studios: [String]?
    public var ageRating: String?
    /// Requests still pending or approved, with who made each: iOS's Cancel Request withdraws only the person's own.
    public var openRequests: [SeerrOpenRequest]?
    public var writers: [String] = []
    /// A trailer on the web; only http and https are kept.
    public var trailerURL: URL?
    /// TMDB's score out of 10; only a title's own page sends it.
    public var rating: Double?
    /// Rotten Tomatoes' Tomatometer, percent, from Seerr's ratings call; asked for beside a title's own page.
    public var criticsScore: Int?
    /// A show's seasons already in the library, and those asked for already, by number; only its own page sends them.
    public var librarySeasons: [Int]?
    public var jellyfinItemIDs: [String]?
    /// The available quality has only some seasons. Kept apart from the shared display status.
    public var partiallyAvailableHD: Bool?
    public var partiallyAvailableUHD: Bool?
    public var isPartiallyAvailable: Bool {
        mediaType == .tv && (partiallyAvailableHD == true || partiallyAvailableUHD == true)
    }
    public var requestedSeasons: [Int]?
    /// The same two lists for 4K, which Seerr keeps apart from 1080p's.
    public var librarySeasons4K: [Int]?
    public var requestedSeasons4K: [Int]?
    /// Requests already made for it, for Cancel Request.
    public var requestIDs: [Int] = []
    /// When it reached the library, for Ready to Watch.
    public var addedAt: Date?
    /// Each quality's own state, which `status` sums up: Request offers only a quality not asked for yet.
    public var hdStatus = SeerrStatus.notRequested
    public var uhdStatus = SeerrStatus.notRequested

    public init(
        tmdbID: Int, mediaType: SeerrMediaType, title: String, year: Int?, posterPath: String?, backdropPath: String?,
        overview: String?, status: SeerrStatus, download: SeerrDownload?
    ) {
        self.tmdbID = tmdbID
        self.mediaType = mediaType
        self.title = title
        self.year = year
        self.posterPath = posterPath
        self.backdropPath = backdropPath
        self.overview = overview
        self.status = status
        self.download = download
    }

    /// The same title with a new state, as after Request.
    public func with(status: SeerrStatus, download: SeerrDownload? = nil) -> SeerrTitle {
        var copy = self
        copy.status = status
        copy.download = download
        return copy
    }

    /// The same title as `page` has it now: each quality and the seasons too, which Request's menu goes by.
    public func standing(as page: SeerrTitle) -> SeerrTitle {
        var copy = with(status: page.status, download: page.download)
        (copy.hdStatus, copy.uhdStatus) = (page.hdStatus, page.uhdStatus)
        (copy.requestedSeasons, copy.requestedSeasons4K) = (page.requestedSeasons, page.requestedSeasons4K)
        copy.openRequests = page.openRequests
        return copy
    }

    public var id: String { "\(mediaType.rawValue)/\(tmdbID)" }
    public var posterURL: URL? { Self.image(posterPath, width: "w500") }
    public var backdropURL: URL? { Self.image(backdropPath, width: "w1280") }
    /// The backdrop at a list row's size: the command bar's.
    public var stillURL: URL? { Self.image(backdropPath, width: "w300") }

    /// TMDB's image host only: a path is appended to it, never a host taken from Seerr's answer.
    static func image(_ path: String?, width: String) -> URL? {
        guard let path, path.hasPrefix("/"), !path.hasPrefix("//") else { return nil }
        return URL(string: "https://image.tmdb.org/t/p/\(width)\(path)")
    }
}

/// One of the person's requests: the title by its TMDB ID (its name comes from the title's own page).
public struct SeerrRequestItem: Identifiable, Hashable, Sendable {
    public let id: Int
    public let tmdbID: Int
    public let mediaType: SeerrMediaType
    public let is4k: Bool
    public let status: SeerrStatus
    public let download: SeerrDownload?
    public let createdAt: Date?
    /// Still waiting on approval (Seerr's request status 1), whatever the title's media status reads as.
    public let pending: Bool
    /// What Seerr's downloader reports for the request's quality, several downloads as one, even when the title is
    /// partly in the library already (media status 4), which `status` reads as available: the Requests list's to use.
    public let inProgress: SeerrDownload?
}

/// What Request sends: a movie, or a show's seasons. A server and profile are sent only by someone who may choose them;
/// without them Seerr uses the quality's default server and its profile.
public struct SeerrRequest: Encodable, Sendable {
    public let mediaType: SeerrMediaType
    public let mediaID: Int
    public let is4k: Bool
    public var seasons: [Int]?
    public var serverID: Int?
    public var profileID: Int?

    public init(mediaType: SeerrMediaType, mediaID: Int, is4k: Bool, seasons: [Int]? = nil) {
        self.mediaType = mediaType
        self.mediaID = mediaID
        self.is4k = is4k
        self.seasons = seasons
    }

    enum CodingKeys: String, CodingKey { case mediaType, mediaID = "mediaId", is4k, seasons, serverID = "serverId", profileID = "profileId" }
}

/// The bits of Seerr's permissions Request reads (Seerr's server/lib/permissions.ts). Admin has every one.
public struct SeerrPermissions: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let admin = SeerrPermissions(rawValue: 2)
    public static let manageRequests = SeerrPermissions(rawValue: 16)
    public static let request = SeerrPermissions(rawValue: 32)
    public static let request4K = SeerrPermissions(rawValue: 1024)
    public static let request4KMovie = SeerrPermissions(rawValue: 2048)
    public static let request4KTV = SeerrPermissions(rawValue: 4096)
    public static let requestAdvanced = SeerrPermissions(rawValue: 8192)
    public static let requestMovie = SeerrPermissions(rawValue: 262_144)
    public static let requestTV = SeerrPermissions(rawValue: 524_288)

    public func mayRequest(_ type: SeerrMediaType) -> Bool {
        !intersection([.admin, .request, type == .movie ? .requestMovie : .requestTV]).isEmpty
    }

    public func mayRequest4K(_ type: SeerrMediaType) -> Bool {
        !intersection([.admin, .request4K, type == .movie ? .request4KMovie : .request4KTV]).isEmpty
    }

    /// May send a server and profile with a request; Seerr ignores them from anyone else.
    public var mayChooseProfile: Bool { !intersection([.admin, .manageRequests, .requestAdvanced]).isEmpty }
}

/// A Radarr or Sonarr profile: "HD-1080p".
public struct SeerrProfile: Decodable, Hashable, Sendable, Identifiable {
    public let id: Int
    public let name: String

    public init(id: Int, name: String) {
        self.id = id
        self.name = name
    }
}

/// The server one quality is requested from: Seerr's default for it, its profiles, and the one it uses.
public struct SeerrQualityServer: Hashable, Sendable {
    public let serverID: Int
    public let profileID: Int
    public let profiles: [SeerrProfile]
    /// A successful lookup may return an empty list.
    public let profilesLoaded: Bool
    /// The Radarr or Sonarr server's name in Seerr ("Radarr 4K").
    public var name: String?

    public init(serverID: Int, profileID: Int, profiles: [SeerrProfile], name: String? = nil, profilesLoaded: Bool = true) {
        (self.serverID, self.profileID, self.profiles, self.name) = (serverID, profileID, profiles, name)
        self.profilesLoaded = profilesLoaded
    }

    public var profileName: String? { profiles.first { $0.id == profileID }?.name }
}

/// What Request can ask for, for a movie or a show: each permitted quality with a default Seerr server.
public struct SeerrRequestOptions: Hashable, Sendable {
    public var hd: SeerrQualityServer?
    public var uhd: SeerrQualityServer?
    public var additionalHD: [SeerrQualityServer]
    public var additionalUHD: [SeerrQualityServer]
    /// The person may choose the profile (and so the server) a request goes to.
    public var choosesProfile: Bool
    /// The Seerr user Kinofin signs in as, from `/auth/me`.
    public var userID: Int? = nil

    public init(hd: SeerrQualityServer?, uhd: SeerrQualityServer?, choosesProfile: Bool,
        additionalHD: [SeerrQualityServer] = [], additionalUHD: [SeerrQualityServer] = []) {
        (self.hd, self.uhd, self.choosesProfile) = (hd, uhd, choosesProfile)
        (self.additionalHD, self.additionalUHD) = (additionalHD, additionalUHD)
    }
}

/// One of Seerr's Radarr or Sonarr servers, as `/service/radarr` lists them.
struct RawServer: Decodable {
    let id: Int
    var name: String? = nil
    let is4k: Bool
    let isDefault: Bool
    let activeProfileId: Int?
}

public enum SeerrError: Error, Equatable, Sendable {
    case invalidAddress
    case unreachable
    case untrustedCertificate
    case keyRejected
    case sessionRejected
    case signInRefused
    case emailSignInRefused
    case permissionDenied
    case quotaReached
    case blocklisted
    case noSeasonsAvailable
    case server(status: Int)
}

// MARK: Seerr's JSON

struct RawPage: Decodable {
    let results: [RawTitle]
}

struct RawTitle: Decodable {
    let id: Int
    let mediaType: String?
    let title: String?
    let name: String?
    let releaseDate: String?
    let firstAirDate: String?
    let posterPath: String?
    let backdropPath: String?
    let overview: String?
    let runtime: Int?
    let seasons: [RawSeason]?
    let mediaInfo: RawMedia?
    let tagline: String?
    let genres: [RawName]?
    let originalLanguage: String?
    let credits: RawCredits?
    let relatedVideos: [RawVideo]?
    var voteAverage: Double? = nil
    var productionCompanies: [RawName]?
    var networks: [RawName]?
    var releases: RawCertifications?
    var contentRatings: RawCertifications?
}

struct RawCertifications: Decodable {
    struct Region: Decodable {
        struct Release: Decodable { let certification: String? }
        let country: String?
        let rating: String?
        let releases: [Release]?

        enum CodingKeys: String, CodingKey {
            case country = "iso_3166_1", rating, releases = "release_dates"
        }
    }
    let results: [Region]?

    func rating(in country: String?) -> String? {
        guard let country, let region = results?.first(where: { $0.country == country }) else { return nil }
        return ([region.rating] + (region.releases ?? []).map(\.certification))
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }
}

struct RawName: Decodable { let name: String }

struct RawCredits: Decodable {
    let cast: [RawCast]?
    let crew: [RawCrew]?
}

struct RawCast: Decodable {
    let name: String
    let character: String?
    let profilePath: String?
}

struct RawCrew: Decodable {
    let name: String
    let job: String?
}

struct RawVideo: Decodable {
    let url: String?
    let type: String?
}

struct RawSeason: Decodable {
    let seasonNumber: Int
    var episodeCount: Int? = nil
}

struct RawMedia: Decodable {
    var mediaAddedAt: String? = nil
    let status: Int?
    let tmdbId: Int?
    let mediaType: String?
    let requests: [RawRequestState]?
    let downloadStatus: [RawDownload]?
    /// 4K is kept beside 1080p, in fields of its own.
    var status4k: Int? = nil
    var jellyfinMediaId: String? = nil
    var jellyfinMediaId4k: String? = nil
    var downloadStatus4k: [RawDownload]? = nil
    /// Each season's own media status, as `status` is the title's.
    var seasons: [RawMediaSeason]? = nil
}

struct RawMediaSeason: Decodable {
    let seasonNumber: Int
    let status: Int?
    var status4k: Int? = nil
}

struct RawRequestState: Decodable {
    struct User: Decodable { let id: Int }
    let id: Int
    let status: Int
    var is4k: Bool? = nil
    var requestedBy: User? = nil
}

/// A request Seerr still holds open (1 pending approval, 2 approved), and the Seerr user who made it.
public struct SeerrOpenRequest: Codable, Hashable, Sendable {
    public let id: Int
    public let requestedBy: Int?
    public init(id: Int, requestedBy: Int?) { (self.id, self.requestedBy) = (id, requestedBy) }
}

struct RawDownload: Decodable {
    let estimatedCompletionTime: String?
    let size: Double?
    let sizeLeft: Double?
    /// Radarr's and Sonarr's own word for it: "downloading", "queued", "paused".
    var status: String? = nil
}

struct RawRequestPage: Decodable {
    let results: [RawRequest]
}

struct RawRequest: Decodable {
    let id: Int
    let status: Int
    let is4k: Bool?
    let createdAt: String?
    let media: RawMedia?
}

/// With format styles: an `ISO8601DateFormatter` made for each date took a second for a page of 100 requests.
enum SeerrDates {
    static func instant(_ text: String?) -> Date? { text.flatMap(JellyfinJSON.parseDate) }

    /// "2027-06-01": midnight UTC that day.
    static func day(_ text: String?) -> Date? {
        text.flatMap { try? Date.ISO8601FormatStyle().year().month().day().parse($0) }
    }
}
