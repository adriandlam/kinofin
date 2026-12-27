import Foundation
import KinofinKit
import KinofinModels
import Testing

@Test func notificationLinksReadTheLinkKey() {
    let current = "kinofin://item/s/n"
    #expect(DownloadNotice.linkKey == "kinofinLink")
    #expect(DownloadNotice.link(in: ["kinofinLink": current])?.absoluteString == current)
    #expect(DownloadNotice.link(in: ["kinofinLink": "https://example.invalid"]) == nil)
}

@Test func backgroundDownloadNoticesRespectPreferenceAndGroupEveryEpisodeInASeason() {
    var episode = BaseItem(id: "e7", name: "Offshore", serverID: "s", type: "Episode")
    episode.seriesName = "Harbour Lights"
    episode.parentIndexNumber = 4
    episode.indexNumber = 7

    var manifest = DownloadManifest(itemID: episode.id, serverID: "s", sourceID: "src", container: "mp4", total: 2, seriesID: "show")
    let single = Download(manifest: manifest, bytes: 2, state: .done)
    func notice(_ download: Download, _ group: [Download], background: Bool = true) -> DownloadNotice? {
        DownloadNotice.finished(download, item: episode, in: group, inBackground: background)
    }
    #expect(notice(single, [], background: false) == nil)
    #expect(notice(single, [])?.title == "Harbour Lights, S4, E7")
    #expect(notice(single, [])?.link.itemID == "e7")

    manifest.notificationBatch = .init(title: "Harbour Lights", seasons: [4], episodeCount: 2)
    let first = Download(manifest: manifest, bytes: 2, state: .done)
    manifest.itemID = "e8"
    let queued = Download(manifest: manifest, bytes: 0, state: .queued)
    let last = Download(manifest: manifest, bytes: 2, state: .done)
    #expect(notice(first, [first, queued]) == nil)
    // An episode removed or stopped doesn't hold the season's notice back; it counts what arrived.
    #expect(notice(first, [first])?.title == "Harbour Lights, Season 4, 1 Episode")
    let failed = Download(manifest: manifest, bytes: 0, state: .stopped(.cantDownload))
    #expect(notice(first, [first, failed])?.title == "Harbour Lights, Season 4, 1 Episode")
    #expect(notice(last, [first, last])?.title == "Harbour Lights, Season 4, 2 Episodes")
    #expect(notice(last, [first, last])?.link.itemID == "show")

    manifest.notificationBatch = .init(title: "Harbour Lights", seasons: [3, 4], episodeCount: 1)
    let multiple = Download(manifest: manifest, bytes: 2, state: .done)
    #expect(notice(multiple, [multiple])?.title == "Harbour Lights, 2 Seasons, 1 Episode")

    // Specials are named as the show's page names them, and a special by its name, not "S0".
    manifest.notificationBatch = .init(title: "Harbour Lights", seasons: [0], episodeCount: 1)
    let specials = Download(manifest: manifest, bytes: 2, state: .done)
    #expect(notice(specials, [specials])?.title == "Harbour Lights, Specials, 1 Episode")
    episode.parentIndexNumber = 0
    #expect(notice(single, [])?.title == "Harbour Lights, Offshore")
}
