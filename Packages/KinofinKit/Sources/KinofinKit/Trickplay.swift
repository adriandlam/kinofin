import CoreGraphics
import Foundation

/// One width of a title's scene thumbnails as the server made them: one every `interval` ms, laid out `tileWidth` by
/// `tileHeight` on each JPEG sheet.
public struct Trickplay: Decodable, Hashable, Sendable {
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

/// A title's scene thumbnails as its server lists them: each copy's, in every width it made.
public struct ScenePreviews: Decodable, Hashable, Sendable {
    private let trickplay: [String: [String: Trickplay]]?
    enum CodingKeys: String, CodingKey { case trickplay = "Trickplay" }

    /// The copy's at the smallest width of at least 320, else the widest; nil when the server made none.
    public func copy(_ sourceID: String) -> Trickplay? {
        let widths = (trickplay?[sourceID] ?? [:]).values.sorted { $0.width < $1.width }
        return widths.first { $0.width >= 320 } ?? widths.last
    }
}

/// What `/Items/{id}` answers. The thumbnails are read apart: a list Kinofin can't read doesn't cost the title.
struct WholeItem: Decodable {
    let item: BaseItem
    init(from decoder: any Decoder) throws {
        var item = try BaseItem(from: decoder)
        item.previews = try? ScenePreviews(from: decoder)
        self.item = item
    }
}

extension JellyfinClient {
    /// The copy's scene thumbnails (`ScenePreviews.copy`), and nothing else of its title.
    public func trickplay(itemID: String, sourceID: String) async throws -> Trickplay? {
        let item: ScenePreviews = try await send(
            "GET", "/Items/\(segment(itemID))",
            query: [URLQueryItem(name: "userId", value: userID), URLQueryItem(name: "fields", value: "Trickplay")])
        return item.copy(sourceID)
    }

    /// One sheet of thumbnails, a JPEG.
    public func trickplaySheet(itemID: String, sourceID: String, width: Int, index: Int) async throws -> Data {
        try await exchange(
            "GET", "/Videos/\(segment(itemID))/Trickplay/\(width)/\(index).jpg",
            query: [URLQueryItem(name: "MediaSourceId", value: sourceID)])
    }
}
