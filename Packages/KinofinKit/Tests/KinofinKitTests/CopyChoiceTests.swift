import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit

private func copy(_ server: String, width: Int, height: Int, range: String = "SDR", bitrate: Int? = nil) -> PlayableCopy {
    let video = MediaStream(
        type: "Video", index: 0, videoRange: range == "SDR" ? "SDR" : "HDR", videoRangeType: range, width: width,
        height: height)
    return PlayableCopy(
        serverID: server, serverName: server, itemID: "i-\(server)",
        source: MediaSource(id: "ms-\(server)", container: "mkv", mediaStreams: [video], bitrate: bitrate))
}

@Test func qualityLabels() {
    #expect(copy("a", width: 3840, height: 2160, range: "DOVIWithHDR10").quality == "4K HDR")
    #expect(copy("a", width: 3840, height: 1600).quality == "4K")
    #expect(copy("a", width: 1920, height: 1080).quality == "1080p")
    #expect(copy("a", width: 1920, height: 800).quality == "1080p")
    #expect(copy("a", width: 1280, height: 720).quality == "720p")
    #expect(copy("a", width: 720, height: 480).quality == "SD")
    #expect(PlayableCopy(serverID: "a", serverName: "a", itemID: "i", source: MediaSource(id: nil, container: nil)).quality == "SD")
}

private let uhd = copy("edinburgh", width: 3840, height: 2160, range: "DOVIWithHDR10")
private let hd = copy("home", width: 1920, height: 1080)

@Test func prefersHDROnHDRDisplay() {
    let display = DisplayCapabilities(supportsHDR: true, maxHeight: 1964)
    #expect(CopyChoice.defaultCopy([hd, uhd], display: display, unreachable: []) == uhd)
}

@Test func prefers1080pOnSDR() {
    let display = DisplayCapabilities(supportsHDR: false, maxHeight: 1080)
    #expect(CopyChoice.defaultCopy([uhd, hd], display: display, unreachable: []) == hd)
}

@Test func skipsUnreachable() {
    let display = DisplayCapabilities(supportsHDR: true, maxHeight: 2160)
    #expect(CopyChoice.defaultCopy([uhd, hd], display: display, unreachable: ["edinburgh"]) == hd)
    #expect(CopyChoice.defaultCopy([uhd], display: display, unreachable: ["edinburgh"]) == nil)
}

@Suite struct AutomaticCopyChoiceTests {
    private let display = DisplayCapabilities(supportsHDR: true, maxHeight: 2160)
    private let home4K = copy("home", width: 3840, height: 2160, bitrate: 24_000_000)
    private let away1080p = copy("away", width: 1920, height: 1080, bitrate: 8_000_000)

    @Test func automaticPicksTheBestPictureThatFits() {
        #expect(pick(home: 30_000_000, away: 20_000_000) == home4K)
        #expect(pick(home: 3_000_000, away: 20_000_000) == away1080p)
        #expect(pick(home: 30_000_000, away: 20_000_000, unreachable: ["home"]) == away1080p)
    }

    @Test func automaticPicksTheMostHeadroomWhenNothingFits() {
        #expect(pick(home: 12_000_000, away: 6_000_000) == away1080p)
        #expect(pick(home: 12_000_000, away: 2_000_000) == home4K)
    }

    @Test func unmeasuredAndBestPictureUseTheOldRanking() {
        let copies = [away1080p, home4K]
        let legacy = CopyChoice.defaultCopy(copies, display: display, unreachable: []) { $0 == away1080p }
        #expect(legacy == home4K)
        #expect(CopyChoice.defaultCopy(copies, display: display, unreachable: [], mode: .automatic(speeds: [:])) { $0 == away1080p } == legacy)
        #expect(CopyChoice.defaultCopy(copies, display: display, unreachable: [], mode: .bestPicture) { $0 == away1080p } == legacy)
    }

    @Test func unknownBitrateFitsAtTwentyMegabitsAndAnUnmeasuredCopyHasNoWarning() {
        #expect(CopyChoice.streamsSmoothly(uhd, speed: 20_000_000) == true)
        #expect(CopyChoice.streamsSmoothly(uhd, speed: 19_999_999) == false)
        #expect(CopyChoice.streamsSmoothly(uhd, speed: nil) == nil)
        #expect(CopyChoice.defaultCopy([uhd, away1080p], display: display, unreachable: [],
            mode: .automatic(speeds: ["edinburgh": 19_999_999, "away": 10_000_000])) == away1080p)
    }

    private func pick(home: Int, away: Int, unreachable: Set<String> = []) -> PlayableCopy? {
        CopyChoice.defaultCopy([away1080p, home4K], display: display, unreachable: unreachable,
            mode: .automatic(speeds: ["home": home, "away": away]))
    }
}

/// A server's item ID is one path segment in every request, as in image paths.
@Test func itemIDEscapedInPath() async throws {
    let transport = FakeTransport { _ in (200, Fixture.data("item-movie.json")) }
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: transport)
    _ = try await client.item(id: "../System?x=1")
    _ = try? await client.episodes(seriesID: "a/b")
    let paths = transport.requests.map { $0.url!.path(percentEncoded: true) }
    #expect(paths == ["/Items/%2E%2E%2FSystem%3Fx%3D1", "/Shows/a%2Fb/Episodes"])
    #expect(transport.requests[1].url?.query()?.contains("seasonId") == false)
}
