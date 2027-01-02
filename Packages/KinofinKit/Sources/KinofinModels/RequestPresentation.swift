import Foundation
import KinofinKit

/// A Seerr title's poster on Discover and Requests: its line under the name and what its foot shows.
public struct SeerrPoster: Identifiable, Equatable, Sendable {
    public enum Foot: Equatable, Sendable {
        /// Request applies; the Mac's tile offers it in a capsule.
        case request
        case requested
        case downloading(Double)
        case none
    }
    public let title: SeerrTitle
    public var id: String { title.id }
    public let name: String
    /// One short status under the name: "2025", "18 Dec", "Requested", "Downloading", "In Library",
    /// "Partly in Library" on Discover; "Ready in 20 min", "Needs Approval" on Requests.
    public let line: String
    public let foot: Foot
    public let picture: URLRequest?
    public let accessibilityLabel: String

    /// `onRequests`: the Requests page's tile, whose section heading says the rest and whose line says which wait it is.
    public init(_ title: SeerrTitle, onRequests: Bool = false, now: Date = .now) {
        self.title = title
        name = title.title
        picture = title.posterURL.map { URLRequest(url: $0) }
        let year = title.year.map(String.init) ?? ""
        let unreleased = title.released.map { $0 > now } ?? false
        switch title.status {
        case .downloading:
            foot = .downloading(RequestsRules.bar(title) ?? 0)
        case .available:
            foot = .none
        case .notRequested, .declined:
            foot = onRequests ? .none : .request
        default:
            foot = onRequests ? .none : .requested
        }
        // Where it is with the request first, then when it opens, then its year.
        let opens = title.mediaType == .movie && unreleased ? title.released.map { RequestsRules.releaseDay($0, month: .abbreviated) } : nil
        if onRequests {
            line = RequestsRules.tileLine(title, now: now)
        } else if title.status == .downloading {
            line = RequestsRules.downloadWord(title)
        } else if foot == .requested {
            line = "Requested"
        } else if title.status == .available {
            line = Self.inLibrary(title)
        } else if let opens {
            line = opens
        } else {
            line = year
        }
        let spokenDay = opens.map { "In Theaters \($0)" }
        accessibilityLabel = [name, onRequests ? nil : year.isEmpty ? nil : year,
            Self.spoken(title, now: now, line: onRequests ? line : foot == .request ? spokenDay : nil)]
            .compactMap { $0 }.joined(separator: ", ")
    }

    static func inLibrary(_ title: SeerrTitle) -> String { title.isPartiallyAvailable ? "Partly in Library" : "In Library" }

    /// "Requested", "Downloading, ready in 20 minutes", "In Library".
    static func spoken(_ title: SeerrTitle, now: Date, line: String?) -> String? {
        switch title.status {
        case .downloading:
            guard RequestsRules.left(title, now: now) != nil, let finishes = title.download?.finishes else {
                return RequestsRules.downloadWord(title)
            }
            return "Downloading, ready in \(RequestsRules.spokenSpan(finishes.timeIntervalSince(now)))"
        case .available: return inLibrary(title)
        case .notRequested: return line
        default: return line ?? RequestRules.statusLabel(title.status) ?? "Requested"
        }
    }
}

/// One of Request's menu rows: "1080p", its server ("Bristol") or profile under it, why it can't be chosen.
public struct RequestChoiceRow: Identifiable, Equatable, Sendable {
    public let quality: RequestQuality
    public var id: RequestQuality { quality }
    public let title: String
    public let detail: String?
    public let taken: String?
    /// The server whose profile the person may choose among more than one.
    public let profiles: SeerrQualityServer?
    /// The servers it can go to while open, Seerr's default first (`RequestRules.servers`): more than one is a choice.
    public var servers: [SeerrQualityServer] = []
}

/// A season in Request's seasons sheet, greyed when the library has it or it's asked for.
public struct RequestSeasonRow: Identifiable, Equatable, Sendable {
    public let number: Int
    public var id: Int { number }
    public var title: String { "Season \(number)" }
    public let taken: String?
    /// Seerr's episode count, when it sent one.
    public var episodes: Int? = nil
}

