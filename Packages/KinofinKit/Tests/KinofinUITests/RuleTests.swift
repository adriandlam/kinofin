import AppKit
import Foundation
@testable import KinofinKit
import KinofinTestSupport
import SwiftUI
import Testing

@testable import KinofinUI

/// Harbour Lights' season 4 as `/Shows/t1/Episodes` lists it, files included when asked for, then a special.
private func harbourEpisodes(played: Set<Int>, files: Bool = true, size: Int64 = 2_000_000_000) -> [BaseItem] {
    func file(_ id: String) -> [MediaSource] {
        [MediaSource(id: "ms-\(id)", container: "mkv", supportsDirectPlay: true, size: size, path: "/tv/\(id).mkv")]
    }
    var special = episode("h0e1", show: "Harbour Lights", season: 0, number: 1, minutes: 20)
    special.seriesID = "t1"
    if files { special.mediaSources = file(special.id) }
    return (1...10).map { n in
        var e = episode("h4e\(n)", show: "Harbour Lights", season: 4, number: n, minutes: 50)
        e.seriesID = "t1"
        e.userData = UserData(played: played.contains(n))
        if files { e.mediaSources = file(e.id) }
        return e
    } + [special]
}

/// Home's server, whose Harbour Lights episodes are watched as `played` says at the moment they are asked for.
private func harbourServer(_ played: Locked<Set<Int>>, size: Int64 = 2_000_000_000) -> FakeTransport {
    FakeTransport { request in
        guard request.url?.path == "/Shows/t1/Episodes" else { return try homeServer.handle(request) }
        let fields = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "fields" }?.value ?? ""
        let list = harbourEpisodes(played: played.value, files: fields.contains("MediaSources"), size: size)
        return (200, Data("{\"Items\":".utf8) + json(list) + Data(",\"TotalRecordCount\":\(list.count)}".utf8))
    }
}

/// Signed in to `server`, downloads going nowhere (no client), with Settings in a scratch suite.
@MainActor private func library(_ folder: URL, _ server: FakeTransport, removeWatched: Bool, free: Int64 = 1_000_000_000_000)
    async throws -> (AppModel, LibraryModel)
{
    let (app, library) = try await signedIn(folder, server: server)
    let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "rules-\(UUID().uuidString)")))
    prefs.removeWatchedDownloads = removeWatched
    library.remembers = prefs
    library.downloadStore = DownloadStore(root: library.downloadStore.root, freeSpace: { free })
    library.downloads = Downloader(
        store: library.downloadStore, configuration: StubServer.configuration, freeSpace: { free }, client: { _ in nil })
    return (app, library)
}

@MainActor private func harbour(_ library: LibraryModel) async throws -> MergedItem {
    let show = try #require(library.home?.recentShows.first { $0.title == "Harbour Lights" })
    await library.detail(show).load()
    return library.detail(show).merged
}

// MARK: The rule

/// Episodes 1 to 10 with 1 to 4 watched: the next three unwatched are 5, 6 and 7.
@Test func keepsNextThreeUnwatched() {
    let wanted = DownloadRule.wanted(harbourEpisodes(played: [1, 2, 3, 4]), count: 3)
    #expect(wanted.map(\.id) == ["h4e5", "h4e6", "h4e7"])
}

/// Specials are never counted, and an episode with no file (one not aired yet) is not one to keep.
@Test func skipsSpecials() {
    var list = harbourEpisodes(played: Set(1...8))
    list[9].mediaSources = []
    #expect(DownloadRule.wanted(list, count: 3).map(\.id) == ["h4e9"])
    #expect(DownloadRule.wanted(harbourEpisodes(played: Set(1...10)), count: 3).isEmpty)
}

/// The rules live beside the downloads, and the folder scan leaves their file alone.
@Test func rulesKeptBesideTheDownloads() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = DownloadStore(root: folder)
    #expect(store.rules().isEmpty)
    let show = BaseItem(id: "t1", name: "Harbour Lights", serverID: "s1", type: "Series")
    store.saveRules([DownloadRule(serverID: "s1", show: show)])
    _ = store.scan()
    let rules = store.rules()
    #expect(rules.map(\.id) == ["s1/t1"] && rules.first?.show.name == "Harbour Lights" && rules.first?.show.serverID == "s1")
    #expect(rules.first?.count == 3)
}

// MARK: In the library

