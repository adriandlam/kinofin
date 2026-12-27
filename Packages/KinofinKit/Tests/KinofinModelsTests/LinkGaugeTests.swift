import Foundation
import KinofinKit
import Testing

@testable import KinofinModels

private let mbps = 1_000_000

@Suite struct LinkGaugeTests {
    /// One burst tick (the server filling the cache at the opening) doesn't move the median; a minute of ticks is kept.
    @Test func thePaceIsTheMedianOfTheLastMinute() {
        var gauge = LinkGauge()
        #expect(gauge.median == nil)
        gauge.add(40 * mbps)
        #expect(gauge.median == 40 * mbps)
        for _ in 0..<3 { gauge.add(8 * mbps) }
        #expect(gauge.median == 8 * mbps, "three steady ticks outvote the burst")
        gauge.add(0)
        #expect(gauge.samples.count == 4, "nothing moved is no sample")
        gauge.add(10 * mbps)
        gauge.add(6 * mbps)
        #expect(gauge.samples.count == LinkGauge.window)
        #expect(gauge.median == 8 * mbps)
        gauge.add(6 * mbps)
        #expect(gauge.samples.first == 8 * mbps && gauge.median == 8 * mbps, "the burst has aged out")
    }

    /// An opening's pace is five seconds of arriving without a gap. A server slow to start (its playlist, then nothing for
    /// 20 s), or one that converts a piece at a time, says nothing of the link.
    @Test func anOpeningsPaceCountsOnlyWhatArrivesWithoutAGap() {
        func pace(_ brought: [Int64]) -> Int? {
            var (opening, total, pace) = (OpeningPace(), Int64(0), Int?.none)
            for (second, bytes) in brought.enumerated() {
                total += bytes
                pace = opening.pace(total: total, now: .seconds(second))
            }
            return pace
        }
        // The first second, partly silent, is left out.
        #expect(pace([0, 90_000] + Array(repeating: 375_000, count: 5)) == 3 * mbps)
        #expect(pace([0, 90_000] + Array(repeating: 375_000, count: 4)) == nil, "too short to tell")
        #expect(pace([0, 900] + Array(repeating: 0, count: 20) + [2_000_000, 2_500_000]) == nil)
        #expect(pace(Array(repeating: [1_500_000, 0], count: 20).flatMap { $0 }) == nil)
        #expect(pace([0, 90_000] + Array(repeating: 375_000, count: 3) + [0, 0, 90_000, 375_000, 375_000]) == 3 * mbps, "a gap between")
    }

    /// Before a tick has been sampled, the engine's own figure, then the server's remembered rate; after, the stream's.
    @Test func theStreamOutranksTheEngineAndTheMemory() {
        var gauge = LinkGauge()
        #expect(gauge.estimate(engine: nil, remembered: nil) == nil)
        #expect(gauge.estimate(engine: nil, remembered: 5 * mbps) == 5 * mbps)
        #expect(gauge.estimate(engine: 30 * mbps, remembered: 5 * mbps) == 30 * mbps)
        gauge.add(8 * mbps)
        #expect(gauge.estimate(engine: 30 * mbps, remembered: 5 * mbps) == 8 * mbps)
    }

    /// A minute at 200 Mbit/s, then a link of 5: the stalling stream adds no tick, so the engine's figure says so.
    @Test func aSlowedLinkOutranksTheFastMinuteBeforeIt() {
        var gauge = LinkGauge()
        for _ in 0..<LinkGauge.window { gauge.add(200 * mbps) }
        let fit = gauge.stepDown(
            starvedWaits: 2, longWait: false, manual: false, downloaded: false, current: 40 * mbps, engine: 5 * mbps,
            remembered: 150 * mbps)
        #expect(fit == 4 * mbps)
    }

    /// A 60 Mbit/s original on a link delivering 8: two starved waits step straight to what fits (6 Mbps), where the
    /// engine's burst-inflated 30 Mbit/s would have stepped to 20 and stalled again. One wait alone, a manual choice
    /// or a downloaded file never step down.
    @Test func stallsStepDownToWhatTheLinkDelivered() {
        var gauge = LinkGauge()
        gauge.add(40 * mbps)
        for _ in 0..<4 { gauge.add(8 * mbps) }
        func fit(
            _ gauge: LinkGauge, waits: Int = 2, long: Bool = false, manual: Bool = false, downloaded: Bool = false,
            engine: Int? = nil, remembered: Int? = nil
        ) -> Int? {
            gauge.stepDown(
                starvedWaits: waits, longWait: long, manual: manual, downloaded: downloaded, current: 60 * mbps,
                engine: engine, remembered: remembered)
        }
        #expect(fit(gauge, engine: 30 * mbps) == 6 * mbps)
        #expect(fit(LinkGauge(), engine: 30 * mbps) == 20 * mbps)
        #expect(fit(LinkGauge(), waits: 0, long: true, remembered: 11 * mbps) == 8 * mbps)
        #expect(fit(gauge, waits: 1) == nil)
        #expect(fit(gauge, long: true, manual: true) == nil)
        #expect(fit(gauge, long: true, downloaded: true) == nil)
    }
}
