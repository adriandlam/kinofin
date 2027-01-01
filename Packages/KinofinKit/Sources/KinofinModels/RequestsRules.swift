import Foundation
import KinofinKit

/// Requests' rows, by what's happening to each title.
public enum RequestsSection: Hashable, CaseIterable, Sendable {
    case downloading, waiting, comingSoon, ready

    public var title: String {
        switch self {
        case .downloading: "Downloading"
        case .waiting: "Waiting"
        case .comingSoon: "Coming Soon"
        case .ready: "Ready to Watch"
        }
    }
}

public enum RequestsFilter: Hashable, CaseIterable, Sendable {
    case all, movies, shows

    public var title: String {
        switch self {
        case .all: "All"
        case .movies: "Movies"
        case .shows: "TV Shows"
        }
    }
}

public enum RequestsRules {
    /// The row a title's state puts it in.
    public static func section(_ status: SeerrStatus) -> RequestsSection? {
        switch status {
        case .downloading: .downloading
        case .requested, .needsApproval, .searching: .waiting
        case .comingSoon: .comingSoon
        case .available: .ready
        case .declined: .waiting
        case .notRequested: nil
        }
    }

    public static func sections(_ titles: [SeerrTitle], filter: RequestsFilter) -> [(RequestsSection, [SeerrTitle])] {
        let kept = titles.filter { title in
            switch filter {
            case .all: true
            case .movies: title.mediaType == .movie
            case .shows: title.mediaType == .tv
            }
        }
        return RequestsSection.allCases.compactMap { row in
            let inRow = kept.filter { section($0.status) == row }
            return inRow.isEmpty ? nil : (row, inRow)
        }
    }

    /// Under a Requests tile: when it's ready, when it comes out, or which wait it is, since Waiting holds several
    /// ("Searching", "Needs Approval", "Declined"); else the year, as under every poster.
    public static func tileLine(_ title: SeerrTitle, now: Date = .now) -> String {
        switch title.status {
        case .searching: "Searching"
        case .declined: "Declined"
        case .requested: "Requested"
        case .downloading where title.download?.paused == true || left(title, now: now) != nil, .comingSoon(.some),
            .needsApproval:
            line(title, now: now)
        default: title.year.map(String.init) ?? ""
        }
    }

