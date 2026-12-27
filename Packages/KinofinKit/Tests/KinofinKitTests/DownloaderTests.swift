import Foundation
@testable import KinofinKit
import KinofinTestSupport
import Testing

private let modified = "Wed, 02 Dec 2026 10:00:00 GMT"

private func bytes(_ count: Int, seed: UInt8 = 1) -> Data {
    Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) })
}

private func root() -> URL {
    FileManager.default.temporaryDirectory.appending(path: "kinofin-downloads-\(UUID().uuidString)")
}

private func manifest(_ item: String, server: String = "s1", total: Int64) -> DownloadManifest {
    DownloadManifest(itemID: item, serverID: server, sourceID: item, container: "mkv", total: total)
}

@MainActor private func downloader(
    _ servers: [String: StubServer], root: URL = root(), retry: [Duration] = [.seconds(60)],
    free: @escaping @Sendable () -> Int64 = { 1_000_000_000_000 }, isThere: @escaping @Sendable () async -> Bool = { true }
) -> Downloader {
    let clients = Dictionary(uniqueKeysWithValues: servers.map { id, server in
        // It says who it is, which a 404 makes the app ask.
        let itself = Data(#"{"Id":"\#(id)","ServerName":"\#(id)","Version":"12.4.0"}"#.utf8)
        return (id, JellyfinClient(
            baseURL: server.baseURL, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T",
            transport: FakeTransport { _ in (200, itself) }, isThere: isThere))
    })
    return Downloader(
        store: DownloadStore(root: root), configuration: StubServer.configuration, freeSpace: free,
        retryDelays: retry, client: { clients[$0] })
}

@MainActor private func eventually(
    _ what: String = "", _ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation
) async {
    let end = ContinuousClock.now + .seconds(10)
    while !condition() {
        guard ContinuousClock.now < end else {
            Issue.record("Timed out waiting \(what)", sourceLocation: sourceLocation)
            return
        }
        try? await Task.sleep(for: .milliseconds(5))
    }
}

/// Pausing keeps what arrived; resuming asks only for the rest, and the bar never runs backwards. A relaunch finds the
/// pause where it was left.
@Test @MainActor func pauseAndResumeKeepBytes() async throws {
    let file = bytes(1_000_000)
    let hold = Locked(true)
    let server = StubServer(handler: StubServer.file(file, lastModified: modified, chunk: 16 * 1024, hold: hold))
    let folder = root()
    var d = downloader(["s1": server], root: folder)
    d.add([manifest("dune", total: Int64(file.count))])
    let id = d.downloads[0].id
    await eventually { (d.download(id)?.bytes ?? 0) > 0 }
    d.pause(id)
    hold.value = false
    #expect(d.download(id)?.state == .paused)
    let kept = d.download(id)!.bytes

    d = downloader(["s1": server], root: folder)
    #expect(d.download(id)?.state == .paused)
    #expect(d.download(id)!.bytes >= kept)
    var seen: [Int64] = []
    d.resume(id)
    await eventually {
        seen.append(d.download(id)?.bytes ?? 0)
        return d.download(id)?.state == .done
    }
    #expect(seen == seen.sorted())
    let resumed = server.requests.last!
    #expect(resumed.value(forHTTPHeaderField: "Range")?.hasPrefix("bytes=") == true)
    #expect(resumed.value(forHTTPHeaderField: "Range") != "bytes=0-")
    #expect(resumed.value(forHTTPHeaderField: "If-Range") == modified)
    let store = DownloadStore(root: folder)
    #expect(try Data(contentsOf: store.fileURL(d.download(id)!.manifest)) == file)
}

/// The file changed on the server while paused: the server sends it whole, and the download starts over from it.
@Test @MainActor func changedFileStartsOver() async throws {
    let old = bytes(500_000), new = bytes(300_000, seed: 9)
    let server = StubServer(
        handler: StubServer.file(old, lastModified: modified, chunk: 16 * 1024, hold: Locked(true)))
    let folder = root()
    let d = downloader(["s1": server], root: folder)
    d.add([manifest("dune", total: Int64(old.count))])
    let id = d.downloads[0].id
    await eventually { (d.download(id)?.bytes ?? 0) > 0 }
    d.pause(id)
    server.answer(StubServer.file(new, lastModified: "Thu, 03 Dec 2026 10:00:00 GMT"))
    d.resume(id)
    await eventually { d.download(id)?.state == .done }
    #expect(server.requests.last?.value(forHTTPHeaderField: "If-Range") == modified)
    #expect(d.download(id)?.manifest.total == Int64(new.count))
    #expect(try Data(contentsOf: DownloadStore(root: folder).fileURL(d.download(id)!.manifest)) == new)
}

/// A manifest whose IDs can't be a folder (a server's "../x") never joins the list, added or brought back by Undo.
@Test @MainActor func unsafeIDsNeverJoin() {
    let d = downloader([:])
    let m = manifest("../x", total: 10)
    #expect(d.add([m]) == nil)
    d.attach(Download(manifest: manifest("..", total: 10), bytes: 10, state: .done))
    #expect(d.downloads.isEmpty)
}

/// One download at a time from each server; the two servers run side by side.
@Test @MainActor func oneAtATimePerServerParallelAcross() async throws {
    let file = bytes(400_000)
    let hold = Locked(true)
    let slow = StubServer.file(file, lastModified: modified, chunk: 16 * 1024, hold: hold)
    let s1 = StubServer("s1", handler: slow), s2 = StubServer("s2", handler: slow)
    let d = downloader(["s1": s1, "s2": s2])
    d.add([manifest("a", total: Int64(file.count)), manifest("b", total: Int64(file.count))])
    d.add([manifest("c", server: "s2", total: Int64(file.count))])
    await eventually { s1.requests.count == 1 && s2.requests.count == 1 }
    #expect(d.downloads.map(\.state) == [.downloading, .queued, .downloading])
    hold.value = false
    await eventually { d.downloads.allSatisfy { $0.state == .done } }
    #expect(s1.requests.count == 2 && s2.requests.count == 1)
}

/// A redirect to another host isn't followed: the token never leaves its server.
@Test @MainActor func redirectToAnotherHostRefused() async throws {
    let elsewhere = StubServer("elsewhere") { _ in .init(body: Data(count: 10)) }
    let server = StubServer { _ in .init(status: 302, headers: ["Location": "https://\(elsewhere.host)/file"]) }
    let d = downloader(["s1": server])
    d.add([manifest("dune", total: 10)])
    await eventually { d.downloads[0].state == .stopped(.cantDownload) }
    #expect(elsewhere.requests.isEmpty)
}

/// No answer: it waits, and tries again when the network comes back or after a while.
@Test @MainActor func unreachableWaitsThenRetries() async throws {
    let file = bytes(10_000)
    let down = Locked(true)
    let serve = StubServer.file(file, lastModified: modified)
    let server = StubServer { request in down.value ? .init(error: URLError(.cannotConnectToHost)) : serve(request) }
    let d = downloader(["s1": server])
    d.add([manifest("dune", total: Int64(file.count))])
    await eventually { d.downloads[0].state == .waiting(.unreachable) }
    down.value = false
    d.retryWaiting()
    await eventually { d.downloads[0].state == .done }

    down.value = true
    let later = downloader(["s1": server], retry: [.milliseconds(200)])
    later.add([manifest("arrival", total: Int64(file.count))])
    await eventually { later.downloads[0].state == .waiting(.unreachable) }
    down.value = false
    await eventually("for the timed retry") { later.downloads[0].state == .done }
}

/// The line drops on the way: the rest is asked for a second later, not after a minute. Where little had come, or the
/// file would begin again, it waits as for a server that is away.
@Test @MainActor func aLineThatDroppedOnTheWayGoesOnASecondLater() async throws {
    let file = bytes(3_500_000)
    func dropping(after sent: Int, dated: Bool = true) -> StubServer {
        let serve = StubServer.file(file, lastModified: modified, chunk: 1_100_000)
        let drops = Locked(2)
        return StubServer { request in
            var reply = serve(request)
            if !dated { reply.headers["Last-Modified"] = nil }
            guard drops.value > 0 else { return reply }
            drops.value -= 1
            // The pause: what came just before the line dropped is not always handed on. 50 ms was too short once,
            // beside a build.
            (reply.body, reply.error, reply.pause) = (
                Data(reply.body.prefix(sent)), URLError(.networkConnectionLost), .milliseconds(500)
            )
            return reply
        }
    }
    let goesOn = dropping(after: 1_100_000)
    let little = dropping(after: 10_000)
    let again = dropping(after: 1_100_000, dated: false)
    let folder = root()
    let d = downloader(["s1": goesOn, "s2": little, "s3": again], root: folder, retry: [.seconds(3600)])
    d.add(["s1", "s2", "s3"].map { manifest("dune", server: $0, total: Int64(file.count)) })
    let id = Download.id(serverID: "s1", itemID: "dune")
    await eventually { d.download(id)?.state == .done }
    let ranges = goesOn.requests.map { $0.value(forHTTPHeaderField: "Range") }
    #expect(ranges == [nil, "bytes=1100000-", "bytes=2200000-"])
    #expect(try Data(contentsOf: DownloadStore(root: folder).fileURL(d.download(id)!.manifest)) == file)
    #expect(little.requests.count == 1 && again.requests.count == 1)
    #expect(d.downloads.filter { $0.id != id }.allSatisfy { $0.state == .waiting(.unreachable) })
}

/// The Mac is on another network, where its server's plain http address can be another machine's: nothing is asked for
/// there, with the sign-in, until the server has said who it is.
@Test @MainActor func aServerSaysWhoItIsBeforeItIsAskedForAFile() async throws {
    let file = bytes(10_000), there = Locked(false)
    let server = StubServer(handler: StubServer.file(file, lastModified: modified))
    let d = downloader(["s1": server], isThere: { there.value })
    d.add([manifest("dune", total: Int64(file.count))])
    await eventually { d.downloads[0].state == .waiting(.unreachable) }
    #expect(server.requests.isEmpty)
    there.value = true
    d.retryWaiting()
    await eventually { d.downloads[0].state == .done }
}

/// 400, 401, 403 and 404 stop with their own reason; 403 also marks the server. A 404 keeps its folder: a server whose
/// media went offline for a moment must not cost the hours already downloaded.
@Test @MainActor func status400And401And403Stop() async throws {
    let server = StubServer { request in
        switch request.url!.pathComponents[2] {
        case "a": .init(status: 400)
        case "b": .init(status: 401)
        case "c": .init(status: 403)
        default: .init(status: 404)
        }
    }
    let folder = root()
    let d = downloader(["s1": server], root: folder)
    d.add(["a", "b", "c", "d"].map { manifest($0, total: 10) })
    await eventually { d.downloads.allSatisfy { if case .stopped = $0.state { true } else { false } } }
    #expect(d.downloads.map(\.state) == [.stopped(.cantDownload), .stopped(.signIn), .stopped(.forbidden), .stopped(.gone)])
    #expect(d.forbiddenServers == ["s1"])
    #expect(d.gone.map(\.itemID) == ["d"])
    #expect(DownloadStore(root: folder).scan().map(\.manifest.itemID).sorted() == ["a", "b", "c", "d"])
}

/// A file that ends short isn't kept: it is fetched once more, then given up.
@Test @MainActor func finishedSizeMustMatch() async throws {
    let server = StubServer { _ in .init(headers: ["Content-Length": "100"], body: Data(count: 50)) }
    let folder = root()
    let d = downloader(["s1": server], root: folder)
    d.add([manifest("dune", total: 100)])
    await eventually { d.downloads[0].state == .stopped(.cantDownload) }
    #expect(server.requests.count == 2)
    let m = d.downloads[0].manifest
    #expect(!FileManager.default.fileExists(atPath: try DownloadStore(root: folder).fileURL(m).path))
}

/// On a hotspot or Low Data Mode it waits for Wi-Fi, unless the person says Download Now.
@Test @MainActor func expensiveNetworkWaits() async throws {
    let file = bytes(10_000)
    let serve = StubServer.file(file, lastModified: modified)
    let server = StubServer { request in
        guard request.allowsExpensiveNetworkAccess else {
            return .init(
                error: URLError(
                    .notConnectedToInternet,
                    userInfo: [NSURLErrorNetworkUnavailableReasonKey: URLError.NetworkUnavailableReason.expensive.rawValue]))
        }
        return serve(request)
    }
    let d = downloader(["s1": server])
    d.add([manifest("dune", total: Int64(file.count))])
    await eventually { d.downloads[0].state == .waiting(.wifi) }
    #expect(server.requests[0].allowsConstrainedNetworkAccess == false)
    d.downloadNow(d.downloads[0].id)
    await eventually { d.downloads[0].state == .done }
}

/// Streaming from a server pauses that server's download only, until playback stops.
@Test @MainActor func streamingPausesThatServerOnly() async throws {
    let file = bytes(600_000)
    let hold = Locked(true)
    let slow = StubServer.file(file, lastModified: modified, chunk: 16 * 1024, hold: hold)
    let s1 = StubServer("s1", handler: slow), s2 = StubServer("s2", handler: slow)
    let d = downloader(["s1": s1, "s2": s2])
    d.add([manifest("a", total: Int64(file.count))])
    d.add([manifest("b", server: "s2", total: Int64(file.count))])
    await eventually { d.downloads.allSatisfy { $0.bytes > 0 } }
    d.streamingServer = "s1"
    #expect(d.downloads.map(\.state) == [.waiting(.streaming), .downloading])
    hold.value = false
    await eventually { d.downloads[1].state == .done }
    #expect(s1.requests.count == 1)
    d.streamingServer = nil
    await eventually { d.downloads[0].state == .done }
    #expect(s1.requests.last?.value(forHTTPHeaderField: "Range") != nil)
}

/// A 404 halfway through (the server's media drive dropped out) keeps every byte that arrived.
@Test @MainActor func missingFileKeepsThePart() async throws {
    let file = bytes(400_000)
    let hold = Locked(true)
    let server = StubServer(handler: StubServer.file(file, lastModified: modified, chunk: 16 * 1024, hold: hold))
    let folder = root()
    let d = downloader(["s1": server], root: folder)
    d.add([manifest("dune", total: Int64(file.count))])
    let id = d.downloads[0].id
    await eventually { (d.download(id)?.bytes ?? 0) > 0 }
    d.pause(id)
    hold.value = false
    let kept = d.download(id)!.bytes
    server.answer { _ in .init(status: 404) }
    d.resume(id)
    await eventually { d.download(id)?.state == .stopped(.gone) }
    #expect(DownloadStore(root: folder).scan().map(\.bytes) == [kept])
    // The drive is back: Resume asks for the rest, so the hours already downloaded count.
    server.answer(StubServer.file(file, lastModified: modified, chunk: 16 * 1024))
    d.resume(id)
    await eventually { d.download(id)?.state == .done }
    #expect(server.requests.last?.value(forHTTPHeaderField: "Range") == "bytes=\(kept)-")
    #expect(try Data(contentsOf: DownloadStore(root: folder).fileURL(d.download(id)!.manifest)) == file)
}

/// The file is as long as the server said and no longer: a body past its Content-Length, one with no length at all, or
/// a range that runs past or stops short of the file's end never fills the disk, and the download stops.
@Test @MainActor func neverWritesPastTheSize() async throws {
    let file = bytes(100_000)
    let replies: [StubServer.Reply] = [
        .init(headers: ["Content-Length": "1000"], body: file),
        .init(body: file),
        .init(status: 206, headers: ["Content-Range": "bytes 0-999/1000"], body: file),
        .init(status: 206, headers: ["Content-Range": "bytes 0-99/100000"], body: file),
    ]
    for reply in replies {
        let server = StubServer { _ in reply }
        let folder = root()
        let d = downloader(["s1": server], root: folder)
        d.add([manifest("dune", total: 1000)])
        var most: Int64 = 0
        await eventually("\(reply.headers)") {
            most = max(most, d.downloads[0].bytes)
            return d.downloads[0].state == .stopped(.cantDownload)
        }
        #expect(most <= 1000 && server.requests.count == 1, "\(reply.headers)")
        #expect(DownloadStore(root: folder).scan().allSatisfy { $0.bytes <= 1000 && !$0.done }, "\(reply.headers)")
    }
}

/// "Sign In to <server> Again", then signed in (the accounts reload): it goes on by itself, not stuck saying so.
@Test @MainActor func signedInAgainGoesOn() async throws {
    let file = bytes(100_000)
    let server = StubServer { _ in .init(status: 401) }
    let d = downloader(["s1": server])
    d.add([manifest("dune", total: Int64(file.count))])
    await eventually { d.downloads[0].state == .stopped(.signIn) }
    server.answer(StubServer.file(file, lastModified: modified))
    d.retryWaiting()
    await eventually { d.downloads[0].state == .done }
}

/// A page in place of the file (a captive portal on plain HTTP, a proxy's sign-in) is neither written over the part
/// nor taken for a finished download: it waits, as when the server can't be reached.
@Test @MainActor func aWebPageIsNotTheFile() async throws {
    let file = bytes(400_000)
    let hold = Locked(true)
    let server = StubServer(handler: StubServer.file(file, lastModified: modified, chunk: 16 * 1024, hold: hold))
    let folder = root()
    let d = downloader(["s1": server], root: folder)
    d.add([manifest("dune", total: Int64(file.count))])
    let id = d.downloads[0].id
    await eventually { (d.download(id)?.bytes ?? 0) > 0 }
    d.pause(id)
    hold.value = false
    let kept = d.download(id)!.bytes
    let portal = Data("<html>Sign in to the Wi-Fi</html>".utf8)
    server.answer { _ in .init(headers: ["Content-Type": "text/html; charset=utf-8"], body: portal) }
    d.resume(id)
    await eventually { d.download(id)?.state == .waiting(.unreachable) }
    #expect(DownloadStore(root: folder).scan().map(\.bytes) == [kept])

    let fresh = downloader(["s1": server])
    fresh.add([manifest("arrival", total: Int64(portal.count))])
    await eventually { fresh.downloads[0].state == .waiting(.unreachable) }
}

@Test func sharedFreeSpaceKeepsTheReserveAndAccountsForOutstandingDownloads() {
    #expect(DownloadStore.availableSpace(free: 23_000_000_000, reserved: 2_000_000_000) == 1_000_000_000)
    #expect(DownloadStore.availableSpace(free: 20_000_000_000) == 0)
    #expect(DownloadStore.availableSpace(free: 19_000_000_000) == -1_000_000_000)
    #expect(DownloadStore.availableSpace(free: 0, reserved: Int64.max) == Int64.min)
}

@Test func smallerDownloadsRequestConvertedVideoWithoutReusingTheOriginalRange() throws {
    var download = DownloadManifest(itemID: "movie", serverID: "s1", sourceID: "version", container: "mp4", total: 100)
    download.lastModified = modified
    let client = JellyfinClient(baseURL: URL(string: "https://example.invalid")!,
        identity: ClientIdentity(deviceID: "test", deviceName: "Mac"), transport: FakeTransport { _ in (500, Data()) })
    let original = try Downloader.request(download, client: client, offset: 10)
    #expect(original.url?.path() == "/Items/version/Download")
    #expect(original.value(forHTTPHeaderField: "Range") == "bytes=10-")
    download.convertedBitrate = 2_000_000
    let smaller = try Downloader.request(download, client: client, offset: 10)
    #expect(smaller.url?.path() == "/Videos/movie/stream.mp4")
    #expect(smaller.url?.query()?.contains("MediaSourceId=version") == true)
    #expect(smaller.value(forHTTPHeaderField: "Range") == nil)
}

/// The 20 GB rule holds while a download runs, not only when it starts: a file bigger than the server first said,
/// or a disk that other apps fill meanwhile, makes it wait instead of eating into what is kept free.
@Test @MainActor func keepsTheRuleWhileDownloading() async throws {
    let file = bytes(400_000)
    // Sixteen seconds of file: two were over before a busy machine looked. The rule stops it long before the end.
    let server = StubServer(
        handler: StubServer.file(file, lastModified: modified, chunk: 1024, pause: .milliseconds(40)))
    let keep: Int64 = 20_000_000_000
    let free = Locked(keep + 100_000)
    let d = downloader(["s1": server], free: { free.value })
    // The server said 10 bytes; the answer says 400 KB, more than the disk can give beyond 20 GB.
    d.add([manifest("dune", total: 10)])
    let id = d.downloads[0].id
    await eventually { if case .waiting(.space) = d.download(id)?.state { true } else { false } }
    #expect(d.download(id)?.manifest.total == Int64(file.count))

    free.value = keep + 10_000_000
    d.retryWaiting()
    await eventually { (d.download(id)?.bytes ?? 0) > 0 }
    #expect(d.download(id)?.state == .downloading)
    free.value = keep - 1
    await eventually { if case .waiting(.space) = d.download(id)?.state { true } else { false } }
    #expect(d.download(id)!.bytes < Int64(file.count))
}

/// "Ready in" waits for 10 s of measured rate: a download's first moments (a connection still getting up to speed)
/// say nothing honest about the hours left.
@Test func rateWaitsForTenSeconds() {
    let start = ContinuousClock.now
    #expect(Downloader.rate(from: (start, 1_000), bytes: 50_000_000, now: start + .seconds(9)) == nil)
    #expect(Downloader.rate(from: (start, 1_000), bytes: 20_001_000, now: start + .seconds(10)) == 2_000_000)
}

/// Asked for the whole file, a 206 that isn't it from its start is no file at all: given up, never asked for again
/// and again.
@Test @MainActor func aBadRangeFromTheStartStops() async throws {
    let server = StubServer { _ in .init(status: 206, body: Data(count: 10)) }
    let d = downloader(["s1": server])
    d.add([manifest("dune", total: 10)])
    await eventually { d.downloads[0].state == .stopped(.cantDownload) }
    #expect(server.requests.count == 1)
}

/// A part file that is a symlink (planted in the folder) is never written through: what it points at stays as it was.
@Test @MainActor func aSymlinkedPartIsNotWrittenThrough() async throws {
    let folder = root()
    let store = DownloadStore(root: folder)
    let m = manifest("dune", total: 10)
    try store.create(m)
    let victim = root()
    try Data("precious".utf8).write(to: victim)
    defer { try? FileManager.default.removeItem(at: victim) }
    try FileManager.default.removeItem(at: store.partURL(m))
    try FileManager.default.createSymbolicLink(at: store.partURL(m), withDestinationURL: victim)
    let server = StubServer { _ in .init(headers: ["Content-Length": "10"], body: Data(count: 10)) }
    let d = downloader(["s1": server], root: folder)
    await eventually { d.downloads.first?.state == .stopped(.cantSave) }
    #expect(try Data(contentsOf: victim) == Data("precious".utf8))
}

/// A folder that can't be made here is this Mac's failure, never put on a server nobody asked.
@Test @MainActor func aFolderThatCantBeMadeIsNotTheServersFault() async throws {
    let file = root()
    try Data().write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    let server = StubServer { _ in .init(body: Data(count: 10)) }
    let d = downloader(["s1": server], root: file)
    d.add([manifest("dune", total: 10)])
    #expect(d.downloads.map(\.state) == [.stopped(.cantSave)] && server.requests.isEmpty)
}

/// A server without its sign-in is away, or hasn't said who it is since launch: nothing is sent to its address, and the
/// download waits for it rather than ask for a sign-in.
@Test @MainActor func aServerWithoutItsSignInIsWaitedFor() async {
    let file = bytes(1_000)
    let server = StubServer(handler: StubServer.file(file, lastModified: modified))
    var token: String?
    let d = Downloader(store: DownloadStore(root: root()), configuration: StubServer.configuration, freeSpace: { 1_000_000_000_000 },
        retryDelays: [.seconds(60)], client: { _ in
            JellyfinClient(baseURL: server.baseURL, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: token,
                transport: FakeTransport { _ in (500, Data()) })
        })
    d.add([manifest("dune", total: Int64(file.count))])
    #expect(d.downloads.map(\.state) == [.waiting(.unreachable)] && server.requests.isEmpty)
    token = "T"
    d.retryWaiting()
    await eventually { d.downloads[0].state == .done }
}
