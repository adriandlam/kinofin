import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit

/// What a kept show of Alex's has in line while Robin uses this Mac (`Downloader.rests`). It came down with Robin's sign-in,
/// for somebody who never asked, or was refused as theirs: the iPhone's queue has always left it for its own person.
@MainActor @Suite final class RestingDownloadsTests {
    private let folder = temporaryDirectory()
    private let hold = Locked(false)
    private let files: StubServer
    private var user: String? = "alex"
    private static let film = Data(count: 100_000)

    init() {
        files = StubServer(
            handler: StubServer.file(
                Self.film, lastModified: "Wed, 02 Dec 2026 10:00:00 GMT", chunk: 16 * 1024, hold: hold))
    }
    deinit { try? FileManager.default.removeItem(at: folder) }

    private var store: DownloadStore { DownloadStore(root: folder) }
    private func mac(free: Int64 = 1_000_000_000_000) -> Downloader {
        let api = FakeTransport { request in
            guard request.url?.path == "/System/Info/Public" else { return (404, Data()) }
            return (200, Data(#"{"Id":"bristol","ServerName":"Bristol","Version":"12.4.0"}"#.utf8))
        }
        let address = files.baseURL
        return Downloader(
            store: store, configuration: StubServer.configuration, freeSpace: { free }, retryDelays: [.seconds(3_600)],
            client: { [weak self] _ in
                self?.user.map {
                    JellyfinClient(
                        baseURL: address, identity: ClientIdentity(deviceID: "d", deviceName: "Mac"), token: "T-\($0)",
                        userID: $0, transport: api)
                }
            })
    }
    /// Asked for in this order, a second apart. `keeper`: whose kept show put them in line.
    private func manifests(_ ids: String..., keeper: String? = nil, from: Int = 0, total: Int64? = nil)
        -> [DownloadManifest]
    {
        ids.enumerated().map { at, id in
            var manifest = DownloadManifest(
                itemID: id, serverID: "bristol", sourceID: id, container: "mkv",
                total: total ?? Int64(Self.film.count), ruleID: keeper == nil ? nil : "bristol/show",
                addedAt: Date(timeIntervalSince1970: Double(from + at)))
            manifest.ownerUserID = keeper
            return manifest
        }
    }
    /// Switch User, as the Mac follows it.
    private func switchUser(to person: String?, on mac: Downloader) {
        user = person
        mac.retryWaiting()
    }
    private func state(_ id: String, _ mac: Downloader) -> DownloadState? { mac.download("bristol/\(id)")?.state }
    /// Each file asked for, and whose sign-in asked.
    private var fetched: [String] {
        files.requests.map { request in
            let person = ["alex", "robin"].first {
                request.value(forHTTPHeaderField: "Authorization")?.contains("T-\($0)") == true
            }
            return "\(request.url?.pathComponents.dropLast().last ?? "") as \(person ?? "nobody")"
        }
    }

    /// The one coming in is Alex's own transfer and goes on. The rest keep their place, also one put next, and Robin's film
    /// behind it comes. Another launch as Robin leaves them too; back as Alex they come as they were.
    @Test func theyWaitForTheirOwnPerson() async {
        hold.value = true
        var mac = mac()
        mac.add(manifests("e1", "e2", "e3", keeper: "alex"))
        await waitUntil { mac.downloads[0].bytes > 0 }
        mac.downloadNext(["bristol/e2"])
        switchUser(to: "robin", on: mac)
        mac.add(manifests("film", from: 3))
        hold.value = false
        await waitUntil { state("film", mac) == .done }
        #expect(state("e1", mac) == .done && state("e2", mac) == .queued && state("e3", mac) == .queued)
        #expect(fetched == ["e1 as alex", "film as robin"])

        mac = self.mac()
        mac.add(manifests("other", from: 4))
        await waitUntil { state("other", mac) == .done }
        #expect(state("e2", mac) == .queued && state("e3", mac) == .queued)
        switchUser(to: "alex", on: mac)
        await waitUntil { mac.downloads.allSatisfy { $0.state == .done } }
        #expect(fetched.dropFirst(2) == ["other as robin", "e2 as alex", "e3 as alex"])
    }

    /// They say Queued, as room has nothing to do with it, and what Robin adds gets the room they would have had.
    @Test(arguments: [0, 21]) func theyTakeNoRoom(limit: Int) {
        let mac = mac(free: DownloadStore.keepFree + 25_000_000_000)
        mac.limit = limit
        // It plays from there: nothing starts.
        mac.streamingServer = "bristol"
        mac.add(manifests("e1", "e2", "e3", keeper: "alex", total: 10_000_000_000))
        #expect(mac.downloads.map(\.state.isOutOfSpace) == [false, false, true])
        switchUser(to: "robin", on: mac)
        #expect(mac.add(manifests("a", "b", from: 3, total: 10_000_000_000)) == nil)
        #expect(mac.downloads.map(\.manifest.itemID) == ["a", "b", "e1", "e2", "e3"])
        #expect(mac.downloads.allSatisfy { $0.state == .queued })
    }

    /// A button pressed on one, or the same show kept by Robin too: it comes now, as Robin's own, and Alex's kept show
    /// doesn't take it away again.
    @Test(arguments: ["Resume", "Download Now", "Download Next", "Keep Next"])
    func whoAsksForOneGetsIt(press: String) async throws {
        let mac = mac()
        mac.streamingServer = "bristol"
        mac.add(manifests("e1", "e2", keeper: "alex"))
        switchUser(to: "robin", on: mac)
        mac.streamingServer = nil
        #expect(state("e2", mac) == .queued && fetched.isEmpty)
        switch press {
        case "Resume":
            mac.pause("bristol/e2")
            mac.resume("bristol/e2")
        case "Download Now": mac.downloadNow("bristol/e2")
        case "Download Next": mac.downloadNext(["bristol/e2"])
        default: mac.add(manifests("e2", keeper: "robin", from: 2))
        }
        await waitUntil { state("e2", mac) == .done }
        #expect(state("e1", mac) == .queued && fetched == ["e2 as robin"] && mac.downloads.count == 2)
        let saved = try #require(store.manifest(serverID: "bristol", itemID: "e2"))
        let kept = press == "Keep Next"
        #expect(saved.ownerUserID == (kept ? "robin" : nil) && saved.ruleID == (kept ? "bristol/show" : nil))
        #expect(store.scan().map(\.manifest) == mac.downloads.map(\.manifest))
    }

    /// Alex let it use his hotspot. Robin, who resumes it, didn't.
    @Test func downloadNowIsHisWhoPressedIt() async throws {
        let mac = mac()
        mac.streamingServer = "bristol"
        mac.add(manifests("e1", keeper: "alex"))
        mac.downloadNow("bristol/e1")
        #expect(mac.downloads[0].manifest.anyNetwork == true)
        switchUser(to: "robin", on: mac)
        mac.pause("bristol/e1")
        mac.resume("bristol/e1")
        #expect(mac.downloads[0].manifest.anyNetwork == nil)
        #expect(store.manifest(serverID: "bristol", itemID: "e1")?.anyNetwork == nil)
        switchUser(to: "alex", on: mac)
        mac.downloadNow("bristol/e1")
        #expect(store.manifest(serverID: "bristol", itemID: "e1")?.anyNetwork == true)
    }

    /// Resume All asks for no one of them: Alex's stay Alex's, and wait for him.
    @Test func resumeAllLeavesThemAsTheyAre() async {
        let mac = mac()
        mac.streamingServer = "bristol"
        mac.add(manifests("e1", "e2", keeper: "alex"))
        switchUser(to: "robin", on: mac)
        mac.streamingServer = nil
        for download in mac.downloads { mac.pause(download.id) }
        for download in mac.downloads { mac.resume(download.id, asked: false) }
        #expect(mac.downloads.allSatisfy { $0.state == .queued && mac.rests($0) } && fetched.isEmpty)
        switchUser(to: "alex", on: mac)
        await waitUntil { mac.downloads.allSatisfy { $0.state == .done } }
        #expect(fetched == ["e1 as alex", "e2 as alex"])
    }

    /// Alex asked for the season too, with E1 and E2 of it in line for the show he keeps. It comes whole and in its order
    /// whoever is here, as all that is asked for by hand does: it came without those two. They still go with his show.
    @Test func aSeasonAskedForComesWhole() async throws {
        let mac = mac()
        mac.streamingServer = "bristol"
        mac.add(manifests("e1", "e2", keeper: "alex"))
        mac.putWithSeason(["bristol/e1", "bristol/e2"])
        mac.add(manifests("e3", from: 2))
        switchUser(to: "robin", on: mac)
        mac.streamingServer = nil
        await waitUntil { mac.downloads.allSatisfy { $0.state == .done } }
        #expect(fetched == ["e1 as robin", "e2 as robin", "e3 as robin"])
        let saved = try #require(store.manifest(serverID: "bristol", itemID: "e2"))
        #expect(saved.ownerUserID == "alex" && saved.ruleID == "bristol/show")
    }

    /// With nobody on its server it waits for that, as ever, and what names nobody is everybody's.
    @Test func theRestGoOnAsBefore() async {
        let mac = mac()
        mac.streamingServer = "bristol"
        mac.add(manifests("e1", keeper: "alex") + manifests("film", from: 1))
        user = nil
        mac.streamingServer = nil
        #expect(mac.downloads.allSatisfy { $0.state == .waiting(.unreachable) })
        switchUser(to: "robin", on: mac)
        await waitUntil { state("film", mac) == .done }
        #expect(state("e1", mac) == .queued && fetched == ["film as robin"])
    }
}