    /// "2 hr 10 min", "20 min": how long until something is ready, to the minute, as Apple's apps write a length
    /// (the owner, 2026-12-12: Apple style everywhere).
    public static func span(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded()))
        let (hours, rest) = (minutes / 60, minutes % 60)
        if hours == 0 { return "\(rest) min" }
        return rest == 0 ? "\(hours) hr" : "\(hours) hr \(rest) min"
    }

    /// The same span as VoiceOver says it: "20 minutes", "2 hours 10 minutes".
    public static func spokenSpan(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded()))
        let (hours, rest) = (minutes / 60, minutes % 60)
        let words = [hours > 0 ? "\(hours) \(hours == 1 ? "hour" : "hours")" : nil, rest > 0 ? "\(rest) \(rest == 1 ? "minute" : "minutes")" : nil]
        return words.compactMap { $0 }.joined(separator: " ")
    }

    /// "Paused" while nothing of it moves, as on a server whose disk is full: "Downloading" stood there for days.
    static func downloadWord(_ title: SeerrTitle) -> String {
        title.download?.paused == true ? "Paused" : "Downloading"
    }

    /// "7 hr 12 min", until a download is there; nil where Seerr doesn't say, that time is over, or it is paused.
    static func left(_ title: SeerrTitle, now: Date) -> String? {
        guard let download = title.download, download.paused != true, let finishes = download.finishes, finishes > now
        else { return nil }
        return span(finishes.timeIntervalSince(now))
    }

    /// A title's state in a line, where nothing else says it (its own page, a Discover tile): "Ready in 20 min",
    /// "In Theaters 18 Dec", "Searching".
    public static func line(_ title: SeerrTitle, now: Date = .now) -> String {
        switch title.status {
        case .downloading: return left(title, now: now).map { "Ready in \($0)" } ?? downloadWord(title)
        case .comingSoon(let date):
            guard let date else { return "Coming Soon" }
            let day = releaseDay(date, month: .abbreviated)
            return title.mediaType == .movie ? "In Theaters \(day)" : "Premieres \(day)"
        case .searching: return "Searching"
        case .needsApproval: return "Needs Approval"
        case .requested: return "Requested"
        case .declined: return "Declined"
        case .available:
            guard let added = title.addedAt else { return "Ready to Watch" }
            return Calendar.current.isDateInToday(added) ? "Added today" : "Added \(added.formatted(.dateTime.weekday(.wide)))"
        case .notRequested: return ""
        }
    }

    /// "18 Dec", "19 March 2026": day first, as the boards write it. A release date is a calendar day, not an
    /// instant, so it's read in UTC, where Seerr wrote it; the day a file was added is read where the device is.
    public static func releaseDay(
        _ date: Date, month: Date.FormatStyle.Symbol.Month, year: Bool = false, timeZone: TimeZone = .gmt
    ) -> String {
        let format: Date.FormatString = year ? "\(day: .defaultDigits) \(month: month) \(year: .defaultDigits)" : "\(day: .defaultDigits) \(month: month)"
        var style = Date.VerbatimFormatStyle(format: format, timeZone: timeZone, calendar: Calendar(identifier: .gregorian))
        style.locale = Locale.current
        return date.formatted(style)
    }

    /// The accent bar inside a downloading tile, 0 to 1.
    public static func bar(_ title: SeerrTitle) -> Double? {
        title.status == .downloading ? title.download?.fraction ?? 0 : nil
    }

    /// Each request's title from its own page (name, poster, release date), once per title however many qualities were
    /// asked for. A title whose page didn't come keeps the one `known` had; `missing` counts the requests left with
    /// neither, so the list can say so instead of hiding them (owner, 2026-12-17: "Requested shows don't show in
    /// requests"); `whole`: every page came. Nil when Seerr didn't give the requests or when it gave some but none of
    /// their pages could be shown.
    package static func titles(_ seerr: SeerrClient, known: [SeerrTitle], requestedBy: Int) async
        -> (titles: [SeerrTitle], missing: Int, whole: Bool)?
    {
        guard let requests = try? await seerr.requests(requestedBy: requestedBy) else { return nil }
        var seen = Set<String>()
        let unique = requests.filter { seen.insert("\($0.mediaType.rawValue)/\($0.tmdbID)").inserted }
        let page: @Sendable (SeerrRequestItem) async -> SeerrTitle? = { request in
            try? await seerr.title(request.mediaType, tmdbID: request.tmdbID)
        }
        // Six pages at a time: a hundred at once is more than a small Seerr answers, and a show's page is its heaviest.
        var pages = await withTaskGroup(of: (Int, SeerrTitle?).self) { group in
            var next = 0
            var pages: [Int: SeerrTitle] = [:]
            while next < min(6, unique.count) {
                let index = next
                group.addTask { (index, await page(unique[index])) }
                next += 1
            }
            for await (index, found) in group {
                pages[index] = found
                let following = next
                guard next < unique.count,
                    group.addTaskUnlessCancelled(operation: { (following, await page(unique[following])) })
                else { continue }
                next += 1
            }
            return pages
        }
        // A page that failed is asked for once more, after the others.
        for index in unique.indices where pages[index] == nil && !Task.isCancelled {
            pages[index] = await page(unique[index])
        }
        let held = Dictionary(known.map { ("\($0.mediaType.rawValue)/\($0.tmdbID)", $0) }) { first, _ in first }
        var missing = 0
        let titles: [SeerrTitle] = unique.indices.compactMap { index in
            let request = unique[index]
            guard let page = pages[index] ?? held["\(request.mediaType.rawValue)/\(request.tmdbID)"] else {
                missing += 1
                return nil
            }
            // The title's own page knows the release date; the request knows the download.
            let title = request.status == .downloading || page.status == .notRequested ? page.with(status: request.status, download: request.download) : page
            return inProgress(title, requests: requests.filter { $0.mediaType == request.mediaType && $0.tmdbID == request.tmdbID })
        }
        return !unique.isEmpty && titles.isEmpty ? nil : (titles, missing, pages.count == unique.count)
    }

    /// In the Requests list only: a show partly in the library with seasons still asked for is a request in progress,
    /// not Ready to Watch, which is where Seerr's "partly available" would file it. Needs Approval while a request for
    /// it waits on one, Downloading when Seerr reports downloads, else Searching. Its page and its tiles elsewhere
    /// keep In Library; a movie, and a show with nothing more on its way, are left as they are.
    public static func inProgress(_ title: SeerrTitle, requests: [SeerrRequestItem]) -> SeerrTitle {
        guard title.mediaType == .tv, title.status == .available,
            title.requestedSeasons?.isEmpty == false || title.requestedSeasons4K?.isEmpty == false
        else { return title }
        if requests.contains(where: \.pending) { return title.with(status: .needsApproval) }
        if let download = requests.lazy.compactMap(\.inProgress).first { return title.with(status: .downloading, download: download) }
        return title.with(status: .searching)
    }

    /// Under the Requests list's sections, when some requests' pages never came: "2 requests couldn’t be loaded".
    public static func missingLine(_ count: Int) -> String? {
        count > 0 ? "\(count) \(count == 1 ? "request" : "requests") couldn’t be loaded" : nil
    }
}

/// Discover's shelves, in the Mac's order.
public enum DiscoverRules {
    /// Each list Seerr gave with something in it. Throws when it gave neither, so the page can say why.
    public static func shelves(_ seerr: SeerrClient) async throws -> [(String, [SeerrTitle])] {
        async let trending = seerr.discover(SeerrDiscoverQuery(.trending), page: 1).titles
        async let upcoming = seerr.discover(SeerrDiscoverQuery(.upcoming(.movie)), page: 1).titles
        let later = try? await upcoming
        let first: [SeerrTitle]
        do { first = try await trending } catch {
            guard later != nil else { throw error }
            first = []
        }
        return [("Trending", first), ("Upcoming Movies", later ?? [])].filter { !$0.1.isEmpty }
    }
}

/// A title shows once on a page of shelves: in the first shelf that has it. A shelf left empty goes.
public enum ShelvesOnce {
    public static func apply<Shelf, Title>(_ shelves: [(Shelf, [Title])], id: (Title) -> String) -> [(Shelf, [Title])] {
        var seen: Set<String> = []
        return shelves.compactMap { name, titles in
            let kept = titles.filter { seen.insert(id($0)).inserted }
            return kept.isEmpty ? nil : (name, kept)
        }
    }
}
