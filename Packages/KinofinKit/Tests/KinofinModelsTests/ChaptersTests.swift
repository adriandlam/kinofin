import Foundation
import KinofinKit
@testable import KinofinModels
import KinofinTestSupport
import Observation
import Testing

/// The chapters a title can be sent to by name: the iPhone's More menu and the Mac's Playback menu.
@MainActor @Suite struct ChaptersTests {
    private let chapters = PlayerPolicy.chapters([
        Chapter(startPositionTicks: 0, name: "Low Tide"),
        Chapter(startPositionTicks: PlaybackClock.ticks(600), name: " "),
        Chapter(startPositionTicks: PlaybackClock.ticks(1_200)),
    ])
    private var extras: PlayerExtras {
        let client = JellyfinClient(
            baseURL: URL(string: "https://server.invalid")!, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"),
            token: "t", userID: "u", transport: FakeTransport { _ in (404, Data()) })
        let source = MediaSource(id: "film", container: "mkv")
        return PlayerExtras(
            client: client, copy: PlayableCopy(serverID: "s", serverName: "Bristol", itemID: "film", source: source))
    }

    @Test func everyChapterHasANameAndOnlyTheLaterOnesAMark() {
        #expect(chapters.map(\.name) == ["Low Tide", "Chapter 2", "Chapter 3"])
        let extras = extras
        extras.chapters = chapters
        #expect(extras.chapterStarts == [600, 1_200])
        // One from the start is the whole title.
        #expect(PlayerPolicy.chapters([Chapter(startPositionTicks: 0, name: "Low Tide")]).isEmpty)
        #expect(PlayerPolicy.chapters([]).isEmpty)
    }

    /// The menu is made over whenever this is set, and an open one with it.
    @Test func theChapterPlayingIsSetOnlyAsItChanges() {
        let extras = extras
        extras.follow(700)
        #expect(extras.currentChapter == nil)
        // They come in after the title started.
        extras.chapters = chapters
        #expect(extras.currentChapter == 1)
        nonisolated(unsafe) var changes = 0
        withObservationTracking { _ = extras.currentChapter } onChange: { changes += 1 }
        for time in stride(from: 700.0, to: 1_199, by: 0.25) { extras.follow(time) }
        #expect(changes == 0 && extras.currentChapter == 1)
        extras.follow(1_200)
        #expect(changes == 1 && extras.currentChapter == 2)
        // Picked while paused, a chapter can land a moment before its start.
        extras.follow(599.8)
        #expect(extras.currentChapter == 1)
        extras.follow(0)
        #expect(extras.currentChapter == 0)
    }
}
