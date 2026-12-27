import Foundation
import KinofinKit
import KinofinTestSupport
import Synchronization
import Testing

/// Builds `.sup` bytes from segments, so the tests know every byte.
private enum Sup {
    static func be16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    static func be32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    static func segment(_ type: UInt8, seconds: Double, _ payload: [UInt8]) -> [UInt8] {
        [0x50, 0x47] + be32(Int(seconds * 90_000)) + be32(0) + [type] + be16(payload.count) + payload
    }
    /// A presentation: 1920×1080, with one object at (x, y), or none (which clears the screen).
    static func pcs(at seconds: Double, object: (x: Int, y: Int)?) -> [UInt8] {
        var payload = be16(1920) + be16(1080) + [0x10] + be16(1) + [0x80, 0x00, 0x00]
        if let object { payload += [0x01] + be16(0) + [0x00, 0x00] + be16(object.x) + be16(object.y) } else { payload += [0x00] }
        return segment(0x16, seconds: seconds, payload)
    }
    static func wds(at seconds: Double) -> [UInt8] {
        segment(0x17, seconds: seconds, [0x01, 0x00] + be16(100) + be16(900) + be16(4) + be16(2))
    }
    /// Entry 1 white, entry 2 black, both opaque (BT.709 limited range).
    static func pds(at seconds: Double) -> [UInt8] {
        segment(0x14, seconds: seconds, [0x00, 0x00, 1, 235, 128, 128, 255, 2, 16, 128, 128, 255])
    }
    static func ods(at seconds: Double, width: Int, height: Int, rle: [UInt8]) -> [UInt8] {
        let length = 4 + rle.count
        let payload = be16(0) + [0x00, 0xC0] + [UInt8(length >> 16), UInt8(length >> 8 & 0xFF), UInt8(length & 0xFF)]
            + be16(width) + be16(height) + rle
        return segment(0x15, seconds: seconds, payload)
    }
    static func end(at seconds: Double) -> [UInt8] { segment(0x80, seconds: seconds, []) }

    /// One 4×2 image shown at 1 s (row one: white, black, white, white; row two clear), cleared at 3 s.
    static var tiny: Data {
        let rle: [UInt8] = [1, 2, 0x00, 0x82, 0x01, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00]
        return Data(
            pcs(at: 1, object: (100, 900)) + wds(at: 1) + pds(at: 1) + ods(at: 1, width: 4, height: 2, rle: rle) + end(at: 1)
                + pcs(at: 3, object: nil) + wds(at: 3) + end(at: 3))
    }
}

private func pixel(_ image: PGSImage, _ x: Int, _ y: Int) -> [UInt8] {
    let at = (y * image.width + x) * 4
    return Array(image.rgba[at..<at + 4])
}

@Test func parsesOneSet() throws {
    let sets = try PGS.parse(Sup.tiny)
    #expect(sets.count == 1)
    let set = try #require(sets.first)
    #expect(set.start == 1 && set.end == 3)
    #expect(set.screenWidth == 1920 && set.screenHeight == 1080)
    let image = try #require(set.images.first)
    #expect((image.x, image.y, image.width, image.height) == (100, 900, 4, 2))
    #expect(pixel(image, 0, 0) == [255, 255, 255, 255])
    #expect(pixel(image, 1, 0) == [0, 0, 0, 255])
    #expect(pixel(image, 3, 0) == [255, 255, 255, 255])
    #expect(pixel(image, 0, 1)[3] == 0)
}

/// A set with no objects only ends the one before; the last set, never cleared, has no end.
@Test func emptySetEndsPrevious() throws {
    let open = Data(
        Sup.pcs(at: 2, object: (0, 0)) + Sup.pds(at: 2) + Sup.ods(at: 2, width: 1, height: 1, rle: [1, 0x00, 0x00])
            + Sup.end(at: 2))
    let sets = try PGS.parse(open)
    #expect(sets.count == 1 && sets[0].start == 2 && sets[0].end == nil)
}

/// The four run-length codes: one pixel, a short and a long run of colour 0, and a long run of a colour.
@Test func rleRuns() {
    let line: [UInt8] = [5] + [0x00, 0x03] + [0x00, 0x41, 0x00] + [0x00, 0xC0, 0x04, 0x07] + [0x00, 0x00]
    let pixels = PGS.decodeRLE(line, width: 264, height: 1)
    #expect(pixels.count == 264)
    #expect(pixels[0] == 5)
    #expect(pixels[1...259].allSatisfy { $0 == 0 })
    #expect(pixels[260...263].allSatisfy { $0 == 7 })
}

