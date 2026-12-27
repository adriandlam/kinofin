import Foundation

/// A link into Kinofin, for Shortcuts and anything that opens URLs (Home Assistant, a note):
/// `kinofin://item/<serverID>/<itemID>` opens the title's page, `kinofin://play/<serverID>/<itemID>` plays it when it
/// comes from the app itself (`allowed`).
public struct KinofinLink: Equatable, Sendable {
    public enum Action: String, Sendable {
        case open = "item"
        case play
    }

    public var action: Action
    public var serverID: String
    public var itemID: String

    public init(action: Action, serverID: String, itemID: String) {
        self.action = action
        self.serverID = serverID
        self.itemID = itemID
    }

    public init?(url: URL) {
        guard KinofinInfo.acceptsURLScheme(url.scheme), let host = url.host(percentEncoded: false),
            let action = Action(rawValue: host)
        else { return nil }
        // Split by hand: `pathComponents` decodes %2F first, and an ID with a slash in it became two.
        let parts = url.path(percentEncoded: true).split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        guard parts.count == 2, let server = parts.first?.removingPercentEncoding,
            let item = parts.last?.removingPercentEncoding,
            !server.isEmpty, !item.isEmpty
        else { return nil }
        self.init(action: action, serverID: server, itemID: item)
    }

    /// What it may do. Any web page can open a kinofin:// URL and must not start playback unasked (commit security
    /// review, 2026-12-05): a play link plays only for the person's own shortcut or Siri (`trusted`), and else opens
    /// the page.
    public func allowed(trusted: Bool) -> Self {
        trusted ? self : KinofinLink(action: .open, serverID: serverID, itemID: itemID)
    }

    /// An ID is its server's own: another can have the same for something else.
    public func names(_ copy: ItemCopy) -> Bool { copy.serverID == serverID && copy.item.id == itemID }

    /// The title it names among the lists held in memory, its copies on the other servers along.
    public func title(in lists: [[MergedItem]]) -> MergedItem? {
        lists.lazy.compactMap { list in list.first { $0.copies.contains(where: names) } }.first
    }

    public var url: URL {
        let encode = { (id: String) in
            id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~")))
                ?? id
        }
        return URL(string: "\(KinofinInfo.urlScheme)://\(action.rawValue)/\(encode(serverID))/\(encode(itemID))")!
    }
}
