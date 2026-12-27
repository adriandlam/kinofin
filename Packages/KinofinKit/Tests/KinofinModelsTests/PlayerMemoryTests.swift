import Foundation
import KinofinKit
@testable import KinofinModels
import KinofinTestSupport
import Testing

@MainActor @Suite struct PlayerMemoryTests {
    private let suite = "player-memory-\(UUID().uuidString)"

    @Test func episodesShareAllFourChangesAndMoviesHaveTheirOwn() throws {
        let defaults = try #require(testDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = Preferences(defaults: defaults)
        let client = JellyfinClient(baseURL: URL(string: "https://server.invalid")!,
            identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"),
            token: "t", userID: "u", transport: FakeTransport { _ in (404, Data()) })
        func open(_ id: String, series: String? = nil, server: String = "s") -> TouchPlayerModel {
            var item = BaseItem(id: id, name: id, serverID: server, type: series == nil ? "Movie" : "Episode")
            item.seriesID = series
            let copy = PlayableCopy(serverID: server, serverName: server, itemID: id, source: MediaSource(id: id, container: "mp4"))
            return TouchPlayerModel(copy: copy, item: item, client: client, start: .resume(nil), prefs: prefs)
        }

        let first = open("one", series: "show")
        first.setSpeed(1.5)
        first.setAudioOffset(-0.15)
        first.setSubtitleOffset(0.3)
        first.setFills(true)
        let next = open("two", series: "show")
        #expect(next.speed == 1.5 && next.audioOffset == -0.15 && next.subtitleOffset == 0.3 && next.fills)

        let movie = open("movie")
        #expect(movie.speed == 1 && movie.audioOffset == 0 && movie.subtitleOffset == 0 && !movie.fills)
        movie.setFills(true)
        #expect(open("movie").fills && !open("another-movie").fills)
        #expect(open("two", series: "show", server: "other").speed == 1)
    }

    @Test func keepsTwoHundredMostRecentlyChangedTitlesIncludingMigratedValues() throws {
        let defaults = try #require(testDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = Preferences(defaults: defaults)
        prefs.setSpeed(1.5, for: "legacy")
        prefs.setSubtitleOffset(0.5, for: "legacy")
        prefs.setAudioOffset(-0.2, for: "legacy")
        let memory = PlayerMemory(preferences: prefs)
        #expect(memory.changes(for: "legacy") == PlayerChanges(speed: 1.5, audioOffset: -0.2, subtitleOffset: 0.5))
        for n in 1..<200 { memory.remember(true, at: \.fills, for: "show-\(n)") }
        memory.remember(0.1, at: \.audioOffset, for: "show-1")
        memory.remember(true, at: \.fills, for: "show-200")
        #expect(memory.changes(for: "legacy") == PlayerChanges())
        memory.remember(true, at: \.fills, for: "show-201")
        #expect(memory.changes(for: "show-2") == PlayerChanges())
        #expect(memory.changes(for: "show-1") == PlayerChanges(audioOffset: 0.1, fills: true))
        #expect(memory.changes(for: "show-201").fills)
        #expect((try JSONSerialization.jsonObject(with: #require(prefs.playerMemoryData)) as? [Any])?.count == 200)
    }
}

extension PlayerMemoryTests {
    /// Saved before downloads' Play Anyway was kept: the rest still loads.
    @Test func whatAnEarlierBuildSavedStillLoads() throws {
        let name = "player-memory-old-\(UUID().uuidString)"
        let prefs = Preferences(defaults: try #require(testDefaults(suiteName: name)))
        prefs.playerMemoryData = Data(
            #"[{"key":"s/show","changes":{"speed":1.5,"audioOffset":0,"subtitleOffset":0.3,"fills":true}}]"#.utf8)
        let saved = PlayerMemory(preferences: prefs).changes(for: "s/show")
        #expect(saved == PlayerChanges(speed: 1.5, subtitleOffset: 0.3, fills: true))
    }
}

@Suite struct PlayerPreferencesTests {
    @Test func pinchingZoomsToFillAndBack() {
        #expect(PlayerGestures.zoomsToFill(magnification: 1.2, fills: false))
        #expect(!PlayerGestures.zoomsToFill(magnification: 0.8, fills: true))
    }
}