@MainActor @Test func changingTheGlobalKeepCountPreservesTheMacsShowOverride() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await library(folder, harbourServer(Locked([])), removeWatched: false)
    let show = BaseItem(id: "t1", name: "Harbour Lights", serverID: "s1", type: .series)
    let other = BaseItem(id: "other", name: "Field Notes", serverID: "other-server", type: .series)
    let own = DownloadRule(serverID: "s1", show: show, count: 3)
    library.rules = [own, DownloadRule(serverID: "other-server", show: other, count: 3)]
    library.remembers?.keepShowCounts = [own.id: 3]

    await library.setKeepCount(5)
    #expect(library.rules.map(\.count) == [3, 5])
    #expect(library.downloadStore.rules().map(\.count) == [3, 5])
    #expect(library.downloads.downloads.map(\.id) == ["s1/h4e1", "s1/h4e2", "s1/h4e3"])
}

/// Keep Next 3 Episodes downloads the three unwatched after the last watched, from the server the rule names, each
/// marked as the rule's; a card says so. Turning it off keeps what came.
@MainActor @Test func keepNextThreeDownloadsTheNextThree() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let played = Locked<Set<Int>>([1, 2, 3, 4])
    let (_, library) = try await library(folder, harbourServer(played), removeWatched: false)
    let show = try await harbour(library)
    await library.keepNext(show, serverID: "s1")
    #expect(library.rules.map(\.id) == ["s1/t1"] && library.downloadStore.rules().count == 1)
    #expect(library.downloads.downloads.map(\.id) == ["s1/h4e5", "s1/h4e6", "s1/h4e7"])
    #expect(library.downloads.downloads.allSatisfy { $0.manifest.ruleID == "s1/t1" && $0.manifest.seriesID == "t1" })
    #expect(library.downloads.downloads.first?.manifest.sourceID == "ms-h4e5" && library.downloads.downloads.first?.manifest.total == 2_000_000_000)
    let card = try #require(library.cards.cards.last)
    #expect(card.title == "Downloading Harbour Lights" && card.detail == "3 Episodes, 6 GB")
    // Another episode watched: the next one comes; the watched one stays, as removing is off.
    played.value.insert(5)
    await library.evaluateRules()
    #expect(library.downloads.downloads.map(\.id) == ["s1/h4e5", "s1/h4e6", "s1/h4e7", "s1/h4e8"])
    await library.keepNext(show, serverID: nil)
    #expect(library.rules.isEmpty && library.downloadStore.rules().isEmpty && library.downloads.downloads.count == 4)
}

/// With Remove Watched Downloads on, an episode the rule downloaded goes once it is watched anywhere, behind an Undo
/// card; one downloaded by hand is the rule's to leave alone. With it off, nothing goes.
@MainActor @Test func watchedElsewhereRemovedForRulesOnly() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let played = Locked<Set<Int>>([1, 2, 3, 4])
    let (_, library) = try await library(folder, harbourServer(played), removeWatched: true)
    let show = try await harbour(library)
    // Episode 2, downloaded by hand before.
    let manual = DownloadManifest(itemID: "h4e2", serverID: "s1", sourceID: "ms-h4e2", container: "mkv", total: 4, seriesID: "t1")
    library.downloads.add([manual])
    await library.keepNext(show, serverID: "s1")
    played.value.formUnion([5, 6])
    await library.evaluateRules()
    #expect(library.downloads.downloads.map(\.id) == ["s1/h4e2", "s1/h4e7", "s1/h4e8", "s1/h4e9"])
    let card = try #require(library.cards.cards.last)
    #expect(card.title == "Removed 2 Downloads" && card.action?.label == "Undo")
    // Until the card closes the files stay.
    #expect(FileManager.default.fileExists(atPath: try library.downloadStore.folder(DownloadManifest(itemID: "h4e5", serverID: "s1", sourceID: "ms-h4e5", container: "mkv", total: 0)).path))
    library.cards.dismiss(card)
    #expect(!FileManager.default.fileExists(atPath: try library.downloadStore.folder(DownloadManifest(itemID: "h4e5", serverID: "s1", sourceID: "ms-h4e5", container: "mkv", total: 0)).path))
    // Off: nothing more goes, however much is watched.
    library.remembers?.removeWatchedDownloads = false
    played.value.insert(7)
    await library.evaluateRules()
    #expect(library.downloads.downloads.map(\.id).contains("s1/h4e7"))
}

