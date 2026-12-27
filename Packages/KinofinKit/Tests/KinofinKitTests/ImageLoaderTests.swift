import CoreGraphics
import Foundation
import ImageIO
import KinofinTestSupport
import Testing
import UniformTypeIdentifiers

@testable import KinofinKit

/// A 4×6 PNG, the shape of a poster.
func tinyPNG() -> Data {
    let context = CGContext(
        data: nil, width: 4, height: 6, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 4, height: 6))
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    return data as Data
}

@Test func secondLoadHitsDisk() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let png = tinyPNG()
    let transport = FakeTransport { _ in (200, png) }
    let ref = ImageRef(serverID: "s1", itemID: "i1", kind: .primary, tag: "t", maxWidth: 300)
    let base = URL(string: "https://jellyfin.example.com")!
    let loader = ImageLoader(cache: DiskImageCache(directory: folder), transport: transport, baseURL: { _ in base })
    let first = await loader.image(ref)
    #expect(first?.width == 4 && first?.height == 6)
    #expect(transport.requests.first?.url?.path == "/Items/i1/Images/Primary")
    // A new loader has an empty memory cache: the second image must come from disk.
    let again = ImageLoader(cache: DiskImageCache(directory: folder), transport: transport, baseURL: { _ in base })
    #expect(await again.image(ref) != nil)
    #expect(transport.requests.count == 1)
}

/// A picture kept beside a download draws with its server away, once the image cache has let it go.
@Test func savedPictureDrawsWithoutTheServer() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let png = tinyPNG()
    let transport = FakeTransport { _ in throw JellyfinError.unreachable }
    let ref = ImageRef(serverID: "s1", itemID: "i1", kind: .backdrop, tag: "t", maxWidth: 2560)
    let loader = ImageLoader(
        cache: DiskImageCache(directory: folder), transport: transport, baseURL: { _ in URL(string: "https://jellyfin.example.com")! },
        saved: { $0 == ref ? png : nil })
    #expect(await loader.image(ref)?.width == 4)
    #expect(transport.requests.isEmpty)
}

@Test func failedLoadIsNil() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = FakeTransport { _ in (404, Data()) }
    let loader = ImageLoader(
        cache: DiskImageCache(directory: folder), transport: transport,
        baseURL: { _ in URL(string: "https://jellyfin.example.com")! })
    #expect(await loader.image(ImageRef(serverID: "s1", itemID: "i1", kind: .logo, tag: "t", maxWidth: 600)) == nil)
}

/// Hotel Wi-Fi, or a proxy, answers a picture's address with its own page and status 200. Kept as the poster, it stayed
/// blank until the artwork cache was cleared; one kept before now is asked for again.
@Test func aWebPageIsNeverKeptAsAPicture() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (page, png) = (Data("<html><body>Welcome to our Wi-Fi</body></html>".utf8), tinyPNG())
    let answer = Locked(page)
    let disk = DiskImageCache(directory: folder)
    let loader = ImageLoader(
        cache: disk, transport: FakeTransport { _ in (200, answer.value) },
        baseURL: { _ in URL(string: "https://jellyfin.example.com")! }, retryAfter: [])
    let ref = ImageRef(serverID: "s1", itemID: "i1", kind: .primary, tag: "t", maxWidth: 300)
    let artwork = ImageLoader.Artwork(request: URLRequest(url: URL(string: "https://jellyfin.example.com/Items/i1/Images/Primary")!), diskName: "artwork")
    #expect(await loader.image(ref) == nil)
    #expect(await loader.data(for: artwork) == nil)
    #expect(await disk.data(named: ref.cacheName) == nil)
    #expect(await disk.data(named: "artwork") == nil)
    await disk.store(page, named: ref.cacheName)
    await disk.store(page, named: "artwork")
    answer.value = png
    #expect(await loader.image(ref) != nil)
    #expect(await loader.data(for: artwork) == png)
}

@Test func cacheNameStable() {
    let a = ImageRef(serverID: "s1", itemID: "i1", kind: .primary, tag: "t", maxWidth: 300)
    let b = ImageRef(serverID: "s1", itemID: "i1", kind: .primary, tag: "t", maxWidth: 300)
    let c = ImageRef(serverID: "s1", itemID: "i1", kind: .primary, tag: "u", maxWidth: 300)
    #expect(a.cacheName == b.cacheName && a.cacheName != c.cacheName)
    #expect(!ImageRef(serverID: "../x", itemID: "i/1", kind: .primary, tag: "t", maxWidth: 1).cacheName.contains("/"))
}

