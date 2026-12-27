import Foundation
import KinofinModels
import KinofinTestSupport
import Testing

@testable import KinofinKit
@testable import KinofinUI

/// What one person asked for, and another uses this Mac by the time its answer or its turn comes. alex is on both servers,
/// Robin on the first alone.
@MainActor @Suite final class SwitchUserAnswersTests {
    private let folder = temporaryDirectory()
    private let hold = Locked(false)
    /// The film's page, the list of films and the show's episodes don't come.
    private let fails = Locked(false)
    private let files: StubServer
    private let api: FakeTransport
    private let gate: GatedTransport

    init() {
        let fails = fails
        files = StubServer(
            handler: StubServer.file(
                Data(count: 100_000), lastModified: "Wed, 02 Dec 2026 10:00:00 GMT", chunk: 16 * 1024, hold: hold))
        api = FakeTransport { request in
            let server = request.url?.host() == "b.example.com" ? "s2" : "s1"
            func list(_ items: [BaseItem]) -> (Int, Data) {
                (200, Data("{\"Items\":".utf8) + json(items) + Data(",\"TotalRecordCount\":\(items.count)}".utf8))
            }
            switch request.url?.path {
            case "/System/Info/Public":
                return (200, json(PublicSystemInfo(id: server, serverName: server, version: "12")))
            case "/Items/Latest": return (200, Data("[]".utf8))
            case "/Items/m1":
                if fails.value { throw JellyfinError.unreachable }
                return (200, json(Self.film(on: server)))
            case "/Shows/t1/Episodes":
                if fails.value { throw JellyfinError.unreachable }
                return list(
                    (1...6).map { number in
                        var item = episode("e\(number)", show: "Harbour Lights", season: 1, number: number, minutes: 50)
                        item.mediaSources = [MediaSource(id: item.id, container: "mkv", size: 100_000)]
                        return item
                    })
            case "/Items":
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                guard query.contains(URLQueryItem(name: "includeItemTypes", value: "Movie")) else { return list([]) }
                if fails.value { throw JellyfinError.unreachable }
                return list([Self.film(on: server)])
            case let path where path?.contains("/Images/") == true: return (404, Data())
            default: return list([])
            }
        }
        gate = GatedTransport(api)
    }
    deinit { try? FileManager.default.removeItem(at: folder) }

    private nonisolated static func film(on server: String) -> BaseItem {
        var film = BaseItem(id: "m1", name: "Low Tide", serverID: server, type: "Movie")
        film.providerIDs = ["Tmdb": "1001"]
        film.mediaSources = [MediaSource(id: "m1", container: "mkv", size: 100_000)]
        return film
    }
    private func film(_ servers: String...) -> MergedItem {
        LibraryMerger.merge(servers.map { [ItemCopy(serverID: $0, item: Self.film(on: $0))] })[0]
    }
    private let show = MergedItem(
        serverID: "s1", item: BaseItem(id: "t1", name: "Harbour Lights", serverID: "s1", type: .series))

