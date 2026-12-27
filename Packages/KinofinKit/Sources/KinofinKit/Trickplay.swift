import CoreGraphics
import Foundation

/// One width of a title's scene thumbnails as the server made them: one every `interval` ms, laid out `tileWidth` by
/// `tileHeight` on each JPEG sheet.
public struct Trickplay: Decodable, Sendable, Equatable {
    public let width: Int
    public let height: Int
    public let tileWidth: Int
    public let tileHeight: Int
    public let thumbnailCount: Int
    public let interval: Int

    enum CodingKeys: String, CodingKey {
        case width = "Width", height = "Height", tileWidth = "TileWidth", tileHeight = "TileHeight"
        case thumbnailCount = "ThumbnailCount", interval = "Interval"
    }

    /// The sheet holding the thumbnail for `seconds`, and where on it, in pixels.
    public func frame(at seconds: Double) -> (sheet: Int, rect: CGRect)? {
        let perSheet = tileWidth * tileHeight
        guard thumbnailCount > 0, interval > 0, perSheet > 0 else { return nil }
        let index = min(max(Int(seconds * 1000) / interval, 0), thumbnailCount - 1)
        let onSheet = index % perSheet
        let rect = CGRect(x: onSheet % tileWidth * width, y: onSheet / tileWidth * height, width: width, height: height)
        return (index / perSheet, rect)
    }
}

extension JellyfinClient {
    private struct TrickplayItem: Decodable {
        let trickplay: [String: [String: Trickplay]]?
        enum CodingKeys: String, CodingKey { case trickplay = "Trickplay" }

        func copy(_ sourceID: String) -> Trickplay? {
            let widths = (trickplay?[sourceID] ?? [:]).values.sorted { $0.width < $1.width }
            return widths.first { $0.width >= 320 } ?? widths.last
        }
    }
    private struct WholeItem: Decodable {
        let item: BaseItem
        let thumbnails: TrickplayItem?
        init(from decoder: any Decoder) throws {
            (item, thumbnails) = (try BaseItem(from: decoder), try? TrickplayItem(from: decoder))
        }
    }

    /// The copy's scene thumbnails at the smallest width of at least 320, else the widest; nil when the server made
    /// none.
    public func trickplay(itemID: String, sourceID: String) async throws -> Trickplay? {
        let item: TrickplayItem = try await send(
            "GET", "/Items/\(segment(itemID))",
            query: [URLQueryItem(name: "userId", value: userID), URLQueryItem(name: "fields", value: "Trickplay")])
        return item.copy(sourceID)
    }

    /// The title with its chapters, and those thumbnails: one answer has both.
    public func itemWithTrickplay(id: String, sourceID: String) async throws -> (item: BaseItem, trickplay: Trickplay?) {
        let whole: WholeItem = try await send("GET", "/Items/\(segment(id))", query: [URLQueryItem(name: "userId", value: userID)])
        return (whole.item, whole.thumbnails?.copy(sourceID))
    }

    /// One sheet of thumbnails, a JPEG.
    public func trickplaySheet(itemID: String, sourceID: String, width: Int, index: Int) async throws -> Data {
        try await exchange(
            "GET", "/Videos/\(segment(itemID))/Trickplay/\(width)/\(index).jpg",
            query: [URLQueryItem(name: "MediaSourceId", value: sourceID)])
    }
}