@Test func badMagicThrows() {
    #expect(throws: PGS.ParseError.self) { try PGS.parse(Data([0x00, 0x01, 0x02])) }
    #expect(throws: PGS.ParseError.self) { try PGS.parse(Data([0x50, 0x47, 0x00])) }
}

/// The track comes from the server as it is in the file, a `.sup` stream.
@Test func fetchesSupStream() async throws {
    let transport = FakeTransport { request in
        request.url?.path == "/Videos/i1/m1/Subtitles/3/Stream.sup" ? (200, Sup.tiny) : (404, Data())
    }
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: transport)
    let sets = try await client.pgsSubtitles(itemID: "i1", sourceID: "m1", index: 3)
    #expect(sets.count == 1 && sets[0].start == 1)
}

/// The server is told this Mac draws PGS itself, so it never re-encodes the video to burn them in.
@Test func profileTakesPGSAsIs() throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let json = String(decoding: try encoder.encode(DeviceProfile.standard(av1: false)), as: UTF8.self)
    #expect(json.contains(#"{"Format":"pgssub","Method":"External"}"#))
    #expect(json.contains(#"{"Format":"dvdsub","Method":"Encode"}"#))
}

/// A bitmap bigger than its frame (or than 4096 on a side) is corrupt or hostile: skipped, never allocated.
@Test func oversizedObjectSkipped() throws {
    let huge = Data(
        Sup.pcs(at: 1, object: (0, 0)) + Sup.pds(at: 1) + Sup.ods(at: 1, width: 65535, height: 65535, rle: [1, 0x00, 0x00])
            + Sup.end(at: 1))
    #expect(try PGS.parse(huge).isEmpty)
    let wide = Data(
        Sup.pcs(at: 1, object: (0, 0)) + Sup.pds(at: 1) + Sup.ods(at: 1, width: 2000, height: 10, rle: [1, 0x00, 0x00])
            + Sup.end(at: 1))
    #expect(try PGS.parse(wide).isEmpty)
}

/// A film's subtitles stay run-length coded until shown: decoded up front, 1,500 lines ran to gigabytes.
@Test func subtitlesStayCodedUntilShown() throws {
    // 1000×120, every line one run of white: about 720 bytes coded, 480,000 decoded.
    let line: [UInt8] = [0x00, 0xC0 | UInt8(1000 >> 8), UInt8(1000 & 0xFF), 0x01, 0x00, 0x00]
    let rle = Array([[UInt8]](repeating: line, count: 120).joined())
    let data = Data(
        Sup.pcs(at: 1, object: (460, 900)) + Sup.wds(at: 1) + Sup.pds(at: 1) + Sup.ods(at: 1, width: 1000, height: 120, rle: rle)
            + Sup.end(at: 1))
    let image = try #require(try PGS.parse(data).first?.images.first)
    #expect(image.storedBytes < 10_000)
    #expect(pixel(image, 999, 119) == [255, 255, 255, 255])
}

/// Jellyfin extracts the track with ffmpeg before sending a byte, which can take minutes: this one request may wait.
@Test func supFetchWaitsForExtraction() async throws {
    let transport = FakeTransport { _ in (200, Sup.tiny) }
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: transport)
    _ = try await client.pgsSubtitles(itemID: "i1", sourceID: "m1", index: 3)
    #expect(transport.requests.first?.timeoutInterval == 300)
}

/// Taking a track out of a film can last longer than a proxy waits for the server: it is asked again until it has it,
/// but not for ever. One it can't take out isn't. A text track and a picture track alike.
@Test(
    arguments: [
        ([504, 524, 200], 3, true), ([500, 200], 1, false), ([404, 200], 1, false),
        (Array(repeating: 504, count: 12), 9, false),
    ] as [([Int], Int, Bool)], [false, true])
func aSubtitleIsAskedForUntilTheServerHasIt(server: ([Int], Int, Bool), picture: Bool) async {
    let (answers, asked, has) = server
    let turns = Mutex(answers)
    let client = JellyfinClient(baseURL: URL(string: "https://jellyfin.example.com")!,
        identity: ClientIdentity(deviceID: "d", deviceName: "Test"), token: "secret",
        transport: FakeTransport { _ in (turns.withLock { $0.removeFirst() }, Sup.tiny) })
    let had =
        if picture {
            (try? await client.pgsSubtitles(itemID: "i1", sourceID: "m1", index: 2, pause: .zero))?.count == 1
        } else {
            await client.hasSubtitle(itemID: "i1", sourceID: "m1", index: 2, pause: .zero)
        }
    #expect(had == has)
    #expect(answers.count - turns.withLock { $0.count } == asked)
}
