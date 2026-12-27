import Foundation
import KinofinKit

/// Where Trakt stands: this build has no Trakt app, signed out, or signed in as someone.
public enum TraktState: Equatable, Sendable {
    case unavailable, signedOut
    case signedIn(username: String?)
}

public enum TraktChangeFailure: Error, Equatable, Sendable {
    case unreachable, refused, signedOut

    public static let title = "Trakt Wasn’t Changed"

    public var message: String {
        switch self {
        case .unreachable: "Trakt isn’t reachable."
        case .refused: "Trakt didn’t take the change."
        case .signedOut: "Sign in to Trakt again in Settings."
        }
    }
}

/// Trakt's state, scrobbling decision, sign-in result, and title metadata on both apps.
public enum TraktRules {
    /// The Keychain entry the token is kept under.
    public static let secretKey = "trakt"
    public static func stars(forRating rating: Int) -> Double { Double(rating) / 2 }

    /// The rating under a finger `fraction` of the way along five stars: each half star is one of Trakt's ten points.
    public static func rating(at fraction: Double) -> Int { min(10, max(1, Int((fraction * 10).rounded(.up)))) }

    /// "3.5 of 5 stars".
    public static func starCount(_ rating: Int) -> String { "\(stars(forRating: rating).formatted()) of 5 stars" }

    public static func state(hasApp: Bool, token: TraktToken?) -> TraktState {
        guard hasApp else { return .unavailable }
        return token.map { .signedIn(username: $0.username) } ?? .signedOut
    }

    public static func scrobbles(pluginLinkedForUser: Bool?) -> Bool { pluginLinkedForUser != true }

    /// Where Trakt sent the person back to: the code to trade for a token, or what to say (empty when they said no).
    public static func code(from callback: URL, state: String) -> Result<String, SignInRefusal> {
        let query = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard query.first(where: { $0.name == "state" })?.value == state, let code = query.first(where: { $0.name == "code" })?.value
        else {
            return .failure(SignInRefusal(message: query.contains { $0.name == "error" } ? "" : signInFailed))
        }
        return .success(code)
    }

    public struct SignInRefusal: Error, Equatable, Sendable {
        public let message: String
        public init(message: String) { self.message = message }
    }

    public static let signInFailed = "Trakt didn’t sign you in. \(invitedOnly)"
    /// Trakt lets nobody else in until it has approved Kinofin (25 December 2026). Goes with Trakt's yes.
    static let invitedOnly = "During the beta, only invited people can sign in to Trakt."
    /// Word for word what Trakt asks an app to say in its settings (its API use policy, October 2026).
    public static let notice = "Kinofin uses Trakt but is not endorsed or certified by Trakt."
    /// What stands under Trakt in Settings.
    public static func footer(signedIn: Bool) -> String { signedIn ? notice : "\(invitedOnly) \(notice)" }

    /// The trade of code for token failed: unreachable, or refused.
    public static func exchangeFailure(_ error: any Error) -> String {
        changeFailure(error, signedIn: true) == .unreachable ? TraktChangeFailure.unreachable.message : signInFailed
    }

    public static func changeFailure(_ error: any Error, signedIn: Bool) -> TraktChangeFailure {
        if (error as? TraktError) == .unreachable { return .unreachable }
        return signedIn ? .refused : .signedOut
    }

    /// A title's outside IDs, from every copy.
    public static func ids(_ item: MergedItem) -> TraktIDs {
        var all: [String: String] = [:]
        for copy in item.copies { all.merge(copy.item.providerIDs ?? [:]) { a, _ in a } }
        return TraktIDs(providerIDs: all)
    }

    public static func kind(_ item: MergedItem) -> TraktKind? {
        switch item.representative.type {
        case .movie: .movie
        case .series: .show
        default: nil
        }
    }

    /// The person's rating of the title, 1 to 10.
    public static func rating(_ item: MergedItem, in ratings: [TraktRating]) -> Int? {
        guard let kind = kind(item) else { return nil }
        let ids = ids(item)
        return ratings.first { $0.kind == kind && $0.ids.matches(ids) }?.rating
    }

    /// A title Seerr found, as Trakt knows it: its TMDB number is enough for the watchlist and a rating.
    public static func title(_ seerr: SeerrTitle) -> TraktTitle {
        TraktTitle(kind: seerr.mediaType == .tv ? .show : .movie, title: seerr.title, year: seerr.year, ids: TraktIDs(tmdb: seerr.tmdbID))
    }

    /// A Request page's Trakt entries, as a library title's menu has them: nil `watchlisted` (signed out) is none.
    public static func requestEntries(watchlisted: Bool?) -> [ItemMenuEntry] {
        watchlisted.map { [$0 ? .removeFromWatchlist : .addToWatchlist, .rateOnTrakt] } ?? []
    }

    /// `ratings` with the title's rating set, or taken away with nil.
    public static func rated(_ ratings: [TraktRating], kind: TraktKind, ids: TraktIDs, _ rating: Int?) -> [TraktRating] {
        var ratings = ratings
        ratings.removeAll { $0.kind == kind && $0.ids.matches(ids) }
        if let rating { ratings.append(TraktRating(kind: kind, ids: ids, rating: rating)) }
        return ratings
    }
}
