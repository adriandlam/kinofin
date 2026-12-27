import KinofinKit

public enum EpisodeArtwork: String, CaseIterable, Codable, Identifiable, Sendable {
    case still = "Episode Still", season = "Season Poster", show = "Show Poster"
    public var id: Self { self }

    public func hidesSpoilers(_ item: BaseItem, next: BaseItem?, on: Bool) -> Bool {
        self == .still && Spoilers.hidden(item, next: next, on: on)
    }

    public func reference(for item: BaseItem, width: Int, backdropWidth: Int? = nil) -> ImageRef? {
        guard item.type == .episode else { return nil }
        switch self {
        case .still:
            return item.image(.primary, maxWidth: width) ?? backdropWidth.flatMap { item.image(.backdrop, maxWidth: $0) }
        case .season:
            return parentPoster(item.seasonID, for: item, width: width) ?? Self.show.reference(for: item, width: width)
        case .show:
            return item.seriesPoster(maxWidth: width) ?? parentPoster(item.seriesID, for: item, width: width)
        }
    }

    // Episodes carry their season ID, while the season's image tag lives on the season DTO.
    private func parentPoster(_ id: String?, for item: BaseItem, width: Int) -> ImageRef? {
        id.map { ImageRef(serverID: item.serverID, itemID: $0, kind: .primary, tag: "", maxWidth: width) }
    }
}