    private func mac() async throws -> LibraryModel {
        let store = AccountStore(
            file: folder.appending(path: "accounts.json"),
            credentials: CredentialStore(keychain: FakeKeychain(), service: "t"))
        for (server, user, name) in [("s1", "u1", "alex"), ("s1", "u2", "Robin"), ("s2", "u9", "alex")] {
            let address = server == "s1" ? files.baseURL : URL(string: "https://b.example.com")!
            await store.add(
                Account(
                    serverID: server, serverName: server, baseURL: address, userID: user, userName: name,
                    primaryImageTag: nil), token: "T-\(user)")
        }
        let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "answers-\(UUID().uuidString)")))
        let identity = ClientIdentity(deviceID: "D1", deviceName: "Mac")
        let mac = makeLibrary(
            accounts: store, identity: identity, transport: gate,
            cache: HomeCache(file: folder.appending(path: "home.json")),
            imageCache: DiskImageCache(directory: folder.appending(path: "images")),
            session: SignedInAccounts(
                accounts: store, identity: identity, transport: gate, prefs: prefs, discover: nil,
                sleep: { _ in await Task.yield() }))
        mac.remembers = prefs
        await mac.loadAccounts()
        mac.downloadStore = DownloadStore(root: mac.downloadStore.root, freeSpace: { 1_000_000_000_000 })
        mac.downloads = Downloader(
            store: mac.downloadStore, configuration: StubServer.configuration, freeSpace: { 1_000_000_000_000 },
            client: { [weak mac] in mac?.client(for: $0) })
        return mac
    }
    private func person(_ request: URLRequest) -> String? {
        ["u1", "u2", "u9"].first {
            request.value(forHTTPHeaderField: "Authorization")?.contains("T-\($0)") == true
        }
    }

    /// Each episode fetched, and with whose sign-in.
    private var fetched: [String] {
        files.requests.map { "\($0.url?.pathComponents.dropLast().last ?? "") as \(person($0) ?? "nobody")" }
    }
    /// alex keeps the show: E1 to E3 are in line for him, and nothing comes until the player lets go of the server.
    private func keepingMac() async throws -> LibraryModel {
        let mac = try await mac()
        mac.downloads.streamingServer = "s1"
        await mac.keepNext(show, serverID: "s1")
        return mac
    }
    private func title(_ id: String) -> MergedItem {
        MergedItem(serverID: "s1", item: BaseItem(id: id, name: id, serverID: "s1", type: .episode))
    }
    private func copy(_ id: String) -> PlayableCopy {
        PlayableCopy(serverID: "s1", serverName: "s1", itemID: id, source: MediaSource(id: id, container: "mkv"))
    }

    /// The page asks once more when its server is there after all. By then with the next person's servers: one of them was
    /// asked for the last person's film by its name, on a server the two share and on one only the last is on.
    @Test(arguments: [("Robin", "s1", "alex", ["u1", "u9"]), ("alex", "s2", "Robin", ["u2"])])
    func aPageIsNotAskedForAsTheNextPerson(first: String, server: String, next: String, users: [String]) async throws {
        let mac = try await mac()
        await mac.switchUser(to: first)
        mac.health.setForeground(true)
        defer { mac.health.setForeground(false) }
        await mac.health.check()
        fails.value = true
        gate.hold { $0.url?.path == "/Items/m1" }
        let page = mac.detail(film(server))
        let load = Task { await page.load() }
        await gate.untilHeld()
        await mac.switchUser(to: next)
        #expect(mac.failingIDs.isEmpty)
        gate.open()
        await load.value
        let asked = api.requests.filter {
            $0.url?.path == "/Items/m1" || $0.url?.query()?.contains("searchTerm") == true
        }
        #expect(!asked.isEmpty && !asked.contains { users.contains(person($0) ?? "") })
    }

    /// Nor is the episode that Play would start on a show's page. It is another one, and asked for, once a server that was
    /// away has left with its person.
    @Test func aShowsNextEpisodeIsNotAskedForAsTheNextPerson() async throws {
        let mac = try await mac()
        let page = mac.detail(show)
        await page.load()
        #expect(page.playing?.model.item.id == "e1")
        await mac.switchUser(to: "Robin")
        #expect(page.nextEpisode != nil && page.playing == nil)
    }

    /// The list on screen asks once more as well, when a server that gave it no answer is there after all. Not with the next
    /// person's servers either: their films would be in Robin's list.
    @Test(arguments: [true, false]) func aListIsAskedForOnceMore(stays: Bool) async throws {
        let mac = try await mac()
        fails.value = true
        await mac.switchUser(to: "Robin")
        // Asked for by itself as Robin comes: once that has failed, only the page asks.
        let movies = mac.grid(.movies)
        await waitUntil { movies.failed && !movies.loading }
        mac.health.setForeground(true)
        defer { mac.health.setForeground(false) }
        await mac.health.check()
        gate.hold { $0.url?.path == "/System/Info/Public" }
        let load = Task { await mac.loadPage(movies) }
        await gate.untilHeld()
        #expect(movies.missed == ["s1"])
        fails.value = false
        let switching = Task { if !stays { await mac.switchUser(to: "alex") } }
        await waitUntil { mac.currentPerson == (stays ? "Robin" : "alex") }
        gate.open()
        await switching.value
        await load.value
        #expect(movies.items.map(\.title) == (stays ? ["Low Tide"] : []))
    }

    /// Dropped without a word, answered or not, as on iPhone and iPad: it went into the queue for the next person, or a card
    /// told them that it couldn't.
    @Test(arguments: [true, false], ["season", "film"])
    func aDownloadAskedForGoesWithItsPerson(answered: Bool, what: String) async throws {
        let mac = try await mac()
        fails.value = !answered
        gate.hold { ["/Shows/t1/Episodes", "/Items/m1"].contains($0.url?.path) }
        let (show, film) = (show, film("s1", "s2"))
        let asking = Task {
            if what == "season" {
                await mac.downloadSeason(show, season: 1, serverID: "s1")
            } else {
                await mac.startDownload(film)
            }
        }
        await gate.untilHeld()
        await mac.switchUser(to: "Robin")
        gate.open()
        await asking.value
        #expect(mac.downloads.downloads.isEmpty && mac.cards.cards.isEmpty && mac.choosingDownload == nil)
    }

    /// Download Which Copy? is about the servers of whoever was asked.
    @Test func aChoiceOfCopiesClosesAtASwitch() async throws {
        let mac = try await mac()
        await mac.startDownload(film("s1", "s2"))
        #expect(mac.choosingDownload?.copies.count == 2)
        await mac.switchUser(to: "Robin")
        #expect(mac.choosingDownload == nil)
    }

    /// alex keeps the show, and has one episode coming and two in line. With Robin here the one goes on as his and the two
    /// wait for him, until Robin asks for them too: they come once, as Robin's, with the others Robin asked for.
    @Test(arguments: [true, false]) func whatAnotherHasInLineComesForWhoAsksToo(keeps: Bool) async throws {
        let mac = try await mac()
        hold.value = true
        await mac.keepNext(show, serverID: "s1")
        await waitUntil { mac.downloads.downloads.first?.bytes ?? 0 > 0 }
        await mac.switchUser(to: "Robin")
        await mac.evaluateRules()
        hold.value = false
        await waitUntil { mac.downloads.downloads.first?.state == .done }
        #expect(mac.downloads.downloads.map(\.state) == [.done, .queued, .queued])

        if keeps {
            await mac.keepNext(show, serverID: "s1")
        } else {
            await mac.downloadSeason(show, season: 1, serverID: "s1")
        }
        await waitUntil { mac.downloads.downloads.allSatisfy { $0.state == .done } }
        #expect(fetched == ["e1 as u1"] + (2...(keeps ? 3 : 6)).map { "e\($0) as u2" })
        #expect(mac.cards.cards.last?.detail.hasPrefix(keeps ? "2 Episodes" : "5 Episodes") == true)
    }

    /// Play waits for a film's page that is still on its way. Switch User since: it started as the next person, with their
    /// sign-in and their resume point.
    @Test func aPlayGoesWithItsPerson() async throws {
        let mac = try await mac()
        gate.hold { $0.url?.path == "/Items/m1" }
        let page = mac.detail(film("s1"))
        let pressing = Task { await page.play() }
        await gate.untilHeld()
        await mac.switchUser(to: "Robin")
        gate.open()
        await pressing.value
        #expect(mac.playing == nil && mac.cards.cards.isEmpty)
        // Robin's own page of it plays.
        await mac.detail(film("s1")).play()
        #expect(mac.playing != nil)
    }

    /// alex asked for the season as well as keeping the show. With Robin here it all comes, in its order.
    @Test func aSeasonAskedForByHandComesWhole() async throws {
        let mac = try await keepingMac()
        await mac.downloadSeason(show, season: 1, serverID: "s1")
        await mac.switchUser(to: "Robin")
        mac.downloads.streamingServer = nil
        await waitUntil { mac.downloads.downloads.allSatisfy { $0.state == .done } }
        #expect(fetched == (1...6).map { "e\($0) as u2" })
    }

    /// What waits for alex says Queued to Robin, who can ask for it: with Download Next on each, also the first in line, and
    /// with Download Season, which was greyed out as if all of it were here. Pause All and Resume All don't ask.
    @Test func whatWaitsForAnotherCanBeAskedFor() async throws {
        let mac = try await keepingMac()
        let season = ["e1", "e2", "e3"].map(title)
        let ids: Set = ["s1/e1", "s1/e2", "s1/e3"]
        #expect(mac.downloadOffer(season[0]) == .existing(.queued, next: false) && mac.hereOrComingIDs == ids)
        await mac.switchUser(to: "Robin")
        #expect(season.allSatisfy { mac.downloadOffer($0) == .existing(.queued, next: true) })
        #expect(mac.hereOrComingIDs.isDisjoint(with: ids))
        mac.pauseAll()
        #expect(mac.canResumeAll && !mac.canPauseAll)
        mac.resumeAll()
        mac.downloads.streamingServer = nil
        #expect(mac.downloads.downloads.allSatisfy { $0.state == .queued && $0.manifest.ownerUserID == "u1" })
        #expect(fetched.isEmpty)
    }

    /// What lies beside alex's episodes (subtitles, where the intro is) is asked for as alex alone.
    @Test func theDetailsAreAskedForAsTheirPerson() async throws {
        let mac = try await keepingMac()
        func asked() -> Set<String> {
            Set(api.requests.filter { $0.url?.path.hasPrefix("/Items/e") == true }.compactMap(person))
        }
        await waitUntil { asked() == ["u1"] }
        await mac.switchUser(to: "Robin")
        await waitUntil { !mac.retryingDetails }
        await mac.retryDetails()
        #expect(asked() == ["u1"] && mac.downloads.downloads.allSatisfy(\.manifest.wantsDetails))
    }

    /// Robin stops one that alex's kept show had in line. It said no for alex too, and never came for him again. What alex
    /// stops himself stays away.
    @Test func whatAnotherStopsComesAgainForItsPerson() async throws {
        let mac = try await keepingMac()
        func kept() -> [String] { mac.downloads.downloads.map(\.manifest.itemID) }
        await mac.switchUser(to: "Robin")
        mac.removeDownload("s1/e2")
        await mac.switchUser(to: "alex")
        await mac.evaluateRules()
        #expect(kept() == ["e1", "e3", "e2"])
        mac.removeDownload("s1/e3")
        await mac.evaluateRules()
        #expect(kept() == ["e1", "e2"])
        // Nor does one a build before 28 wrote down, with nobody's name.
        mac.remembers?.declinedKeepEpisodes = ["s1/t1/e2"]
        mac.removeDownload("s1/e2", rememberDeclined: false)
        await mac.evaluateRules()
        #expect(kept() == ["e1", "e3"])
    }

    /// Robin watches E1, which came for alex, and a film that nobody's kept show brought. With Remove Watched Downloads on the
    /// film goes. The episode stays until alex has seen it, also when Switch User closed Robin's player while alex's kept
    /// show was already asking what is next.
    @Test func whatCameForAnotherIsntRemovedOnceWatched() async throws {
        let mac = try await keepingMac()
        mac.remembers?.removeWatchedDownloads = true
        mac.startDownload(film("s1"), copy: copy("m1"))
        func here() -> [String] { mac.downloads.downloads.map(\.manifest.itemID).sorted() }
        await mac.switchUser(to: "Robin")
        let robins = mac.detailServers
        mac.playbackEnded([copy("m1")], finished: true)
        mac.playbackEnded([copy("e1")], finished: true)
        #expect(here() == ["e1", "e2", "e3"])
        await mac.switchUser(to: "alex")
        gate.hold { $0.url?.path == "/Shows/t1/Episodes" }
        let asking = Task { await mac.evaluateRules() }
        await gate.untilHeld()
        mac.playbackEnded([copy("e1")], finished: true, servers: robins)
        gate.open()
        await asking.value
        #expect(here() == ["e1", "e2", "e3"])
        mac.playbackEnded([copy("e1")], finished: true)
        #expect(here() == ["e2", "e3"])
    }
}
