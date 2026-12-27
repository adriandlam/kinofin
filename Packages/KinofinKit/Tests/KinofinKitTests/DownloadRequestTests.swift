import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

private let gb: Int64 = 1_000_000_000

private func client() -> JellyfinClient {
    JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: FakeTransport { _ in (500, Data()) })
}

/// The original file (the ruling: never a server-converted copy), by its source: an alternate version's source id is
/// its own item id. The token goes in the header, never in the address.
@Test func downloadsTheOriginal() throws {
    let request = try client().downloadRequest(sourceID: "m2")
    #expect(request.url?.absoluteString == "https://jellyfin.example.com/Items/m2/Download")
    #expect(request.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"T\"") == true)
    #expect(request.value(forHTTPHeaderField: "Range") == nil)
    #expect(try client().downloadRequest(sourceID: "../x").url?.path(percentEncoded: true) == "/Items/%2E%2E%2Fx/Download")
}

/// A resume asks for the rest, only if the file is the one the first part came from.
@Test func resumeSendsRangeAndIfRange() throws {
    let request = try client().downloadRequest(sourceID: "m2", from: 1000, ifRange: "Wed, 02 Dec 2026 10:00:00 GMT")
    #expect(request.value(forHTTPHeaderField: "Range") == "bytes=1000-")
    #expect(request.value(forHTTPHeaderField: "If-Range") == "Wed, 02 Dec 2026 10:00:00 GMT")
}

@MainActor private func downloader(free: Int64) throws -> Downloader {
    let server = StubServer { _ in .init(pause: .seconds(60)) }
    let c = JellyfinClient(
        baseURL: server.baseURL, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T",
        transport: FakeTransport { _ in (500, Data()) })
    let root = FileManager.default.temporaryDirectory.appending(path: "kinofin-downloads-\(UUID().uuidString)")
    return Downloader(
        store: DownloadStore(root: root), configuration: StubServer.configuration, freeSpace: { free }, client: { _ in c })
}

private func manifest(_ item: String, server: String = "s1", total: Int64) -> DownloadManifest {
    DownloadManifest(itemID: item, serverID: server, sourceID: item, container: "mkv", total: total)
}

/// 20 GB of the disk always stays free: a download that would cross it waits and says by how much.
@Test @MainActor func waitsWhenTooBig() throws {
    let d = try downloader(free: 61 * gb)
    let short = d.add([manifest("dune", total: 58 * gb)])
    #expect(short == .space(needed: 58 * gb, free: 41 * gb))
    #expect(d.downloads.map(\.state) == [.waiting(.space(needed: 58 * gb, free: 41 * gb))])
}

/// A season is checked as a whole at the click; then each episode starts as it fits, so they never overshoot together.
@Test @MainActor func seasonCheckedAsAWhole() throws {
    let d = try downloader(free: 30 * gb)
    let short = d.add([manifest("e1", total: 4 * gb), manifest("e2", total: 4 * gb), manifest("e3", total: 4 * gb)])
    #expect(short == .space(needed: 12 * gb, free: 10 * gb))
    #expect(d.downloads.map(\.state) == [.downloading, .queued, .waiting(.space(needed: 4 * gb, free: 2 * gb))])
}

/// Two servers download side by side: the second checks against what the first still needs.
@Test @MainActor func parallelDownloadsReserveSpace() throws {
    let d = try downloader(free: 30 * gb)
    #expect(d.add([manifest("a", server: "s1", total: 8 * gb)]) == nil)
    #expect(d.add([manifest("b", server: "s2", total: 8 * gb)]) == .space(needed: 8 * gb, free: 2 * gb))
    #expect(d.downloads.map(\.state) == [.downloading, .waiting(.space(needed: 8 * gb, free: 2 * gb))])
}

/// A server's sizes can be anything up to Int64.max: summed, as a season or as what is on its way, they wait for space
/// instead of trapping.
@Test @MainActor func hugeSizesNeverTrap() throws {
    let d = try downloader(free: 30 * gb)
    #expect(d.add([manifest("a", total: .max), manifest("b", total: .max)]) == .space(needed: .max, free: 10 * gb))
    #expect(d.downloads.map(\.state) == Array(repeating: .waiting(.space(needed: .max, free: 10 * gb)), count: 2))
    #expect([Int64.max, .max, -1].sizeSum() == .max && [Int64(4), -1, 5].sizeSum() == 9)

    let store = DownloadStore(root: FileManager.default.temporaryDirectory.appending(path: "kinofin-downloads-\(UUID().uuidString)"))
    for id in ["a", "b"] {
        try store.create(DownloadManifest(itemID: id, serverID: "s1", sourceID: id, container: "mkv", total: .max, paused: true))
    }
    let paused = Downloader(store: store, configuration: StubServer.configuration, freeSpace: { 0 }, client: { _ in nil })
    #expect(paused.add([manifest("c", total: 1)]) == .space(needed: 1, free: 0))
}
