import Foundation
import KinofinKit
@testable import KinofinModels
import KinofinTestSupport
import Testing

/// The Mac's remaining features on iOS, by the rules both apps share.
@MainActor @Suite struct MacParityTests {
    private func defaults() -> UserDefaults { testDefaults(suiteName: "parity-\(UUID())")! }
    private var show: BaseItem { BaseItem(id: "show", name: "Harbour Lights", serverID: "bristol", type: "Series") }

    @Test func downloadNowIsOfferedOnlyWhileADownloadWaitsForWiFi() {
        #expect(DownloadRules.offersDownloadNow(.waiting(.wifi)))
        #expect(!DownloadRules.offersDownloadNow(.waiting(.unreachable)))
        #expect(!DownloadRules.offersDownloadNow(.waiting(.space(needed: 10, free: 1))))
        #expect(!DownloadRules.offersDownloadNow(.downloading))
        #expect(!DownloadRules.offersDownloadNow(.paused))
        #expect(!DownloadRules.offersDownloadNow(.done))
    }

    @Test func aShowHasOneRulePerServerAndOffTakesItOut() {
        let other = DownloadRule(serverID: "bristol", show: BaseItem(id: "other", name: "Field Notes", serverID: "bristol", type: "Series"))
        let three = DownloadRule(serverID: "bristol", show: show, count: 3)
        let five = DownloadRules.keeping([other, three], show: show, serverID: "bristol", count: 5)
        #expect(five.count == 2 && five.contains(other))
        let kept = try? #require(five.first { $0.show.id == "show" })
        #expect(kept?.count == 5 && kept?.show == three.show)
        #expect(DownloadRules.keeping(five, show: show, serverID: "bristol", count: 0) == [other])
        // Another server's rule for the same show is its own.
        #expect(DownloadRules.keeping([three], show: show, serverID: "edinburgh", count: 3).count == 2)
        #expect(DownloadRules.keepCounts.map(DownloadRules.keepTitle) == ["Off", "Next 3", "Next 5", "Next 10"])
    }

    @Test func theSettingsCountIsEveryShows() {
        let a = DownloadRule(serverID: "s", show: show, count: 10)
        let b = DownloadRule(serverID: "s", show: BaseItem(id: "b", name: "B", serverID: "s", type: "Series"), count: 3)
        #expect(DownloadRules.counts([a, b], setting: 5).map(\.count) == [5, 5])
        #expect(DownloadRules.counts([a, b], setting: 0).map(\.count) == [0, 0])
    }

    @Test func keepMenuAndNewDownloadUseTheSettingsChoices() {
        let d = defaults()
        let prefs = Preferences(defaults: d)
        #expect(DownloadRules.keepMenuTitle(DownloadRules.nextCount(prefs.keepDownloads)) == "Keep Next 3 Episodes")
        d.set(10, forKey: Preferences.Key.keepDownloads.rawValue)
        let count = DownloadRules.nextCount(prefs.keepDownloads)
        #expect(DownloadRules.keepMenuTitle(count) == "Keep Next 10 Episodes")
        let rule = DownloadRule(serverID: "bristol", show: show, count: count)
        #expect(DownloadRules.counts([rule], setting: 0).first?.count == 0)
        #expect(DownloadRules.keepMenuTitle(DownloadRules.nextCount(0)) == "Keep Next 3 Episodes")

        let source = MediaSource(id: "video", container: "mkv", size: 1_900_000_000)
        let original = DownloadRules.manifest(item: show, serverID: "bristol", source: source, quality: prefs.downloadQuality)
        #expect(original.container == "mkv" && original.convertedBitrate == nil && original.total == 1_900_000_000)
        d.set("Smaller", forKey: Preferences.Key.downloadQuality.rawValue)
        let smaller = DownloadRules.manifest(item: show, serverID: "bristol", source: source, quality: prefs.downloadQuality)
        #expect(smaller.container == "mp4" && smaller.convertedBitrate == DownloadRules.smallerBitrate)
    }

    /// Off in Settings lets a kept show rest, and a count there brings it back. Off on its page forgets it.
    @Test func aKeptShowFollowsTheSetting() async {
        let store = DownloadStore(root: FileManager.default.temporaryDirectory.appending(path: "kinofin-parity-\(UUID())"), freeSpace: { 0 })
        let model = TouchDownloads(store: store, defaults: defaults(), configuration: .ephemeral)
        func isKept() -> Bool { model.keeps(show: "show", serverID: "bristol") }
        #expect(!isKept())
        await model.toggleKeep(true, show: show, serverID: "bristol")
        #expect(isKept() && store.rules().map(\.count) == [3])
        model.keepCount = 10
        #expect(isKept() && store.rules().map(\.count) == [10])
        model.keepCount = 0
        #expect(!isKept() && model.keptShows.isEmpty && store.rules().count == 1)
        model.keepCount = 5
        #expect(isKept() && store.rules().map(\.count) == [5])
        await model.toggleKeep(false, show: show, serverID: "bristol")
        #expect(!isKept() && store.rules().isEmpty)
        await model.toggleKeep(true, show: show, serverID: "bristol")
        model.removeAll()
        #expect(store.rules().isEmpty && model.downloads.isEmpty)
    }

