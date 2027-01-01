import CoreMedia
import KinofinModels
import Testing

@Suite struct PictureInPicturePlaybackTests {
    @Test func usesTheTitleTimeline() {
        let range = PictureInPicturePlayback.timeRange(duration: 123.25)
        #expect(range.start == .zero && range.duration.seconds == 123.25)
        #expect(!PictureInPicturePlayback.timeRange(duration: .infinity).isValid)
        #expect(!PictureInPicturePlayback.timeRange(duration: 0).isValid)
        #expect(PictureInPicturePlayback.mediaTime(-5, duration: 123.25) == .zero)
        #expect(PictureInPicturePlayback.mediaTime(130, duration: 123.25) == range.end)
        #expect(PictureInPicturePlayback.mediaTime(.nan, duration: 100) == nil)
    }

    @Test func noEnd() {
        let range = PictureInPicturePlayback.timeRange(duration: 0, live: true)
        #expect(range.start == .negativeInfinity && range.duration == .positiveInfinity)
    }

    @Test func preservesAspectAndCapsBothAxes() throws {
        let landscape = try #require(PictureInPicturePlayback.frameSize(width: 3840, height: 2160))
        let portrait = try #require(PictureInPicturePlayback.frameSize(width: 1080, height: 1920))
        let small = try #require(PictureInPicturePlayback.frameSize(width: 320, height: 240))
        #expect(landscape.width == 960 && landscape.height == 540)
        #expect(portrait.width == 540 && portrait.height == 960)
        #expect(small.width == 320 && small.height == 240)
        #expect(PictureInPicturePlayback.frameSize(width: 0, height: 1080) == nil)
    }

    @Test func fastPlaybackDoesNotIncreasePiPFrameRate() {
        var cadence = PictureInPicturePlayback.Cadence(sourceFPS: 24)
        let displayed = (0..<48).filter { cadence.accept(at: 10 + Double($0) / 48) }
        #expect(displayed == Array(stride(from: 0, to: 48, by: 2)))
        let resumesAfterGap = cadence.accept(at: 13)
        let dropsEarlyFrame = !cadence.accept(at: 13.01)
        #expect(resumesAfterGap && dropsEarlyFrame)
    }

    @Test(arguments: [23.976, 29.97, 59.94]) func framesALittleOffTheBeatAllShow(fps: Double) {
        var cadence = PictureInPicturePlayback.Cadence(sourceFPS: fps)
        let off = [0.004, 0, -0.001, 0.003, 0, 0.002, -0.001]
        let displayed = (0..<240).filter { cadence.accept(at: 10 + Double($0) / fps + off[$0 % off.count]) }
        #expect(displayed.count == 240)
    }
}
