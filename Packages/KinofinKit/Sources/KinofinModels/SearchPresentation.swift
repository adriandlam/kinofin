import Foundation
import KinofinKit

/// The last searches, newest first, once each whatever its case; each person's own on a shared phone.
public struct RecentSearches {
    public static let limit = 5
    private static let deviceKey = Preferences.Key.recentSearches.rawValue
    private let key: String
    private let defaults: UserDefaults
    /// `person`: who is searching; nil, the one list kept before lists were each person's.
    public init(defaults: UserDefaults, person: String? = nil) {
        self.defaults = defaults
        key = person.map { "\(Self.deviceKey)/\($0)" } ?? Self.deviceKey
        // That older list goes to the first person to open Search, once.
        if key != Self.deviceKey, defaults.object(forKey: key) == nil, let kept = defaults.stringArray(forKey: Self.deviceKey) {
            defaults.set(kept, forKey: key)
            defaults.removeObject(forKey: Self.deviceKey)
        }
    }

    public func read() -> [String] { defaults.stringArray(forKey: key) ?? [] }

    @discardableResult public func add(_ term: String) -> [String] {
        let term = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return read() }
        let kept = read().filter { $0.caseInsensitiveCompare(term) != .orderedSame }
        let all = Array(([term] + kept).prefix(Self.limit))
        defaults.set(all, forKey: key)
        return all
    }

    /// One term swiped away, whatever its case.
    @discardableResult public func remove(_ term: String) -> [String] {
        let kept = read().filter { $0.caseInsensitiveCompare(term) != .orderedSame }
        defaults.set(kept, forKey: key)
        return kept
    }

    public func clear() { defaults.removeObject(forKey: key) }
}

