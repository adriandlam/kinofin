import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

/// "Ends at 22:00" under Play: from where the title starts, at the speed it is watched at.
@MainActor @Suite struct EndsAtTests {
    private let evening = Date(timeIntervalSince1970: 1_796_155_200)
    private let hour = 3_600 * PlaybackClock.tick

    private func item(_ type: ItemKind = .movie, runtime: Int64?, at ticks: Int64 = 0, series: String? = nil) -> MergedItem {
        var item = BaseItem(id: "m1", name: "The Long Voyage", serverID: "s1", type: type)
        (item.runTimeTicks, item.seriesID, item.userData) = (runtime, series, UserData(playbackPositionTicks: ticks))
        return MergedItem(id: "m1", copies: [ItemCopy(serverID: "s1", item: item)])
    }

    @Test func itCountsFromWhereItStartsAtTheSpeedItPlays() {
        func end(_ runtime: Int64?, from ticks: Int64 = 0, speed: Double = 1) -> TimeInterval? {
            PlaybackClock.end(runtime: runtime, from: ticks, speed: speed, now: evening)?.timeIntervalSince(evening)
        }
        #expect(end(2 * hour) == 7_200 && end(2 * hour, from: hour / 2) == 5_400 && end(2 * hour, speed: 1.5) == 4_800)
        #expect(end(nil) == nil && end(0) == nil && end(2 * hour, from: 2 * hour) == nil && end(2 * hour, from: 3 * hour) == nil)
    }

    /// The page's: from the title's place, at the speed kept for it, or for its show. A title whose length isn't known, or
    /// a show with nothing left to say, has none.
    @Test func thePageSaysItForWhatPlayStarts() throws {
        let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "ends-at-\(UUID())")))
        func text(_ after: TimeInterval) -> String { PlaybackClock.endsAt(evening + after) }
        #expect(text(7_200).hasPrefix("Ends at ") && text(7_200) != text(5_400))
        #expect(PageRules.endsAt(item(runtime: 2 * hour), now: evening, prefs: prefs) == text(7_200))
        #expect(PageRules.endsAt(item(runtime: 2 * hour, at: hour / 2), now: evening, prefs: prefs) == text(5_400))
        #expect(PageRules.endsAt(item(runtime: nil), now: evening, prefs: prefs) == nil)
        // An episode goes at its show's speed.
        prefs.setSpeed(1.5, for: SubtitleSync.key(serverID: "s1", seriesID: "show", itemID: "show"))
        #expect(PageRules.endsAt(item(.episode, runtime: 2 * hour, series: "show"), now: evening, prefs: prefs) == text(4_800))
        #expect(PageRules.endsAt(item(runtime: 2 * hour), now: evening, prefs: prefs) == text(7_200))
    }

    /// The extended cut picked under Copy ends later than the one the page has first, whether it is another file of that
    /// title or another server's. A file that doesn't say its length has its title's.
    @Test func theCutThatPlaysSaysWhenItEnds() throws {
        let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "ends-at-cut-\(UUID())")))
        var longer = BaseItem(id: "v1", name: "The Long Voyage", serverID: "s2", type: .movie)
        longer.runTimeTicks = 3 * hour
        let film = MergedItem(id: "m1", copies: item(runtime: 2 * hour).copies + [ItemCopy(serverID: "s2", item: longer)])
        func ends(_ server: String, _ id: String, file: Int64?) -> String? {
            let source = MediaSource(id: "file", container: "mkv", runTimeTicks: file)
            return PageRules.endsAt(film, playing: PlayableCopy(serverID: server, serverName: server, itemID: id, source: source), now: evening, prefs: prefs)
        }
        #expect(ends("s1", "m1", file: 5 * hour / 2) == PlaybackClock.endsAt(evening + 9_000))
        #expect(ends("s2", "v1", file: nil) == PlaybackClock.endsAt(evening + 10_800))
        #expect(ends("s1", "m1", file: nil) == PlaybackClock.endsAt(evening + 7_200))
    }

    /// So does the time left, on the bar under it and in what VoiceOver says of Play: a show's page has its episode's.
    @Test(arguments: [false, true]) func theCutThatPlaysSaysWhatIsLeft(ofShow: Bool) {
        let begun = item(ofShow ? .episode : .movie, runtime: 2 * hour, at: hour, series: ofShow ? "show" : nil)
        let longer = PlayableCopy(serverID: "s1", serverName: "Bristol", itemID: "m1", source: MediaSource(id: "file", container: "mkv", runTimeTicks: 5 * hour / 2))
        let show = MergedItem(serverID: "s1", item: BaseItem(id: "show", name: "Harbour Lights", serverID: "s1", type: .series))
        let page = PagePresentation(merged: ofShow ? show : begun, copies: [], episodes: ofShow ? [begun] : [])
        #expect(page.mainAccessibilityLabel.hasSuffix(", 1 hr left") && page.watchBar?.fraction == 0.5)
        let its = page.playing(longer)
        #expect(its.mainAccessibilityLabel.hasSuffix(", 1 hr 30 min left") && its.watchTrailing == "1 hr 30 min left")
        #expect(its.watchBar?.fraction == 0.4 && its.watchBar?.label == page.watchBar?.label)
        #expect(its.playing(nil).watchBar == page.watchBar)
    }

    /// The line above it: who a music video is by comes first, and only there.
    @Test func aMusicVideosArtistLeadsItsLine() {
        var clip = BaseItem(id: "v1", name: "Harbour Song", serverID: "s1", type: .musicVideo)
        (clip.artists, clip.genres, clip.productionYear, clip.runTimeTicks) = (["Cardiff", "Leeds"], ["Folk"], 2021, hour / 15)
        #expect(PageMetadata(item: clip).line.text == "Cardiff and Leeds, Folk, 2021, 4 min")
        clip.artists = nil
        #expect(PageMetadata(item: clip).line.text == "Folk, 2021, 4 min")
    }
}