/// Closing the player on a watched title with its download, and the setting on: the card "Removed …" with Undo. The
/// folder stays until the card closes; Undo brings the download back as it was. With the setting off, or the title
/// not finished, nothing goes.
@MainActor @Test func removalWaitsForUndoCard() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await library(folder, harbourServer(Locked([])), removeWatched: true)
    var episode = BaseItem(id: "h4e3", name: "Fog Bank", serverID: "s1", type: "Episode")
    (episode.seriesName, episode.parentIndexNumber, episode.indexNumber) = ("Harbour Lights", 4, 3)
    let m = DownloadManifest(itemID: "h4e3", serverID: "s1", sourceID: "ms-h4e3", container: "mkv", total: 4, seriesID: "t1")
    try library.downloadStore.create(m)
    try Data(count: 4).write(to: library.downloadStore.partURL(m))
    try library.downloadStore.finish(m)
    library.downloadStore.saveItem(episode, for: m)
    library.downloads = Downloader(store: library.downloadStore, configuration: StubServer.configuration, client: { _ in nil })
    let copy = PlayableCopy(serverID: "s1", serverName: "home", itemID: "h4e3", source: MediaSource(id: "ms-h4e3", container: "mkv"))

    library.playbackEnded([copy], finished: false)
    #expect(library.downloads.downloads.count == 1 && library.cards.cards.isEmpty)

    library.playbackEnded([copy], finished: true)
    let card = try #require(library.cards.cards.last)
    #expect(card.title == "Removed Harbour Lights S4, E3" && card.detail == "0 KB" && card.action?.label == "Undo")
    #expect(try library.downloads.downloads.isEmpty && FileManager.default.fileExists(atPath: library.downloadStore.fileURL(m).path))
    card.action?.run()
    library.cards.dismiss(card)
    #expect(try library.downloads.downloads.map(\.state) == [.done] && FileManager.default.fileExists(atPath: library.downloadStore.fileURL(m).path))

    library.playbackEnded([copy], finished: true)
    library.cards.dismiss(try #require(library.cards.cards.last))
    #expect(try library.downloads.downloads.isEmpty && !FileManager.default.fileExists(atPath: library.downloadStore.folder(m).path))

    // Off (the default): a watched title keeps its download.
    try library.downloadStore.create(m)
    library.downloads = Downloader(store: library.downloadStore, configuration: StubServer.configuration, client: { _ in nil })
    library.remembers?.removeWatchedDownloads = false
    library.playbackEnded([copy], finished: true)
    #expect(library.downloads.downloads.count == 1)
}

/// Download again while the Undo card shows (the title's page, or its season): the download comes back as Undo
/// would bring it, so the card closing later deletes nothing of it.
@MainActor @Test func downloadAgainBeforeTheCardCloses() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await library(folder, harbourServer(Locked([])), removeWatched: true)
    let show = try await harbour(library)
    var episode = BaseItem(id: "h4e3", name: "Fog Bank", serverID: "s1", type: "Episode")
    (episode.seriesName, episode.parentIndexNumber, episode.indexNumber) = ("Harbour Lights", 4, 3)
    let m = DownloadManifest(itemID: "h4e3", serverID: "s1", sourceID: "ms-h4e3", container: "mkv", total: 4, seriesID: "t1")
    try library.downloadStore.create(m)
    try Data(count: 4).write(to: library.downloadStore.partURL(m))
    try library.downloadStore.finish(m)
    library.downloadStore.saveItem(episode, for: m)
    library.downloads = Downloader(store: library.downloadStore, configuration: StubServer.configuration, client: { _ in nil })
    let copy = PlayableCopy(serverID: "s1", serverName: "home", itemID: "h4e3", source: MediaSource(id: "ms-h4e3", container: "mkv"))

    library.playbackEnded([copy], finished: true)
    var card = try #require(library.cards.cards.last)
    library.startDownload(MergedItem(id: "h4e3", copies: [ItemCopy(serverID: "s1", item: episode)]), copy: copy)
    library.cards.dismiss(card)
    #expect(library.downloads.download("s1/h4e3")?.state == .done)
    #expect(FileManager.default.fileExists(atPath: try library.downloadStore.fileURL(m).path))

    library.playbackEnded([copy], finished: true)
    card = try #require(library.cards.cards.last)
    await library.downloadSeason(show, season: 4, serverID: "s1")
    library.cards.dismiss(card)
    #expect(library.downloads.download("s1/h4e3")?.state == .done)
    #expect(FileManager.default.fileExists(atPath: try library.downloadStore.fileURL(m).path))
}

