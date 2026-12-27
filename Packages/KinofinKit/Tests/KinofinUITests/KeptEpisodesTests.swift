import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

@testable import KinofinUI

/// The Mac's side of two rules it shares with the iPhone: Download Season takes from every entry a server has of the
/// show, and Keep Next brings back an episode watched here once it is marked as unwatched, not before.
@MainActor @Suite struct KeptEpisodesTests {
    /// Harbour Lights is twice on the server: season 4 under "t1", season 5 under "t9".
    private let gate: GatedTransport
    /// Whether that server has season 4's first episode as watched. The others aren't.
    private let watched = Locked(false)
    /// Whether that server has a better file of it by now, which makes it a new item there.
    private let replaced = Locked(false)
    private let show = MergedItem(id: "harbour", copies: ["t1", "t9"].map {
        ItemCopy(serverID: "s1", item: BaseItem(id: $0, name: "Harbour Lights", serverID: "s1", type: .series))
    })

    init() {
        gate = GatedTransport(FakeTransport { [watched, replaced] request in
            let (season, numbers) = switch request.url?.path {
            case "/Shows/t1/Episodes": (4, 1...6)
            case "/Shows/t9/Episodes": (5, 1...2)
            default: (0, 0...0)
            }
            guard season > 0 else { return try homeServer.handle(request) }
            let list = numbers.map { n in
                let place = "s\(season)e\(n)"
                let id = replaced.value && place == "s4e1" ? "better" : place
                var e = episode(id, show: "Harbour Lights", season: season, number: n, minutes: 50)
                e.mediaSources = [MediaSource(id: e.id, container: "mkv", size: 2_000_000_000)]
                e.userData = UserData(played: watched.value && place == "s4e1")
                return e
            }
            return (200, Data("{\"Items\":".utf8) + json(list) + Data(",\"TotalRecordCount\":\(list.count)}".utf8))
        })
    }
    /// Remove Watched Downloads is on, and the files go nowhere. `prefs`: as the app left them the last time.
    private func library(_ folder: URL, prefs: Preferences? = nil) async throws -> LibraryModel {
        let (_, library) = try await signedIn(folder, server: gate)
        let fresh = Preferences(defaults: try #require(testDefaults(suiteName: "kept-episodes-\(UUID())")))
        fresh.removeWatchedDownloads = true
        library.remembers = prefs ?? fresh
        library.downloads = Downloader(
            store: library.downloadStore, configuration: StubServer.configuration, freeSpace: { 1_000_000_000_000 },
            client: { _ in nil })
        return library
    }
    /// `through`: the server whose copy played, when it isn't the one the download is from.
    private func finishFirst(in library: LibraryModel, through other: String? = nil) {
        let file = MediaSource(id: "s4e1", container: "mkv")
        let copies = [other, "s1"].compactMap { $0 }.map {
            PlayableCopy(serverID: $0, serverName: $0, itemID: "s4e1", source: file)
        }
        library.playbackEnded(copies, finished: true)
        library.cards.cards.forEach(library.cards.dismiss)
    }
    private func kept(_ library: LibraryModel) -> Set<String> { Set(library.downloads.downloads.map(\.id)) }

    @Test func aSeasonInTheSecondEntryIsDownloaded() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try await library(folder)
        func said() -> [String?] { [library.cards.cards.last?.title, library.cards.cards.last?.detail] }
        await library.downloadSeason(show, season: 5, serverID: "s1")
        #expect(library.downloads.downloads.map(\.id) == ["s1/s5e1", "s1/s5e2"])
        #expect(library.downloads.downloads.allSatisfy { $0.manifest.seriesID == "t9" })
        #expect(said() == ["Downloading Harbour Lights Season 5", "2 Episodes, 4 GB"])
        await library.downloadSeason(show, season: 5, serverID: "s1")
        #expect(said() == ["Couldn’t Start Download", "There are no episodes left to download."])
    }