/// Counts downloads at once; each waits until the test opens the gate, and gives up when cancelled.
private final class HeldTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var now = 0, peak = 0, started = 0, open = false, permits = 0
    private var asked: [String] = []
    /// `releaseOne` lets none of this host's go.
    private let asleep: String?
    init(asleep: String? = nil) { self.asleep = asleep }
    var peakAtOnce: Int { lock.withLock { peak } }
    var startedCount: Int { lock.withLock { started } }
    /// The items asked for, in the order their downloads began.
    var order: [String] { lock.withLock { asked } }
    func release() { lock.withLock { open = true } }
    /// Lets one held download finish, which frees one slot: the next to begin is the loader's choice. With all let go
    /// at once, six waiting loads are given slots together and begin in any order (2026-12-02: two tests here failed
    /// one run in three for reading that order as the queue's).
    func releaseOne() async throws {
        let before = startedCount
        lock.withLock { permits += 1 }
        for _ in 0..<1000 where startedCount == before { try await Task.sleep(for: .milliseconds(2)) }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { now += 1; started += 1; peak = max(peak, now); asked.append(request.url?.pathComponents.dropFirst(2).first ?? "") }
        defer { lock.withLock { now -= 1 } }
        func mayGo() -> Bool {
            lock.withLock {
                if !open, permits > 0, request.url?.host() != asleep {
                    permits -= 1
                    return true
                }
                return open
            }
        }
        while !mayGo() { try await Task.sleep(for: .milliseconds(5)) }
        return (tinyPNG(), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

/// A grid asking for many covers at once gets a few at a time, not hundreds: hundreds at once timed out together and
/// took the server's other calls with them (2026-12-01). A cover nobody waits for any more is never fetched.
@Test func coversLoadAFewAtATime() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = HeldTransport()
    let loader = ImageLoader(
        cache: DiskImageCache(directory: folder), transport: transport, baseURL: { _ in URL(string: "https://jellyfin.example.com")! })
    let refs = (0..<30).map { ImageRef(serverID: "s1", itemID: "i\($0)", kind: .primary, tag: "t", maxWidth: 300) }
    let wanted = refs.prefix(20).map { ref in Task { await loader.image(ref) } }
    let scrolledAway = refs.suffix(10).map { ref in Task { await loader.image(ref) } }
    try await Task.sleep(for: .milliseconds(200))
    scrolledAway.forEach { $0.cancel() }
    transport.release()
    for task in wanted { #expect(await task.value != nil) }
    #expect(transport.peakAtOnce <= ImageLoader.downloadsAtOnce)
    #expect(transport.startedCount < 30, "\(transport.startedCount) fetched; the scrolled-away covers went too")
}

/// What is fetched for later waits behind what a view wants, even one that asked after it; among itself, the first
/// asked for goes first; and one a view then asks for moves up.
@Test func whatIsFetchedForLaterWaitsItsTurn() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = HeldTransport()
    let loader = ImageLoader(
        cache: DiskImageCache(directory: folder), transport: transport, baseURL: { _ in URL(string: "https://jellyfin.example.com")! })
    func ref(_ id: String) -> ImageRef { ImageRef(serverID: "s1", itemID: id, kind: .primary, tag: "t", maxWidth: 300) }
    // Every slot taken.
    let busy = (0..<ImageLoader.downloadsAtOnce).map { n in Task { await loader.image(ref("busy\(n)")) } }
    while transport.startedCount < ImageLoader.downloadsAtOnce { try await Task.sleep(for: .milliseconds(5)) }
    await loader.prefetch([ref("near"), ref("far"), ref("wanted")])
    let seen = Task { await loader.image(ref("seen")) }
    try await Task.sleep(for: .milliseconds(50))
    let wanted = Task { await loader.image(ref("wanted")) }
    try await Task.sleep(for: .milliseconds(50))
    for _ in 0..<4 { try await transport.releaseOne() }
    let after = Array(transport.order.dropFirst(ImageLoader.downloadsAtOnce))
    transport.release()
    for task in busy + [seen, wanted] { #expect(await task.value != nil) }
    let place = { (id: String) in after.firstIndex(of: id) ?? -1 }
    #expect(Set(after) == ["near", "far", "wanted", "seen"], "\(after)")
    #expect(place("seen") < place("near") && place("wanted") < place("near") && place("near") < place("far"), "\(after)")
    // Nothing waited on them, and they are in memory all the same, once decoded: seconds later on a busy Mac.
    for _ in 0..<6000 where loader.memory.image(for: ref("far")) == nil { try await Task.sleep(for: .milliseconds(5)) }
    #expect(loader.memory.image(for: ref("near")) != nil && loader.memory.image(for: ref("far")) != nil)
}

/// A fling down a long grid asks for row after row for later: only so many wait, and the oldest are let go.
@Test func onlySoMuchWaitsForLater() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = HeldTransport()
    let loader = ImageLoader(
        cache: DiskImageCache(directory: folder), transport: transport, baseURL: { _ in URL(string: "https://jellyfin.example.com")! })
    func ref(_ id: String) -> ImageRef { ImageRef(serverID: "s1", itemID: id, kind: .primary, tag: "t", maxWidth: 300) }
    let busy = (0..<ImageLoader.downloadsAtOnce).map { n in Task { await loader.image(ref("busy\(n)")) } }
    while transport.startedCount < ImageLoader.downloadsAtOnce { try await Task.sleep(for: .milliseconds(5)) }
    let rows = (0..<ImageLoader.laterAtOnce + 30).map { ref("row\($0)") }
    await loader.prefetch(rows)
    // Until every row has reached the queue and the oldest were let go: with a slot free before then, a row that should
    // have been let go was fetched (a busy Mac, 2026-12-24).
    for _ in 0..<6000 where await loader.loading > ImageLoader.downloadsAtOnce + ImageLoader.laterAtOnce {
        try await Task.sleep(for: .milliseconds(5))
    }
    transport.release()
    for task in busy { _ = await task.value }
    // The newest asked for is the last to arrive: once it has, all that will be fetched has been.
    for _ in 0..<6000 where loader.memory.image(for: rows.last!) == nil { try await Task.sleep(for: .milliseconds(5)) }
    #expect(transport.startedCount == ImageLoader.downloadsAtOnce + ImageLoader.laterAtOnce)
    #expect(loader.memory.image(for: rows[0]) == nil && loader.memory.image(for: rows.last!) != nil)
    // One let go is fetched like any other when a view asks.
    #expect(await loader.image(rows[0]) != nil)
}

/// A cover a tile is waiting for is never one of those let go, and never waits behind what is only for later: a grid
/// asks for the rows ahead as its tiles appear, which can name a tile's own cover a moment before the tile asks.
/// Queued as "for later" then, it was dropped when the queue filled and the tile stayed blank (owner, 2026-12-02:
/// "some covers are blank").
@Test func aCoverATileWantsIsNeverLetGo() async throws {
    for round in 0..<25 {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let transport = HeldTransport()
        let loader = ImageLoader(
            cache: DiskImageCache(directory: folder), transport: transport, baseURL: { _ in URL(string: "https://jellyfin.example.com")! })
        func ref(_ id: String) -> ImageRef { ImageRef(serverID: "s1", itemID: id, kind: .primary, tag: "t", maxWidth: 300) }
        let busy = (0..<ImageLoader.downloadsAtOnce).map { n in Task { await loader.image(ref("busy\(n)")) } }
        while transport.startedCount < ImageLoader.downloadsAtOnce { try await Task.sleep(for: .milliseconds(2)) }
        // The row ahead names the tile's cover, the tile asks for it, and a fling queues far more for later.
        await loader.prefetch([ref("tile")])
        let tile = Task { await loader.image(ref("tile")) }
        await loader.prefetch((0..<ImageLoader.laterAtOnce + 20).map { ref("row\($0)") })
        // Until the tile's cover is waiting for a slot: freed sooner (a slow machine, the whole suite running), a
        // slot went to a row and the tile's cover was second, which is no fault (2026-12-02, one run in a dozen).
        for _ in 0..<1000 where await loader.viewsWaiting == 0 { try await Task.sleep(for: .milliseconds(2)) }
        try await Task.sleep(for: .milliseconds(20))
        try await transport.releaseOne()
        let after = transport.order.dropFirst(ImageLoader.downloadsAtOnce)
        #expect(after.first == "tile", "round \(round): the tile's cover waited behind \(after.prefix(3))")
        transport.release()
        #expect(await tile.value != nil, "round \(round): the tile's cover was let go")
        for task in busy { _ = await task.value }
    }
}

/// A fling names every row before its tiles come, so nearly all it flies past was asked for ahead, taken by a tile and
/// left again. Those were still fetched, for nobody, and kept what was on screen waiting for six seconds (2026-12-24).
/// The rows no tile has reached yet are fetched as before, and a tile that comes back asks again.
@Test(arguments: [true, false]) func coversFlownPastAreLetGo(queued: Bool) async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = HeldTransport()
    let loader = ImageLoader(
        cache: DiskImageCache(directory: folder), transport: transport, baseURL: { _ in URL(string: "https://jellyfin.example.com")! })
    func ref(_ id: String) -> ImageRef { ImageRef(serverID: "s1", itemID: id, kind: .primary, tag: "t", maxWidth: 300) }
    let busy = (0..<ImageLoader.downloadsAtOnce).map { n in Task { await loader.image(ref("busy\(n)")) } }
    while transport.startedCount < ImageLoader.downloadsAtOnce { try await Task.sleep(for: .milliseconds(5)) }
    let rows = (0..<30).map { ref("row\($0)") }
    await loader.prefetch(rows)
    let tiles = rows.prefix(20).map { row in Task { await loader.image(row) } }
    // The tiles go once their covers wait for a slot, or before those have looked on the disk.
    if queued { for _ in 0..<1000 where await loader.viewsWaiting < tiles.count { try await Task.sleep(for: .milliseconds(5)) } }
    tiles.forEach { $0.cancel() }
    for _ in 0..<400 where await loader.loading > busy.count + 10 { try await Task.sleep(for: .milliseconds(5)) }
    transport.release()
    for task in busy { #expect(await task.value != nil) }
    for _ in 0..<6000 where await loader.loading > 0 { try await Task.sleep(for: .milliseconds(5)) }
    #expect(Set(transport.order.dropFirst(busy.count)) == Set((20..<30).map { "row\($0)" }), "\(transport.startedCount) fetched")
    #expect(await loader.image(rows[0]) != nil)
}

/// Cut off, a download takes its connection with it over HTTP/1.1, and the next cover waits for a new one: a fling back
/// up did that to the covers its tiles had asked for themselves (2026-12-24). A page's backdrop is cut: left behind, it
/// would hold up the next page's. `phone`: asked for as the iPhone does.
@Test(arguments: [(ImageKind.primary, true, false), (.primary, false, false), (.primary, false, true), (.backdrop, false, false),
    (.backdrop, false, true)])
func aCoverIsLetFinishOnceItIsDownloading(kind: ImageKind, ahead: Bool, phone: Bool) async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = HeldTransport()
    let disk = DiskImageCache(directory: folder), base = URL(string: "https://jellyfin.example.com")!
    let loader = ImageLoader(cache: disk, transport: transport, baseURL: { _ in base })
    let row = ImageRef(serverID: "s1", itemID: "row", kind: kind, tag: "t", maxWidth: 300)
    if ahead { await loader.prefetch([row]) }
    let tile = Task {
        if phone {
            _ = await loader.data(for: ImageLoader.Artwork(request: URLRequest(url: row.url(baseURL: base)), diskName: row.cacheName))
        } else {
            _ = await loader.image(row)
        }
    }
    while transport.startedCount < 1 { try await Task.sleep(for: .milliseconds(5)) }
    try await Task.sleep(for: .milliseconds(50))
    tile.cancel()
    try await Task.sleep(for: .milliseconds(50))
    transport.release()
    for _ in 0..<6000 where await loader.loading > 0 { try await Task.sleep(for: .milliseconds(5)) }
    #expect((await disk.data(named: row.cacheName) != nil) == (kind == .primary))
    #expect(transport.startedCount == 1)
}

