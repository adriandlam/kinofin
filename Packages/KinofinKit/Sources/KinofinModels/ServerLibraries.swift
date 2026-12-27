import Foundation
import KinofinKit

/// The Libraries page: each server's own libraries that hold video, under the server's names and in its order, less
/// those Settings hides. The one place that knows which libraries show, on iPhone, iPad and Mac.
public struct ServerLibraries: Equatable, Sendable {
    public struct Section: Identifiable, Equatable, Sendable {
        /// The server's ID. Two servers' libraries of one name stay two.
        public let id: String
        /// The server's name, where there are several.
        public let title: String?
        public let libraries: [ItemCopy]
    }

    public let sections: [Section]
    /// The libraries left out because Kinofin can't play what is in them; nil with none.
    public let note: String?
    /// Whether a row leads here. Not where each server has one library of films and one of shows: Movies and TV Shows
    /// have all of it already.
    public let isOffered: Bool

    public init(_ libraries: [ItemCopy], servers: [SignedInServer], visibility: LibraryVisibility = LibraryVisibility())
    {
        let shown = libraries.filter { visibility.shows(LibraryID(server: $0.serverID, item: $0.item.id)) }
        sections = servers.compactMap { server in
            let own = shown.filter { $0.serverID == server.id && Self.plays($0.item.collectionType) }
            return own.isEmpty
                ? nil : Section(id: server.id, title: servers.count > 1 ? server.name : nil, libraries: own)
        }
        note = Self.note(shown.map { ($0.item.name, $0.item.collectionType) })
        isOffered = sections.contains { section in
            let kinds = section.libraries.map(\.item.collectionType)
            return kinds.contains { $0 != .movies && $0 != .tvShows } || Set(kinds).count < kinds.count
        }
    }

    /// No kind is films and shows together. Collections and playlists have pages of their own.
    static func plays(_ kind: CollectionKind?) -> Bool {
        [nil, .movies, .tvShows, .homeVideos, .musicVideos].contains(kind)
    }

    /// The same line under Settings' list, which names none of them either.
    public static func note(_ libraries: [BrowseLibrary]) -> String? { note(libraries.map { ($0.name, $0.kind) }) }

    private static func note(_ libraries: [(name: String, kind: CollectionKind?)]) -> String? {
        var seen = Set<String>()
        let names = libraries.filter {
            [.music, .books, .photos].contains($0.kind) && seen.insert($0.name.lowercased()).inserted
        }.map(\.name)
        guard !names.isEmpty else { return nil }
        return String(localized: "Not shown: \(names.formatted(.list(type: .and))). Kinofin plays video only.")
    }

    public static func symbol(_ kind: CollectionKind?) -> String {
        switch kind {
        case .movies: LibraryLink(.movies).symbol
        case .tvShows: LibraryLink(.shows).symbol
        case .homeVideos: "video"
        case .musicVideos: "music.note.tv"
        default: "film.stack"
        }
    }
}

extension BaseItem {
    /// A library, among the channels a server lists beside them.
    var isLibrary: Bool { type == .collectionFolder || type == .userView }

    /// A library with only what names it and says its kind. A grid is known by the whole of its library: with a new
    /// picture from the server, the same library would open as another page.
    var asLibrary: BaseItem {
        var library = BaseItem(id: id, name: name, serverID: serverID, type: type)
        library.collectionType = collectionType
        return library
    }
}
