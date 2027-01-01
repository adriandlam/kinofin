import KinofinKit
import KinofinModels
import Testing

private let second: Int64 = 10_000_000
private func item(_ type: String) -> BaseItem {
    var item = BaseItem(id: "item", name: "Title", serverID: "server", type: ItemKind(rawValue: type))
    item.imageTags = ["Primary": "still"]
    item.backdropImageTags = ["backdrop"]
    item.parentBackdropItemID = "show"
    item.parentBackdropImageTags = ["show-backdrop"]
    return item
}

@Suite struct NowPlayingExtrasTests {
    @Test func filmsUseTheirBackdropAndEpisodesUseTheirStill() {
        let film = NowPlayingExtras.picture(for: item("Movie"), hideSpoilers: true)
        #expect(film?.itemID == "item" && film?.kind == .backdrop && film?.tag == "backdrop")
        let episode = NowPlayingExtras.picture(for: item("Episode"), hideSpoilers: false)
        #expect(episode?.itemID == "item" && episode?.kind == .primary && episode?.tag == "still")
    }

    @Test func hideSpoilersUsesOnlyTheShowsBackdropAndNeverFallsBackToTheStill() {
        var episode = item("Episode")
        let hidden = NowPlayingExtras.picture(for: episode, hideSpoilers: true)
        #expect(hidden?.itemID == "show" && hidden?.kind == .backdrop && hidden?.tag == "show-backdrop")
        episode.parentBackdropImageTags = nil
        #expect(NowPlayingExtras.picture(for: episode, hideSpoilers: true) == nil)
    }

    @Test func aChannelsPictureIsItsLogo() {
        let logo = NowPlayingExtras.picture(for: item("TvChannel"), hideSpoilers: true)
        #expect(logo?.itemID == "item" && logo?.kind == .primary && logo?.tag == "still")
    }

    @Test func titlesWithNoPicturesKeepThePlaceholder() {
        #expect(NowPlayingExtras.picture(for: BaseItem(id: "film", name: "Film", serverID: "s", type: "Movie"), hideSpoilers: false) == nil)
        #expect(NowPlayingExtras.picture(for: nil, hideSpoilers: false) == nil)
    }

    @Test func eachSupportedSegmentHasAPillOnlyInsideItsHalfOpenInterval() {
        for (kind, expected) in [(MediaSegment.Kind.intro, NowPlayingPill.intro(endTicks: 20 * second)),
                                 (.recap, .recap(endTicks: 20 * second)), (.outro, .nextEpisode)] {
            let segments = [MediaSegment(kind: kind, start: 10, end: 20)]
            for position in [9, 20, 21] {
                #expect(NowPlayingExtras.pill(item: item("Episode"), position: Int64(position) * second, segments: segments, controls: [.seek, .nextTrack]) == nil)
            }
            for position in [10, 15, 19] {
                #expect(NowPlayingExtras.pill(item: item("Episode"), position: Int64(position) * second, segments: segments, controls: [.seek, .nextTrack]) == expected)
            }
        }
    }

    @Test func overlappingSegmentsOfferTheOneThatEndsFirst() {
        let segments = [MediaSegment(kind: .intro, start: 0, end: 50), MediaSegment(kind: .recap, start: 10, end: 30)]
        #expect(NowPlayingExtras.pill(item: item("Episode"), position: 15 * second, segments: segments, controls: [.seek]) == .recap(endTicks: 30 * second))
    }

    @Test func outroRequiresAnEpisodeAndNextTrackAndSkipRequiresSeek() {
        let outro = [MediaSegment(kind: .outro, start: 10, end: 20)]
        #expect(NowPlayingExtras.pill(item: item("Movie"), position: 15 * second, segments: outro, controls: [.nextTrack]) == nil)
        #expect(NowPlayingExtras.pill(item: item("Episode"), position: 15 * second, segments: outro, controls: [.seek]) == nil)
        #expect(NowPlayingExtras.pill(item: item("Episode"), position: 15 * second, segments: [.init(kind: .intro, start: 10, end: 20)], controls: []) == nil)
    }

    @Test func failedSegmentsUnknownTitlesAndMovesNeverOfferAPill() {
        let segments = [MediaSegment(kind: .intro, start: 0, end: 20)]
        #expect(NowPlayingExtras.pill(item: item("Episode"), position: 10 * second, segments: nil, controls: [.seek]) == nil)
        #expect(NowPlayingExtras.pill(item: nil, position: 10 * second, segments: segments, controls: [.seek]) == nil)
        #expect(NowPlayingExtras.pill(item: item("Episode"), position: 10 * second, segments: segments, controls: [.seek], isMoving: true) == nil)
        #expect(NowPlayingPill.intro(endTicks: 20 * second).command == .seek(ticks: 20 * second))
        #expect(NowPlayingPill.recap(endTicks: 20 * second).title == "Skip Recap")
        #expect(NowPlayingPill.intro(endTicks: 20 * second).title == "Skip Intro")
        #expect(NowPlayingPill.nextEpisode.title == "Next Episode" && NowPlayingPill.nextEpisode.command == .nextTrack)
    }
}

@Suite struct ScrubChapterTests {
    private let chapters = [Chapter(startPositionTicks: 0), Chapter(startPositionTicks: 20 * second), Chapter(startPositionTicks: 40 * second)]

    @Test func noChaptersOrOnlyAStartAtZeroHaveNoTicksOrCrossings() {
        for chapters in [[], [Chapter(startPositionTicks: 0)]] {
            #expect(NowPlayingExtras.chapterPositions(chapters, duration: 100 * second, width: 100, thumb: 0).isEmpty)
            #expect(!NowPlayingExtras.crossesChapter(from: 0, to: 50 * second, chapters: chapters, duration: 100 * second))
        }
    }

    @Test func ticksUseTheTrackWidthAndStayOutFromUnderTheThumb() {
        #expect(NowPlayingExtras.chapterPositions(chapters, duration: 100 * second, width: 100, thumb: 0) == [20, 40])
        #expect(NowPlayingExtras.chapterPositions(chapters, duration: 100 * second, width: 100, thumb: 20 * second) == [40])
        // The knob is 16 pt: a mark 8 pt from its middle would stick out of its edge.
        #expect(NowPlayingExtras.chapterPositions(chapters, duration: 100 * second, width: 100, thumb: 28 * second) == [40])
        #expect(NowPlayingExtras.chapterPositions(chapters, duration: nil, width: 100, thumb: 0).isEmpty)
    }

    @Test func crossingForwardOrBackFiresAndJumpingTwoStartsStillReturnsOneFeedback() {
        #expect(NowPlayingExtras.crossesChapter(from: 10 * second, to: 25 * second, chapters: chapters, duration: 100 * second))
        #expect(NowPlayingExtras.crossesChapter(from: 25 * second, to: 10 * second, chapters: chapters, duration: 100 * second))
        #expect(NowPlayingExtras.crossesChapter(from: 10 * second, to: 50 * second, chapters: chapters, duration: 100 * second))
        #expect(!NowPlayingExtras.crossesChapter(from: 21 * second, to: 39 * second, chapters: chapters, duration: 100 * second))
        #expect(!NowPlayingExtras.crossesChapter(from: 20 * second, to: 20 * second, chapters: chapters, duration: 100 * second))
    }
}
