import Foundation
import KinofinKit

public struct PagePlaylistRow: Equatable, Identifiable, Sendable {
    public let serverID: String
    public let playlistID: String
    public let itemID: String
    public let title: String
    public var id: String { "\(serverID)/\(playlistID)" }
    /// The version picked on the page, when it is on this playlist's server: the playlist gets the copy they chose.
    public func adding(_ picked: PlayableCopy?) -> PagePlaylistRow {
        guard let picked, picked.serverID == serverID else { return self }
        return PagePlaylistRow(serverID: serverID, playlistID: playlistID, itemID: picked.itemID, title: title)
    }
    public init(serverID: String, playlistID: String, itemID: String, title: String) {
        self.serverID = serverID; self.playlistID = playlistID; self.itemID = itemID; self.title = title
    }
}
