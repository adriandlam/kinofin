import Foundation
import KinofinKit
import Observation

/// Rotten Tomatoes' scores Seerr gave this session, by media type and TMDB id, so a title is asked for once wherever
/// it shows: its request page, a library title's page that Jellyfin gave no score, Home's hero. "Asked, none" is kept
/// too. Best effort: nothing waits on it, and a badge lands when its answer does.
@MainActor @Observable public final class SeerrCritics {
    /// Each title asked for: its score, or nil inside when Seerr had none.
    // ponytail: a failed ask is kept as "none" until the app restarts or Seerr changes; give it a retry time if
    // scores go missing after a blip.
    private var answers: [String: Int?] = [:]
    @ObservationIgnored private var asking: [String: Task<Int?, Never>] = [:]
    @ObservationIgnored private var account = 0

    public init() {}

    private static func key(_ type: SeerrMediaType, _ tmdbID: Int) -> String { "\(type.rawValue)/\(tmdbID)" }

    /// What is known now, without asking: nil until Seerr answers, and when it had none.
    public func score(_ type: SeerrMediaType, tmdbID: Int) -> Int? { answers[Self.key(type, tmdbID)] ?? nil }

    /// Whether Seerr was asked and has answered, score or none.
    public func asked(_ type: SeerrMediaType, tmdbID: Int) -> Bool { answers[Self.key(type, tmdbID)] != nil }

    /// Asks Seerr, once a session per title: every later call gets the first answer. Nil without Seerr.
    @discardableResult public func load(_ type: SeerrMediaType, tmdbID: Int, client: SeerrClient?) async -> Int? {
        let key = Self.key(type, tmdbID)
        if let known = answers[key] { return known }
        guard let client else { return nil }
        let account = account
        let ask = asking[key] ?? Task { await client.criticsScore(type, tmdbID: tmdbID) }
        asking[key] = ask
        let score = await ask.value
        // Seerr changed meanwhile: this answer was another account's.
        guard account == self.account else { return nil }
        answers[key] = .some(score)
        asking[key] = nil
        return score
    }

    /// Another Seerr, or none: what the last one said goes.
    public func forget() {
        account += 1
        (answers, asking) = ([:], [:])
    }
}

/// What Trakt said this session, by title: a title is asked for once wherever it shows.
/// "Asked, none" is kept; a failed ask isn't, so the next page to open asks again. Best effort, as Seerr's are.
@MainActor @Observable public final class TraktScoreStore {
    /// Under each of the title's outside IDs, so a page that knows more of them than Home did finds the same answer.
    private var answers: [String: TraktScores] = [:]
    @ObservationIgnored private var asking: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var account = 0

    public init() {}

    /// What is known now, without asking.
    public func scores(_ kind: TraktKind, _ ids: TraktIDs) -> TraktScores? {
        WatchlistShelf.keys(kind, ids).lazy.compactMap { self.answers[$0] }.first
    }

    /// `client`: nil when nobody is signed in, and then nothing is asked.
    @discardableResult public func load(_ kind: TraktKind, _ ids: TraktIDs, client: @escaping @MainActor () async -> TraktClient?) async -> TraktScores? {
        if let known = scores(kind, ids) { return known }
        let keys = WatchlistShelf.keys(kind, ids)
        guard !keys.isEmpty else { return nil }
        let account = account
        let ask = keys.lazy.compactMap { self.asking[$0] }.first ?? Task {
            let found = try? await client()?.score(kind: kind, ids: ids)
            // Signed out meanwhile: this answer was another account's.
            guard account == self.account else { return }
            for key in keys {
                asking[key] = nil
                if let found { answers[key] = found }
            }
        }
        for key in keys { asking[key] = ask }
        await ask.value
        return scores(kind, ids)
    }

    /// Signed out of Trakt, or in as someone else.
    public func forget() {
        account += 1
        (answers, asking) = ([:], [:])
    }
}

/// Where a title's Tomatometer comes from: Jellyfin's `criticRating` on any of its copies, else Trakt's while signed in
/// there, else Seerr's ratings call by the title's TMDB id (owner, 2026-12-17: "Missing rotten tomatoes for most
/// movies?", "Possible to pull ratings from trakt too?").
public enum CriticsRules {
    /// Jellyfin's score: the page's own item first (the representative, or the one its page loaded), then each copy.
    public static func jellyfin(_ merged: MergedItem, item: BaseItem? = nil) -> Float? {
        ([item?.criticRating] + merged.copies.map(\.item.criticRating)).compactMap { $0 }.first
    }

    /// What Seerr is asked by when no copy has a score: a movie's or a show's TMDB id, from whichever copy has one.
    /// Nil for an episode or anything else, a title with a score already, or one without a TMDB id.
    public static func seerrKey(_ merged: MergedItem, item: BaseItem? = nil) -> (type: SeerrMediaType, tmdbID: Int)? {
        let base = item ?? merged.representative
        guard jellyfin(merged, item: item) == nil,
            let type: SeerrMediaType = base.type == .movie ? .movie : base.type == .series ? .tv : nil,
            let id = ([base] + merged.copies.map(\.item)).lazy.compactMap({ copy in
                copy.providerIDs?.first { $0.key.lowercased() == "tmdb" }.flatMap { Int($0.value) }
            }).first
        else { return nil }
        return (type, id)
    }

    /// The score a title shows: any copy's, else what Trakt said, else what Seerr said.
    public static func score(_ merged: MergedItem, item: BaseItem? = nil, trakt: TraktScores? = nil, seerr: Int? = nil) -> CriticsScore? {
        jellyfin(merged, item: item).map(CriticsScore.init) ?? score(trakt: trakt, seerr: seerr)
    }

    /// The same for a title with no copies, not in the library.
    public static func score(trakt: TraktScores?, seerr: Int?) -> CriticsScore? {
        (trakt?.critics ?? seerr).flatMap { CriticsScore(Float($0)) }
    }
}

extension SeerrCritics {
    /// A library title's score from Seerr, as known now; nil when a copy has its own, or Seerr hasn't one (yet).
    public func score(for merged: MergedItem, item: BaseItem? = nil) -> Int? {
        CriticsRules.seerrKey(merged, item: item).flatMap { score($0.type, tmdbID: $0.tmdbID) }
    }

    /// Asks Seerr for a library title's score, once, when it needs one: no copy's own and none from Trakt, a movie or a
    /// show with a TMDB id, and Seerr connected. For a title's opened page and Home's hero, never for every tile of a
    /// shelf.
    public func load(for merged: MergedItem, item: BaseItem? = nil, trakt: TraktScores? = nil, client: SeerrClient?) async {
        guard trakt?.critics == nil, let client, let key = CriticsRules.seerrKey(merged, item: item) else { return }
        await load(key.type, tmdbID: key.tmdbID, client: client)
    }
}