/// A server that is asleep keeps each of its slots for ten seconds, and the covers of the one beside it waited behind
/// them for up to two minutes. One with nothing on its way is asked for a cover at once, for later too; from the first
/// that comes in, views have its even share of the six there, and no more.
@Test func aSilentServerLeavesTheOthersTheirShare() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = HeldTransport(asleep: "bristol.example.com")
    let loader = ImageLoader(
        cache: DiskImageCache(directory: folder), transport: transport,
        baseURL: { URL(string: "https://\($0).example.com") })
    func ref(_ server: String, _ n: Int) -> ImageRef {
        ImageRef(serverID: server, itemID: "\(server)\(n)", kind: .primary, tag: "t", maxWidth: 300)
    }
    /// Until so many downloads have begun, and so many views wait in line.
    func expect(begun: Int, waiting: Int, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<1000 {
            if transport.startedCount == begun, await loader.viewsWaiting == waiting { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        let inLine = await loader.viewsWaiting
        Issue.record("\(inLine) wait, and \(transport.order) have begun", sourceLocation: sourceLocation)
    }
    let silent = (0..<10).map { n in Task { await loader.image(ref("bristol", n)) } }
    try await expect(begun: 6, waiting: 4)
    await loader.prefetch((0..<3).map { ref("leeds", $0) })
    try await expect(begun: 6 + 1, waiting: 4)
    let tiles = (0..<10).map { n in Task { await loader.image(ref("leeds", n)) } }
    try await expect(begun: 6 + 1, waiting: 4 + 9)
    try await transport.releaseOne()
    try await expect(begun: 6 + 1 + 3, waiting: 4 + 6)
    try await transport.releaseOne()
    try await expect(begun: 6 + 1 + 4, waiting: 4 + 5)
    transport.release()
    for task in silent + tiles { #expect(await task.value != nil) }
    #expect(transport.startedCount == 20)
}

/// Found to be away while its covers wait in line, a server is asked for none of them: each still was, and kept a slot
/// for ten seconds more.
@Test func coversInLineAreNotAskedOfAServerFoundAway() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = HeldTransport()
    let base = URL(string: "https://jellyfin.example.com")!
    let loader = ImageLoader(cache: DiskImageCache(directory: folder), transport: transport, baseURL: { _ in base })
    let covers = (0..<10).map { n in
        Task { await loader.image(ImageRef(serverID: "s1", itemID: "i\(n)", kind: .primary, tag: "t", maxWidth: 300)) }
    }
    for _ in 0..<1000 where await loader.viewsWaiting < 4 { try await Task.sleep(for: .milliseconds(5)) }
    loader.setAway([base])
    transport.release()
    for cover in covers { _ = await cover.value }
    #expect(transport.startedCount == ImageLoader.downloadsAtOnce, "\(transport.order)")
}

/// A cover that fails once (a busy server, a dropped connection) is asked for again; one the server says isn't there
/// is not.
@Test func aCoverThatFailsIsAskedForAgain() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let png = tinyPNG()
    let transport = FakeTransport { request in
        request.url?.path.contains("/missing/") == true ? (404, Data()) : (200, png)
    }
    let asked = Counter()
    let flaky = FlakyTransport(transport) { request in
        guard request.url?.path.contains("/flaky/") == true else { return false }
        return asked.next() <= 2
    }
    let loader = ImageLoader(
        cache: DiskImageCache(directory: folder), transport: flaky, baseURL: { _ in URL(string: "https://jellyfin.example.com")! },
        retryAfter: [.milliseconds(1), .milliseconds(1)])
    #expect(await loader.image(ImageRef(serverID: "s1", itemID: "flaky", kind: .primary, tag: "t", maxWidth: 300)) != nil)
    #expect(asked.value == 3)
    #expect(await loader.image(ImageRef(serverID: "s1", itemID: "missing", kind: .primary, tag: "t", maxWidth: 300)) == nil)
    #expect(transport.requests.filter { $0.url?.path.contains("/missing/") == true }.count == 1)
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func next() -> Int { lock.withLock { count += 1; return count } }
}

