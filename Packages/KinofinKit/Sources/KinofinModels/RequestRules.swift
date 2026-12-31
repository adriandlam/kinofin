import Foundation
import KinofinKit

/// Which copies Request asks for: 1080p goes to Seerr's default server, 4K to its 4K server.
public enum RequestQuality: String, Codable, Hashable, CaseIterable, Sendable {
    case hd, uhd, both

    public var title: String {
        switch self {
        case .hd: "1080p"
        case .uhd: "4K"
        case .both: "1080p and 4K"
        }
    }
}

/// One of Request's choices: a quality, the profile it goes to, and, once asked for, why it can't be again.
public struct RequestChoice: Hashable, Identifiable, Sendable {
    public let quality: RequestQuality
    /// "HD-1080p"; both profiles for both.
    public var detail: String?
    /// "Requested", "In Library": not to be chosen.
    public var taken: String?
    public var id: RequestQuality { quality }
    public var open: Bool { taken == nil }

    public init(quality: RequestQuality, detail: String? = nil, taken: String? = nil) {
        self.quality = quality
        self.detail = detail
        self.taken = taken
    }
}

public enum RequestRules {
    /// Not asked for yet, or turned down: Request applies.
    public static func open(_ status: SeerrStatus) -> Bool { [.notRequested, .declined].contains(status) }

    /// What a title asked for is doing, in a word; nil where the button or the library says it.
    public static func statusLabel(_ status: SeerrStatus) -> String? {
        switch status {
        case .downloading: "Downloading"
        case .searching: "Requested"
        case .needsApproval: "Requested"
        case .comingSoon: "Coming Soon"
        case .declined: "Declined"
        case .requested, .notRequested, .available: nil
        }
    }

    /// "Default" under the profile Seerr uses when none is picked, as the Mac's picker starts on it.
    public static func profileNote(_ profile: SeerrProfile, server: SeerrQualityServer) -> String? {
        profile.id == server.profileID ? "Default" : nil
    }

    /// A row a quality Seerr has a server for, the person may ask for, and that isn't asked for already; 1080p and 4K
    /// when both are open. Without Seerr's answer, the three there always were.
    public static func choices(_ title: SeerrTitle, options: SeerrRequestOptions?, profiles: [Bool: Int]) -> [RequestChoice] {
        guard let options else { return RequestQuality.allCases.map { RequestChoice(quality: $0) } }
        func name(_ is4k: Bool) -> String? {
            guard let server = is4k ? options.uhd : options.hd else { return nil }
            let id = profiles[is4k] ?? server.profileID
            return server.profiles.first { $0.id == id }?.name
        }
        func taken(_ status: SeerrStatus) -> String? {
            open(status) ? nil : status == .available ? "In Library" : statusLabel(status) ?? "Requested"
        }
        var rows: [RequestChoice] = []
        if options.hd != nil { rows.append(RequestChoice(quality: .hd, detail: name(false), taken: taken(title.hdStatus))) }
        if options.uhd != nil { rows.append(RequestChoice(quality: .uhd, detail: name(true), taken: taken(title.uhdStatus))) }
        // No server in Seerr to send it to, or a person who may not ask: Seerr takes it for its owner to see to, or says why
        // not. With no row at all Request was grey on the iPhone and did nothing on the Mac.
        if rows.isEmpty { rows.append(RequestChoice(quality: .hd, taken: taken(title.hdStatus))) }
        if rows.count == 2, rows.allSatisfy(\.open) {
            let names = [name(false), name(true)].compactMap { $0 }
            rows.append(RequestChoice(quality: .both, detail: names.count == 2 ? names.joined(separator: " and ") : nil))
        }
        return rows
    }

    /// The quality Request's choices open on: the one last asked for while it is open, else the first open.
    public static func defaultQuality(_ open: [RequestChoice], last: RequestQuality?) -> RequestQuality {
        open.first { $0.quality == last }?.quality ?? open.first?.quality ?? .hd
    }

    /// One click's request, as a tile's Request makes it without opening its choices: 1080p when Seerr won't say what
    /// it has, else the one open destination. Nil when there is a choice to make (or nothing left to ask for).
    public static func oneClick(_ title: SeerrTitle, options: SeerrRequestOptions?) -> RequestQuality? {
        guard let options else { return .hd }
        let open = menuLines(title, options: options).filter(\.open)
        guard open.count == 1, case .quality(let quality, _, _, _) = open[0],
            !missingProfiles(choices(title, options: options, profiles: [:]), options: options) else { return nil }
        return quality
    }

    public static func missingProfiles(_ choices: [RequestChoice], options: SeerrRequestOptions?) -> Bool {
        guard let options, options.choosesProfile else { return false }
        return choices.contains { $0.open && server($0.quality, options: options)?.profiles.isEmpty == true }
    }

    /// The server a quality goes to, when the person may choose its profile among more than one.
    public static func profileChoice(_ quality: RequestQuality, options: SeerrRequestOptions?) -> SeerrQualityServer? {
        guard let options, options.choosesProfile, quality != .both,
            let server = quality == .uhd ? options.uhd : options.hd, server.profiles.count > 1
        else { return nil }
        return server
    }

