import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit
@testable import KinofinModels

/// Download with no server in reach, and Download Next: which copy is added, the iPhone's queue, and where they are offered.
/// The Mac's queue is in `DownloadQueueTests`.
@MainActor @Suite final class QueuedDownloadsTests {
    private let folder = temporaryDirectory()
    /// Who is at Bristol's address; nil, nobody.
    private let who = Locked<String?>(nil)
    /// Whether Bristol lets who is signed in download.
    private let allows = Locked(true)
    /// What Bristol says of a film; one that isn't here has only its name and `From Bristol.`
    private let pages = Locked<[String: BaseItem]>([:])
    /// Holds a file back after its first piece.
    private let hold = Locked(false)
    private let api: FakeTransport
    private let files: StubServer
    private static let file = Data((0..<100_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    private static let modified = "Wed, 02 Dec 2026 10:00:00 GMT"

    init() {
        let who = who
        let allows = allows
        let pages = pages
        api = FakeTransport { request in
            guard let id = who.value else { throw JellyfinError.unreachable }
            return switch request.url?.path {
            case "/System/Info/Public": (200, Data(#"{"Id":"\#(id)","ServerName":"Bristol","Version":"12.4.0"}"#.utf8))
            case "/Users/Me": (200, Data(#"{"Policy":{"EnableContentDownloading":\#(allows.value)}}"#.utf8))
            case "/Items/a": (200, try Self.details("a", pages.value["a"]))
            case "/Items/b": (200, try Self.details("b", pages.value["b"]))
            default: (404, Data())
            }
        }
        files = StubServer(
            handler: StubServer.file(Self.file, lastModified: Self.modified, chunk: 16 * 1024, hold: hold))
    }
    deinit { try? FileManager.default.removeItem(at: folder) }

    /// Kinofin opened on this iPhone.
    private func opened(audio language: String? = nil) -> TouchDownloads {
        let defaults = testDefaults(suiteName: "kinofin-tests-queued-\(UUID())")!
        if let language { Preferences(defaults: defaults).audioLanguage = language }
        return TouchDownloads(
            store: DownloadStore(root: folder.appending(path: "Downloads"), freeSpace: { 112_000_000_000 }),
            defaults: defaults,
            configuration: StubServer.configuration,
            retryAfter: .seconds(3_600))
    }
    /// `token`: nil while its sign-in is held back, as with no answer from any of a server's addresses.
    private func bristol(as user: String = "alex", token: String? = "t") -> SignedInServer {
        SignedInServer(
            id: "bristol", name: "Bristol",
            client: JellyfinClient(
                baseURL: files.baseURL, identity: ClientIdentity(deviceID: "d", deviceName: "Phone"), token: token,
                userID: user,
                transport: api))
    }
    /// A film as its page has it. `size` is not its file's on the server: that is another one by then.
    private static func film(
        _ id: String = "a", on server: String = "bristol", height: Int = 1080, container: String? = "mkv",
        size: Int64? = 2_100_000_000
    ) -> BaseItem {
        var film = BaseItem(id: id, name: "Far Shore", serverID: server, type: .movie)
        film.mediaSources = [
            MediaSource(
                id: id, container: container,
                mediaStreams: [MediaStream(type: .video, index: 0, width: height * 16 / 9, height: height)], size: size)
        ]
        return film
    }
    nonisolated private static func details(_ id: String, _ page: BaseItem?) throws -> Data {
        var film = page ?? BaseItem(id: id, name: "Far Shore", serverID: "bristol", type: .movie)
        film.overview = "From Bristol."
        return try JellyfinJSON.encoder.encode(film)
    }
    private static func title(_ films: BaseItem...) -> MergedItem {
        MergedItem(id: "film", copies: films.map { ItemCopy(serverID: $0.serverID, item: $0) })
    }
    private func order(_ phone: TouchDownloads) -> [String] { phone.downloads.map(\.manifest.itemID) }
    private func states(_ phone: TouchDownloads) -> [DownloadState] { phone.downloads.map(\.state) }
    /// The films asked for, in order, and all else that was asked.
    private var fetched: [String] { files.requests.compactMap { $0.url?.pathComponents.dropLast().last } }
    private var asked: Set<String> { Set(api.requests.compactMap { $0.url?.path }) }
    /// All of them wait for Bristol, and nobody is being asked.
    private func waits(_ phone: TouchDownloads) async {
        await waitUntil { states(phone).allSatisfy { $0 == .waiting(.unreachable) } && phone.downloadTaskIDs.isEmpty }
    }
    /// Nobody is being asked, and nothing is being taken back from the system.
    private func settled(_ phone: TouchDownloads) async { await waitUntil { phone.downloadTaskIDs.isEmpty } }
    /// What the system has of Bristol's, in the order it runs them.
    private func handedOver(_ phone: TouchDownloads) async -> [String] {
        await phone.transferSession(for: "bristol/a").allTasks.filter { $0.state == .running }
            .sorted { $0.taskIdentifier < $1.taskIdentifier }
            .compactMap { $0.taskDescription?.split { "/|".contains($0) }.dropFirst().first.map(String.init) }
    }
    /// Only this one sends anything, as on one connection. In crumbs, forty seconds of them: behind the rest of the suite
    /// it is looked at late, and was all here by then.
    private func onlySends(_ id: String) {
        let first = StubServer.file(
            Self.file, lastModified: Self.modified, chunk: 1024, pause: .milliseconds(400), hold: hold)
        let later = StubServer.file(Self.file, lastModified: Self.modified, chunk: 0, pause: .milliseconds(10))
        files.answer { $0.url?.path.hasPrefix("/Items/\(id)/") == true ? first($0) : later($0) }
    }
    /// These were handed to the system as the app was left, the first of them coming in. Now the app is open out of
    /// Bristol's reach.
    private func leftBristol(with ids: [String], rule: String? = nil) async -> TouchDownloads {
        (who.value, hold.value) = ("bristol", true)
        onlySends(ids[0])
        let phone = opened()
        phone.servers = [bristol()]
        phone.add(items: ids.map { Self.film($0) }, serverID: "bristol", copy: .original, ruleID: rule)
        await waitUntil { phone.downloads[0].bytes > 0 }
        phone.inFront = false
        #expect(await handedOver(phone) == ids)
        phone.inFront = true
        who.value = nil
        await phone.checkStalled(at: .now.addingTimeInterval(DownloadSpeed.window + 1))
        #expect(states(phone).first == .waiting(.unreachable))
        return phone
    }

    // MARK: Which copy

    private func queued(
        _ title: MergedItem, picked: PlayableCopy? = nil, saved: SavedTitles? = nil, excluding: Set<String> = [],
        prefer: String? = nil
    ) -> String? {
        CopyRule.queued(
            title, picked: picked, saved: saved, names: ["bristol": "Bristol", "leeds": "Leeds"],
            display: DisplayCapabilities(supportsHDR: false, maxHeight: 1080), excluding: excluding, prefer: prefer
        ).map { $0.item.serverID == $0.copy.serverID ? $0.copy.serverID : "another's item" }
    }

    /// The one picked on the page, else the one Play would take, of the servers this person is signed in to and may
    /// download from.
    @Test func theCopyIsThePagesOrTheOnePlayWouldTake() {
        let both = Self.title(Self.film(on: "leeds", height: 2160), Self.film(on: "bristol"), Self.film(on: "york"))
        let picked = PageRules.copies([("leeds", Self.film(on: "leeds", height: 2160))], names: [:])[0]
        #expect(queued(both) == "bristol" && queued(both, prefer: "leeds") == "leeds")
        #expect(
            queued(both, picked: picked) == "leeds" && queued(both, picked: picked, excluding: ["leeds"]) == "bristol")
        #expect(queued(both, excluding: ["leeds", "bristol"]) == nil)
    }

    /// A list's record says nothing of the file: without its size and kind there is no download.
    @Test func withoutItsFilesFactsThereIsNothingToAdd() async throws {
        for film in [Self.film(container: nil), Self.film(container: ""), Self.film(size: nil), Self.film(size: 0)] {
            #expect(queued(Self.title(film)) == nil)
        }
        var bare = Self.film()
        bare.mediaSources = nil
        #expect(queued(Self.title(bare)) == nil)

        // Its page was opened on this device before: a tile's menu has the file from there, for that person.
        let pages = PageStore(directory: folder.appending(path: "pages"))
        let person = Locked<String?>("alex")
        await pages.keep(Self.film(), server: "bristol", user: "alex")
        let saved = SavedTitles(
            store: DownloadStore(root: folder.appending(path: "Downloads")), downloads: { [] }, pages: pages,
            person: { _ in person.value })
        #expect(queued(Self.title(bare), saved: saved) == "bristol")
        #expect(queued(Self.title(bare), saved: saved, excluding: ["bristol"]) == nil)
        let phone = opened()
        phone.servers = [bristol()]
        #expect(
            phone.queuedCopy(of: Self.title(bare), saved: saved, signedOut: [], prefer: nil)?.source.size
                == 2_100_000_000)
        #expect(phone.queuedCopy(of: Self.title(bare), saved: saved, signedOut: ["bristol"], prefer: nil) == nil)
        person.value = "sam"
        #expect(queued(Self.title(bare), saved: saved) == nil)
    }

    // MARK: Added with no server in reach

    /// Neither the film nor its details are asked for before Bristol has said who it is: not as it is added, nor as the app
    /// is left, nor at the next launch with another machine at its address. Then it starts, and its details come too.
    @Test func addedWithNoServerItWaitsForItsOwn() async throws {
        var phone = opened()
        phone.servers = [bristol()]
        phone.add(items: [Self.film()], serverID: "bristol", copy: .original, away: true)
        #expect(states(phone) == [.waiting(.unreachable)] && phone.issue == nil)
        #expect(phone.item(phone.downloads[0])?.name == "Far Shore")
        #expect(DownloadRules.status(phone.downloads[0], server: "Bristol") == "Can’t Reach Bristol")
        await waits(phone)
        phone.inFront = false
        await waits(phone)
        phone = opened()
        who.value = "another"
        await phone.update(servers: [bristol()])
        await waits(phone)
        phone.inFront = false
        await waits(phone)
        #expect(files.requests.isEmpty && !asked.contains("/Items/a"))

        who.value = "bristol"
        phone.inFront = true
        await phone.update(servers: [bristol()])
        await waitUntil { states(phone) == [.done] && phone.item(phone.downloads[0])?.overview == "From Bristol." }
        #expect(fetched == ["a"] && phone.downloads[0].manifest.total == Int64(Self.file.count))
        #expect(try Data(contentsOf: phone.store.fileURL(phone.downloads[0].manifest)) == Self.file)
    }

    /// The film can be gone by then, or the permission to download it, or the sign-in: said as for any other.
    @Test(arguments: [(404, DownloadFailure.gone), (403, .forbidden), (401, .signIn)])
    func whatChangedMeanwhileIsSaidOnceItStarts(status: Int, failure: DownloadFailure) async {
        files.answer { _ in .init(status: status) }
        let phone = opened()
        phone.servers = [bristol()]
        phone.add(items: [Self.film()], serverID: "bristol", copy: .original, away: true)
        await waits(phone)
        who.value = "bristol"
        await phone.update(servers: [bristol()])
        await waitUntil { states(phone) == [.stopped(failure)] }
    }

    /// Somebody else uses Bristol by the time it is back: the download isn't theirs, and waits for who asked for it.
    @Test func itWaitsForThePersonWhoAskedForIt() async {
        let phone = opened()
        phone.servers = [bristol()]
        phone.add(items: [Self.film()], serverID: "bristol", copy: .original, away: true)
        await waits(phone)
        who.value = "bristol"
        await phone.update(servers: [bristol(as: "sam")])
        await waitUntil { phone.downloadTaskIDs.isEmpty }
        #expect(phone.visible.isEmpty && files.requests.isEmpty && !asked.contains("/Items/a"))
        await phone.update(servers: [bristol()])
        await waitUntil { states(phone) == [.done] }
    }

    /// Room comes first: that is something the person can do something about, server or not.
    @Test func withoutRoomItSaysThat() async {
        let phone = opened()
        phone.servers = [bristol()]
        phone.limit = 1
        phone.add(items: [Self.film()], serverID: "bristol", copy: .original, away: true)
        await waitUntil { states(phone) == [.waiting(.limit)] }
        phone.limit = 0
        await waits(phone)
        #expect(files.requests.isEmpty)
    }

    /// Paused before anything was asked for it, it asks who is there as well once it goes on.
    @Test func pausedItStillAsksFirst() async {
        var phone = opened()
        phone.servers = [bristol()]
        phone.add(items: [Self.film()], serverID: "bristol", copy: .original, away: true)
        await waits(phone)
        phone.pause("bristol/a")
        phone = opened()
        who.value = "another"
        phone.servers = [bristol()]
        phone.resume("bristol/a")
        await waits(phone)
        #expect(files.requests.isEmpty)
    }

    /// Far down the line, its details come as soon as Bristol is back, not with its turn.
    @Test func itsDetailsComeBeforeItsTurn() async {
        (who.value, hold.value) = ("bristol", true)
        let phone = opened()
        phone.servers = [bristol()]
        phone.add(items: [Self.film()], serverID: "bristol", copy: .original)
        await waitUntil { phone.downloads[0].bytes > 0 }
        who.value = nil
        phone.add(items: [Self.film("b")], serverID: "bristol", copy: .original, away: true)
        #expect(!asked.contains("/Items/b"))
        who.value = "bristol"
        await phone.update(servers: [bristol()])
        await waitUntil { phone.item(phone.downloads[1])?.overview == "From Bristol." }
        #expect(states(phone) == [.downloading, .queued] && fetched == ["a"])
        phone.removeAll()
    }

    /// One that waits its turn, paused and resumed, doesn't hold up the details of what is added next.
    @Test func resumedInLineItHoldsUpNoDetails() async {
        (who.value, hold.value) = ("bristol", true)
        let phone = opened()
        phone.servers = [bristol()]
        phone.add(items: ["c", "a"].map { Self.film($0) }, serverID: "bristol", copy: .original)
        await waitUntil { phone.downloads[0].bytes > 0 }
        phone.pause("bristol/a")
        phone.resume("bristol/a")
        phone.add(items: [Self.film("b")], serverID: "bristol", copy: .original)
        await waitUntil { phone.item(phone.downloads[2])?.overview == "From Bristol." }
        // Nor did they wait until somebody was asked who is there, as they did for the check on a stalled one.
        #expect(!asked.contains("/System/Info/Public"))
        phone.removeAll()
    }

    /// The page it was added from can be weeks old. Its server has given the film another track since, before the one this
    /// person hears, and what is asked for by the old number is another language. So it is for one that was paused as its
    /// server came back, though all that lies beside it came then.
    @Test(arguments: [false, true]) func aSmallerCopyHasTheSoundOfToday(paused: Bool) async throws {
        func film(_ languages: String...) -> BaseItem {
            var film = Self.film()
            film.mediaSources![0].mediaStreams += languages.enumerated().map {
                MediaStream(type: .audio, index: $0 + 1, codec: "aac", language: $1)
            }
            return film
        }
        let phone = opened(audio: "eng")
        phone.servers = [bristol()]
        phone.add(items: [film("jpn", "eng")], serverID: "bristol", copy: .smaller, away: true)
        #expect(phone.downloads[0].manifest.audioIndex == 2)
        await waits(phone)
        if paused { phone.pause("bristol/a") }
        pages.value["a"] = film("jpn", "fre", "eng")
        who.value = "bristol"
        await phone.update(servers: [bristol()])
        if paused {
            #expect(states(phone) == [.paused] && !phone.downloads[0].manifest.wantsDetails)
            phone.resume("bristol/a")
        }
        await waitUntil { states(phone) == [.done] }
        let request = try #require(
            files.requests.first?.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
        #expect(files.requests.count == 1 && request.queryItems?.first { $0.name == "AudioStreamIndex" }?.value == "3")
        #expect(phone.store.scan().first?.manifest.audioIndex == 3)
    }

    /// Its login proxy has refused the header this device sends. Only the person can put that right, and some proxies lock out
    /// whoever keeps trying.
    @Test func aProxyThatRefusedIsNotAskedAgain() async {
        ServerAccess.setHeaders([ServerHeader(name: "X-Login", value: "old")], at: files.baseURL)
        ServerAccess.note(.loginPage, at: files.baseURL)
        defer { ServerAccess.setHeaders([], at: files.baseURL) }
        who.value = "bristol"
        let phone = opened()
        phone.servers = [bristol()]
        phone.add(items: [Self.film()], serverID: "bristol", copy: .original, away: true)
        await phone.update(servers: [bristol()])
        await waits(phone)
        #expect(!asked.contains("/System/Info/Public") && files.requests.isEmpty)
    }

    /// Bristol said that Alex can't download. The next launch still knows with Bristol away, and offers nothing; somebody
    /// else there isn't refused with them. Signed out, it is forgotten.
    @Test func whoMayNotDownloadIsNotOfferedIt() async {
        (who.value, allows.value) = ("bristol", false)
        var phone = opened()
        await phone.update(servers: [bristol()])
        who.value = nil
        phone = opened()
        func isOffered(to user: String) -> Bool {
            phone.servers = [bristol(as: user, token: nil)]
            return phone.queuedCopy(of: Self.title(Self.film()), saved: nil, signedOut: [], prefer: nil) != nil
        }
        #expect(!isOffered(to: "alex") && isOffered(to: "sam"))
        phone.signedOut(serverID: "bristol", userID: "sam")
        phone.signedOut(serverID: "leeds")
        #expect(!isOffered(to: "alex"))
        phone.signedOut(serverID: "bristol", userID: "alex")
        #expect(isOffered(to: "alex") && phone.store.refusals().isEmpty)
    }

    // MARK: Download Next

    /// What is coming in goes on, the last one pressed comes first, and the next launch reads the same. `addedAt` tells a
    /// download from the next one of its title: it stays.
    @Test func downloadNextComesRightAfterWhatIsComingIn() async {
        (who.value, hold.value) = ("bristol", true)
        let phone = opened()
        phone.servers = [bristol()]
        phone.add(items: ["a", "b", "c", "d"].map { Self.film($0) }, serverID: "bristol", copy: .original)
        await waitUntil { phone.downloads[0].bytes > 0 }
        let added = phone.downloads.map(\.manifest.addedAt)
        phone.downloadNext(["bristol/d"])
        phone.downloadNext(["bristol/c"])
        #expect(order(phone) == ["a", "c", "d", "b"] && states(phone) == [.downloading, .queued, .queued, .queued])
        let kept = phone.store.scan().map(\.manifest)
        #expect(kept.map(\.itemID) == order(phone))
        #expect(kept.sorted { $0.itemID < $1.itemID }.map(\.addedAt) == added)
        hold.value = false
        await waitUntil { states(phone).allSatisfy { $0 == .done } }
        #expect(fetched == ["a", "c", "d", "b"])
    }

    /// The system runs what it got as the app was left in the order it got it. Back in the app, what would come before the
    /// one put next is taken back, and handed over again behind it.
    @Test func whatTheSystemHasInLineMakesRoom() async {
        (who.value, hold.value) = ("bristol", true)
        onlySends("a")
        let phone = opened()
        phone.servers = [bristol()]
        phone.add(items: ["a", "b", "c"].map { Self.film($0) }, serverID: "bristol", copy: .original)
        await waitUntil { phone.downloads[0].bytes > 0 }
        phone.inFront = false
        #expect(await handedOver(phone) == ["a", "b", "c"])
        phone.inFront = true
        phone.downloadNext(["bristol/c"])
        await settled(phone)
        #expect(await handedOver(phone) == ["a", "c"] && states(phone) == [.downloading, .queued, .queued])
        phone.inFront = false
        #expect(await handedOver(phone) == ["a", "c", "b"])
        phone.removeAll()
    }

    /// Those that fit have their room as the app is left. Put next, one that waits for room is weighed before those after it.
    @Test func putNextItGetsTheRoomOfThoseAfterIt() async {
        (who.value, hold.value) = ("bristol", true)
        onlySends("a")
        let phone = opened()
        phone.servers = [bristol()]
        phone.limit = 3
        phone.add(items: ["a", "b", "c"].map { Self.film($0) }, serverID: "bristol", copy: .original)
        await waitUntil { phone.downloads[0].bytes > 0 }
        phone.inFront = false
        #expect(states(phone) == [.downloading, .queued, .waiting(.limit)])
        phone.inFront = true
        phone.downloadNext(["bristol/c"])
        await settled(phone)
        phone.inFront = false
        #expect(await handedOver(phone) == ["a", "c"] && states(phone) == [.downloading, .queued, .waiting(.limit)])
        phone.removeAll()
    }

    /// Its server goes while another comes in. The one put next is first once that is back.
    @Test func putNextWhileItsServerIsAwayItComesFirst() async {
        (who.value, hold.value) = ("bristol", true)
        let phone = opened()
        phone.servers = [bristol()]
        phone.add(items: ["a", "b"].map { Self.film($0) }, serverID: "bristol", copy: .original)
        await waitUntil { phone.downloads[0].bytes > 0 }
        who.value = nil
        await phone.checkStalled(at: .now.addingTimeInterval(DownloadSpeed.window + 1))
        #expect(states(phone) == [.waiting(.unreachable), .queued])
        phone.downloadNext(["bristol/b"])
        await settled(phone)
        #expect(order(phone) == ["b", "a"] && fetched == ["a"])
        who.value = "bristol"
        await phone.update(servers: [bristol()])
        await waitUntil { fetched == ["a", "b"] }
        hold.value = false
        await waitUntil { states(phone).allSatisfy { $0 == .done } }
        #expect(fetched == ["a", "b", "a"])
    }

    /// At home the system runs what it has with the app closed, and what is taken from it on the train nobody could hand
    /// over again. So there only the order is kept, whether or not the sign-in is held back. Back at home it gets that.
    @Test(arguments: [true, false]) func onTheTrainTheSystemKeepsWhatItHas(signedIn: Bool) async {
        let phone = await leftBristol(with: ["a", "b", "c", "d"])
        if !signedIn { await phone.update(servers: [bristol(token: nil)]) }
        phone.downloadNext(["bristol/c"])
        await settled(phone)
        #expect(order(phone) == ["c", "a", "b", "d"] && phone.store.scan().map(\.manifest.itemID) == order(phone))
        phone.inFront = false
        await settled(phone)
        #expect(await handedOver(phone) == ["a", "b", "c", "d"])

        phone.inFront = true
        who.value = "bristol"
        await phone.update(servers: [bristol()])
        await settled(phone)
        #expect(await handedOver(phone) == ["c"] && states(phone) == [.downloading, .queued, .queued, .queued])
        // Something is coming in, so nobody has to be asked before the part of the first goes on.
        phone.freeze(phone.downloads, rates: ["bristol/c": 100_000])
        phone.inFront = false
        #expect(await handedOver(phone) == ["c", "a", "b", "d"])
        phone.removeAll()
    }

    /// The first goes on by itself once its server is there again: it comes in, and the one put next is behind it.
    @Test func whatComesInAgainPutsTheOrderRight() async {
        let phone = await leftBristol(with: ["a", "b", "c"])
        phone.downloadNext(["bristol/c"])
        await settled(phone)
        who.value = "bristol"
        hold.value = false
        await waitUntil { states(phone)[1] == .downloading }
        await settled(phone)
        #expect(await handedOver(phone) == ["a", "c"] && order(phone) == ["c", "a", "b"])
        phone.removeAll()
    }

    /// Nor does a film added there take anything back, though it comes before what a kept show has in line.
    @Test func aFilmAddedOnTheTrainTakesNothingFromTheSystem() async {
        let phone = await leftBristol(with: ["k1", "k2", "k3"], rule: "bristol/show")
        phone.add(items: [Self.film()], serverID: "bristol", copy: .original, away: true)
        await settled(phone)
        phone.inFront = false
        await settled(phone)
        #expect(order(phone) == ["a", "k1", "k2", "k3"])
        #expect(await handedOver(phone) == ["k1", "k2", "k3"])
        phone.inFront = true
        who.value = "bristol"
        await phone.update(servers: [bristol()])
        await waitUntil { fetched.last == "a" }
        #expect(await handedOver(phone) == ["a"])
        phone.removeAll()
    }

    /// Two people use this iPhone. What one has in line stays with the system when the other adds a film: nobody could hand
    /// it over again before the first is back.
    @Test func somebodyElsesStayWithTheSystem() async {
        (who.value, hold.value) = ("bristol", true)
        onlySends("k1")
        let phone = opened()
        phone.servers = [bristol()]
        phone.add(
            items: ["k1", "k2"].map { Self.film($0) }, serverID: "bristol", copy: .original, ruleID: "bristol/show")
        await waitUntil { phone.downloads[0].bytes > 0 }
        phone.inFront = false
        await phone.update(servers: [bristol(as: "sam")])
        phone.inFront = true
        phone.add(items: [Self.film()], serverID: "bristol", copy: .original)
        await settled(phone)
        // Nor when the one coming in has stalled.
        await phone.checkStalled(at: .now.addingTimeInterval(DownloadSpeed.window + 1))
        #expect(await handedOver(phone) == ["k1", "k2"])
        phone.inFront = false
        #expect(await handedOver(phone) == ["k1", "k2", "a"])
        for download in phone.downloads { phone.remove(download.id) }
    }

    /// So it is when they come in side by side.
    @Test func somebodyElsesComeInSideBySide() async {
        who.value = "bristol"
        files.answer(StubServer.file(Self.file, lastModified: Self.modified, chunk: 500, pause: .milliseconds(10)))
        let phone = opened()
        phone.servers = [bristol()]
        phone.add(items: ["a", "b"].map { Self.film($0) }, serverID: "bristol", copy: .original)
        phone.inFront = false
        await waitUntil { states(phone) == [.downloading, .downloading] }
        await phone.update(servers: [bristol(as: "sam")])
        phone.inFront = true
        await waitUntil { states(phone).allSatisfy { $0 == .done } }
        #expect(fetched == ["a", "b"])
    }

    /// A copy the server converts can't go on from its part. Of two that come in side by side the one handed over last
    /// waits, which is never that one, whatever comes first in the queue.
    @Test func backInTheAppASmallerCopyKeepsWhatItHas() async {
        (who.value, hold.value) = ("bristol", true)
        let whole = StubServer.file(Self.file, lastModified: Self.modified, chunk: 16 * 1024, hold: hold)
        // The second comes in for twenty seconds, while the first is held back. Behind the rest of the suite it was taken
        // back late, with all of it here: nothing was left to ask for, which is a 416.
        let crumbs = StubServer.file(Self.file, lastModified: Self.modified, chunk: 1024, pause: .milliseconds(200))
        files.answer { [hold] in
            hold.value && $0.url?.path.hasPrefix("/Items/a/") == true ? crumbs($0) : whole($0)
        }
        let phone = opened()
        phone.servers = [bristol()]
        phone.add(items: [Self.film("k1")], serverID: "bristol", copy: .smaller, ruleID: "bristol/show")
        await waitUntil { phone.downloads[0].bytes > 0 }
        phone.add(items: [Self.film()], serverID: "bristol", copy: .original)
        #expect(order(phone) == ["a", "k1"] && states(phone) == [.queued, .downloading])
        phone.inFront = false
        await waitUntil { states(phone) == [.downloading, .downloading] }
        phone.inFront = true
        await waitUntil { states(phone) == [.queued, .downloading] }
        hold.value = false
        await waitUntil { states(phone).allSatisfy { $0 == .done } }
        #expect(fetched == ["k1", "a", "a"])
    }

    /// Asked for while a kept show has its first episodes in line, a season comes in as it airs. They still go with the show.
    @Test func aSeasonTakesAlongWhatItsShowKeeps() async {
        (who.value, hold.value) = ("bristol", true)
        let phone = opened()
        phone.servers = [bristol()]
        func episodes(_ numbers: ClosedRange<Int>, season: Int = 1) -> [BaseItem] {
            numbers.map {
                var episode = BaseItem(id: "s\(season)e\($0)", name: "", serverID: "bristol", type: .episode)
                (episode.seriesID, episode.parentIndexNumber, episode.indexNumber) = ("show", season, $0)
                episode.mediaSources = Self.film(episode.id).mediaSources
                return episode
            }
        }
        phone.add(items: [Self.film()], serverID: "bristol", copy: .original)
        phone.add(
            items: episodes(1...2) + episodes(1...1, season: 2), serverID: "bristol", copy: .original,
            ruleID: "bristol/show")
        #expect(order(phone) == ["a", "s1e1", "s1e2", "s2e1"])
        phone.add(items: episodes(3...4), serverID: "bristol", copy: .original, seasonBatchTitle: "Far Shore")
        let expected = ["a", "s1e1", "s1e2", "s1e3", "s1e4", "s2e1"]
        #expect(order(phone) == expected && phone.store.scan().map(\.manifest.itemID) == expected)
        #expect(phone.downloads.filter { $0.manifest.ruleID == "bristol/show" }.count == 3)
        phone.removeAll()
    }

    // MARK: Where it is offered

    private static func row(
        _ id: String, _ state: DownloadState, on server: String = "bristol", turn: Int? = nil, rule: String? = nil
    ) -> Download {
        // Asked for in the order of their names.
        var manifest = DownloadManifest(
            itemID: id, serverID: server, sourceID: id, container: "mkv", total: 10, ruleID: rule,
            addedAt: Date(timeIntervalSince1970: Double(id.unicodeScalars.last!.value)))
        manifest.turn = turn
        return Download(manifest: manifest, bytes: state == .done ? 10 : 0, state: state)
    }

    /// Only behind another that waits at the same server: not first in line, not on its way, paused, stopped or here.
    @Test func itIsOfferedOnlyWhereItDoesSomething() {
        let line = [
            Self.row("a", .downloading), Self.row("b", .paused), Self.row("c", .queued),
            Self.row("d", .queued, on: "leeds"),
            Self.row("e", .waiting(.unreachable)), Self.row("f", .queued), Self.row("g", .paused),
            Self.row("h", .stopped(.gone)),
            Self.row("i", .done),
        ]
        func isOffered(_ ids: String...) -> Bool {
            DownloadRules.offersDownloadNext(Set(ids.map { "bristol/\($0)" }), in: line)
        }
        #expect(isOffered("e") && isOffered("f"))
        for id in ["a", "b", "c", "g", "h", "i"] { #expect(!isOffered(id)) }
        #expect(!DownloadRules.offersDownloadNext(["leeds/d"], in: line))
        // A show's: not when all that waits of it is in front, but with another title before one of its episodes.
        #expect(!isOffered("c", "e") && isOffered("c", "f") && isOffered("a", "b", "e"))
        // The menus have it from the same rule, before Pause and Stop.
        let title = Self.title(Self.film("e"))
        #expect(
            DownloadRules.offer(title, downloads: line, forbiddenServers: [])
                == .existing(.waiting(.unreachable), next: true))
        #expect(
            ItemMenuRule.downloadEntries(.existing(.queued, next: true), copies: []) == [
                .downloadNext, .pauseDownload, .stopDownload,
            ])
        #expect(ItemMenuRule.downloadEntries(.existing(.waiting(.wifi), next: true), copies: []).first == .downloadNow)
        let tile = TouchItemMenu.groups(
            for: title, place: .tile, facts: .init(download: .existing(.waiting(.unreachable), next: true), away: true))
        #expect(tile.first { $0.kind == .state }?.entries.last == .downloadNext)
        #expect(TouchItemMenu.title(.downloadNext) == "Download Next")
    }

    /// What waits for somebody else to come back says Queued like the others, and nothing else would bring it: Download Next
    /// does, for the first in line too. It holds nobody up, so there is nothing to go before for what stands behind it.
    @Test func whatWaitsForSomebodyElseCanBeAskedFor() {
        let line = [Self.row("a", .queued), Self.row("b", .queued), Self.row("c", .queued), Self.row("d", .queued)]
        func offersNext(_ id: String, refused: Set<String> = []) -> Bool {
            DownloadRules.offer(Self.title(Self.film(id)), downloads: line, forbiddenServers: refused) {
                ["a", "b"].contains($0.manifest.itemID)
            } == .existing(.queued, next: true)
        }
        #expect(offersNext("a") && offersNext("b") && !offersNext("c") && offersNext("d"))
        // It would be asked for with this person's sign-in.
        #expect(!offersNext("a", refused: ["bristol"]) && offersNext("a", refused: ["leeds"]))
    }

    /// The lists show the order they will come in: what was put next, what was asked for, and what a kept show added.
    @Test func theListsFollowTheQueue() {
        var line = [
            Self.row("a", .queued, rule: "bristol/show"), Self.row("b", .downloading), Self.row("c", .queued),
            Self.row("d", .queued),
            Self.row("e", .paused), Self.row("f", .done), Self.row("g", .queued, rule: "bristol/show"),
        ]
        let changed = line.putNext(["bristol/d", "bristol/g"], after: ["bristol/b"])
        #expect(line.map(\.manifest.itemID) == ["b", "d", "g", "c", "e", "f", "a"])
        #expect(changed.map(\.itemID).sorted() == ["b", "d", "g"])
        func film(_ download: Download) -> BaseItem? {
            BaseItem(id: download.manifest.itemID, name: download.manifest.itemID, serverID: "bristol", type: .movie)
        }
        for sort in DownloadsSort.allCases {
            let rows = DownloadsOrder.arranged(
                DownloadGroup.groups(line, item: film, coming: true), filter: .all, sort: sort, item: film)
            // Paused, it has no turn: it stands last of those that aren't here yet.
            #expect(rows.map(\.title) == ["b", "d", "g", "c", "a", "e", "f"])
        }
        // A show's page: what was put next, then as they aired, whenever each was asked for.
        func episode(_ download: Download) -> BaseItem? {
            var episode = BaseItem(id: download.manifest.itemID, name: "", serverID: "bristol", type: .episode)
            (episode.seriesID, episode.parentIndexNumber) = ("show", 1)
            episode.indexNumber = ["c": 1, "a": 2, "f": 3, "d": 4, "g": 5, "b": 6, "e": 7][episode.id]
            return episode
        }
        #expect(
            DownloadGroup.episodeOrder(line, item: episode).map(\.manifest.itemID) == [
                "b", "d", "g", "c", "a", "e", "f",
            ])
    }

    @Test func aPageWithNothingDownloadedNamesWhatItShowsInstead() {
        #expect(
            [.movies, .shows, .collections].map(GridSortChoices.showAllTitle) == [
                "Show All Movies", "Show All TV Shows", "Show All",
            ])
    }
}
