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

/// Kept in memory only, it was forgotten when Kinofin was closed: the download waited for Wi-Fi at the next launch. Once the
/// film is here nothing is left of it.
@Test @MainActor func downloadNowOutlivesTheApp() async throws {
    let file = Data(count: 10_000)
    let serve = StubServer.file(file, lastModified: "Wed, 02 Dec 2026 10:00:00 GMT")
    let server = StubServer { request in
        request.allowsExpensiveNetworkAccess
            ? serve(request)
            : .init(
                error: URLError(
                    .notConnectedToInternet,
                    userInfo: [
                        NSURLErrorNetworkUnavailableReasonKey: URLError.NetworkUnavailableReason.expensive.rawValue
                    ]))
    }
    let client = JellyfinClient(
        baseURL: server.baseURL, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T",
        // It says who it is, as a server is asked after a launch.
        transport: FakeTransport { _ in (200, Data(#"{"Id":"s1","ServerName":"Bristol","Version":"12.4.0"}"#.utf8)) })
    let folder = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: folder) }
    func launch(away: Bool) -> Downloader {
        Downloader(
            store: DownloadStore(root: folder), configuration: StubServer.configuration,
            freeSpace: { 1_000_000_000_000 }, client: { _ in away ? nil : client })
    }
    let first = launch(away: true)
    first.add([
        DownloadManifest(itemID: "film", serverID: "s1", sourceID: "film", container: "mkv", total: Int64(file.count))
    ])
    first.downloadNow("s1/film")

    let second = launch(away: false)
    second.retryWaiting()
    await waitUntil { [.done, .waiting(.wifi)].contains(second.downloads.first?.state) }
    #expect(second.downloads.first?.state == .done)
    #expect(DownloadStore(root: folder).scan().map(\.manifest.anyNetwork) == [nil])
}