/// Undo on one still waiting for room: it goes back through the 20 GB free rule, never straight to its server.
@MainActor @Test func undoWaitsForSpaceAgain() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await library(folder, harbourServer(Locked([])), removeWatched: true, free: 35_000_000_000)
    let m = DownloadManifest(itemID: "h4e3", serverID: "s1", sourceID: "ms-h4e3", container: "mkv", total: 30_000_000_000)
    library.downloads.add([m])
    let taken = try #require(library.downloads.detach("s1/h4e3"))
    library.downloads.attach(taken)
    guard case .waiting(.space)? = library.downloads.download("s1/h4e3")?.state else {
        Issue.record("\(String(describing: library.downloads.download("s1/h4e3")?.state))")
        return
    }
}

/// Undo on a rule's episode keeps it for good: it becomes a download of its own, which the rule never removes again.
@MainActor @Test func undoKeepsARuleEpisode() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let played = Locked<Set<Int>>([1, 2, 3, 4])
    let (_, library) = try await library(folder, harbourServer(played), removeWatched: true)
    let show = try await harbour(library)
    await library.keepNext(show, serverID: "s1")
    played.value.insert(5)
    await library.evaluateRules()
    let card = try #require(library.cards.cards.last)
    #expect(card.title == "Removed Harbour Lights S4, E5")
    card.action?.run()
    library.cards.dismiss(card)
    #expect(library.downloads.download("s1/h4e5")?.manifest.ruleID == nil)
    await library.evaluateRules()
    #expect(library.downloads.download("s1/h4e5") != nil)
}

/// Download Season takes every episode of the season from the server picked, checked against the 20 GB free rule as a
/// whole: too little room and they all wait, with a card that says how much is needed.
@MainActor @Test func waitsForFreeSpace() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await library(folder, harbourServer(Locked([])), removeWatched: false, free: 35_000_000_000)
    let show = try await harbour(library)
    await library.downloadSeason(show, season: 4, serverID: "s1")
    #expect(library.downloads.downloads.count == 10)
    #expect(library.downloads.downloads.allSatisfy { $0.manifest.ruleID == nil && $0.manifest.seriesID == "t1" })
    let card = try #require(library.cards.cards.last)
    #expect(card.title == "Waiting to Download Harbour Lights Season 4" && card.detail == "Not Enough Storage")
}

/// Download Season with room: a card names the season, its count and size; what is already here is not fetched twice.
@MainActor @Test func downloadSeasonSkipsWhatIsHere() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await library(folder, harbourServer(Locked([])), removeWatched: false)
    let show = try await harbour(library)
    library.downloads.add([DownloadManifest(itemID: "h4e1", serverID: "s1", sourceID: "ms-h4e1", container: "mkv", total: 4, seriesID: "t1")])
    await library.downloadSeason(show, season: 4, serverID: "s1")
    #expect(library.downloads.downloads.count == 10)
    let card = try #require(library.cards.cards.last)
    #expect(card.title == "Downloading Harbour Lights Season 4" && card.detail == "9 Episodes, 18 GB")
}

/// Its episodes share their show and its pictures. Both came anew with every episode.
@MainActor @Test func aSeasonAsksForItsShowOnce() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let shows = harbourServer(Locked([]))
    let server = FakeTransport { request in
        request.url!.path.contains("/Images/") ? (200, Data("jpeg".utf8)) : try shows.handle(request)
    }
    let (_, library) = try await library(folder, server, removeWatched: false)
    let show = try await harbour(library)
    let before = server.requests.count
    await library.downloadSeason(show, season: 4, serverID: "s1")
    await waitUntil { library.downloads.downloads.allSatisfy { $0.manifest.detailsAt != nil } }
    let asked = server.requests.dropFirst(before).map { $0.url!.path }.filter { $0.hasPrefix("/Items/t1") }
    #expect(asked.sorted() == ["/Items/t1", "/Items/t1/Images/Backdrop"])
}