    @Test func removeAllAsksWithTheCountAndSize() {
        #expect(DownloadRules.removeAllMessage(count: 3, bytes: 1_900_000_000, device: "iPhone")
            == "1.9 GB in 3 downloads are removed from this iPhone and stay in your library.")
        #expect(DownloadRules.removeAllMessage(count: 1, bytes: 9_400_000_000, device: "iPad").hasPrefix("9.4 GB in 1 download "))
    }

    @Test func onlyWhenTheAudioIsInAnotherLanguageReadsInTitleCaseOnIOSAndReachesTheTrackChoice() {
        #expect(SettingsChoices.onlyForeignTitle(audio: "", titleCase: true) == "Only for Foreign Audio")
        #expect(SettingsChoices.onlyForeignTitle(audio: "") == "Only when the audio is in another language")
        let d = defaults()
        d.set("eng", forKey: Preferences.Key.audioLanguage.rawValue); d.set(true, forKey: Preferences.Key.subtitlesOn.rawValue)
        d.set(true, forKey: Preferences.Key.onlyForeignAudio.rawValue)
        #expect(Preferences(defaults: d).tracks(forShow: nil).ownLanguage == "eng")
        d.set(false, forKey: Preferences.Key.onlyForeignAudio.rawValue)
        #expect(Preferences(defaults: d).tracks(forShow: nil).ownLanguage == nil)
    }

    @Test func getInfoWithoutACopySaysTheTitleAndYear() {
        var item = BaseItem(id: "m", name: "Low Tide", serverID: "s", type: "Movie"); item.productionYear = 2021
        let info = PagePresentation.info(item, copy: nil)
        #expect(info.prefix(2).map(\.value) == ["Low Tide", "2021"])
    }

    @Test func theProfileSeerrUsesByDefaultIsMarkedDefault() {
        let server = SeerrQualityServer(serverID: 1, profileID: 4, profiles: [SeerrProfile(id: 4, name: "HD-1080p"), SeerrProfile(id: 6, name: "Any")])
        #expect(RequestRules.profileNote(server.profiles[0], server: server) == "Default")
        #expect(RequestRules.profileNote(server.profiles[1], server: server) == nil)
    }

    @Test func diagnosticsSayVersionsAndPlaybackAndScrubServersAndTokens() {
        let text = DiagnosticsReport.text(app: "Kinofin 1.0 (1)", system: "iOS 26.2", servers: ["10.11.5", nil],
            play: LastPlayback(engine: .avPlayer, method: .directPlay, reasons: []), errors: [])
        #expect(text == "Kinofin 1.0 (1)\niOS 26.2\n\nServer 1: Jellyfin 10.11.5, reachable\nServer 2: not reachable\n\nPlayback: Direct Play, AVPlayer, from minute 0\n\nRecent errors: none\n")
        #expect(DiagnosticsReport.scrub("GET https://home.example.com:8096/Items?api_key=SECRET failed", hosts: []) == "GET <server>/Items failed")
        #expect(DiagnosticsReport.scrub(#"Token="abc123""#, hosts: []) == #"Token="<redacted>""#)
        #expect(DiagnosticsReport.scrub("home.example.com timed out", hosts: ["home.example.com"]) == "<server> timed out")
    }

    @Test func showFoldersAsksForFoldersOnlyWhenOnAndIsKeptWithTheMacsKey() {
        #expect(GridRules.sourceKind(.movies) == .folders(.movies) && GridRules.sourceKind(.shows) == .folders(.tvShows))
        // By the library's kind, in the server's own word for it.
        #expect(CollectionKind.movies.rawValue == "movies" && CollectionKind.tvShows.rawValue == "tvshows")
        #expect(GridRules.sourceKind(.shows, folders: false) == .shows)
        #expect(GridRules.sourceKind(.collections, folders: true) == .collections)
        #expect(GridRules.folderType(.favorites) == nil)
        let d = defaults()
        let grid = LibraryGridModel(kind: .movies, defaults: d)
        #expect(grid.showsFolders == false && grid.query.recursive)
        grid.showsFolders = true
        #expect(Preferences(defaults: d).folderViews == [.movies] && d.stringArray(forKey: "folderViews") == ["movies"] && !grid.query.recursive)
        let shows = LibraryGridModel(kind: .shows, defaults: d)
        #expect(shows.showsFolders == false)
        shows.showsFolders = true
        #expect(Preferences(defaults: d).folderViews == [.movies, .tvShows] && d.stringArray(forKey: "folderViews") == ["movies", "tvshows"])
        #expect(LibraryGridModel(kind: .collections, defaults: d).showsFolders == nil)
    }

    @Test func aWatchlistTitleNotInTheLibraryShowsItsYearUnderItsPoster() {
        let entry = WatchlistEntry(title: TraktTitle(kind: .movie, title: "A New Horizon", year: 2026, ids: TraktIDs(trakt: 2)))
        let tile = HomeTile(entry: entry, servers: [])
        #expect(tile.shelfLine == "2026")
    }
}
