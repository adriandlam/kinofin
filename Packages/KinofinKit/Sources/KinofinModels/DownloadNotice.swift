import Foundation
import KinofinKit

public struct DownloadNotice: Equatable, Sendable {
    public let id: String
    public let title: String
    public let link: KinofinLink
    public static let linkKey = "kinofinLink"

    public static func link(in userInfo: [AnyHashable: Any]) -> URL? {
        guard let raw = userInfo[linkKey] as? String, let url = URL(string: raw), KinofinLink(url: url) != nil else { return nil }
        return url
    }

    public static func finished(_ download: Download, item: BaseItem, in downloads: [Download],
        inBackground: Bool) -> Self? {
        guard inBackground, download.state == .done else { return nil }
        let manifest = download.manifest
        if let batch = manifest.notificationBatch, let seriesID = manifest.seriesID {
            // Once nothing of the batch is still coming: an episode that failed or was removed doesn't hold it back.
            let members = downloads.filter { $0.manifest.notificationBatch == batch }
            let done = members.filter { $0.state == .done }.count
            guard done > 0, members.allSatisfy({ $0.state.isStopped || $0.state == .done }) else { return nil }
            let season = batch.seasons.count == 1 ? EpisodesPresentation.seasonLabel(batch.seasons[0]) : "\(batch.seasons.count) Seasons"
            let count = done == 1 ? "1 Episode" : "\(done) Episodes"
            return Self(id: batch.id.uuidString, title: "\(batch.title), \(season), \(count)",
                link: KinofinLink(action: .open, serverID: manifest.serverID, itemID: seriesID))
        }
        return Self(id: "\(download.id)/\(manifest.addedAt.timeIntervalSinceReferenceDate)", title: name(item),
            link: KinofinLink(action: .open, serverID: manifest.serverID, itemID: manifest.itemID))
    }

    /// An episode by its show and number, since its own name alone says little outside the app.
    public static func name(_ item: BaseItem) -> String {
        let episode = item.type == .episode
        let name = episode ? item.seriesName ?? item.name : item.name
        guard episode, let season = item.parentIndexNumber, let number = item.indexNumber else { return name }
        return season == 0 ? "\(name), \(item.name)" : "\(name), S\(season), E\(number)"
    }
}
