import KinofinKit
import Testing

@testable import KinofinModels

@Suite struct PosterLookTests {
    private let sizes = [124.0, 148, 172]

    @Test func mediumKeepsTheRowsAsTheyWereAndEachStepShows() {
        #expect(PosterLook.rowScale(Preferences.Default.posterSize) == 1)
        #expect(sizes.map(PosterLook.rowScale) == [0.8, 1, 1.25])
        // The largest text at Large: a 140 pt poster grown by 320/220 is still whole on a 375 pt iPhone.
        #expect(140 * (320.0 / 220) * PosterLook.rowScale(172) < 375 - 2 * 16)
    }

    @Test func withoutTitlesRowsSitAsCloseAsColumns() {
        #expect(PosterLook.rowSpacing(titles: true) == 20)
        #expect(PosterLook.rowSpacing(titles: false) == 8)
    }

    @Test func aWatchedPosterDimsOnceAndAStillDoesNot() {
        #expect(PosterLook.watchedDim() == 0.45)
        #expect(PosterLook.watchedDim(still: true) == 0)
        #expect(PosterLook.watchedDim(unavailable: true) == 0)
    }

    @Test func thePreviewHasTheColumnsOfTheLibraryBehindIt() {
        #expect(sizes.map { PosterLook.previewColumns($0, width: 338) } == [4, 3, 2])
        #expect(sizes.map { PosterLook.previewColumns($0, width: 754) } == [6, 5, 4])
        // A 13-inch iPad: more columns, not posters too tall for the preview.
        #expect(sizes.map { PosterLook.previewColumns($0, width: 950) } == [7, 6, 5])
    }
}
