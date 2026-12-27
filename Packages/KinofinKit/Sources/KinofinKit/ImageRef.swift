import Foundation

public enum ImageKind: String, Codable, Sendable {
    case primary = "Primary", backdrop = "Backdrop", logo = "Logo", thumb = "Thumb"
    /// A user's picture; `itemID` is the user's ID.
    case user = "User"
}

/// One image of one item at one width. The tag changes when the image does, so a cached file never goes stale.
public struct ImageRef: Hashable, Sendable, Codable {
    public let serverID: String
    public let itemID: String
    public let kind: ImageKind
    public let tag: String
    public let maxWidth: Int

    public init(serverID: String, itemID: String, kind: ImageKind, tag: String, maxWidth: Int) {
        self.serverID = serverID
        self.itemID = itemID
        self.kind = kind
        self.tag = tag
        self.maxWidth = maxWidth
    }

    /// The same picture at another width.
    public func at(width: Int) -> ImageRef {
        ImageRef(serverID: serverID, itemID: itemID, kind: kind, tag: tag, maxWidth: width)
    }

    public func url(baseURL: URL) -> URL {
        var c = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        if kind == .user {
            c.percentEncodedPath += "/UserImage"
            c.queryItems = [
                URLQueryItem(name: "userId", value: itemID), URLQueryItem(name: "tag", value: tag),
                URLQueryItem(name: "maxWidth", value: String(maxWidth)),
            ]
            return c.url!
        }
        // The ID comes from a server: one segment, every other character escaped, so it can't climb or add a query.
        c.percentEncodedPath += "/Items/\(Self.pathSegment(itemID))/Images/\(kind.rawValue)"
        let version = tag.isEmpty ? [] : [URLQueryItem(name: "tag", value: tag)]
        c.queryItems = version + [URLQueryItem(name: "maxWidth", value: String(maxWidth)), URLQueryItem(name: "quality", value: "90")]
        return c.url!
    }

    private static let segmentCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")

    /// Everything but letters, digits, "-" and "_" escaped.
    static func pathSegment(_ id: String) -> String { id.addingPercentEncoding(withAllowedCharacters: segmentCharacters) ?? "" }

    /// A file name: no slashes, stable across launches.
    public var cacheName: String {
        "\(serverID)_\(itemID)_\(kind.rawValue)_\(tag)_\(maxWidth)".map { $0.isLetter || $0.isNumber || $0 == "_" ? $0 : "-" }
            .reduce(into: "") { $0.append($1) }
    }
}

extension BaseItem {
    /// The item's own image, or for an episode or season its show's backdrop and logo. A home or music video's picture
    /// is a frame of itself, so it is its backdrop too, before its folder's.
    public func image(_ kind: ImageKind, maxWidth: Int) -> ImageRef? {
        func ref(_ item: String?, _ tag: String?) -> ImageRef? {
            guard let item, let tag else { return nil }
            return ImageRef(serverID: serverID, itemID: item, kind: kind, tag: tag, maxWidth: maxWidth)
        }
        switch kind {
        case .backdrop:
            return ref(id, backdropImageTags?.first)
                ?? (ItemKind.clips.contains(type) ? image(.primary, maxWidth: maxWidth) : nil)
                ?? ref(parentBackdropItemID, parentBackdropImageTags?.first)
        case .logo:
            return ref(id, imageTags?["Logo"]) ?? ref(parentLogoItemID, parentLogoImageTag)
        case .primary, .thumb:
            return ref(id, imageTags?[kind.rawValue])
        case .user:
            return nil
        }
    }

    /// Whether its own picture is a poster. Any other (a frame of a video, an episode or a film with no poster, a
    /// square, a playlist's cover, a folder's) is wider, and comes out soft when it is asked for as small as one.
    public var hasPoster: Bool {
        (primaryImageAspectRatio ?? 0) <= 0.75 && [.movie, .series, .season, .boxSet].contains(type)
    }

    /// An episode's show poster, for shelves of posters.
    public func seriesPoster(maxWidth: Int) -> ImageRef? {
        guard let seriesID, let tag = seriesPrimaryImageTag else { return nil }
        return ImageRef(serverID: serverID, itemID: seriesID, kind: .primary, tag: tag, maxWidth: maxWidth)
    }
}

extension MergedItem {
    /// The first copy's that has one: not every server holds a title's logo.
    public func image(_ kind: ImageKind, maxWidth: Int) -> ImageRef? {
        copies.lazy.compactMap { $0.item.image(kind, maxWidth: maxWidth) }.first
    }
}
