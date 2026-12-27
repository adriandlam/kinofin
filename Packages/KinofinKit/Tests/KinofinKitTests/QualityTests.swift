import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit

/// Quality as Settings stores it: never set is Original, and so is the Auto saved before it went (-1); anything else
/// is a limit.
@Test func qualityIsOriginalUntilSaidOtherwise() throws {
    let defaults = try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)"))
    let prefs = Preferences(defaults: defaults)
    #expect(prefs.quality == .original)
    defaults.set(-1, forKey: Preferences.Key.maxBitrate.rawValue)
    #expect(prefs.quality == .original)
    defaults.set(8_000_000, forKey: Preferences.Key.maxBitrate.rawValue)
    #expect(prefs.quality == .limit(8_000_000))
    #expect([Quality.original, .limit(8_000_000)].map(\.stored) == [0, 8_000_000])
}

/// After stalls the next stream is a step under the one that stalled, and under what the link was seen to carry.
@Test func afterStallsTheNextStepIsLower() {
    let mbps = 1_000_000
    #expect(LinkSpeed.lower(than: 70 * mbps, observed: nil) == 60 * mbps)
    #expect(LinkSpeed.lower(than: 20 * mbps, observed: nil) == 15 * mbps)
    #expect(LinkSpeed.lower(than: 70 * mbps, observed: 11 * mbps) == 8 * mbps)
    // What the link was seen to carry is above what plays: still a step down, never up.
    #expect(LinkSpeed.lower(than: 8 * mbps, observed: 50 * mbps) == 6 * mbps)
    #expect(LinkSpeed.lower(than: mbps, observed: nil) == nil)
}

/// One offer never goes under a watchable 1080p: a link seen at 2.4 Mbit/s offered 1 Mbps (owner, 2026-12-06).
/// Already at that floor, the link decides.
@Test func offersStayWatchable() {
    let mbps = 1_000_000
    #expect(LinkSpeed.lower(than: 11 * mbps, observed: 2_408_134) == 4 * mbps)
    // Budget 8 is a fit, not a step past.
    #expect(LinkSpeed.lower(than: 11 * mbps, observed: 10 * mbps) == 8 * mbps)
    #expect(LinkSpeed.lower(than: 4 * mbps, observed: 2 * mbps) == 1 * mbps)
}

/// What a server streams at is remembered from playback a quarter at a time, so one slow evening moves it and doesn't
/// replace it.
@Test func aRateIsRememberedAQuarterAtATime() {
    let mbps = 1_000_000
    #expect(LinkSpeed.remember(nil, 8 * mbps) == 8 * mbps)
    #expect(LinkSpeed.remember(8 * mbps, 4 * mbps) == 7 * mbps)
}

/// Each server keeps its own rate, between launches.
@Test func eachServerRemembersItsOwnRate() throws {
    let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)")))
    #expect(prefs.streamRate(for: "s1") == nil)
    prefs.rememberStreamRate(8_000_000, for: "s1")
    prefs.rememberStreamRate(4_000_000, for: "s1")
    #expect(prefs.streamRate(for: "s1") == 7_000_000 && prefs.streamRate(for: "s2") == nil)
}

/// A title is offered lighter at the start when the server is remembered to stream under seven tenths of what it
/// weighs: the most that fits, never under a watchable 1080p from above it.
@Test func aTitleTooHeavyForTheServerIsOfferedLighter() {
    let mbps = 1_000_000
    #expect(LinkSpeed.startOffer(bitrate: 11 * mbps, rate: 3_200_000) == 4 * mbps)
    #expect(LinkSpeed.startOffer(bitrate: 11 * mbps, rate: 7_600_000) == 6 * mbps)
    #expect(LinkSpeed.startOffer(bitrate: 11 * mbps, rate: 8 * mbps) == nil)
    #expect(LinkSpeed.startOffer(bitrate: 11 * mbps, rate: 50 * mbps) == nil)
}

/// "3.2 Mbps" under 10, whole numbers over, in the quality menus' unit.
@Test func ratesReadPlainly() {
    #expect(LinkSpeed.text(3_240_000) == "3.2 Mbps")
    #expect(LinkSpeed.text(23_400_000) == "23 Mbps")
}

/// An offer closed for a show stays closed, the newest 200 kept.
@Test func closedStartOffersAreKeptNewestFirst() throws {
    let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)")))
    #expect(!prefs.declinedStartOffer("s1/t1"))
    for i in 0...200 { prefs.declineStartOffer("s1/t\(i)") }
    #expect(!prefs.declinedStartOffer("s1/t0") && prefs.declinedStartOffer("s1/t1") && prefs.declinedStartOffer("s1/t200"))
}
