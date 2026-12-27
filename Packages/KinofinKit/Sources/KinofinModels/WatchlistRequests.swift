import CryptoKit
import Foundation
import KinofinKit
import Observation

/// Seerr requests from Trakt lists and the opt-in automatic pass over a confirmed Watchlist.
@MainActor @Observable public final class WatchlistRequests {
    public struct Destination: Codable, Hashable, Sendable {
        public let quality: RequestQuality
        let server: Int?
        let profile: Int?

        // The old saved 1080p default already has this shape.
        public static let automatic = Destination(quality: .hd, server: nil, profile: nil)
        fileprivate static let fourK = Destination(quality: .uhd, server: nil, profile: nil)
    }

    public struct Row: Identifiable, Sendable {
        public let id: Destination
        public let title: String
    }

    private struct Settings: Codable {
        var enabled = false
        var movies: Destination?
        var shows: Destination?
        var handled: Set<String> = []

        subscript(_ type: SeerrMediaType) -> Destination? {
            get { type == .movie ? movies : shows }
            set { if type == .movie { movies = newValue } else { shows = newValue } }
        }
    }

    private struct Account: Equatable {
        let key: String
        let traktSession: Int
        let seerrSession: UUID
    }

    private struct Match {
        let account: Account
        let entries: [WatchlistEntry]
        let isCurrent: @MainActor () -> Bool
    }

    private let seerr: SeerrModel
    private let defaults: UserDefaults
    private let trakt: @MainActor () -> (username: String?, session: Int)
    private var settingsRevision = 0
    private var match: Match?
    @ObservationIgnored private var membership: (account: Account, ids: Set<String>)?
    @ObservationIgnored private var pending: Match?
    @ObservationIgnored private(set) var running: Task<Void, Never>?
    @ObservationIgnored private var manualIDs: Set<String> = []
    @ObservationIgnored private var automaticRequest: (id: String, task: Task<Void, any Error>)?

    public init(
        seerr: SeerrModel, defaults: UserDefaults = .standard,
        trakt: @escaping @MainActor () -> (username: String?, session: Int)
    ) {
        self.seerr = seerr
        self.defaults = defaults
        self.trakt = trakt
    }

    private var account: Account? {
        let person = trakt()
        guard !seerr.changingAccount, let address = seerr.baseURL, let user = seerr.userID, seerr.hasSeerr == true,
            let username = person.username, !username.isEmpty,
            let identity = try? JSONEncoder().encode([username.lowercased(), address.absoluteString, String(user)])
        else { return nil }
        // The defaults key identifies the pair without storing usernames, addresses or credentials.
        let key = Preferences.Key.watchlistRequestsPrefix.rawValue + SHA256.hash(data: identity).description
        return Account(key: key, traktSession: person.session, seerrSession: seerr.accountID)
    }

