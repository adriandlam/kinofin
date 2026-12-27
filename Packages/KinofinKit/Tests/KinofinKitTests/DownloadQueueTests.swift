import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit

/// A download added while its server is away, and Download Next: the Mac's queue, and what of both is on the disk. The
/// iPhone's queue is in `QueuedDownloadsTests`.
@MainActor @Suite final class DownloadQueueTests {
    private let folder = temporaryDirectory()
    /// Who is at the server's address; nil, nobody.
    private let who = Locked<String?>("bristol")
    /// Whether it lets Alex download.
    private let allows = Locked(true)
    private let hold = Locked(false)
    private let api: FakeTransport
    private let files: StubServer
    private static let film = Data((0..<100_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })

    init() {
        let who = who
        let allows = allows
        api = FakeTransport { request in
            guard let id = who.value else { throw JellyfinError.unreachable }
            return switch request.url?.path {
            case "/System/Info/Public": (200, Data(#"{"Id":"\#(id)","ServerName":"Bristol","Version":"12.4.0"}"#.utf8))
            case "/Users/Me": (200, Data(#"{"Policy":{"EnableContentDownloading":\#(allows.value)}}"#.utf8))
            default: (404, Data())
            }
        }
        files = StubServer(
            handler: StubServer.file(
                Self.film, lastModified: "Wed, 02 Dec 2026 10:00:00 GMT", chunk: 16 * 1024, hold: hold))
    }
    deinit { try? FileManager.default.removeItem(at: folder) }

    private var store: DownloadStore { DownloadStore(root: folder) }
    private var bristol: JellyfinClient {
        JellyfinClient(
            baseURL: files.baseURL, identity: ClientIdentity(deviceID: "d", deviceName: "Mac"), token: "t",
            userID: "alex", transport: api)
    }
    /// Kinofin opened on this Mac.
    private func mac(
        retry: Duration = .seconds(3_600), free: Int64 = 1_000_000_000_000,
        renewed: @escaping @MainActor ([DownloadManifest], JellyfinClient) async -> [DownloadManifest] = { _, _ in [] }
    ) -> Downloader {
        let client = bristol
        return Downloader(
            store: store, configuration: StubServer.configuration, freeSpace: { free },
            retryDelays: [retry], renewed: renewed,
            client: { $0 == "bristol" ? client : nil })
    }
    /// Asked for in this order, a second apart. `from`: how many were before them.
    private func manifests(_ ids: String..., rule: String? = nil, from: Int = 0) -> [DownloadManifest] {
        ids.enumerated().map { at, id in
            DownloadManifest(
                itemID: id, serverID: "bristol", sourceID: id, container: "mkv", total: Int64(Self.film.count),
                ruleID: rule,
                addedAt: Date(timeIntervalSince1970: Double(from + at)))
        }
    }
    private func order(_ mac: Downloader) -> [String] { mac.downloads.map(\.manifest.itemID) }
    /// The films asked for, in order.
    private var fetched: [String] { files.requests.compactMap { $0.url?.pathComponents.dropLast().last } }

    /// Nothing is asked of its address, least of all with the sign-in, before the server there has said who it is: not as
    /// it is added, not at the next launch, and not of another machine that has the address by then.
    @Test func addedWithNoServerItWaitsForItsOwn() async throws {
        who.value = nil
        var mac = mac()
        #expect(mac.add(manifests("film"), away: true) == .unreachable)
        #expect(mac.downloads.map(\.state) == [.waiting(.unreachable)] && api.requests.isEmpty)
        who.value = "another"
        mac.retryWaiting(only: "bristol")
        await waitUntil { api.requests.count == 1 && mac.downloads[0].state == .waiting(.unreachable) }
        mac = self.mac()
        await waitUntil { api.requests.count == 2 && mac.downloads[0].state == .waiting(.unreachable) }
        #expect(files.requests.isEmpty)
        #expect(api.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization")?.contains("Token") != true })

        who.value = "bristol"
        mac.retryWaiting(only: "leeds")
        #expect(mac.downloads[0].state == .waiting(.unreachable))
        mac.retryWaiting(only: "bristol")
        await waitUntil { mac.downloads[0].state == .done }
        #expect(fetched == ["film"] && api.requests.count == 3)
        #expect(try Data(contentsOf: store.fileURL(mac.downloads[0].manifest)) == Self.film)
        // It has said so: the next one doesn't ask again.
        mac.add(manifests("other", from: 1))
        await waitUntil { mac.downloads[1].state == .done }
        #expect(api.requests.count == 3)
    }

    /// The file can be gone by then, or the permission to download it: said as for any other.
    @Test(arguments: [(404, DownloadFailure.gone), (403, .forbidden), (401, .signIn)])
    func whatChangedMeanwhileIsSaidOnceItStarts(status: Int, failure: DownloadFailure) async {
        files.answer { _ in .init(status: status) }
        let mac = mac()
        mac.add(manifests("film"), away: true)
        #expect(mac.downloads[0].state == .waiting(.unreachable))
        mac.retryWaiting(only: "bristol")
        await waitUntil { mac.downloads[0].state == .stopped(failure) }
    }

    /// Without room it says that, as there is something to do about it. With room it waits for its server.
    @Test func withoutRoomItSaysThat() async {
        who.value = nil
        let mac = mac()
        mac.limit = 1
        var film = manifests("film")[0]
        film.total = 2_000_000_000
        #expect(mac.add([film], away: true) == .limit && mac.downloads[0].state == .waiting(.limit))
        mac.limit = 0
        await waitUntil { mac.downloads[0].state == .waiting(.unreachable) }
        #expect(files.requests.isEmpty)
    }

    /// What is coming in goes on, the last one pressed comes first, a show's episodes keep their order among themselves, and
    /// the next launch reads the same. `addedAt` tells a download from the next one of its title: it stays.
    @Test func downloadNextComesRightAfterWhatIsComingIn() async {
        hold.value = true
        let mac = mac()
        let asked = manifests("running", "film", "e1", "e2", "other")
        mac.add(asked)
        await waitUntil { mac.downloads[0].bytes > 0 }
        mac.downloadNext(["bristol/other"])
        #expect(order(mac) == ["running", "other", "film", "e1", "e2"])
        mac.downloadNext(["bristol/e2", "bristol/e1"])
        #expect(order(mac) == ["running", "e1", "e2", "other", "film"])
        #expect(mac.downloads.map(\.state) == [.downloading, .queued, .queued, .queued, .queued])
        let kept = store.scan().map(\.manifest)
        #expect(kept.map(\.itemID) == order(mac))
        #expect(kept.sorted { $0.addedAt < $1.addedAt }.map(\.itemID) == asked.map(\.itemID))
        hold.value = false
        await waitUntil { mac.downloads.allSatisfy { $0.state == .done } }
        #expect(fetched == ["running", "e1", "e2", "other", "film"])
    }

    /// It is weighed before those after it, which hold the room it waits for.
    @Test func putNextItGetsTheRoomOfThoseAfterIt() {
        let mac = mac(free: DownloadStore.keepFree + 40_000_000_000)
        // It plays from there: nothing starts.
        mac.streamingServer = "bristol"
        mac.add(
            manifests("a", "b", "c", "d", "e").map {
                var film = $0
                film.total = 10_000_000_000
                return film
            })
        #expect(mac.downloads.map(\.state.isOutOfSpace) == [false, false, false, false, true])
        mac.downloadNext(["bristol/e"])
        #expect(order(mac) == ["e", "a", "b", "c", "d"])
        #expect(mac.downloads.map(\.state.isOutOfSpace) == [false, false, false, false, true])
    }

    /// Asked for while a kept show has its first episodes in line, a season comes in as it airs. They still go with the show.
    @Test func aSeasonTakesAlongWhatItsShowKeeps() {
        let mac = mac()
        mac.streamingServer = "bristol"
        mac.add(manifests("film"))
        mac.add(manifests("e1", "e2", "other", rule: "bristol/show", from: 1))
        mac.putWithSeason(["bristol/film", "bristol/e1", "bristol/e2"])
        mac.add(manifests("e3", "e4", from: 4))
        #expect(order(mac) == ["film", "e1", "e2", "e3", "e4", "other"])
        #expect(
            mac.downloads.map(\.manifest.ruleID) == [nil, "bristol/show", "bristol/show", nil, nil, "bristol/show"])
        #expect(store.scan().map(\.manifest) == mac.downloads.map(\.manifest))
    }

    /// Its page can be weeks old by then, and its server has given the film another track since: it is asked for by the
    /// number that has now (`DownloadRules.renewed`), and once.
    @Test func aCopyToConvertHasTheSoundOfToday() async throws {
        let mac = mac(renewed: { waiting, _ in
            waiting.map {
                var film = $0
                film.audioIndex = 3
                return film
            }
        })
        var film = manifests("film")[0]
        (film.convertedBitrate, film.audioIndex) = (4_000_000, 2)
        mac.add([film], away: true)
        mac.retryWaiting(only: "bristol")
        await waitUntil { mac.downloads[0].state == .done }
        let request = try #require(
            files.requests.first?.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
        #expect(
            files.requests.count == 1 && request.queryItems?.first { $0.name == "AudioStreamIndex" }?.value == "3")
        #expect(store.scan().first?.manifest.audioIndex == 3)
    }

    /// The server said that this person can't download. The next launch still knows with the server away, and offers nothing.
    @Test func whoMayNotDownloadIsKnownAtTheNextLaunch() async {
        allows.value = false
        var mac = mac()
        await mac.learnRefusals(["bristol": bristol])
        who.value = nil
        mac = self.mac()
        await mac.learnRefusals(["bristol": bristol])
        #expect(mac.forbiddenServers == ["bristol"] && mac.downloads.isEmpty)
        (who.value, allows.value) = ("bristol", true)
        await mac.learnRefusals(["bristol": bristol])
        #expect(mac.forbiddenServers.isEmpty && store.refusals().isEmpty)
    }

    /// What a kept show added by itself comes after what the person asked for, until Download Next is pressed on it. Added
    /// with no server in reach, that all holds once it is back.
    @Test func whatIsKeptWithAShowComesLast() async {
        who.value = nil
        let mac = mac()
        mac.add(manifests("kept1", "kept2", rule: "bristol/show"), away: true)
        mac.add(manifests("film", from: 2), away: true)
        #expect(order(mac) == ["film", "kept1", "kept2"])
        mac.downloadNext(["bristol/kept2"])
        who.value = "bristol"
        mac.retryWaiting(only: "bristol")
        await waitUntil { mac.downloads.allSatisfy { $0.state == .done } }
        #expect(fetched == ["kept2", "film", "kept1"])
    }

    /// All that waits for a server tries again together. Each after a wait of its own, the first one added would go first.
    @Test func theOneThatComesNextIsTriedFirst() async {
        let mac = mac(retry: .milliseconds(100))
        mac.add(manifests("a", "b", "c"), away: true)
        mac.downloadNext(["bristol/c"])
        await waitUntil { mac.downloads.allSatisfy { $0.state == .done } }
        #expect(fetched == ["c", "a", "b"])
    }

    /// A manifest from an older build says nothing of a turn: first asked, first served, as then.
    @Test func olderManifestsKeepTheirOrder() throws {
        let (first, second) = (manifests("b")[0], manifests("a", from: 1)[0])
        for manifest in [second, first] { try store.create(manifest) }
        #expect(
            try !String(contentsOf: store.folder(first).appending(path: "download.json"), encoding: .utf8).contains(
                "turn"))
        #expect(store.scan().map(\.manifest) == [first, second])
    }

    /// Only a grid has shown its poster, wider than a download's tile asks for: that stands in while its server is away.
    @Test func aGridsPosterStandsInForTheOneThatIsNotKept() async throws {
        let disk = DiskImageCache(directory: folder)
        let poster = ImageRef(serverID: "bristol", itemID: "film", kind: .primary, tag: "t", maxWidth: 360)
        let loader = ImageLoader(
            cache: disk, transport: FakeTransport { _ in throw JellyfinError.unreachable },
            baseURL: { _ in URL(string: "https://jellyfin.example.com") }, retryAfter: [])
        await disk.store(tinyPNG(), named: poster.at(width: 300).cacheName)
        #expect(await loader.image(poster) == nil)
        await disk.store(tinyPNG(), named: poster.at(width: 400).cacheName)
        #expect(await loader.image(poster) != nil)
    }
}