    /// Request's menu, a line per destination (a quality on a server). With no profile to pick (one is no pick), each
    /// is a row titled with its quality, the server's name under it. Once a server has several, every server is a
    /// header over its profiles, so the menu reads one way: "Bristol" over "1080p", "Edinburgh" over "4K" and "1080p".
    /// A name that only repeats the row's title ("1080p" under "1080p") is left off. A quality asked for already is one
    /// closed row saying so, whatever servers it has.
    public static func menuLines(_ title: SeerrTitle, options: SeerrRequestOptions?) -> [RequestMenuLine] {
        let rows = choices(title, options: options, profiles: [:])
        let grouped = options?.choosesProfile == true
            && rows.contains { $0.open && servers($0.quality, options: options).contains { $0.profiles.count > 1 } }
        return rows.flatMap { row -> [RequestMenuLine] in
            let servers = row.open ? self.servers(row.quality, options: options) : []
            guard !servers.isEmpty else {
                let detail = row.taken ?? (row.quality == .both ? bothServers(options) : nil) ?? row.detail
                return [.quality(row.quality, detail: detail == row.quality.title ? nil : detail, open: row.open)]
            }
            return servers.enumerated().map { index, server in
                // Seerr's other servers go by their id; its default by none, so Seerr's own choice still applies.
                let id = index == 0 ? nil : server.serverID
                let name = serverName(server, type: title.mediaType, additional: index > 0)
                let named = name == row.quality.title ? nil : name
                let several = server.profiles.count > 1
                if let options, grouped, several || (named != nil && !server.profiles.isEmpty) {
                    return .profiles(row.quality, server: id, title: header(named, quality: row.quality, options: options),
                        server.profiles.map { RequestMenuProfile(id: $0.id, name: $0.name, note: several ? profileNote($0, server: server) : nil) },
                        open: true)
                }
                let profile = server.profileName
                return .quality(row.quality, server: id, detail: named ?? (profile == row.quality.title ? nil : profile), open: true)
            }
        }
    }

    /// A server over its profiles: its name alone, as each profile says its own quality. "Edinburgh, 4K" stood over a
    /// 1080p profile too (owner, 2026-12-21). The quality stays where a name can't tell: none, or one two servers share.
    static func header(_ name: String?, quality: RequestQuality, options: SeerrRequestOptions) -> String {
        guard let name else { return quality.title }
        let all = [options.hd, options.uhd].compactMap(\.self) + options.additionalHD + options.additionalUHD
        return all.count { $0.name == name } > 1 ? "\(name), \(quality.title)" : name
    }

    /// Where 1080p and 4K together go: "Bristol and Edinburgh"; nil unless both have a name worth saying.
    private static func bothServers(_ options: SeerrRequestOptions?) -> String? {
        guard let hd = options?.hd?.name, let uhd = options?.uhd?.name, !hd.isEmpty, !uhd.isEmpty,
            hd != RequestQuality.hd.title, uhd != RequestQuality.uhd.title else { return nil }
        return hd == uhd ? hd : "\(hd) and \(uhd)"
    }

    /// The servers a quality can go to: Seerr's default for it first; then, for someone who may choose where a
    /// request goes, Seerr's others for that quality whose profiles loaded. None for both, or without Seerr's word.
    public static func servers(_ quality: RequestQuality, options: SeerrRequestOptions?) -> [SeerrQualityServer] {
        guard let options, let primary = server(quality, options: options) else { return [] }
        guard options.choosesProfile else { return [primary] }
        return [primary] + (quality == .uhd ? options.additionalUHD : options.additionalHD).filter(\.profilesLoaded)
    }

    /// A server's name as Seerr has it. One of Seerr's other servers left unnamed goes by its kind and number
    /// ("Radarr 2"), as Watchlist Requests lists it, so two rows of one quality can be told apart.
    public static func serverName(_ server: SeerrQualityServer, type: SeerrMediaType, additional: Bool) -> String? {
        if let name = server.name, !name.isEmpty { return name }
        return additional ? "\(type == .movie ? "Radarr" : "Sonarr") \(server.serverID)" : nil
    }

    /// The server a pick goes to among a quality's: the one of Seerr's others it names, else the default.
    public static func server(_ quality: RequestQuality, options: SeerrRequestOptions?, target: RequestTarget?) -> SeerrQualityServer? {
        let all = servers(quality, options: options)
        return all.dropFirst().first { $0.serverID == target?.server } ?? all.first
    }

    /// The server a quality goes to, for its name under the choice ("Bristol"); nil for both, or without Seerr's word.
    public static func server(_ quality: RequestQuality, options: SeerrRequestOptions?) -> SeerrQualityServer? {
        switch quality {
        case .hd: options?.hd
        case .uhd: options?.uhd
        case .both: nil
        }
    }

    /// A show's seasons Request can still ask for: not in the library, not asked for already.
    public static func requestableSeasons(_ title: SeerrTitle) -> [Int] {
        title.seasons.filter { seasonTaken($0, of: title) == nil }
    }