    @Test func anEpisodeMarkedAsUnwatchedComesAgain() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try await library(folder)
        library.downloads.add([
            DownloadManifest(
                itemID: "s4e1", serverID: "s1", sourceID: "s4e1", container: "mkv", total: 4, seriesID: "t1")
        ])
        finishFirst(in: library)
        #expect(library.downloads.downloads.isEmpty)
        // Its server had it as watched, and has it as unwatched again.
        await library.keepNext(show, serverID: "s1")
        #expect(kept(library) == ["s1/s4e1", "s1/s4e2", "s1/s4e3"])
    }

    /// Once the server has a better file of one that is here, that comes too, as on iPhone and iPad. The old one goes with it
    /// when the episode is watched.
    @Test func aBetterFileOnTheServerComesToo() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try await library(folder)
        await library.keepNext(show, serverID: "s1")
        replaced.value = true
        await library.evaluateRules()
        #expect(kept(library) == ["s1/s4e1", "s1/better", "s1/s4e2", "s1/s4e3"])
        watched.value = true
        await library.evaluateRules()
        #expect(kept(library) == ["s1/s4e2", "s1/s4e3", "s1/s4e4"])
    }

    /// Asked before the last report had gone, and answered after: the answer still has it as unwatched.
    @Test func anOldAnswerDoesNotBringItBack() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try await library(folder)
        await library.keepNext(show, serverID: "s1")
        #expect(kept(library) == ["s1/s4e1", "s1/s4e2", "s1/s4e3"])
        gate.hold { $0.url?.path == "/Shows/t1/Episodes" }
        let asking = Task { await library.evaluateRules() }
        await gate.untilHeld()
        finishFirst(in: library)
        gate.open()
        // What asks because it ended asks a server that knows: that one waits.
        gate.hold { $0.url?.path == "/Shows/t1/Episodes" }
        await asking.value
        #expect(kept(library) == ["s1/s4e2", "s1/s4e3", "s1/s4e4"])
        gate.open()
    }

    /// Its last report waits here for a server that is away, or was away a moment ago.
    @Test func anEpisodeItsServerHasYetToHearOfStaysAway() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try await library(folder)
        await library.keepNext(show, serverID: "s1")
        let server = try #require(library.detailServers.first)
        await library.titles.wait(.progress(ticks: 0, at: .now, finished: true), itemID: "s4e1", server: server)
        await library.evaluateRules()
        #expect(kept(library) == ["s1/s4e2", "s1/s4e3", "s1/s4e4"])
    }

    /// How an episode comes to be unwatched again: marked here, with its season, with its whole show, or on another
    /// device once its server had heard that it was watched.
    enum Unwatched: CaseIterable { case here, withItsSeason, withItsShow, onAnotherDevice }

    /// Watched through another server's copy: the last report goes there, and the server the show is kept from never
    /// hears of it. It gives up its place all the same, also once the app is opened again, until it is marked as
    /// unwatched.
    @Test(arguments: [true, false], Unwatched.allCases)
    func anEpisodeWatchedOnAnotherServerStaysAway(removes: Bool, unwatched: Unwatched) async throws {
        let (folder, next) = (try scratchFolder(), try scratchFolder())
        defer { for folder in [folder, next] { try? FileManager.default.removeItem(at: folder) } }
        let left: Set = ["s1/s4e2", "s1/s4e3", "s1/s4e4"]
        var library = try await library(folder)
        library.remembers?.removeWatchedDownloads = removes
        await library.keepNext(show, serverID: "s1")
        finishFirst(in: library, through: "s2")
        await library.evaluateRules()
        #expect(kept(library) == (removes ? left : left.union(["s1/s4e1"])))
        library = try await self.library(next, prefs: library.remembers)
        await library.keepNext(show, serverID: "s1")
        #expect(kept(library) == left)
        let noted = library.remembers?.watchedElsewhere

        switch unwatched {
        case .here:
            let first = BaseItem(id: "s4e1", name: "The Keeper", serverID: "s1", type: .episode)
            await library.setPlayed(MergedItem(serverID: "s1", item: first), false)
        case .withItsSeason:
            // Only the server it was watched through has it as watched, so only that one is told.
            var item = episode("s4e1", show: "Harbour Lights", season: 4, number: 1, minutes: 50)
            let here = ItemCopy(serverID: "s1", item: item)
            item.userData = UserData(played: true)
            let other = episode("s5e1", show: "Harbour Lights", season: 5, number: 1, minutes: 50)
            let season = try #require(PageRules.mark(season: 4, in: [
                MergedItem(id: "first", copies: [here, ItemCopy(serverID: "s2", item: item)]),
                MergedItem(serverID: "s1", item: other),
            ]))
            // Nobody is signed in there, so nobody can tell it: it is still watched.
            await library.mark(season)
            #expect(library.remembers?.watchedElsewhere == noted)
            await library.store.add(
                Account(
                    serverID: "s2", serverName: "Leeds", baseURL: URL(string: "https://leeds.example.com")!,
                    userID: "u2", userName: "alex", primaryImageTag: nil), token: "T2")
            await library.loadAccounts()
            await library.mark(season)
        case .withItsShow:
            await library.setPlayed(show, false)
        case .onAnotherDevice:
            watched.value = true
            await library.evaluateRules()
            watched.value = false
        }
        await library.evaluateRules()
        #expect(kept(library) == left.union(["s1/s4e1"]))
        guard unwatched == .withItsSeason else { return }
        // Undone, it is watched there again, and this server still hasn't heard.
        #expect(library.remembers?.watchedElsewhere.isEmpty == true)
        library.cards.cards.first { $0.action?.label == "Undo" }?.action?.run()
        await waitUntil { library.remembers?.watchedElsewhere == noted }
    }
}