    private func settings(for account: Account) -> Settings {
        defaults.data(forKey: account.key).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) } ?? Settings()
    }

    private func save(_ settings: Settings, for account: Account) {
        defaults.set(try? JSONEncoder().encode(settings), forKey: account.key)
    }

    public var enabled: Bool {
        _ = settingsRevision
        return account.map { settings(for: $0).enabled } ?? false
    }

    public func needsFreshMatch(preparingEnable: Bool) -> Bool {
        enabled || (preparingEnable && account != nil)
    }

    public var backlogCount: Int? {
        guard let match, match.account == account, match.isCurrent() else { return nil }
        return match.entries.count { $0.owned == nil }
    }

    public func setEnabled(_ enabled: Bool, onlyNew: Bool = false) {
        guard let account else { return }
        var stored = settings(for: account)
        guard stored.enabled != enabled, !enabled || backlogCount != nil else { return }
        if enabled, onlyNew, let match { stored.handled.formUnion(match.entries.flatMap { Self.keys($0.title) }) }
        stored.enabled = enabled
        save(stored, for: account)
        settingsRevision += 1
        if enabled { schedule() }
    }

    public func destination(for type: SeerrMediaType, manual: Bool = false) -> Destination? {
        _ = settingsRevision
        guard let account, let options = seerr.requestOptions?[type] else { return manual ? .automatic : nil }
        return Self.resolve(settings(for: account)[type], options: options) ?? (manual ? .automatic : nil)
    }

    public func setDestination(_ destination: Destination, for type: SeerrMediaType, rerun: Bool = true) {
        guard let account else { return }
        var stored = settings(for: account)
        stored[type] = destination
        save(stored, for: account)
        settingsRevision += 1
        if rerun { schedule() }
    }

    public static func rows(for type: SeerrMediaType, options: SeerrRequestOptions) -> [Row] {
        var rows = [Row(id: .automatic, title: "Automatic")]
        if options.uhd != nil { rows.append(Row(id: .fourK, title: "4K")) }
        guard options.choosesProfile else { return rows }
        let hd = [options.hd].compactMap(\.self) + options.additionalHD
        let uhd = [options.uhd].compactMap(\.self) + options.additionalUHD
        let showNames = hd.count + uhd.count > 1
        for (quality, servers) in [(RequestQuality.hd, hd), (.uhd, uhd)] {
            for server in servers {
                let service = type == .movie ? "Radarr" : "Sonarr"
                // The server as Request's menu heads it; the only one goes by its quality.
                let place = showNames
                    ? RequestRules.header(server.name ?? "\(service) \(server.serverID)", quality: quality, options: options) : quality.title
                rows += server.profiles.map { profile in
                    let note = showNames ? nil : RequestRules.profileNote(profile, server: server)
                    return Row(id: Destination(quality: quality, server: server.serverID, profile: profile.id),
                        title: (place == profile.name ? place : "\(place), \(profile.name)") + (note.map { " (\($0))" } ?? ""))
                }
            }
        }
        return rows
    }

    private static func resolve(_ saved: Destination?, options: SeerrRequestOptions) -> Destination? {
        guard let saved, saved != .automatic else { return .automatic }
        guard saved.quality != .both else { return nil }
        let primary = RequestRules.server(saved.quality, options: options)
        if saved == .fourK { return primary == nil ? nil : saved }
        let additional = saved.quality == .uhd ? options.additionalUHD : options.additionalHD
        guard options.choosesProfile, let server = ([primary].compactMap(\.self) + additional)
            .first(where: { $0.serverID == saved.server }), server.profilesLoaded,
            server.profiles.contains(where: { $0.id == saved.profile })
        else { return nil }
        return saved
    }

    private static func unrequested(_ title: SeerrTitle) -> Bool {
        title.hdStatus == .notRequested && title.uhdStatus == .notRequested && !title.isPartiallyAvailable
            && title.requestIDs.isEmpty
    }

    /// Under a watchlist title no server has: what Seerr is doing with it. Its "In Library" is left out, as the servers
    /// say otherwise.
    public static func missingLabel(_ status: SeerrStatus?) -> String? { status == .available ? nil : statusLabel(status) }

    public static func statusLabel(_ status: SeerrStatus?) -> String? {
        switch status {
        case .requested: "Requested"
        case .available: "In Library"
        case let status?: RequestRules.statusLabel(status)
        case nil: nil
        }
    }

    private static func keys(_ title: TraktTitle) -> [String] {
        var keys = WatchlistShelf.keys(title.kind, title.ids)
        if let id = title.ids.trakt { keys.append("\(title.kind.rawValue)/trakt:\(id)") }
        return keys
    }

    /// Even without a library match, a confirmed removal forgets the title, including while the switch is off.
    public func observeWatchlist(_ watchlist: [TraktTitle]) {
        guard let account else { return }
        let ids = Set(watchlist.flatMap(Self.keys))
        membership = (account, ids)
        var stored = settings(for: account)
        if !stored.handled.isSubset(of: ids) {
            stored.handled.formIntersection(ids)
            save(stored, for: account)
        }
    }

    public func update(
        watchlist: [TraktTitle], library: WatchlistShelf.Index?, isCurrent: @escaping @MainActor () -> Bool
    ) {
        guard let account, isCurrent() else { return }
        observeWatchlist(watchlist)
        match = library.map { Match(account: account, entries: $0.entries(watchlist), isCurrent: isCurrent) }
        schedule()
    }

    public func schedule() {
        guard let match, match.account == account, match.isCurrent(), enabled else { return }
        pending = match
        guard running == nil else { return }
        running = Task {
            while let next = pending {
                pending = nil
                await run(next)
            }
            running = nil
        }
    }

    private func canContinue(_ match: Match) -> Bool {
        match.account == account && match.isCurrent() && enabled && pending == nil
    }

    private func remember(_ keys: [String], for account: Account, manual: Bool = false) {
        var stored = settings(for: account)
        if manual {
            stored.handled.formUnion(keys)
        } else if let membership, membership.account == account {
            stored.handled.formUnion(membership.ids.intersection(keys))
        } else {
            return
        }
        save(stored, for: account)
    }

    private func run(_ match: Match) async {
        guard canContinue(match) else { return }
        let stored = settings(for: match.account)
        var handled: [String] = []
        let candidates = match.entries.filter { entry in
            let keys = Self.keys(entry.title)
            if !stored.handled.isDisjoint(with: keys) || entry.owned != nil {
                if !stored.handled.isSuperset(of: keys) { handled += keys }
                return false
            }
            return (entry.title.ids.tmdb ?? 0) > 0
        }
        // At once: each save reads and writes the whole list, and one for each title of 1,000 held the app up for a second.
        if !handled.isEmpty { remember(handled, for: match.account) }
        guard !candidates.isEmpty, let options = await seerr.loadRequestOptions(refresh: true), canContinue(match),
            let client = await seerr.client(), canContinue(match)
        else { return }

        for entry in candidates {
            guard canContinue(match) else { return }
            let keys = Self.keys(entry.title)
            guard let title = entry.title.seerrTitle, !manualIDs.contains(title.id),
                settings(for: match.account).handled.isDisjoint(with: keys),
                let options = options[title.mediaType],
                let destination = Self.resolve(settings(for: match.account)[title.mediaType], options: options),
                destination != .automatic || options.hd != nil || options.uhd != nil
            else { continue }
            let task = Task {
                try await request(entry.title, as: title, to: destination, options: options, client: client,
                    account: match.account, manual: false, canSend: { self.canContinue(match) })
            }
            automaticRequest = (title.id, task)
            defer { automaticRequest = nil }
            do {
                try await task.value
            } catch SeerrError.unreachable, SeerrError.untrustedCertificate, SeerrError.keyRejected,
                SeerrError.sessionRejected, SeerrError.signInRefused,
                SeerrError.emailSignInRefused, SeerrError.permissionDenied, SeerrError.quotaReached,
                SeerrError.server(status: 502), SeerrError.server(status: 503), SeerrError.server(status: 504)
            {
                return
            } catch {
                guard canContinue(match) else { return }
            }
        }
    }

    /// Return the titles that still need a retry. Reserve them before refreshing options so the next automatic pass
    /// cannot start one, and let any automatic request already in progress finish first.
    public func requestManually(_ titles: [TraktTitle]) async -> [TraktTitle.ID: SeerrError] {
        guard !titles.isEmpty else { return [:] }
        func failures(_ error: SeerrError) -> [TraktTitle.ID: SeerrError] {
            Dictionary(titles.map { ($0.id, error) }, uniquingKeysWith: { first, _ in first })
        }
        guard manualIDs.isEmpty else { return failures(.server(status: 429)) }
        manualIDs = Set(titles.compactMap { $0.seerrTitle?.id })
        defer { manualIDs.removeAll() }
        let destinations = [
            SeerrMediaType.movie: destination(for: .movie, manual: true) ?? .automatic,
            .tv: destination(for: .tv, manual: true) ?? .automatic,
        ]
        let session = (trakt().session, seerr.accountID)
        if let automaticRequest, manualIDs.contains(automaticRequest.id) { _ = await automaticRequest.task.result }
        guard session == (trakt().session, seerr.accountID) else { return failures(.unreachable) }
        guard let options = await seerr.loadRequestOptions(refresh: true) else {
            return failures(seerr.requestOptionsError ?? .unreachable)
        }
        guard let client = await seerr.client(),
            let current = account,
            session == (current.traktSession, current.seerrSession)
        else { return failures(.unreachable) }

        var results: [TraktTitle.ID: SeerrError] = [:]
        var seen: Set<String> = []
        for traktTitle in titles {
            guard let title = traktTitle.seerrTitle, title.tmdbID > 0, let options = options[title.mediaType] else {
                results[traktTitle.id] = .server(status: 404)
                continue
            }
            guard seen.insert(title.id).inserted else { continue }
            let destination = Self.resolve(destinations[title.mediaType], options: options) ?? .automatic
            do {
                try await request(traktTitle, as: title, to: destination, options: options, client: client,
                    account: current, manual: true, canSend: { self.account == current })
            } catch {
                let problem = error as? SeerrError ?? .unreachable
                results[traktTitle.id] = problem
                guard problem == .unreachable else { continue }
                // Asked for each of the rest, a silent Seerr held the sheet for ten seconds a title.
                for rest in titles.drop(while: { $0.id != traktTitle.id }) where rest.seerrTitle.map({ !seen.contains($0.id) }) ?? true {
                    results[rest.id] = .unreachable
                }
                break
            }
        }
        return results
    }

    private func request(
        _ traktTitle: TraktTitle, as title: SeerrTitle, to destination: Destination, options: SeerrRequestOptions,
        client: SeerrClient, account current: Account, manual: Bool, canSend: () -> Bool
    ) async throws {
        let keys = Self.keys(traktTitle)
        func detail() async throws -> SeerrTitle {
            guard canSend() else { throw CancellationError() }
            let found = try await client.title(title.mediaType, tmdbID: title.tmdbID)
            guard canSend() else { throw CancellationError() }
            guard found.tmdbID == title.tmdbID else { throw SeerrError.server(status: 200) }
            return found
        }
        func taken(_ found: SeerrTitle) {
            remember(keys, for: current, manual: manual)
            if manual { seerr.recordWatchlistCheck(found) }
        }

        // A local POST can finish before Seerr's GETs reflect it.
        if manual, canSend(), seerr.watchlistRequestJustSent(title.id) {
            remember(keys, for: current, manual: true)
            return
        }
        let first = try await detail()
        guard Self.unrequested(first) else { taken(first); return }
        // ponytail: another device can still request between this final GET and the POST.
        let full = try await detail()
        guard Self.unrequested(full) else { taken(full); return }

        let seasons = title.mediaType == .tv
            ? full.seasons.filter { $0 > 0 && RequestRules.seasonTaken($0, of: full, quality: .both) == nil }
            : nil
        if seasons?.isEmpty == true {
            if !manual { remember(keys, for: current) }
            throw SeerrError.noSeasonsAvailable
        }
        let is4k = destination.quality == .uhd || (destination == .automatic && options.hd == nil && options.uhd != nil)
        var request = SeerrRequest(mediaType: full.mediaType, mediaID: full.tmdbID, is4k: is4k, seasons: seasons)
        (request.serverID, request.profileID) = (destination.server, destination.profile)
        let accepted: SeerrTitle
        seerr.outdateRequests()
        defer { seerr.outdateRequests() }
        do {
            try await client.request(request)
            var shown = full.with(status: .requested)
            if is4k {
                (shown.uhdStatus, shown.requestedSeasons4K) = (.requested, seasons)
            } else {
                (shown.hdStatus, shown.requestedSeasons) = (.requested, seasons)
            }
            accepted = shown
        } catch SeerrError.noSeasonsAvailable {
            guard current == account else { throw CancellationError() }
            // The POST already happened. A new automatic pass can wait for its outcome.
            let latest = try await client.title(title.mediaType, tmdbID: title.tmdbID)
            guard current == account else { throw CancellationError() }
            guard latest.tmdbID == title.tmdbID else { throw SeerrError.server(status: 200) }
            guard !RequestRules.cancellable(latest, userID: seerr.userID).isEmpty else {
                guard !Self.unrequested(latest) else { throw SeerrError.noSeasonsAvailable }
                taken(latest)
                return
            }
            accepted = latest
        }
        guard current == account else { throw CancellationError() }
        // A new match can arrive during the POST. Record its acceptance before moving to that pass.
        remember(keys, for: current, manual: manual)
        seerr.recordWatchlistRequest(accepted)
    }
}
