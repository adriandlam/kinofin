import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinModels

/// A finished download as the players open it, on the Mac, iPhone and iPad.
@MainActor @Suite struct SavedFileTests {
    private let store = DownloadStore(root: FileManager.default.temporaryDirectory.appending(path: "saved-file-\(UUID().uuidString)"),
        freeSpace: { 1_000_000_000_000 })

    private func film(_ id: String = "m1", hdr: Bool = false, container: String = "mkv", series: String? = nil) -> BaseItem {
        var item = BaseItem(id: id, name: "Dune", serverID: "s1", type: series == nil ? .movie : .episode)
        item.seriesID = series
        item.runTimeTicks = 100 * 60 * PlaybackClock.tick
        item.mediaSources = [MediaSource(id: "ms", container: container, mediaStreams: [
            MediaStream(type: .video, index: 0, codec: hdr ? "hevc" : "h264", videoRangeType: hdr ? "HDR10" : "SDR", width: 1920, height: 1080),
            MediaStream(type: .audio, index: 1, codec: "aac", language: "eng"),
            MediaStream(type: .subtitle, index: 2, codec: "subrip", language: "eng"),
            MediaStream(type: .subtitle, index: 3, codec: "PGSSUB", language: "fre"),
            MediaStream(type: .subtitle, index: 4, codec: "subrip", language: "spa"),
        ], bitrate: 20_000_000)]
        return item
    }

    private func saved(_ item: BaseItem, smaller: Bool = false) throws -> SavedFile {
        var manifest = DownloadManifest(itemID: item.id, serverID: "s1", sourceID: "ms", container: smaller ? "mp4" : item.mediaSources?[0].container ?? "mkv",
            total: 1, seriesID: item.seriesID)
        if smaller { manifest.convertedBitrate = DownloadRules.smallerBitrate }
        try store.create(manifest)
        try Data([1]).write(to: store.partURL(manifest))
        try store.finish(manifest)
        store.saveItem(item, for: manifest)
        return SavedFile(store: store, manifest: manifest)
    }

    private func copy(_ item: BaseItem, source: String = "ms") -> PlayableCopy {
        var file = item.mediaSources![0]
        file.id = source
        return PlayableCopy(serverID: "s1", serverName: "home", itemID: item.id, source: file)
    }

    @Test func aCopyMeansTheFileItWasMadeFrom() throws {
        let item = film()
        let file = try saved(item)
        #expect(file.matches(copy(item)) && file.isThere)
        #expect(!file.matches(copy(item, source: "another cut")) && !file.matches(copy(film("m2"))))
        // A smaller one stands in for the smaller copy alone: the original keeps its picture.
        let smaller = try saved(film("m3"), smaller: true)
        #expect(!smaller.matches(copy(film("m3"))))
        #expect(smaller.matches(copy(try #require(smaller.item))))
        // Deleted in Finder.
        try FileManager.default.removeItem(at: file.url)
        #expect(!file.isThere)
    }

    @Test func subtitlesGoByTheirTrack() throws {
        let file = try saved(film())
        let subs = try store.folder(file.manifest).appending(path: "subs")
        try FileManager.default.createDirectory(at: subs, withIntermediateDirectories: false)
        try Data("1\n00:00:01,000 --> 00:00:02,000\nHello\n".utf8).write(to: subs.appending(path: "2.eng.srt"))
        try Data([0]).write(to: subs.appending(path: "3.fre.sup"))
        let streams = try #require(file.item?.mediaSources?.first?.mediaStreams)
        #expect(file.subtitle(2, in: streams).lines?.map(\.text) == ["Hello"])
        // In the film alone: the player's own to show.
        #expect(file.subtitle(4, in: streams).lines == nil && file.subtitle(nil, in: streams).lines == nil)
        // mpv finds a picture track in the film; it opens no .sup.
        #expect(file.sidecars.keys.sorted() == [2])
    }

    @Test func anHDRFileOnlyMPVOpensStreamsWhileItsServerAnswers() throws {
        let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "saved-file-\(UUID().uuidString)")))
        let display = DisplayCapabilities(supportsHDR: true, maxHeight: 2_160)
        func plays(_ item: BaseItem) throws -> Bool {
            try saved(item).plays(copy(item), answering: true, rate: nil, display: display, prefs: prefs)
        }
        let hdr = film("hdr", hdr: true)
        let file = try saved(hdr)
        func playsHDR(answering: Bool, rate: Int? = nil) -> Bool {
            file.plays(copy(hdr), answering: answering, rate: rate, display: display, prefs: prefs)
        }
        #expect(!playsHDR(answering: true))
        #expect(playsHDR(answering: false))
        // The link is known to be too slow for it.
        #expect(playsHDR(answering: true, rate: 1_000_000))
        // SDR loses nothing in mpv, and AVPlayer opens an MP4 in HDR.
        #expect(try plays(film("sdr")))
        #expect(try plays(film("mp4", hdr: true, container: "mp4")))
        // Play Anyway was the person's answer to it.
        PlayerMemory(preferences: prefs).remember(true, at: \.playsHDRInMPV, for: SubtitleSync.key(serverID: "s1", seriesID: nil, itemID: "hdr"))
        #expect(playsHDR(answering: true))
    }

    @Test func whereItStoppedIsKeptInItsDetails() throws {
        let item = film()
        let file = try saved(item)
        let minute = 60 * PlaybackClock.tick
        #expect(file.saveStop(at: 40 * minute, runtime: 100 * minute, credits: nil) == false)
        #expect(store.item(for: file.manifest)?.userData?.playbackPositionTicks == 40 * minute)
        // An older mark doesn't take it back.
        #expect(!file.saveChange(.played(true), at: .distantPast))
        #expect(file.saveStop(at: 99 * minute, runtime: 100 * minute, credits: nil) == true)
        #expect(store.item(for: file.manifest)?.userData?.played == true && store.item(for: file.manifest)?.userData?.playbackPositionTicks == 0)
        #expect(file.saveChange(.played(false), at: .now) && store.item(for: file.manifest)?.userData?.played == false)
    }

    @Test func underWayIsWhatWasStartedTheLastWatchedFirst() throws {
        func download(
            _ id: String, minutes: Int64, played: Bool = false, ago: TimeInterval, show: String? = nil
        ) throws -> Download {
            var item = film(id)
            item.userData = UserData(playbackPositionTicks: minutes * 60 * PlaybackClock.tick, played: played, lastPlayedDate: .now - ago)
            var manifest = try saved(item).manifest
            manifest.seriesID = show
            return Download(manifest: manifest, bytes: 1, state: .done)
        }
        let all = [try download("old", minutes: 5, ago: 900), try download("seen", minutes: 0, played: true, ago: 5),
            try download("new", minutes: 9, ago: 60), try download("untouched", minutes: 0, ago: 0),
            try download("again", minutes: 3, played: true, ago: 300),
            try download("e1", minutes: 8, ago: 800, show: "harbour"),
            try download("e3", minutes: 2, ago: 200, show: "harbour"),
            try download("other", minutes: 2, ago: 700, show: "lights"),
        ]
        #expect(
            SavedFile.underWay(all) { store.item(for: $0.manifest) }.map(\.manifest.itemID)
                == ["new", "e3", "again", "other", "old"], "one episode of a show")
    }
}
