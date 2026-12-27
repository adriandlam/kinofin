import Foundation
import KinofinKit
@testable import KinofinModels
import KinofinTestSupport
import Testing

private let gb: Int64 = 1_000_000_000

/// Settings › Downloads › Storage Limit: at it new downloads wait and say why, and nothing is ever deleted for it.
@MainActor @Suite struct DownloadLimitTests {
    private let store = DownloadStore(root: temporaryDirectory(), freeSpace: { 1_000 * gb })
    /// Takes every request and stops after a byte, so what starts stays under way at its full size.
    private let server = StubServer { _ in .init(body: Data(count: 1), pause: .seconds(60)) }
    private var client: JellyfinClient {
        JellyfinClient(
            baseURL: server.baseURL, identity: ClientIdentity(deviceID: "D", deviceName: "Device"), token: "T", userID: "u",
            transport: FakeTransport { _ in (404, Data()) })
    }

    private func film(_ id: String, _ size: Int64) -> BaseItem {
        var item = BaseItem(id: id, name: id, serverID: "s", type: .movie)
        item.mediaSources = [MediaSource(id: id, container: "mkv", supportsDirectPlay: true, size: size * gb)]
        return item
    }

    private func manifest(_ id: String, _ size: Int64) -> DownloadManifest {
        DownloadManifest(itemID: id, serverID: "s", sourceID: id, container: "mkv", total: size * gb)
    }

    @Test func whicheverRunsOutFirstCounts() {
        // Of 100 GB free, 20 are the disk's own.
        func room(used: Int64, reserved: Int64 = 0, limit: Int) -> DownloadRoom {
            DownloadRoom(free: 100 * gb, reserved: reserved * gb, used: used * gb, limit: limit)
        }
        #expect(room(used: 900, limit: 0).bytes == 80 * gb && !room(used: 900, limit: 0).limited)
        #expect(room(used: 3, reserved: 1, limit: 10).bytes == 6 * gb)
        #expect(room(used: 4, limit: 10).wait(for: 6 * gb) == nil)
        #expect(room(used: 4, limit: 10).wait(for: 6 * gb + 1) == .limit)
        #expect(room(used: 4, limit: 250).wait(for: 81 * gb) == .space(needed: 81 * gb, free: 80 * gb))
        // More is here than a limit set since then allows; and a file of unknown size waits as well.
        #expect(room(used: 40, limit: 10).bytes == -30 * gb && room(used: 40, limit: 10).wait(for: 0) == .limit)
        // A server can send any size.
        #expect(DownloadRoom(free: .max, reserved: .max, used: .max, limit: .max).wait(for: .max) != nil)
    }

    @Test func theMacsDownloadsWaitAtTheLimit() throws {
        let client = client
        func opened(limit: Int) -> Downloader {
            Downloader(
                store: store, configuration: StubServer.configuration, freeSpace: { 1_000 * gb }, limit: limit,
                client: { _ in client })
        }
        var mac = opened(limit: 10)
        #expect(mac.add([manifest("a", 6)]) == nil && mac.add([manifest("b", 6)]) == .limit)
        #expect(mac.add([manifest("c", 3)]) == nil)
        #expect(mac.downloads.map(\.state) == [.downloading, .waiting(.limit), .queued])
        // The same after a relaunch, and for one paused meanwhile and resumed.
        mac.pause("s/c")
        mac = opened(limit: 10)
        #expect(mac.downloads.map(\.manifest.itemID) == ["a", "b", "c"])
        #expect(mac.downloads.map(\.state) == [.downloading, .waiting(.limit), .paused])
        mac.limit = 7
        mac.resume("s/c")
        #expect(mac.downloads.map(\.state) == [.downloading, .waiting(.limit), .waiting(.limit)])
        // Each counts what is ahead of it.
        mac.limit = 12
        #expect(mac.downloads.map(\.state) == [.downloading, .queued, .waiting(.limit)])
        mac.limit = 25
        #expect(mac.downloads.map(\.state) == [.downloading, .queued, .queued])
        // Lower than what is under way: that goes on, and what is only in line waits.
        mac.limit = 5
        #expect(mac.downloads.map(\.state) == [.downloading, .waiting(.limit), .waiting(.limit)])
        mac.remove("s/a")
        #expect(mac.downloads.map(\.state) == [.waiting(.limit), .downloading])
        mac.limit = 0
        #expect(mac.downloads.map(\.state) == [.queued, .downloading] && store.scan(tidy: false).count == 2)
    }

    @Test func thePhonesDownloadsWaitAtTheLimit() async throws {
        let defaults = testDefaults(suiteName: "download-limit-\(UUID())")!
        let phone = TouchDownloads(
            store: store, defaults: defaults, configuration: StubServer.configuration, retryAfter: .seconds(3_600))
        defer { phone.removeAll() }
        phone.servers = [SignedInServer(id: "s", name: "Bristol", client: client)]
        phone.limit = 10
        #expect(Preferences(defaults: defaults).downloadLimit == 10)
        phone.add(items: [film("a", 6)], serverID: "s", copy: .original)
        await waitUntil { phone.downloads[0].state == .downloading }
        #expect(phone.storage(items: [film("b", 4)], serverID: "s").fits(.original))
        let short = phone.storage(items: [film("b", 6)], serverID: "s")
        #expect(!short.fits(.original) && short.short == "Storage Limit Reached")
        #expect(short.tooLittle(for: .original) == "Raise it in Settings › Downloads.")
        // Kept with its show, it is added without a question, and waits behind the one under way.
        phone.add(items: [film("b", 6)], serverID: "s", copy: .original, ruleID: "rule")
        phone.pause("s/a")
        await waitUntil { phone.downloads[1].state == .downloading }
        phone.resume("s/a")
        phone.pause("s/b")
        await waitUntil { phone.downloads[0].state == .downloading }
        phone.limit = 5
        phone.resume("s/b")
        #expect(phone.downloads.count == 2 && phone.downloads[0].state == .downloading)
        phone.remove("s/a")
        await waitUntil { phone.downloads[0].state == .waiting(.limit) }
        #expect(phone.downloads.map(\.state) == [.waiting(.limit)])
        phone.limit = 0
        await waitUntil { phone.downloads[0].state == .downloading }
        #expect(phone.downloads.map(\.state) == [.downloading])
    }

    @Test func whatWaitsForItSaysSo() {
        let waiting = Download(manifest: manifest("a", 6), bytes: 0, state: .waiting(.limit))
        #expect(DownloadRules.status(waiting, server: "Bristol") == "Storage Limit Reached")
        #expect(DownloadRules.waitingLine(.limit, server: "Bristol") == "Storage Limit Reached")
        let row = DownloadGroup.groups([waiting], item: { _ in film("a", 6) }, coming: true)[0]
        #expect(row.line(server: "Bristol") == "Storage Limit Reached")
        #expect(waiting.state.isOutOfSpace && !DownloadRules.offersDownloadNow(waiting.state))
        #expect(DownloadRules.limits.prefix(3).map(DownloadRules.limitTitle) == ["No Limit", "10 GB", "25 GB"])
    }
}
