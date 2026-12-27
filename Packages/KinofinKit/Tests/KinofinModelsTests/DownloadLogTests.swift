import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit
@testable import KinofinModels

/// A download that fails leaves a line for the report, on the Mac and on the iPhone: why, what the server said, and what
/// was asked for. Never which title, nor where.
@MainActor @Suite struct DownloadLogTests {
    @Test func theLineSaysWhyAndNotWhat() {
        func line(_ state: DownloadState, _ status: Int?, smaller: Bool = false, fromPart: Bool = false) -> String? {
            var manifest = manifest("voyage")
            if smaller { manifest.convertedBitrate = 4_000_000 }
            return DownloadLog.line(
                Download(manifest: manifest, bytes: 0, state: state), status: status, fromPart: fromPart)
        }
        #expect(line(.stopped(.gone), 404) == "Failed: gone, original, status 404")
        #expect(line(.stopped(.signIn), 401, smaller: true) == "Failed: signIn, smaller, status 401")
        #expect(line(.stopped(.cantSave), 206, fromPart: true) == "Failed: cantSave, original, from a part, status 206")
        #expect(line(.waiting(.unreachable), nil, smaller: true) == "Failed: unreachable, smaller")
        #expect(line(.waiting(.space(needed: 5, free: 1)), 200) == "Failed: space, original, status 200")
        for goesOn in [DownloadState.queued, .downloading, .startingOver, .paused, .done] {
            #expect(line(goesOn, 200) == nil)
        }
    }

    /// Each refusal has a status of its own, which finds its lines among the other tests'.
    @Test func bothEnginesSayIt() async {
        await staysAway("mac", status: 590)
        await staysAway("phone", status: 591)
        #expect(await refusesTheRest("mac", status: 491))
        // On a nearly full disk macOS can throw away what this engine has, and then it asks for all of it.
        let wentOn = await refusesTheRest("phone", status: 492)

        let log = DiagnosticsReport.recentErrors(limit: .max)
        func lines(_ status: Int) -> [String] {
            log.filter { $0.hasSuffix("status \(status)") }.map {
                String($0.split(separator: " downloads: ").last ?? "")
            }
        }
        #expect(lines(590) == ["Failed: unreachable, original, status 590"])
        #expect(lines(591) == ["Failed: unreachable, original, status 591"])
        #expect(lines(491) == ["Failed: cantDownload, original, from a part, status 491"])
        #expect(lines(492) == ["Failed: cantDownload, original, \(wentOn ? "from a part, " : "")status 492"])
    }

    /// A server that is off fails every title of its queue, again and again. The report has twenty lines: this takes one.
    private func staysAway(_ engine: String, status: Int) async {
        let store = store()
        defer { try? FileManager.default.removeItem(at: store.root) }
        let server = StubServer { _ in .init(status: status) }
        if engine == "mac" {
            let downloader = mac(server, store)
            downloader.add(["a", "b", "c"].map(manifest))
            await waitUntil { server.requests.count > 6 }
            for download in downloader.downloads { downloader.remove(download.id) }
        } else {
            let model = phone(server, store)
            model.add(items: ["a", "b", "c"].map(film), serverID: "s1", copy: .original)
            await waitUntil { server.requests.count > 6 }
            for download in model.downloads { model.remove(download.id) }
        }
    }

    /// Paused with some of it here, then refused as the rest is asked for. False when all of it was.
    private func refusesTheRest(_ engine: String, status: Int) async -> Bool {
        let store = store()
        let hold = Locked(true)
        defer {
            hold.value = false
            try? FileManager.default.removeItem(at: store.root)
        }
        let server = StubServer(
            handler: StubServer.file(
                Data(count: 1_000_000), lastModified: "Wed, 02 Dec 2026 10:00:00 GMT", chunk: 16 * 1024, hold: hold))
        if engine == "mac" {
            let downloader = mac(server, store)
            downloader.add([manifest("a")])
            await waitUntil { (downloader.downloads.first?.bytes ?? 0) > 0 }
            downloader.pause("s1/a")
            server.answer { _ in .init(status: status) }
            downloader.resume("s1/a")
            await waitUntil { downloader.downloads.first?.state == .stopped(.cantDownload) }
        } else {
            let model = phone(server, store)
            model.add(items: [film("a")], serverID: "s1", copy: .original)
            await waitUntil { (model.downloads.first?.bytes ?? 0) > 0 }
            await withCheckedContinuation { done in model.pause(["s1/a"]) { done.resume() } }
            server.answer { _ in .init(status: status) }
            model.resume("s1/a")
            await waitUntil { model.downloads.first?.state == .stopped(.cantDownload) }
        }
        return server.requests.last?.value(forHTTPHeaderField: "Range") != nil
    }

    // MARK: What the engines need

    private func store() -> DownloadStore {
        DownloadStore(root: temporaryDirectory(), freeSpace: { 1_000_000_000_000 })
    }

    /// It says who it is, and who is signed in, which a refusal makes both engines ask. It knows nothing else.
    private func client(_ server: StubServer) -> JellyfinClient {
        let itself = Data(#"{"Id":"s1","ServerName":"Leeds","Version":"12.4.0"}"#.utf8)
        return JellyfinClient(
            baseURL: server.baseURL, identity: ClientIdentity(deviceID: "D", deviceName: "Device"), token: "T",
            userID: "u",
            transport: FakeTransport {
                ["/System/Info/Public", "/Users/Me"].contains($0.url?.path) ? (200, itself) : (404, Data())
            })
    }

    private func mac(_ server: StubServer, _ store: DownloadStore) -> Downloader {
        let client = client(server)
        return Downloader(
            store: store, configuration: StubServer.configuration, freeSpace: { 1_000_000_000_000 },
            retryDelays: [.milliseconds(20)], client: { _ in client })
    }

    private func phone(_ server: StubServer, _ store: DownloadStore) -> TouchDownloads {
        let model = TouchDownloads(
            store: store, defaults: testDefaults(suiteName: "download-log-\(UUID().uuidString)")!,
            configuration: StubServer.configuration, retryAfter: .milliseconds(20))
        model.servers = [SignedInServer(id: "s1", name: "Leeds", client: client(server))]
        return model
    }

    private func film(_ id: String) -> BaseItem {
        var item = BaseItem(id: id, name: "The Long Voyage", serverID: "s1", type: .movie)
        item.mediaSources = [MediaSource(id: id, container: "mkv", supportsDirectPlay: true, size: 1_000_000)]
        return item
    }

    private func manifest(_ id: String) -> DownloadManifest {
        DownloadManifest(itemID: id, serverID: "s1", sourceID: id, container: "mkv", total: 1_000_000)
    }
}