/// Someone in a requestable title's cast: TMDB's face, name and role.
public struct RequestCast: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let role: String
    public let picture: URLRequest?
    public var accessibilityLabel: String { PersonPresentation.faceLabel(name: name, role: role) }
    public init(person: SeerrPerson) {
        id = person.id; name = person.name; role = person.role ?? ""; picture = person.photoURL.map { URLRequest(url: $0) }
    }
}

/// A title not in the library, as its page shows it.
public struct RequestPagePresentation: Equatable, Sendable {
    public let title: SeerrTitle
    public let genre: String?
    public let year: String?
    public let length: String?
    public let score: String?
    /// Trakt's community score, while signed in to Trakt.
    public let trakt: TraktScore?
    /// The person's own Trakt rating, 1 to 10.
    public let mine: Int?
    /// Rotten Tomatoes' Tomatometer, once Trakt or Seerr's ratings call gave it.
    public let critics: CriticsScore?
    /// The line's rating badges, as a library title's page has them: the Tomatometer when known, TMDB's score,
    /// then the person's own.
    public var badges: [RatingBadge] {
        [critics.map { RatingBadge(critics: $0) }, score.map { RatingBadge(score: $0, source: "TMDB") },
            mine.map { RatingBadge(mine: $0) }].compactMap { $0 }
    }
    /// The original language by name; nil when Seerr left it out.
    public static func language(_ title: SeerrTitle) -> String? {
        title.language.flatMap { $0.isEmpty ? nil : Locale.current.localizedString(forLanguageCode: $0) }
    }

    /// What the Mac's page lists beside the overview. The iPhone's and iPad's builds its own rows, which hold their places while loading.
    public static func information(_ title: SeerrTitle) -> [PageFact] {
        var facts: [PageFact] = []
        if let released = title.released {
            facts.append(PageFact(title.mediaType == .movie ? "In Theaters" : "First Aired",
                RequestsRules.releaseDay(released, month: .abbreviated, year: true)))
        }
        if let language = language(title) { facts.append(PageFact("Language", language)) }
        if let studios = title.studios, !studios.isEmpty {
            facts.append(PageFact(studios.count > 1 ? "Studios" : "Studio", studios.formatted(.list(type: .and))))
        }
        if !title.writers.isEmpty {
            facts.append(PageFact(title.writers.count > 1 ? "Writers" : "Writer", title.writers.formatted(.list(type: .and))))
        }
        return facts
    }
    /// "Directed by Tomas Okoro", under the overview.
    public let directedBy: String?
    /// TMDB's cast. They aren't in the library, so a face opens nothing (the Mac's rule).
    public let cast: [RequestCast]
    /// Once asked for: "Downloading", with "12 min left" and how much of it is there.
    public let status: (headline: String, detail: String?, bar: Double?)?
    /// Over what its status opens: "2.3 of 7.8 GB", as a download to this device has it.
    public var amount: String? {
        guard title.status == .downloading, let download = title.download, let size = download.size else { return nil }
        return DownloadRules.progressSize(Int64(size * download.fraction), of: Int64(size))
    }
    /// Before the status' words, where a download has its ring.
    public var statusSymbol: String {
        switch title.status {
        case .needsApproval, .comingSoon: "clock"
        default: "checkmark"
        }
    }
    /// What leads from a title that has arrived to its own page, with Play.
    public static func way(to title: SeerrTitle) -> (title: String, symbol: String) {
        title.mediaType == .movie
            ? ("Go to Movie", TouchItemMenu.openSymbol)
            : (TouchItemMenu.title(.goToShow), TouchItemMenu.symbol(.goToShow))
    }
    public let canRequest: Bool
    public let choices: [RequestChoiceRow]
    public let accessibilityLabel: String

