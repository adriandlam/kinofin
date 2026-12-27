import CryptoKit
import Foundation
import KinofinKit

public struct SpotlightTitle: Equatable, Sendable {
    public static let cap = 2_500

    public let id: String
    public let title: String
    public let year: Int?
    public let kind: String
    public let overview: String?
    public let copy: ItemCopy

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.title == rhs.title && lhs.year == rhs.year && lhs.kind == rhs.kind &&
            lhs.overview == rhs.overview && lhs.posters(width: 360) == rhs.posters(width: 360)
    }

    /// All that is sent of it, in a word: with the same one, the index holds it as it is.
    public var mark: String {
        let covers = posters(width: 360).map { "\($0.itemID)/\($0.kind.rawValue)/\($0.tag)" }
        let all = ([title, year.map(String.init) ?? "", kind, overview ?? ""] + covers).joined(separator: "\n")
        return Data(SHA256.hash(data: Data(all.utf8)).prefix(9)).base64EncodedString()
    }

    public func posters(width: Int) -> [ImageRef] {
        [copy.item.seriesPoster(maxWidth: width), copy.item.image(.primary, maxWidth: width)].compactMap { $0 }
    }

    /// `local`: what is downloaded. `visibility`: Settings' hidden libraries, whose titles stay out, a download too.
    public static func entries(
        _ lists: [[MergedItem]], users: [String: String], inventory: [String: Set<String>] = [:],
        local: [MergedItem] = [], visibility: LibraryVisibility = LibraryVisibility()
    ) -> [Self] {
        var result: [Self] = []
        var seen = Set<String>(), seenIDs = Set<String>()
        for (index, list) in ([local] + lists).enumerated() {
            for item in visibility.items(list) {
                for copy in item.copies {
                    let base = copy.item
                    if index > 0, inventory[base.type.rawValue]?.contains(copyID(copy)) == false { continue }
                    guard let user = users[copy.serverID], let entry = Self(copy, user: user) else { continue }
                    let identity = LibraryMerger.key(for: base).map { "\(base.type.rawValue)/\($0)" }
                    let key = identity ?? copyID(copy)
                    // The id is server+item+user: a frozen download and its live copy can differ in key but not id.
                    if seen.insert(key).inserted, seenIDs.insert(entry.id).inserted { result.append(entry) }
                    if result.count == cap { return result }
                    break
                }
            }
        }
        return result
    }

    /// Only compared, never kept: plain text. As a link, made for every copy in the library, it was half of what
    /// getting system search ready took.
    public static func copyID(_ copy: ItemCopy) -> String { "\(copy.serverID)/\(copy.item.id)" }

    public init?(_ copy: ItemCopy, user: String) {
        let item = copy.item
        let title = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !copy.serverID.isEmpty, !item.id.isEmpty, !user.isEmpty else { return nil }
        switch item.type {
        case .movie: kind = "Movie"
        case .series: kind = "TV Show"
        case .episode: kind = "Episode"
        case .boxSet: kind = "Collection"
        default: return nil
        }
        self.title = title
        year = item.productionYear
        let excerpt = item.overview?.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.prefix(2).joined(separator: " ")
        overview = excerpt.flatMap { $0.isEmpty ? nil : String($0.prefix(240)) }
        self.copy = copy
        var identifier = URLComponents(string: KinofinLink(action: .open, serverID: copy.serverID, itemID: item.id).url.absoluteString)!
        identifier.queryItems = [URLQueryItem(name: "user", value: user)]
        id = identifier.string!
    }

    public static func link(for identifier: String, users: [String: String]) -> KinofinLink? {
        guard let components = URLComponents(string: identifier), let url = components.url,
            let link = KinofinLink(url: url), link.action == .open,
            let user = components.queryItems?.first(where: { $0.name == "user" })?.value,
            users[link.serverID] == user else { return nil }
        return link
    }
}

/// What the iPhone's own search was given, kept between launches: it was emptied and given up to 2,500 titles again at
/// each one, some three seconds of work and 19 MB of covers, to hold what it had held before.
public struct SpotlightIndexed: Codable, Equatable, Sendable {
    /// `cover`: its picture was on this device when it was sent.
    struct Sent: Codable, Equatable, Sendable { let mark: String, cover: Bool }

    /// The index keeps it beside its titles and loses it with them: with another there, or none, all is sent again.
    public var token = ""
    let scope: [String]
    /// The index lets go of a title after a month: once a week all is sent again.
    let filled: Date
    /// When covers that hadn't come yet were last looked for.
    public var looked: Date
    private(set) var titles: [String: Sent] = [:]

    public init(scope: [String], now: Date = .now) { (self.scope, filled, looked) = (scope, now, now) }

    /// What an earlier launch left in `file`, if it is the same people's and the index still has it.
    public static func left(in file: URL, token: Data?, scope: [String], now: Date = .now) -> Self? {
        guard let token, let data = try? Data(contentsOf: file),
            let left = try? JSONDecoder().decode(Self.self, from: data),
            token == Data(left.token.utf8), left.scope == scope,
            (0..<7 * 86_400).contains(now.timeIntervalSince(left.filled))
        else { return nil }
        return left
    }
    public func save(in file: URL) {
        try? FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(self).write(to: file, options: .atomic)
    }

    /// Once a day: the covers of titles nobody has scrolled past yet aren't here, and most of a new library is sent
    /// without.
    public func looksForCovers(now: Date = .now) -> Bool { !(0..<86_400).contains(now.timeIntervalSince(looked)) }

    /// `whole`: `entries` are all there are. Right after a launch they are Home's alone, and the others aren't gone.
    public func changes(to entries: [SpotlightTitle], whole: Bool, covers: Bool) -> (
        gone: [String], wanted: [SpotlightTitle]
    ) {
        let ids = Set(entries.map(\.id))
        return (
            whole ? titles.keys.filter { !ids.contains($0) } : [],
            entries.filter { entry in titles[entry.id].map { $0.mark != entry.mark || covers && !$0.cover } ?? true }
        )
    }
    /// Not when only its cover was looked for, and still isn't here.
    public func needs(_ entry: SpotlightTitle, cover: Bool) -> Bool { cover || titles[entry.id]?.mark != entry.mark }
    public mutating func sent(_ entry: SpotlightTitle, cover: Bool) {
        titles[entry.id] = Sent(mark: entry.mark, cover: cover)
    }
    public mutating func removed(_ ids: [String]) { for id in ids { titles[id] = nil } }
}