/// Keep Next can have the first episodes of the season in line: they come with the rest of it, as they air, and stay the
/// rule's.
@MainActor @Test func downloadSeasonTakesAlongWhatIsKept() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await library(folder, harbourServer(Locked([])), removeWatched: false)
    let show = try await harbour(library)
    await library.keepNext(show, serverID: "s1")
    library.downloads.add([DownloadManifest(itemID: "m1", serverID: "s1", sourceID: "m1", container: "mkv", total: 4)])
    #expect(library.downloads.downloads.map(\.id) == ["s1/m1", "s1/h4e1", "s1/h4e2", "s1/h4e3"])
    await library.downloadSeason(show, season: 4, serverID: "s1")
    #expect(library.downloads.downloads.map(\.id) == ["s1/h4e1", "s1/h4e2", "s1/h4e3", "s1/m1"] + (4...10).map { "s1/h4e\($0)" })
    #expect(library.downloads.downloads.filter { $0.manifest.ruleID == "s1/t1" }.count == 3)
}

/// Remove All takes the rules with it: otherwise the next launch would fetch their episodes again.
@MainActor @Test func removeAllEndsTheRules() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await library(folder, harbourServer(Locked([])), removeWatched: false)
    let show = try await harbour(library)
    await library.keepNext(show, serverID: "s1")
    library.removeAllDownloads()
    #expect(library.downloads.downloads.isEmpty && library.rules.isEmpty && library.downloadStore.rules().isEmpty)
}

/// The keys a show's choices are kept under in UserDefaults, as the Mac reads and writes them. A count: the server and the
/// show ("server/show") with no person. DIFFERS from the iPhone, which puts the person first ("user/server/show")
/// (`keepChoicesAreKeyedByPersonServerAndShow` in KinofinModelsTests/DownloadEngineContractTests.swift). A count the
/// iPhone's way is not one the Mac reads. An episode taken from the show: as on the iPhone, with the person. rules.json
/// names the rule's owner on both, and so does each download a rule made; one asked for by hand names nobody here.
@MainActor @Test func keepChoicesAreKeyedByServerAndShow() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await library(folder, harbourServer(Locked([1, 2, 3, 4])), removeWatched: false)
    let show = try await harbour(library)
    library.remembers?.keepShowCounts = ["s1/t1": 2, "u1/s1/t1": 5]
    await library.keepNext(show, serverID: "s1")
    #expect(library.rules.map(\.count) == [2] && library.downloads.downloads.map(\.id) == ["s1/h4e5", "s1/h4e6"])
    #expect(library.downloadStore.rules().map(\.id) == ["s1/t1"])
    #expect(library.downloadStore.rules().map(\.ownerUserID) == ["u1"])
    #expect(library.downloads.downloads.map(\.manifest.ownerUserID) == ["u1", "u1"])

    library.removeDownload("s1/h4e5")
    #expect(library.remembers?.declinedKeepEpisodes == ["u1/s1/t1/h4e5"])
}

// MARK: Snapshots

/// The show page with Keep Next 3 on: the glyph filled between ♡ and ⋯, the episodes' marks in their lines.
@MainActor @Test func showPageKeepingNextThree() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await library(folder, harbourServer(Locked([1, 2, 3, 4, 5, 6])), removeWatched: false)
    let show = try await harbour(library)
    await library.keepNext(show, serverID: "s1")
    library.cards.cards.forEach(library.cards.dismiss)
    library.open(show)
    let rep = try await renderWindow(
        RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900), name: "show-keep-next",
        appearance: .darkAqua)
    #expect(hasContent(rep))
}

/// The Downloads page with a rule: its row last, the show's poster, the server it keeps from.
@MainActor @Test func downloadsPageWithRules() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await library(folder, harbourServer(Locked([1, 2, 3, 4])), removeWatched: false)
    let show = try await harbour(library)
    await library.keepNext(show, serverID: "s1")
    library.cards.cards.forEach(library.cards.dismiss)
    library.sidebar = .downloads
    let rep = try await renderWindow(
        RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900), name: "downloads-rules",
        appearance: .darkAqua)
    #expect(hasContent(rep))
}

/// A server's sizes can be anything: a season of Int64.max files waits for space instead of trapping on its sum.
@MainActor @Test func hugeSizesWaitForSpace() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await library(folder, harbourServer(Locked([]), size: .max), removeWatched: false)
    let show = try await harbour(library)
    await library.downloadSeason(show, season: 4, serverID: "s1")
    #expect(library.cards.cards.last?.title == "Waiting to Download Harbour Lights Season 4")
}