    public init(title: SeerrTitle, choices: [RequestChoice], options: SeerrRequestOptions?, canRequest: Bool, trakt: TraktScores? = nil, mine: Int? = nil, now: Date = .now) {
        self.title = title
        self.trakt = trakt?.trakt
        self.mine = mine
        genre = title.genres.first
        year = title.year.map(String.init)
        length = title.runtime.flatMap { $0 > 0 ? EpisodeLabels.runtime(ticks: Int64($0) * 600_000_000) : nil }
        // As the library title's page writes its community rating: the region's decimal mark.
        score = title.rating.map { $0.formatted(.number.precision(.fractionLength(1))) }
        critics = CriticsRules.score(trakt: trakt, seerr: title.criticsScore)
        // Under the overview, as the Mac's page has it.
        directedBy = title.directors.isEmpty ? nil : "Directed by \(title.directors.formatted(.list(type: .and)))"
        cast = title.cast.map { RequestCast(person: $0) }
        if RequestRules.open(title.status) {
            status = nil
        } else if title.status == .available {
            status = ("In Library", nil, nil)
        } else {
            let headline =
                title.status == .downloading
                ? RequestsRules.downloadWord(title) : RequestRules.statusLabel(title.status) ?? "Requested"
            // Short, to stand under "Downloading" with the other buttons beside it.
            let left = title.status == .downloading ? RequestsRules.left(title, now: now).map { "\($0) left" } : nil
            let line = left ?? RequestsRules.line(title, now: now)
            // The owner's: a sent request says "Requested" with a checkmark, without "Searching" under it.
            status = (headline, line == headline || line.isEmpty || title.status == .searching ? nil : line, RequestsRules.bar(title))
        }
        self.canRequest = canRequest
        self.choices = choices.map { choice in
            let server = RequestRules.server(choice.quality, options: options)
            let chooser = RequestRules.profileChoice(choice.quality, options: options)
            return RequestChoiceRow(quality: choice.quality, title: choice.quality.title,
                // Under a quality, the server it goes to; both say nothing more.
                detail: choice.taken ?? (choice.quality == .both ? nil : chooser == nil ? server?.name ?? choice.detail : choice.detail),
                taken: choice.taken, profiles: chooser, servers: choice.open ? RequestRules.servers(choice.quality, options: options) : [])
        }
        accessibilityLabel = "Request \(title.title)"
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.title == rhs.title && lhs.badges == rhs.badges && lhs.trakt == rhs.trakt && lhs.choices == rhs.choices && lhs.canRequest == rhs.canRequest
            && lhs.status?.headline == rhs.status?.headline && lhs.status?.detail == rhs.status?.detail && lhs.status?.bar == rhs.status?.bar
    }

    /// The seasons sheet's rows, every season the title has, as the quality being asked for has them.
    public static func seasons(_ title: SeerrTitle, quality: RequestQuality = .hd) -> [RequestSeasonRow] {
        title.seasons.map { RequestSeasonRow(number: $0, taken: RequestRules.seasonTaken($0, of: title, quality: quality), episodes: title.seasonEpisodes?[$0]) }
    }

    /// "10 episodes": on the right of a season's row, and of All Seasons for every open one; nil when Seerr didn't say.
    public static func episodes(_ count: Int?) -> String? {
        guard let count, count >= 0 else { return nil }
        return count == 1 ? "1 Episode" : "\(count) Episodes"
    }

    public static func allEpisodes(_ rows: [RequestSeasonRow]) -> String? {
        let open = rows.filter { $0.taken == nil }
        guard !open.isEmpty else { return nil }
        var total = 0
        for row in open {
            guard let count = row.episodes, count >= 0 else { return nil }
            let (sum, overflow) = total.addingReportingOverflow(count)
            guard !overflow else { return nil }
            total = sum
        }
        return episodes(total)
    }

    /// "Request 2 Seasons", "Request 1 Season": the button counts what it sends.
    public static func seasonsButton(_ chosen: Int) -> String {
        chosen == 1 ? "Request 1 Season" : "Request \(chosen) Seasons"
    }
}
