import Foundation
import KinofinKit

public enum GenreRules {
    /// Every server's genres, once each whatever its case, in name order.
    public static func merge(_ lists: [[String]]) -> [String] {
        var seen: [String: String] = [:]
        for name in lists.joined() where seen[name.lowercased()] == nil { seen[name.lowercased()] = name }
        return seen.values.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Movies' and shows' genres from every answering server, merged; nil when none answered.
    public static func load(servers: [SignedInServer], failing: Set<String>) async -> [String]? {
        let lists = await withTaskGroup(of: [String]?.self) { group in
            for server in servers where !failing.contains(server.id) {
                group.addTask { try? await server.client.genres(types: ItemKind.moviesAndSeries) }
            }
            return await group.reduce(into: [[String]]()) { if let list = $1 { $0.append(list) } }
        }
        return lists.isEmpty ? nil : merge(lists)
    }
}