/// Fails the requests `fails` picks: once with a server error, otherwise by throwing as a dropped connection does.
private final class FlakyTransport: HTTPTransport, @unchecked Sendable {
    private let inner: any HTTPTransport
    private let fails: @Sendable (URLRequest) -> Bool
    private let calls = Counter()
    init(_ inner: any HTTPTransport, fails: @escaping @Sendable (URLRequest) -> Bool) {
        self.inner = inner
        self.fails = fails
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard fails(request) else { return try await inner.send(request) }
        if calls.next() == 1 {
            return (Data(), HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!)
        }
        throw JellyfinError.unreachable
    }
}

/// Covers are asked for at the size they are drawn. After an update, or with a smaller Poster Size, the ones already here
/// at a larger size are used: nothing is fetched anew, ahead or for a tile, nor grey with no server.
@Test func aCoverKeptLargerIsNotAskedForAgain() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let png = tinyPNG()
    let transport = FakeTransport { _ in throw JellyfinError.unreachable }
    let disk = DiskImageCache(directory: folder)
    await disk.store(png, named: "at600")
    let loader = ImageLoader(cache: disk, transport: transport, baseURL: { _ in nil })
    let cover = ImageLoader.Artwork(
        request: URLRequest(url: URL(string: "https://jellyfin.example.com/Items/i1/Images/Primary?tag=t&maxWidth=360&quality=90")!),
        diskName: "at360", larger: ["at440", "at600"])
    await loader.prefetch(artwork: [cover])
    #expect(await loader.data(for: cover) == png)
    for _ in 0..<6000 where await loader.loading > 0 { try await Task.sleep(for: .milliseconds(5)) }
    #expect(transport.requests.isEmpty)
}

