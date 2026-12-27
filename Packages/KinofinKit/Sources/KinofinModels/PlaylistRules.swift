import Foundation
import KinofinKit

public struct PlaylistEntry: Identifiable, Hashable, Sendable {
    public let id: String
    public let item: MergedItem
    public init(id: String, item: MergedItem) { self.id = id; self.item = item }
}

public enum PlaylistRules {
    public static func newName(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public static func key(_ playlist: ItemCopy) -> String { "\(playlist.serverID)/\(playlist.item.id)" }

    public static func title(_ playlist: ItemCopy, among playlists: [ItemCopy], names: [String: String]) -> String {
        let name = playlist.item.name
        let shared = playlists.contains { $0.serverID != playlist.serverID && $0.item.name.caseInsensitiveCompare(name) == .orderedSame }
        guard shared, let server = names[playlist.serverID] else { return name }
        return "\(name) (\(server))"
    }

    /// What a playlist, collection or folder with no picture of its own shows: the grey says nothing, the symbol which
    /// it is.
    public static func symbol(for item: MergedItem) -> String? {
        guard item.image(.primary, maxWidth: 1) == nil else { return nil }
        return switch item.representative.type {
        case .playlist: LibraryLink(.playlists).symbol
        case .boxSet: LibraryLink(.collections).symbol
        default: GridRules.isFolder(item) ? "folder.fill" : nil
        }
    }

    /// The copy New Playlist… starts one with: on the first answering server that has the title (the Mac's rule).
    public static func home(for item: MergedItem, failing: Set<String>) -> ItemCopy? {
        item.copies.first { !failing.contains($0.serverID) } ?? item.copies.first
    }

    public static func combine(_ found: [String: [BaseItem]], servers: [String], previous: [ItemCopy]) -> [ItemCopy] {
        let all = servers.flatMap { server in
            found[server].map { $0.map { ItemCopy(serverID: server, item: $0) } } ?? previous.filter { $0.serverID == server }
        }
        return all.enumerated().sorted { a, b in
            let order = a.element.item.name.localizedStandardCompare(b.element.item.name)
            return order == .orderedSame ? a.offset < b.offset : order == .orderedAscending
        }.map(\.element)
    }

    public static func entries(_ items: [BaseItem], server: String) -> [PlaylistEntry] {
        items.enumerated().map { index, item in
            PlaylistEntry(id: item.playlistItemID ?? "\(index)", item: MergedItem(serverID: server, item: item))
        }
    }
}

public enum PlaylistBuilder {
    /// `late`: as in `BrowseSources.byServer`.
    public static func lists(
        servers: [SignedInServer], failing: Set<String>, includeCounts: Bool = false,
        late: @escaping @MainActor ([String: [BaseItem]]) -> Void = { _ in }
    ) async -> [String: [BaseItem]] {
        await BrowseSources.byServer(servers, skipping: failing, late: late) {
            try? await $0.client.playlists(includeCounts: includeCounts)
        }
    }
}
