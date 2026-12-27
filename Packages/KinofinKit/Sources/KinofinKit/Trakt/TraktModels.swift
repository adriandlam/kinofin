import CryptoKit
import Foundation

/// The Trakt app this build was made with: its client ID and redirect, from Info.plist (set in local.mk, never in
/// Git). There is no client secret: sign-in is PKCE, as Trakt asks of apps that can't keep one.
public struct TraktApp: Sendable, Equatable {
    public let clientID: String
    public let redirectURI: String

    /// nil without a client ID, or with Xcode's placeholder left unexpanded.
    public init?(clientID: String?, redirectURI: String?) {
        guard let clientID, !clientID.isEmpty, !clientID.hasPrefix("$(") else { return nil }
        self.clientID = clientID
        let redirect = redirectURI ?? ""
        self.redirectURI = redirect.isEmpty || redirect.hasPrefix("$(") ? "\(KinofinInfo.urlScheme)://trakt" : redirect
    }

    public static func fromBundle(_ bundle: Bundle = .main) -> TraktApp? {
        TraktApp(
            clientID: bundle.object(forInfoDictionaryKey: "TraktClientID") as? String,
            redirectURI: bundle.object(forInfoDictionaryKey: "TraktRedirectURI") as? String)
    }

    /// What the sign-in sheet waits for the redirect on. A Trakt app open to everybody may return only to an https
    /// address, where the website passes the answer on to the app's own scheme.
    public var callbackScheme: String {
        guard let scheme = URL(string: redirectURI)?.scheme, scheme != "https" else { return KinofinInfo.urlScheme }
        return scheme
    }
}

/// Proof Key for Code Exchange (RFC 7636): the verifier stays here, its hash goes with the sign-in.
public struct PKCE: Sendable {
    public let verifier: String
    public var challenge: String { Self.challenge(for: verifier) }

    public init() {
        var bytes = [UInt8](repeating: 0, count: 48)
        for i in bytes.indices { bytes[i] = UInt8.random(in: .min ... .max) }
        verifier = Self.base64URL(Data(bytes))
    }

    public static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// A Trakt sign-in, kept in the Keychain as JSON.
public struct TraktToken: Codable, Sendable, Equatable {
    public var accessToken: String
    public var refreshToken: String
    public var expiresAt: Date
    /// The Trakt account's name, for Settings.
    public var username: String?

    public init(accessToken: String, refreshToken: String, expiresAt: Date, username: String? = nil) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.username = username
    }
}

public enum TraktError: Error, Equatable, Sendable {
    case unreachable
    /// The sign-in was refused: expired past refreshing, or revoked on trakt.tv.
    case unauthorized
    case server(status: Int)
    case decoding

    /// Nothing said about what was being sent: it can wait and go again. Not reached, busy, a sign-in taken back, or a
    /// 403, which is about the app or the network (a VPN's address), never about a title.
    public var waits: Bool {
        switch self {
        case .unreachable, .unauthorized: true
        case .server(let status): status == 403 || HTTPStatus.isTemporary(status)
        case .decoding: false
        }
    }
}

/// A title's IDs as Trakt keys them; Jellyfin's provider IDs give the last three.
public struct TraktIDs: Codable, Hashable, Sendable {
    public var trakt: Int?
    public var slug: String?
    public var imdb: String?
    public var tmdb: Int?
    public var tvdb: Int?

    public init(trakt: Int? = nil, slug: String? = nil, imdb: String? = nil, tmdb: Int? = nil, tvdb: Int? = nil) {
        (self.trakt, self.slug, self.imdb, self.tmdb, self.tvdb) = (trakt, slug, imdb, tmdb, tvdb)
    }

    public init(providerIDs: [String: String]?) {
        let ids = Dictionary((providerIDs ?? [:]).map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
        self.init(imdb: ids["imdb"].flatMap { $0.isEmpty ? nil : $0 }, tmdb: ids["tmdb"].flatMap(Int.init), tvdb: ids["tvdb"].flatMap(Int.init))
    }

    public var isEmpty: Bool { imdb == nil && tmdb == nil && tvdb == nil && trakt == nil }

    /// The same title: any outside ID in common.
    public func matches(_ other: TraktIDs) -> Bool {
        (imdb != nil && imdb == other.imdb) || (tmdb != nil && tmdb == other.tmdb) || (tvdb != nil && tvdb == other.tvdb)
            || (trakt != nil && trakt == other.trakt)
    }
}

public enum TraktKind: String, Codable, Sendable {
    case movie, show

    var plural: String { rawValue + "s" }
}

public struct TraktList: Decodable, Hashable, Sendable, Identifiable {
    public struct IDs: Decodable, Hashable, Sendable {
        public let trakt: Int
        public let slug: String?

