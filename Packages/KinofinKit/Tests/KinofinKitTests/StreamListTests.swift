import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit

/// A converted stream's list of segments, made from its beginning.
@Suite struct StreamListTests {
    /// As Jellyfin 12.4 writes it (`DynamicHlsPlaylistGenerator`), for segments this long, in ticks.
    private func list(_ lengths: [Int64], newline: String = "\n") -> Data {
        let query = "?DeviceId=D&MediaSourceId=m1&VideoCodec=h264&PlaySessionId=ps1&ApiKey=T1&TranscodeReasons=ContainerBitrateExceedsLimit"
        func part(_ number: Int, _ start: Int64, _ long: Int64) -> String {
            "hls1/main/\(number).mp4\(query)&runtimeTicks=\(start)&actualSegmentLengthTicks=\(long)"
        }
        var lines = [
            "#EXTM3U", "#EXT-X-PLAYLIST-TYPE:VOD", "#EXT-X-VERSION:7",
            "#EXT-X-TARGETDURATION:\(((lengths.max() ?? 0) + second - 1) / second)",
            "#EXT-X-MEDIA-SEQUENCE:0", "#EXT-X-MAP:URI=\"\(part(-1, 0, 0))\"",
        ]
        var start: Int64 = 0
        for (number, long) in lengths.enumerated() {
            lines += [String(format: "#EXTINF:%.6f, nodesc", Double(long) / 1e7), part(number, start, long)]
            start += long
        }
        return Data((lines + ["#EXT-X-ENDLIST", ""]).joined(separator: newline).utf8)
    }

    private let second: Int64 = 10_000_000

    @Test(arguments: ["\n", "\r\n"])
    func itsBeginningSaysAllOfIt(newline: String) {
        // Two hours and a bit, an exact number of segments, and a clip shorter than one.
        for (last, count) in [(second * 13 / 10, 2_400), (3 * second, 1_000), (second * 2, 0)] {
            let list = list(Array(repeating: 3 * second, count: count) + [last], newline: newline)
            let ticks = Int64(count) * 3 * second + last
            #expect(StreamList.whole(list.prefix(8_192), size: Int64(list.count), lasting: ticks) == list)
        }
    }

    /// Cut at the film's own whole frames, of another length than the film is said to have, or with no size: nothing is
    /// guessed.
    @Test func anyOtherIsReadToTheEnd() {
        let even = list(Array(repeating: 3 * second, count: 100)), ticks = 300 * second
        #expect(StreamList.whole(even.prefix(8_192), size: Int64(even.count), lasting: ticks) != nil)
        #expect(StreamList.whole(even.prefix(8_192), size: Int64(even.count) + 1, lasting: ticks) == nil)
        #expect(StreamList.whole(even.prefix(8_192), size: -1, lasting: ticks) == nil)
        #expect(StreamList.whole(even.prefix(8_192), size: Int64(even.count), lasting: ticks + 3 * second) == nil)
        #expect(StreamList.whole(even.prefix(8_192), size: Int64(even.count), lasting: 0) == nil)
        // One segment longer and one shorter, among the first and far behind them, where only the header tells.
        for place in [4, 50] {
            var lengths = Array(repeating: 3 * second, count: 100)
            lengths[place] += second / 10
            lengths[place + 1] -= second / 10
            let uneven = list(lengths)
            #expect(uneven.count == even.count)
            #expect(StreamList.whole(uneven.prefix(8_192), size: Int64(uneven.count), lasting: ticks) == nil)
        }
        #expect(StreamList.whole(Data("<html>".utf8), size: 6, lasting: ticks) == nil)
    }