/// A title, an episode or a person found in the library.
public struct SearchTitleRow: Identifiable, Equatable, Sendable {
    public let item: MergedItem
    public var id: String { item.id }
    public let title: String
    public let detail: String
    public let picture: URLRequest?
    public let watched: Bool
    public let progress: Double
    /// Only on a server that's down, as Library's poster.
    public let dimmed: Bool
    /// Hide Spoilers: an episode's still stays blurred, as on its show's page.
    public let hidden: Bool
    /// As `EpisodeRow.menuSynopsis`.
    public let menuSynopsis: String?
    public let accessibilityLabel: String
    /// `down`: the servers not answering. `showsKind`: false under a Movies or TV Shows heading, which says it already.
    /// `next`: the episode of its show you're on, for Hide Spoilers (`hideSpoilers`).
    public init(_ item: MergedItem, servers: [SignedInServer], down: Set<String> = [], showsKind: Bool = true,
        episodeArtwork: EpisodeArtwork = .still, next: BaseItem? = nil, hideSpoilers: Bool = false, saved: Set<String> = []) {
        self.item = item
        let base = item.representative
        // What VoiceOver hears after the title: what the tile shows, with the kind always.
        let spoken: String
        switch base.type {
        case .episode:
            title = base.name
            detail = [base.seriesName, Spoilers.number(base)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
            spoken = detail.isEmpty ? "Episode" : detail
            picture = HomeTile(item: item, landscape: true, servers: servers, episodeArtwork: episodeArtwork).picture
        case .person:
            title = item.title
            detail = ""
            spoken = "Person"
            picture = base.imageTags?["Primary"] == nil ? nil : HomeWords.picture(item: item, kind: .primary, servers: servers, width: 240)
        default:
            let kinds: [ItemKind: String] = [.series: "TV Show", .boxSet: "Collection", .playlist: "Playlist",
                .video: "Video", .musicVideo: "Music Video"]
            let kind = kinds[base.type] ?? "Movie"
            // A playlist has no year. Where there are several servers it says whose it is, as in Library's list.
            let owner = servers.count > 1 ? servers.names[base.serverID] : nil
            let line = LibraryWords.tileDetail(base)
            let fact = base.type == .playlist ? owner : line.isEmpty ? nil : line
            title = item.title
            spoken = [kind, fact].compactMap { $0 }.joined(separator: ", ")
            detail = showsKind ? spoken : fact ?? ""
            // A poster in a grid, as Library's are, from a server that answers.
            picture = HomeWords.cover(item: item, servers: servers, down: down)
        }
        watched = base.type != .person && PageRules.tileIsWatched(item)
        progress = base.type == .person ? 0 : PageRules.tileProgress(item)
        dimmed = base.type != .person && Reachability.dimmed(item, down: down, saved: saved)
        hidden = base.type == .episode && episodeArtwork.hidesSpoilers(base, next: next, on: hideSpoilers)
        menuSynopsis = base.type == .episode && Spoilers.hidden(base, next: next, on: hideSpoilers) ? "" : nil
        let state = watched ? "Watched" : progress > 0 ? PageRules.watchBar(started: item, isShow: false)?.timeLeft : nil
        accessibilityLabel = [title, spoken, state, dimmed ? "Server Unavailable" : nil].compactMap { $0 }.joined(separator: ", ")
    }
}

/// A title Seerr found that the library doesn't have, with its Request.
public struct SearchSeerrRow: Identifiable, Equatable, Sendable {
    public enum Request: Equatable, Sendable { case offer, sending, sent(String) }
    public let title: SeerrTitle
    public var id: String { title.id }
    public let name: String
    /// Its kind and year; once asked for, its year and what Seerr is doing with it ("2025, Requested").
    public let detail: String
    public let poster: URL?
    public let request: Request
    public let accessibilityLabel: String
    public var requestLabel: String { "Request \(name)" }
    public init(_ title: SeerrTitle, sending: Bool, sent: Bool) {
        self.title = title
        name = title.title
        let kind = title.mediaType == .movie ? "Movie" : "TV Show"
        poster = title.posterURL
        if sent || !RequestRules.open(title.status) {
            request = .sent(sent ? "Requested" : RequestRules.statusLabel(title.status) ?? "Requested")
        } else {
            request = sending ? .sending : .offer
        }
        let year = title.year.map(String.init)
        if case .sent(let status) = request {
            // The status takes the kind's place; the year stays.
            detail = [year, status].compactMap { $0 }.joined(separator: ", ")
            accessibilityLabel = [name, kind, year, status].compactMap { $0 }.joined(separator: ", ")
        } else {
            detail = [kind, year].compactMap { $0 }.joined(separator: ", ")
            accessibilityLabel = "\(name), \(kind)"
        }
    }
}

public struct SearchSection: Identifiable, Equatable, Sendable {
    public enum Rows: Equatable, Sendable {
        case titles([SearchTitleRow])
        case episodes([SearchTitleRow])
        case people([SearchTitleRow])
        case seerr([SearchSeerrRow])
    }
    public let title: String
    public let rows: Rows
    public var id: String { title }
}

public struct SearchPresentation: Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        /// Nothing typed: Recent alone, at most `RecentSearches.limit`; the genres are Library's grids' filter.
        case start(recent: [String])
        /// Typed and nothing answers yet.
        case searching
        case results([SearchSection])
        case noResults(String)
        /// Nothing found because no server answered: the other tabs' Can't Reach Your Servers, not No Results.
        case unreachable
    }
    public static let prompt = "Movies, TV Shows and More"
    /// The last group, with Seerr: what it found that the library hasn't.
    public static let requestTitle = "Not in Your Library"
    public let term: String
    public let content: Content
    /// Not every server answered: the results, or the lack of them, may not be all there is.
    public let note: String?

    /// `seerr`: what Seerr found for this term; nil while it hasn't answered, or without Seerr. `seerrSettled`: Seerr has
    /// answered or been waited on long enough for No Results to be said. `down`: servers not answering, whose titles dim.
    public init(term: String, results: SearchResults?, nothingFound: Bool, recent: [String],
        seerr: [SeerrTitle]?, hasSeerr: Bool, seerrSettled: Bool,
        sending: Set<String> = [], sent: Set<String> = [], servers: [SignedInServer], down: Set<String> = [],
        episodeArtwork: EpisodeArtwork = .still, hideSpoilers: Bool = false, known: [MergedItem] = [], saved: Set<String> = []) {
        let term = term.trimmingCharacters(in: .whitespacesAndNewlines)
        self.term = term
        note = !term.isEmpty && results.map { $0.answered && !$0.complete } == true ? EmptyStateWords.incomplete : nil
        guard !term.isEmpty else {
            // A list kept before the limit came down shows only its newest.
            content = .start(recent: Array(recent.prefix(RecentSearches.limit)))
            return
        }
        let results = results ?? SearchResults()
        // One search: Seerr's matches come last, each title once however Seerr lists it.
        var seen = Set<String>()
        let found = (seerr ?? []).filter { seen.insert($0.id).inserted }
            .map { SearchSeerrRow($0, sending: sending.contains($0.id), sent: sent.contains($0.id)) }
        // Results only, as Music's and TV's searches: playing and marking live on the title page and its long press.
        var sections: [SearchSection] = []
        // Movies and TV Shows, each title once, the kind with the best match first (owner, 2026-12-13: Top Results
        // then Movies and TV Shows repeated the same titles). The heading says the kind, so a tile says its year.
        let movies = (ItemKind.movie, "Movies"), shows = (ItemKind.series, "TV Shows")
        let kinds = results.top.first?.representative.type == .series ? [shows, movies] : [movies, shows]
        for (type, title) in kinds {
            let titles = results.top.filter { $0.representative.type == type }
            guard !titles.isEmpty else { continue }
            let rows = titles.map { SearchTitleRow($0, servers: servers, down: down, showsKind: false, episodeArtwork: episodeArtwork, saved: saved) }
            sections.append(SearchSection(title: title, rows: .titles(rows)))
        }
        func rows(_ items: [MergedItem], showsKind: Bool = true) -> [SearchTitleRow] {
            items.map { SearchTitleRow($0, servers: servers, down: down, showsKind: showsKind, episodeArtwork: episodeArtwork, saved: saved) }
        }
        if !results.episodes.isEmpty {
            // Hide Spoilers: each still judged by its show's next episode, from these results or Home (`known`).
            let next = Spoilers.next(among: results.episodes + known)
            let episodes = results.episodes.map { episode in
                SearchTitleRow(episode, servers: servers, down: down, episodeArtwork: episodeArtwork,
                    next: hideSpoilers ? next(episode) : nil, hideSpoilers: hideSpoilers, saved: saved)
            }
            sections.append(SearchSection(title: "Episodes", rows: .episodes(episodes)))
        }
        if !results.videos.isEmpty {
            sections.append(SearchSection(title: "Videos", rows: .episodes(rows(results.videos, showsKind: false))))
        }
        for (title, items) in [("Collections", results.collections), ("Playlists", results.playlists)] where !items.isEmpty {
            sections.append(SearchSection(title: title, rows: .titles(rows(items, showsKind: false))))
        }
        if !results.people.isEmpty { sections.append(SearchSection(title: "People", rows: .people(rows(results.people)))) }
        if !found.isEmpty { sections.append(SearchSection(title: Self.requestTitle, rows: .seerr(found))) }
        if !sections.isEmpty {
            content = .results(sections)
        } else if nothingFound, !hasSeerr || seerrSettled {
            // "On Seerr" only once Seerr has answered: down or slow, it wasn't searched.
            content = !results.answered ? .unreachable
                : !results.complete ? .noResults("Nothing found for “\(term)” on the servers that answered.")
                : .noResults(hasSeerr && seerr != nil ? "Nothing in your library or on Seerr matches “\(term)”." : "Nothing in your library matches “\(term)”.")
        } else {
            content = .searching
        }
    }
}