/// The Mac's the same: its grids asked for every poster at 400 before most came at 320, and after the update nobody
/// loads the library again. One kept narrower would come out soft: the server is asked.
@Test func aPosterKeptWiderIsNotAskedForAgain() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let png = tinyPNG()
    let transport = FakeTransport { _ in (200, png) }
    let disk = DiskImageCache(directory: folder)
    let loader = ImageLoader(
        cache: disk, transport: transport, baseURL: { _ in URL(string: "https://jellyfin.example.com") })
    func poster(_ id: String, _ width: Int) -> ImageRef {
        ImageRef(serverID: "s1", itemID: id, kind: .primary, tag: "t", maxWidth: width)
    }
    await disk.store(png, named: poster("wider", 400).cacheName)
    await disk.store(png, named: poster("narrower", 320).cacheName)
    #expect(await loader.image(poster("wider", 320)) != nil)
    #expect(transport.requests.isEmpty)
    #expect(await loader.image(poster("narrower", 400)) != nil)
    #expect(transport.requests.count == 1)
}

/// At Large the grids ask for 400. A poster they had kept at 320 lay on the disk, and its tile stayed grey until the
/// 400 was in, for good with its server away.
@Test func aPosterStandsOnTheSmallerOneKept() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let disk = DiskImageCache(directory: folder)
    let loader = ImageLoader(cache: disk, transport: FakeTransport { _ in (404, Data()) }, baseURL: { _ in nil })
    let large = ImageRef(serverID: "s1", itemID: "i1", kind: .primary, tag: "t", maxWidth: 400)
    #expect(await loader.smaller(large) == nil)
    await disk.store(tinyPNG(), named: large.at(width: 320).cacheName)
    #expect(await loader.smaller(large)?.ref == large.at(width: 320))
    // A home video's page has its frame for a backdrop, and asks for it at 2560: the tile's would be a blur there.
    #expect(await loader.smaller(large.at(width: 2560)) == nil)
    // Its own is here: that comes as fast, and nothing is drawn twice.
    await disk.store(tinyPNG(), named: large.cacheName)
    #expect(await loader.smaller(large) == nil)
}

/// Over plain http the sign-in stays out: another machine may have the server's address by now.
@Test(arguments: ["https", "http"]) func artworkPrefetchWarmsTheExactAuthenticatedTileRequest(scheme: String) async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let png = tinyPNG()
    let transport = FakeTransport { _ in (200, png) }
    let disk = DiskImageCache(directory: folder)
    let loader = ImageLoader(cache: disk, transport: transport, baseURL: { _ in nil })
    var request = URLRequest(url: URL(string: "\(scheme)://jellyfin.example.com/Items/i1/Images/Primary?maxWidth=600")!)
    request.setValue("fake-test-token", forHTTPHeaderField: "Authorization")
    let artwork = ImageLoader.Artwork(request: request, diskName: "artwork")
    await loader.prefetch(artwork: artwork)
    #expect(await loader.data(for: artwork) == png)
    #expect(transport.requests.count == 1)
    #expect(transport.requests.first?.url == request.url)
    #expect(transport.requests.first?.value(forHTTPHeaderField: "Authorization") == (scheme == "https" ? "fake-test-token" : nil))
}