        public init(trakt: Int, slug: String? = nil) {
            self.trakt = trakt
            self.slug = slug
        }
    }

    public let name: String
    public let ids: IDs
    public let itemCount: Int
    public var id: Int { ids.trakt }

    public init(name: String, ids: IDs, itemCount: Int) {
        self.name = name
        self.ids = ids
        self.itemCount = itemCount
    }
}

/// A movie or show on the person's Trakt watchlist.
public struct TraktTitle: Codable, Hashable, Sendable, Identifiable {
    public let kind: TraktKind
    public let title: String
    public let year: Int?
    public let ids: TraktIDs
    /// Trakt's poster, when it sent one.
    public var posterURL: URL?

    public init(kind: TraktKind, title: String, year: Int?, ids: TraktIDs, posterURL: URL? = nil) {
        (self.kind, self.title, self.year, self.ids, self.posterURL) = (kind, title, year, ids, posterURL)
    }

    public var id: String { "\(kind.rawValue)/\(ids.trakt.map(String.init) ?? ids.slug ?? title)" }

    /// Its page on trakt.tv.
    public var webURL: URL {
        let key = ids.slug ?? ids.trakt.map(String.init) ?? ""
        return URL(string: "https://trakt.tv/\(kind.plural)/\(key)")!
    }
}

/// The person's own rating of a movie or show, 1 to 10.
public struct TraktRating: Codable, Hashable, Sendable {
    public let kind: TraktKind
    public let ids: TraktIDs
    public let rating: Int

    public init(kind: TraktKind, ids: TraktIDs, rating: Int) {
        (self.kind, self.ids, self.rating) = (kind, ids, rating)
    }

    /// Trakt's own word for each rating, as its site shows them.
    public static func word(_ rating: Int) -> String {
        ["Weak Sauce :(", "Terrible", "Bad", "Poor", "Meh", "Fair", "Good", "Great", "Superb", "Totally Ninja!"][min(max(rating, 1), 10) - 1]
    }
}

/// Trakt's community rating: 0 to 10, and how many people gave it.
public struct TraktScore: Hashable, Sendable {
    public let rating: Double
    public let votes: Int

    public init(rating: Double, votes: Int) {
        self.rating = rating
        self.votes = votes
    }

    /// What an answer gave: nil without a rating, or with nobody's (Trakt sends 0 for a title no one has rated).
    init?(_ rating: Double?, votes: Int?) {
        guard let rating, (0...10).contains(rating), votes != 0 else { return nil }
        self.init(rating: rating, votes: votes ?? 0)
    }

    /// As trakt.tv writes it: "81%".
    public var percent: String { "\(Int((rating * 10).rounded()))%" }
}

/// What Trakt said of one title: its community's rating, and Rotten Tomatoes' Tomatometer, 0 to 100.
public struct TraktScores: Hashable, Sendable {
    public let trakt: TraktScore?
    public let critics: Int?

    public init(trakt: TraktScore? = nil, critics: Int? = nil) {
        self.trakt = trakt
        self.critics = critics
    }
}

/// What the player tells Trakt: started (or resumed), paused, or stopped, and how far through.
public struct TraktScrobble: Codable, Hashable, Sendable {
    public enum Action: String, Codable, Sendable { case start, pause, stop }

    public enum Target: Codable, Hashable, Sendable {
        case movie(TraktIDs)
        case episode(show: TraktIDs, season: Int, number: Int)
    }

    public let action: Action
    public let target: Target
    /// 0 to 100.
    public let progress: Double

    public init(action: Action, target: Target, progress: Double) {
        self.action = action
        self.target = target
        self.progress = min(max(progress, 0), 100)
    }

    /// Trakt counts a title watched at a stop past 80%: that one waits if it can't be sent. A start or pause sent late
    /// would say something no longer true, so those go now or not at all.
    public var waits: Bool { action == .stop && progress >= 80 }
}

/// A title on Home's Trakt Watchlist: the library's copies when a server has it, else Seerr's page for it when Seerr
/// is set up.
public struct WatchlistEntry: Codable, Hashable, Sendable, Identifiable {
    public let title: TraktTitle
    public var owned: MergedItem?
    public var seerr: SeerrTitle?

    public init(title: TraktTitle, owned: MergedItem? = nil, seerr: SeerrTitle? = nil) {
        self.title = title
        self.owned = owned
        self.seerr = seerr
    }

    public var id: String { title.id }
}

public extension TraktTitle {
    /// The title as Seerr asks for it: its request page loads the rest. nil without a TMDB number.
    var seerrTitle: SeerrTitle? {
        ids.tmdb.map { SeerrTitle(tmdbID: $0, mediaType: kind == .movie ? .movie : .tv, title: title, year: year,
            posterPath: nil, backdropPath: nil, overview: nil, status: .notRequested, download: nil) }
    }
}
