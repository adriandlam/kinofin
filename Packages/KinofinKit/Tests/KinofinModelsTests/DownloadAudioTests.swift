import Foundation
@testable import KinofinKit
@testable import KinofinModels
import KinofinTestSupport
import Testing

/// A smaller download keeps one audio track: the one Play would start with, not whichever comes first in the file.
@MainActor @Suite struct DownloadAudioTests {
    private func film(series: String? = nil) -> BaseItem {
        var item = BaseItem(id: "i1", name: "Low Tide", serverID: "s", type: series == nil ? .movie : .episode)
        item.seriesID = series
        item.runTimeTicks = 100 * 60 * PlaybackClock.tick
        item.mediaSources = [MediaSource(id: "ms", container: "mkv", mediaStreams: [
            MediaStream(type: .video, index: 0, codec: "h264"),
            MediaStream(type: .audio, index: 1, codec: "aac", language: "jpn", channels: 2, isDefault: true),
            MediaStream(type: .audio, index: 2, codec: "ac3", language: "eng", channels: 6),
            MediaStream(type: .audio, index: 3, codec: "ac3", language: "fre", channels: 6),
        ], size: 20_000_000_000)]
        return item
    }

    private func query(_ manifest: DownloadManifest) throws -> [String: String] {
        let client = JellyfinClient(
            baseURL: URL(string: "https://server.invalid")!, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"),
            token: "t", userID: "u", transport: FakeTransport { _ in (404, Data()) })
        let url = try #require(TouchDownloads.request(manifest, client: client).url)
        // The Mac's queue asks for the same.
        #expect(try Downloader.request(manifest, client: client, offset: 0).url == url)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    @Test func itAsksForThePersonsLanguage() throws {
        let prefs = Preferences(defaults: testDefaults(suiteName: "download-audio-\(UUID())")!)
        func manifest(_ item: BaseItem, _ copy: DownloadRules.Copy = .smaller) -> DownloadManifest {
            DownloadRules.manifest(item: item, serverID: "s", source: item.mediaSources![0], quality: copy, prefs: prefs)
        }
        // With no language chosen, the file's own default.
        #expect(manifest(film()).audioIndex == 1)
        prefs.audioLanguage = "eng"
        let asked = try query(manifest(film()))
        #expect(asked["AudioStreamIndex"] == "2" && asked["MaxAudioChannels"] == "2")
        // Another language is another conversion to the server, not the finished one again.
        prefs.audioLanguage = "jpn"
        #expect(try query(manifest(film()))["PlaySessionId"] != asked["PlaySessionId"])
        prefs.audioLanguage = "eng"
        // What was picked in a show goes before the default.
        let episode = film(series: "show")
        TrackDefaults.remember(
            audio: episode.mediaSources![0].mediaStreams[3],
            forShow: SubtitleSync.key(serverID: "s", seriesID: "show", itemID: "i1"), in: prefs)
        #expect(manifest(episode).audioIndex == 3 && manifest(film()).audioIndex == 2)
        // The file as it is keeps every track.
        #expect(manifest(film(), .original).audioIndex == nil)
        // No list of tracks: the server chooses, as before.
        var bare = film(); bare.mediaSources![0].mediaStreams = []
        #expect(try query(manifest(bare))["AudioStreamIndex"] == nil)
    }

    @Test func theSavedFileSaysTheLanguageItIsIn() throws {
        let store = DownloadStore(root: temporaryDirectory())
        var manifest = DownloadManifest(
            itemID: "i1", serverID: "s", sourceID: "ms", container: "mp4", total: 1, convertedBitrate: DownloadRules.smallerBitrate)
        manifest.audioIndex = 2
        try store.create(manifest)
        store.saveItem(film(), for: manifest)
        func languages(_ manifest: DownloadManifest) -> [String?]? {
            SavedFile(store: store, manifest: manifest).item?.mediaSources?.first?.mediaStreams
                .filter { $0.type == .audio }.map(\.language)
        }
        #expect(languages(manifest) == ["eng"])
        // One from before the choice was kept took the first.
        manifest.audioIndex = nil
        #expect(languages(manifest) == ["jpn"])
    }
}