    /// Asked for where the master playlist names it, and a player that has it from the app finds the server by it.
    @Test(arguments: ["\n", "\r\n"])
    func itsAddressesAreWhole(newline: String) async throws {
        let short = list([3 * second, 3 * second], newline: newline)
        let growing = Data(String(decoding: short, as: UTF8.self).replacing("#EXT-X-ENDLIST", with: "").utf8)
        let transport = FakeTransport { request in
            switch request.url?.lastPathComponent {
            case "master.m3u8":
                (200, Data("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nmain.m3u8?AudioCodec=copy&ApiKey=T1\n".utf8))
            case "live.m3u8": (200, Data("#EXTM3U\ngrowing.m3u8\n".utf8))
            case "main.m3u8": (200, short)
            case "growing.m3u8": (200, growing)
            default: (404, Data())
            }
        }
        let client = JellyfinClient(
            baseURL: URL(string: "https://bristol.example/jellyfin")!,
            identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T1", userID: "U1", transport: transport)
        let folder = "https://bristol.example/jellyfin/videos/i1/"
        let stream = try #require(URL(string: folder + "master.m3u8?AudioCodec=eac3,aac&ApiKey=T1"))
        let made = try await client.segments(of: stream, lasting: 6 * second)
        let lines = String(decoding: made, as: UTF8.self).split(separator: "\n")
        #expect(transport.requests.last?.url?.absoluteString == folder + "main.m3u8?AudioCodec=copy&ApiKey=T1")
        #expect(lines.filter { $0.contains("hls1/") }.count == 3 && lines.last == "#EXT-X-ENDLIST")
        #expect(lines.filter { $0.hasPrefix(folder + "hls1/main/") }.count == 2)
        #expect(!lines.contains { $0.contains("\r") })
        #expect(lines.contains { $0.hasPrefix("#EXT-X-MAP:URI=\"\(folder)hls1/main/-1.mp4?") })
        // One that still grows, one that isn't there, and an answer that names none.
        for other in ["live.m3u8", "gone.m3u8", "main.m3u8"] {
            let stream = try #require(URL(string: folder + other))
            await #expect(throws: JellyfinError.self) { try await client.segments(of: stream, lasting: 6 * second) }
        }
    }

    @Test(arguments: ["\n", "\r\n"])
    func aPlaceHasItsSegment(newline: String) throws {
        // Cut at the film's own whole frames.
        let list = list([4 * second, 2 * second, 3 * second], newline: newline)
        func number(_ seconds: Double, in list: Data) -> String? {
            StreamList.segment(at: seconds, in: list)?
                .firstMatch(of: /main\/(\d+)\.mp4\?.*Ticks=\d+$/)
                .map { String($0.1) }
        }
        #expect([0, 3.9, 4, 5.9, 6, 8.9].map { number($0, in: list) } == ["0", "0", "1", "1", "2", "2"])
        #expect(number(9, in: list) == nil)
        // Of a list still coming only whole lines count.
        let end = try #require(list.range(of: Data("main/1.mp4".utf8))).upperBound
        #expect(number(3, in: list[..<end]) == "0" && number(5, in: list[..<end]) == nil)
    }

    /// The film's start in the app's own folder, its place asked for first. When that isn't to be had the list is left,
    /// but not from a server that says it can't make it.
    @Test(arguments: [200, 404, 500]) func whatAPlayerOpensIsHere(status: Int) async throws {
        let short = list([3 * second, 3 * second, second])
        let transport = FakeTransport { request in
            switch request.url?.lastPathComponent {
            case "master.m3u8": (200, Data("#EXTM3U\nmain.m3u8?ApiKey=T1\n".utf8))
            case "main.m3u8": (200, short)
            case let name?: (status, Data(name.utf8))
            case nil: (404, Data())
            }
        }
        let client = JellyfinClient(
            baseURL: URL(string: "https://bristol.example")!,
            identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T1", userID: "U1", transport: transport)
        let stream = try #require(URL(string: "https://bristol.example/videos/i1/master.m3u8?ApiKey=T1"))
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        func lines(from seconds: Double) async throws -> [String] {
            let list = try await client.segments(of: stream, lasting: 7 * second, from: seconds, in: folder)
            return String(decoding: list, as: UTF8.self).split(separator: "\n").map(String.init)
        }
        let whole = try await String(decoding: client.segments(of: stream, lasting: 7 * second), as: UTF8.self)
            .split(separator: "\n").map(String.init)
        guard status == 200 else {
            if status == 500 {
                await #expect(throws: JellyfinError.server(status: 500)) { try await lines(from: 4) }
            } else {
                #expect(try await lines(from: 4) == whole)
            }
            return
        }
        let files = StreamList.Files(in: folder)
        var expected = whole
        let map = try #require(whole.firstIndex { $0.hasPrefix("#EXT-X-MAP:") })
        expected[map] = "#EXT-X-MAP:URI=\"\(files.start.absoluteString)\""
        func entry(_ file: URL) -> [String] { ["#EXTINF:0.001,", file.absoluteString] }
        // From the beginning: its first two segments. The entry behind them has its time from the first.
        var first = expected
        first[map + 1] = whole[map + 1].replacing("3.000000", with: "2.999000")
        first[map + 2] = files.there.absoluteString
        first[map + 4] = files.next.absoluteString
        first.insert(contentsOf: entry(files.empty), at: map + 5)
        #expect(try await lines(from: 0) == first)
        #expect(try Data(contentsOf: files.there) == Data("0.mp4".utf8))
        // From a place: two short entries in front as well.
        expected[map + 1] = whole[map + 1].replacing("3.000000", with: "2.997000")
        var there = expected
        there[map + 4] = files.there.absoluteString
        there[map + 6] = files.next.absoluteString
        there.insert(contentsOf: entry(files.empty), at: map + 7)
        there.insert(contentsOf: entry(files.first) + entry(files.first), at: map + 1)
        #expect(try await lines(from: 4) == there)
        #expect(try Data(contentsOf: files.there) == Data("1.mp4".utf8))
        #expect(try Data(contentsOf: files.start) == Data("-1.mp4".utf8))
        #expect(try Data(contentsOf: files.next) == Data("2.mp4".utf8))
        #expect(try Data(contentsOf: files.empty).isEmpty)
        let asked = transport.requests.suffix(3)
        #expect(asked.first?.url?.lastPathComponent == "1.mp4" && Set(asked.map(\.url?.lastPathComponent)).count == 3)
        #expect(asked.allSatisfy { $0.value(forHTTPHeaderField: "User-Agent") == KinofinInfo.agent })
        // In the last segment there is none after it.
        expected[map + 6] = files.there.absoluteString
        expected.insert(contentsOf: entry(files.empty), at: map + 7)
        expected.insert(contentsOf: entry(files.first) + entry(files.first), at: map + 1)
        #expect(try await lines(from: 6.5) == expected)
    }

    /// One whose disks were asleep takes longer over its first segment than an answer may.
    @Test(.timeLimit(.minutes(1))) func aServerMayBeSlowToConvert() async throws {
        let short = list([3 * second, 3 * second, second])
        let server = try await SecureStubServer.guarded {
            switch $0.path {
            case "/master.m3u8": .file(.init(Data("#EXTM3U\nmain.m3u8\n".utf8)))
            case "/main.m3u8": .file(.init(short))
            default: .file(.init(Data("segment".utf8), pace: 3))
            }
        }
        let client = JellyfinClient(
            baseURL: server.url, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
            transport: URLSessionTransport(timeout: 2))
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try await client.segments(
            of: server.url.appending(path: "master.m3u8"), lasting: 7 * second, from: 4, in: folder)
        #expect(try Data(contentsOf: StreamList.Files(in: folder).there) == Data("segment".utf8))
    }

    /// Each track's times count from its first, in every part of the segment, and an index with others of its own is gone.
    @Test func aSegmentCountsFromZero() {
        func box(_ kind: String, _ body: [UInt8]) -> [UInt8] {
            withUnsafeBytes(of: UInt32(body.count + 8).bigEndian, Array.init) + Array(kind.utf8) + body
        }
        func number(_ value: UInt64, _ bytes: Int) -> [UInt8] {
            withUnsafeBytes(of: value.bigEndian) { $0.suffix(bytes) }
        }
        func track(_ id: UInt64, at time: UInt64, _ bytes: Int) -> [UInt8] {
            let version: [UInt8] = [bytes == 8 ? 1 : 0, 0, 0, 0]
            let times = box("tfdt", version + number(time, bytes))
            return box("traf", box("tfhd", number(id, 8)) + times + box("trun", number(7, 8)))
        }
        func segment(_ index: String, _ start: (UInt64, UInt64)) -> Data {
            let first = box("mfhd", number(1, 8)) + track(1, at: start.0, 8) + track(2, at: start.1, 4)
            let next = track(1, at: start.0 + 24_000, 8) + track(2, at: start.1 + 48_128, 4)
            let data = box("mdat", number(3, 8))
            let head = box("styp", number(1, 8)) + box(index, number(9, 8))
            return Data(head + box("moof", first) + data + box("moof", next) + data)
        }
        #expect(StreamList.fromZero(segment("sidx", (14_745_600, 57_598_976))) == segment("free", (0, 0)))
        // What isn't such a segment stays as it is.
        for other in [Data(), Data("<html>not found</html>".utf8), Data(repeating: 0xff, count: 40)] {
            #expect(StreamList.fromZero(other) == other)
        }
    }

    /// The server is asked for a byte of the place's segment, under the name the player has.
    @Test func aStreamBeginsAtItsPlace() async throws {
        let short = list([3 * second, 3 * second, second])
        let transport = FakeTransport { request in
            switch request.url?.lastPathComponent {
            case "master.m3u8": (200, Data("#EXTM3U\nmain.m3u8?ApiKey=T1\n".utf8))
            case "main.m3u8": (200, short)
            default: (206, Data([0]))
            }
        }
        let client = JellyfinClient(
            baseURL: URL(string: "https://bristol.example")!,
            identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T1", userID: "U1", transport: transport)
        let stream = try #require(URL(string: "https://bristol.example/videos/i1/master.m3u8?ApiKey=T1"))
        await client.begin(stream, at: 5, lasting: 7 * second)
        #expect(transport.requests.map(\.url?.lastPathComponent) == ["master.m3u8", "main.m3u8", "1.mp4"])
        let asked = try #require(transport.requests.last)
        #expect(asked.url?.path() == "/videos/i1/hls1/main/1.mp4")
        #expect(asked.url?.query()?.contains("runtimeTicks=30000000&") == true)
        #expect(asked.value(forHTTPHeaderField: "Range") == "bytes=0-0")
        #expect(asked.value(forHTTPHeaderField: "User-Agent") == KinofinInfo.agent)
        // Past its end, or with nothing there to begin, it asks for no segment.
        await client.begin(stream, at: 8, lasting: 7 * second)
        #expect(transport.requests.count == 5)
    }

    /// Only the server's own word says that it can't make a stream. A proxy that gave up on it, a segment that was let
    /// go for a later one, or no answer at all: it may still come.
    @Test(arguments: [(500, false), (502, true), (504, true), (404, true), (206, true), (nil, true)])
    func aConverterThatBreaksSaysSo(status: Int?, comes: Bool) async throws {
        let short = list([3 * second, 3 * second, second])
        for breaks in ["mp4", "m3u8", "main.m3u8"] {
            let transport = FakeTransport { request in
                let name = try #require(request.url?.lastPathComponent)
                if name.hasSuffix(breaks) {
                    guard let status else { throw URLError(.timedOut) }
                    if status != 206 { return (status, Data("Error processing request.".utf8)) }
                }
                return name == "master.m3u8" ? (200, Data("#EXTM3U\nmain.m3u8\n".utf8)) : (200, short)
            }
            let client = JellyfinClient(
                baseURL: URL(string: "https://bristol.example")!,
                identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T1", userID: "U1",
                transport: transport)
            let stream = try #require(URL(string: "https://bristol.example/videos/i1/master.m3u8"))
            #expect(await client.begin(stream, at: 5, lasting: 7 * second) == comes, "\(breaks)")
        }
    }

    /// Over a real connection: 2.7 MB of list, of which the first lines are taken.
    @Test(.timeLimit(.minutes(1))) func theRestStaysAtTheServer() async throws {
        let long = list(Array(repeating: 3 * second, count: 10_000)), ticks = 30_000 * second
        let server = try await SecureStubServer.guarded {
            .file($0.path == "/main.m3u8" ? .init(long, pace: 0.1) : .init(Data("#EXTM3U\nmain.m3u8\n".utf8)))
        }
        let client = JellyfinClient(
            baseURL: server.url, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T1", userID: "U1",
            transport: URLSessionTransport())
        let stream = server.url.appending(path: "master.m3u8")
        let made = try await client.segments(of: stream, lasting: ticks)
        #expect(made == StreamList.absolute(long, at: server.url.appending(path: "main.m3u8")))
        #expect(server.requests.map(\.path) == ["/master.m3u8", "/main.m3u8"] && server.sent < long.count / 2)
        // It doesn't add up for a longer film, and is read to its end.
        #expect(try await client.segments(of: stream, lasting: ticks + 3 * second) == made)
        #expect(server.sent > long.count)
        // Cut at whole frames it is read as far as the place.
        var lengths = Array(repeating: 3 * second, count: 10_000)
        lengths[9_000] += second / 10
        lengths[9_001] -= second / 10
        let uneven = list(lengths)
        let other = try await SecureStubServer.guarded {
            .file($0.path == "/main.m3u8" ? .init(uneven, pace: 0.1) : .init(Data("#EXTM3U\nmain.m3u8\n".utf8)))
        }
        let away = JellyfinClient(
            baseURL: other.url, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
            transport: URLSessionTransport())
        await away.begin(other.url.appending(path: "master.m3u8"), at: 300, lasting: ticks)
        #expect(other.requests.last?.path.hasPrefix("/hls1/main/100.mp4?") == true && other.sent < uneven.count / 2)
    }
}
