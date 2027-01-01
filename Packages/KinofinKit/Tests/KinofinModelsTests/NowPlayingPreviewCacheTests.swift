import CoreGraphics
import Foundation
import ImageIO
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing
import UniformTypeIdentifiers

@MainActor @Suite struct NowPlayingTrickplayTests {
    /// Two pictures side by side.
    private func sheet() throws -> Data {
        let context = try #require(CGContext(data: nil, width: 640, height: 180, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 640, height: 180))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test func infoAndSheetsUseTheServingCredentialsAndAreFetchedOnlyAsNeeded() async throws {
        let sheetData = try sheet()
        let transport = FakeTransport { request in
            if request.url?.path == "/Items/item" {
                return (200, Data(#"{"Trickplay":{"source":{"320":{"Width":320,"Height":180,"TileWidth":2,"TileHeight":1,"ThumbnailCount":4,"Interval":10000}}}}"#.utf8))
            }
            if request.url?.path.hasSuffix("/0.jpg") == true { return (200, sheetData) }
            return (404, Data())
        }
        let client = JellyfinClient(baseURL: URL(string: "https://serving.example.com")!, identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "serving-token", userID: "user", transport: transport)
        let source = NowPlayingPreviewSource(serverID: "s", itemID: "item", sourceID: "source", client: client)
        let cache = NowPlayingPreviewCache()
        await cache.prepare(source)
        await cache.prepare(source)
        #expect(transport.requests.count == 1 && cache.image(for: source) == nil)
        var dragID = cache.beginDrag()
        await cache.show(at: 10 * 10_000_000, source: source, dragID: dragID)
        #expect(cache.image(for: source)?.width == 320 && cache.image(for: source)?.height == 180)
        // Pixels of its own, not a window onto its sheet's, which would all be decoded and stay.
        #expect((cache.image(for: source)?.bytesPerRow ?? .max) < 640 * 4)
        await cache.show(at: 0, source: source, dragID: dragID)
        #expect(transport.requests.count == 2)
        cache.endDrag()
        #expect(cache.image(for: source) == nil)
        await cache.show(at: 0, source: source, dragID: dragID)
        #expect(cache.image(for: source) == nil)
        dragID = cache.beginDrag()
        await cache.show(at: 0, source: source, dragID: dragID)
        #expect(cache.image(for: source) != nil && transport.requests.count == 2)
        await cache.show(at: 30 * 10_000_000, source: source, dragID: dragID)
        #expect(cache.image(for: source) != nil)
        #expect(transport.requests.count == 3)
        #expect(transport.requests.allSatisfy { $0.url?.host() == "serving.example.com" && $0.value(forHTTPHeaderField: "Authorization")?.contains("serving-token") == true })
        #expect(transport.requests[1].url?.query()?.contains("MediaSourceId=source") == true)
        let other = NowPlayingPreviewSource(serverID: "s", itemID: "next", sourceID: "source", client: client)
        #expect(cache.image(for: other) == nil)
        await cache.prepare(other)
        #expect(cache.image(for: other) == nil)
    }

    /// A quick scrub through the whole film before the server has said where its pictures are: one sheet, where the finger
    /// is by then, and none once it let go.
    @Test(arguments: [true, false]) func aScrubBeforeTheInfoLoadsOnlyWhereItEnds(letsGo: Bool) async throws {
        let sheetData = try sheet()
        let info =
            #"{"Trickplay":{"source":{"320":{"Width":320,"Height":180,"TileWidth":2,"TileHeight":1,"#
            + #""ThumbnailCount":16,"Interval":10000}}}}"#
        let transport = FakeTransport { request in
            (200, request.url?.path.contains("/Trickplay/") == true ? sheetData : Data(info.utf8))
        }
        let gate = GatedTransport(transport)
        let client = JellyfinClient(
            baseURL: URL(string: "https://serving.example.com")!,
            identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"),
            token: "t", userID: "user", transport: gate)
        let source = NowPlayingPreviewSource(serverID: "s", itemID: "item", sourceID: "source", client: client)
        let cache = NowPlayingPreviewCache()
        gate.hold { _ in true }
        let opening = Task { await cache.prepare(source) }
        await gate.untilHeld()
        let dragID = cache.beginDrag()
        let passed = (0..<8).map { sheet in
            Task { await cache.show(at: Int64(sheet) * 20 * 10_000_000, source: source, dragID: dragID) }
        }
        for _ in 0..<50 { await Task.yield() }
        if letsGo { cache.endDrag() }
        gate.open()
        await opening.value
        for show in passed { await show.value }
        #expect(transport.requests.dropFirst().compactMap(\.url?.lastPathComponent) == (letsGo ? [] : ["7.jpg"]))
        #expect((cache.image(for: source) != nil) == !letsGo)
    }

    /// A film scrubbed from end to end kept every sheet. The twelve nearest to the finger stay, also when a far one
    /// comes in late; one that was let go is asked for again once the finger is back on it.
    @Test func twelveSheetsStayAndOneLetGoComesBack() async throws {
        let sheetData = try sheet()
        let info =
            #"{"Trickplay":{"source":{"320":{"Width":320,"Height":180,"TileWidth":2,"TileHeight":1,"#
            + #""ThumbnailCount":40,"Interval":10000}}}}"#
        let transport = FakeTransport { request in
            (200, request.url?.path.contains("/Trickplay/") == true ? sheetData : Data(info.utf8))
        }
        let gate = GatedTransport(transport)
        let client = JellyfinClient(
            baseURL: URL(string: "https://serving.example.com")!,
            identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"),
            token: "t", userID: "user", transport: gate)
        let source = NowPlayingPreviewSource(serverID: "s", itemID: "item", sourceID: "source", client: client)
        let cache = NowPlayingPreviewCache()
        await cache.prepare(source)
        var dragID = cache.beginDrag()
        func show(sheet: Int) async {
            await cache.show(at: Int64(sheet) * 20 * 10_000_000, source: source, dragID: dragID)
        }
        func asked() -> [String] { transport.requests.dropFirst().compactMap { $0.url?.lastPathComponent } }

        gate.hold { $0.url?.lastPathComponent == "0.jpg" }
        let late = Task { await show(sheet: 0) }
        await gate.untilHeld()
        for sheet in 1..<20 { await show(sheet: sheet) }
        gate.open()
        await late.value
        #expect(asked().count == 20)
        for sheet in (8..<20).reversed() { await show(sheet: sheet) }
        #expect(asked().count == 20)

        cache.endDrag()
        dragID = cache.beginDrag()
        await show(sheet: 7)
        #expect(asked().dropFirst(20) == ["7.jpg"] && cache.image(for: source) != nil)
    }
}