    /// Why a season can't be asked for in a quality: "In Library", "Requested"; nil while it can. 4K keeps its own
    /// seasons; both qualities at once can't take a season either already has.
    public static func seasonTaken(_ season: Int, of title: SeerrTitle, quality: RequestQuality = .hd) -> String? {
        func taken(_ library: [Int]?, _ requested: [Int]?) -> String? {
            if library?.contains(season) == true { return "In Library" }
            if requested?.contains(season) == true { return "Requested" }
            return nil
        }
        let hd = taken(title.librarySeasons, title.requestedSeasons)
        let uhd = taken(title.librarySeasons4K, title.requestedSeasons4K)
        return switch quality {
        case .hd: hd
        case .uhd: uhd
        case .both: hd ?? uhd
        }
    }

    /// The requests Cancel Request withdraws: open ones the signed-in Seerr user made, never another person's or a
    /// finished or declined one. A manager's key can see everyone's, so unknown ownership never suffices.
    public static func cancellable(_ title: SeerrTitle, userID: Int?) -> [Int] {
        guard let userID else { return [] }
        return (title.openRequests ?? []).filter { $0.requestedBy == userID }.map(\.id)
    }

    /// A cached page alone can't tell a delayed update from a request cancelled elsewhere.
    public static func shown(_ title: SeerrTitle, page: SeerrTitle?, requestedHere: SeerrStatus?) -> SeerrTitle {
        guard title.status == .notRequested, let requestedHere else { return title }
        if let page, page.status != .notRequested { return title.with(status: page.status, download: page.download) }
        return title.with(status: requestedHere)
    }

    /// Seerr is asked once per copy. A profile goes along only when changed from the server's own: sending that one too
    /// would override Seerr's anime profile and its override rules. `target` naming one of Seerr's other servers sends
    /// that server with its profile, the picked one or else the server's own; never for both, which goes to the defaults.
    public static func requests(_ title: SeerrTitle, quality: RequestQuality, seasons: [Int]?, options: SeerrRequestOptions?,
        profiles: [Bool: Int], target: RequestTarget? = nil) -> [(is4k: Bool, request: SeerrRequest)] {
        let fourK: [Bool] = switch quality {
        case .hd: [false]
        case .uhd: [true]
        case .both: [false, true]
        }
        return fourK.map { is4k in
            var request = SeerrRequest(mediaType: title.mediaType, mediaID: title.tmdbID, is4k: is4k, seasons: title.mediaType == .tv ? seasons ?? title.seasons : nil)
            if let other = servers(quality, options: options).dropFirst().first(where: { $0.serverID == target?.server }) {
                request.serverID = other.serverID
                request.profileID = [target?.profile, other.profileID].compactMap { $0 }.first { id in other.profiles.contains { $0.id == id } }
            } else if let options, options.choosesProfile, let server = is4k ? options.uhd : options.hd,
                let profile = profiles[is4k], profile != server.profileID {
                (request.serverID, request.profileID) = (server.serverID, profile)
            }
            return (is4k, request)
        }
    }
}

/// What a pick in Request's menu adds to its quality. Nil, or both nil, is Seerr's own choice.
public struct RequestTarget: Hashable, Sendable {
    /// One of Seerr's other servers for the quality; nil is its default server.
    public var server: Int?
    /// The profile picked on that server; nil is the server's own.
    public var profile: Int?

    public init(server: Int? = nil, profile: Int? = nil) {
        (self.server, self.profile) = (server, profile)
    }
}

/// A line of Request's menu (`RequestRules.menuLines`). `server` is one of Seerr's other servers, by its id, to send
/// with the request; nil is the quality's default server.
public enum RequestMenuLine: Identifiable, Equatable, Sendable {
    /// One row, titled with the quality; `detail` under it ("Requested", the server's name, a profile's own name).
    case quality(RequestQuality, server: Int? = nil, detail: String?, open: Bool)
    /// A header, the server's name ("Bristol"), over the profiles to pick among.
    case profiles(RequestQuality, server: Int? = nil, title: String, [RequestMenuProfile], open: Bool)

    public var quality: RequestQuality {
        switch self {
        case .quality(let quality, _, _, _), .profiles(let quality, _, _, _, _): quality
        }
    }

    public var server: Int? {
        switch self {
        case .quality(_, let server, _, _), .profiles(_, let server, _, _, _): server
        }
    }

    public var open: Bool {
        switch self {
        case .quality(_, _, _, let open), .profiles(_, _, _, _, let open): open
        }
    }

    /// The quality, and the server when it is one of Seerr's others: "hd", "hd-3".
    public var id: String { quality.rawValue + (server.map { "-\($0)" } ?? "") }
}

/// A profile's row under its quality in Request's menu; `note` is "Default" under Seerr's own.
public struct RequestMenuProfile: Identifiable, Equatable, Sendable {
    public let id: Int
    public let name: String
    public let note: String?

    public init(id: Int, name: String, note: String?) {
        (self.id, self.name, self.note) = (id, name, note)
    }
}
