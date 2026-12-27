import Foundation
import KinofinKit

package struct PageInfoSection: Identifiable {
    package let title: String
    package let rows: [PageFact]
    package var location: String?
    package var id: String { title }
}

extension PagePresentation {
    /// Shows have no file of their own. Count the whole series, including episodes outside the selected season.
    static func generalInfo(_ merged: MergedItem, names: [String: String], seasons: Int, episodes: Int) -> [PageFact] {
        var rows: [PageFact] = []
        var seen = Set<String>()
        let servers = merged.copies.compactMap { names[$0.serverID] }.filter { seen.insert($0).inserted }
        if !servers.isEmpty {
            rows.append(PageFact(servers.count == 1 ? "Server" : "Servers", servers.formatted(.list(type: .and))))
        }
        if episodes > 0 {
            rows.append(PageFact("Seasons", String(seasons)))
            rows.append(PageFact("Episodes", String(episodes)))
        }
        if let added = merged.copies.compactMap(\.item.dateCreated).min() { rows.append(dateAdded(added)) }
        return rows
    }

    /// Only format tracks for the copy being inspected. A page can have several files with dozens of tracks each.
    package func infoSections(copyID: String?) -> [PageInfoSection] {
        guard let copy = sources.first(where: { $0.id == (copyID ?? infoCopyID) })?.copy else { return [] }
        let source = copy.source
        // Two versions on one server can have different dates and lengths.
        let original = merged.copies.first { $0.serverID == copy.serverID && $0.item.id == copy.itemID }?.item
        var file: [PageFact] = []
        if let container = source.container, !container.isEmpty { file.append(PageFact("Container", container.uppercased())) }
        if let bytes = source.size { file.append(PageFact("Size", DownloadManifest.size(bytes))) }
        if let ticks = source.runTimeTicks ?? original?.runTimeTicks ?? item.runTimeTicks, ticks > 0 {
            file.append(PageFact("Duration", EpisodeLabels.runtime(ticks: ticks)))
        }
        if let rate = source.bitrate, rate > 0 { file.append(PageFact("Bit Rate", KeepUpOffer.bitrateLabel(rate))) }
        if let added = original?.dateCreated { file.append(Self.dateAdded(added)) }
        var sections: [PageInfoSection] = []
        let path = source.path?.nilIfEmpty
        if path != nil || !file.isEmpty { sections.append(PageInfoSection(title: "File", rows: file, location: path)) }
        let streams = source.mediaStreams
        if let video = streams.first(where: { $0.type == .video }) {
            let rows = Self.videoInfo(video)
            if !rows.isEmpty { sections.append(PageInfoSection(title: "Video", rows: rows)) }
        }
        for (title, type) in [("Audio", StreamKind.audio), ("Subtitles", .subtitle)] {
            let tracks = streams.filter { $0.type == type }
            guard !tracks.isEmpty else { continue }
            let rows = tracks.map { track in
                let format = type == .audio ? MediaWording.sound(track) : MediaWording.codec(track.codec)
                let rate = track.bitRate.flatMap { $0 > 0 && type == .audio ? KeepUpOffer.bitrateLabel($0) : nil }
                let external = type == .subtitle && track.isExternal == true ? "External" : nil
                let details = CaptionFacts([format, rate, external, track.isDefault == true ? "Default" : nil])
                return PageFact(TrackLabels.label(track, among: tracks), details.text)
            }
            sections.append(PageInfoSection(title: title, rows: rows))
        }
        return sections
    }

    private static func dateAdded(_ date: Date) -> PageFact {
        PageFact("Date Added", RequestsRules.releaseDay(date, month: .wide, year: true, timeZone: .current))
    }

    private static func videoInfo(_ video: MediaStream) -> [PageFact] {
        var rows: [PageFact] = []
        if let codec = MediaWording.codec(video.codec) {
            rows.append(PageFact("Codec", CaptionFacts([codec, video.profile]).text))
        }
        if let width = video.width, let height = video.height {
            rows.append(PageFact("Resolution", "\(width) × \(height)"))
        }
        if let ratio = video.aspectRatio, !ratio.isEmpty { rows.append(PageFact("Aspect Ratio", ratio)) }
        if let rate = video.averageFrameRate ?? video.realFrameRate, rate > 0 {
            let value = rate.formatted(.number.precision(.fractionLength(0...3)).grouping(.never))
            rows.append(PageFact("Frame Rate", "\(value) fps"))
        }
        if let range = MediaWording.dynamicRange(video) { rows.append(PageFact("Dynamic Range", range)) }
        if let depth = video.bitDepth { rows.append(PageFact("Bit Depth", "\(depth)-bit")) }
        if let space = video.colorSpace, !space.isEmpty {
            let name = switch space.lowercased() {
            case "bt2020nc", "bt2020c", "bt2020": "BT.2020"
            case "bt709": "BT.709"
            case "smpte170m", "bt470bg": "BT.601"
            default: space
            }
            rows.append(PageFact("Color Space", name))
        }
        if let rate = video.bitRate, rate > 0 { rows.append(PageFact("Bit Rate", KeepUpOffer.bitrateLabel(rate))) }
        return rows
    }
}
