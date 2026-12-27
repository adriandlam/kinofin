import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit

/// Download Now is for the download it is chosen on. Removed and downloaded again, the title waits for Wi-Fi as any
/// other: it went over the hotspot without a word.
@Test @MainActor func downloadNowGoesWithItsDownload() async throws {
    let file = Data(count: 10_000), serve = StubServer.file(file, lastModified: "Wed, 02 Dec 2026 10:00:00 GMT")
    let server = StubServer { request in
        request.allowsExpensiveNetworkAccess ? serve(request) : .init(error: URLError(.notConnectedToInternet,
            userInfo: [NSURLErrorNetworkUnavailableReasonKey: URLError.NetworkUnavailableReason.expensive.rawValue]))
    }
    let client = JellyfinClient(
        baseURL: server.baseURL, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T",
        transport: FakeTransport { _ in (404, Data()) })
    let folder = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: folder) }
    let downloads = Downloader(
        store: DownloadStore(root: folder), configuration: StubServer.configuration,
        freeSpace: { 1_000_000_000_000 }, client: { _ in client })
    let film = DownloadManifest(
        itemID: "film", serverID: "s1", sourceID: "film", container: "mkv", total: Int64(file.count))
    func waitsForWiFi() async { await waitUntil { downloads.downloads.first?.state == .waiting(.wifi) } }

    downloads.add([film])
    await waitsForWiFi()
    downloads.downloadNow("s1/film")
    await waitUntil { downloads.downloads.first?.state == .done }
    downloads.remove("s1/film")
    downloads.add([film])
    await waitsForWiFi()

    // Behind an Undo card and then deleted, the same.
    downloads.downloadNow("s1/film")
    await waitUntil { downloads.downloads.first?.state == .done }
    let taken = try #require(downloads.detach("s1/film"))
    DownloadStore(root: folder).remove(taken.manifest)
    downloads.add([film])
    await waitsForWiFi()
}
