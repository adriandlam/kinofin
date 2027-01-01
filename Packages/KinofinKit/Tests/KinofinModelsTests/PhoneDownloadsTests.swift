import AVFoundation
import Foundation
import KinofinKit
@testable import KinofinModels
import KinofinTestSupport
import QuartzCore
import Synchronization
import Testing

@MainActor @Suite struct PhoneDownloadsTests {
    private func episode(_ number: Int, season: Int = 4, played: Bool = false) -> BaseItem {
        var item = BaseItem(id: "s\(season)e\(number)", name: "Episode \(number)", serverID: "s", type: "Episode")
        item.seriesID = "show"; item.seriesName = "Harbour Lights"; item.parentIndexNumber = season; item.indexNumber = number
        item.userData = UserData(played: played); item.runTimeTicks = 2_800 * PlaybackClock.tick
        item.mediaSources = [MediaSource(id: item.id, container: "mp4", supportsDirectPlay: true, size: 2_100_000_000)]
        return item
    }
    private func store() -> DownloadStore {
        DownloadStore(root: FileManager.default.temporaryDirectory.appending(path: "kinofin-downloads-phone-\(UUID())"), freeSpace: { 112_000_000_000 })
    }
    private func model(store: DownloadStore) -> TouchDownloads {
        TouchDownloads(store: store, defaults: testDefaults(suiteName: "kinofin-tests-downloads-\(UUID())")!, configuration: .ephemeral)
    }
    private func client(_ transport: FakeTransport = FakeTransport { _ in (204, Data()) }) -> JellyfinClient {
        JellyfinClient(baseURL: URL(string: "https://home.invalid/jellyfin")!, identity: ClientIdentity(deviceID: "d", deviceName: "Phone"), token: "secret", userID: "u", transport: transport)
    }
    private var dated: JSONEncoder { let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; return encoder }
    @Test func aBreakDoesNotCountIntoTheSpeed() {
        let start = Date(timeIntervalSince1970: 0)
        var speed = DownloadSpeed(at: start, bytes: 0)
        speed.add(5_000, at: start.addingTimeInterval(12))
        // Its server was away for seven minutes: neither the wait nor the bytes before it count.
        speed.add(6_000, at: start.addingTimeInterval(432))
        #expect(speed.rate == nil)
        speed.add(1_006_000, at: start.addingTimeInterval(442))
        #expect(speed.rate == 100_000)
    }
    @Test func aSpecialIsCalledOne() {
        #expect(Spoilers.number(episode(1, season: 0)) == "Special 1" && Spoilers.number(episode(1, season: 4)) == "S4, E1")
    }
    @Test func stampingFillsOnlyAMissingSeriesID() {
        var orphan = episode(2); orphan.seriesID = nil
        let stamped = DownloadRules.stamped([episode(1), orphan], seriesID: "fallback")
        #expect(stamped.map(\.seriesID) == ["show", "fallback"])
    }
    @Test func seasonCommandsUseTheSelectedSeasonAndDisableWhenEveryEpisodeIsCovered() {
        #expect(DownloadRules.seasonTitle(4) == "Download Season 4")
        #expect(DownloadRules.seasonTitle(0) == "Download Specials")
        #expect(!DownloadRules.seasonDisabled(episodeIDs: ["1", "2"], existingIDs: ["1"]))
        #expect(DownloadRules.seasonDisabled(episodeIDs: ["1", "2"], existingIDs: ["1", "2", "elsewhere"]))
        #expect(DownloadRules.seasonDisabled(episodeIDs: [], existingIDs: []))
        #expect([0, 3, 5, 10].map(DownloadRules.nextCount) == [3, 3, 5, 10])
    }

    /// Download Seasons: every season with its episode count, a season fully downloaded marked so; offered only
    /// for a show of more than one season, on whichever servers; the page's season is chosen to start; Download
    /// fetches the chosen seasons' episodes not yet downloaded.
    @Test func downloadSeasonsListsEachSeasonAndSkipsWhatsDownloaded() {
        let items = [episode(1, season: 1), episode(2, season: 1), episode(1, season: 2), episode(1, season: 0)]
        let merged = items.map { MergedItem(id: $0.id, copies: [ItemCopy(serverID: "a", item: $0)]) }
        let picks = DownloadRules.seasonPicks(merged, serverID: "a", covered: ["a/s2e1"])
        // Specials last, as on the show's page.
        #expect(picks == [
            DownloadRules.SeasonPick(number: 1, episodes: 2, downloaded: false),
            DownloadRules.SeasonPick(number: 2, episodes: 1, downloaded: true),
            DownloadRules.SeasonPick(number: 0, episodes: 1, downloaded: false),
        ])
        #expect(picks.map(\.detail) == ["2 Episodes", "Downloaded", "1 Episode"] && picks[2].title == "Specials")
        #expect(DownloadRules.ordered(items).map(\.id) == ["s1e1", "s1e2", "s2e1", "s0e1"])
        #expect(DownloadRules.offersSeasonPicks([picks]) && DownloadRules.offersSeasonPicks([[picks[0]], [picks[1]]]))
        #expect(!DownloadRules.offersSeasonPicks([[picks[0]], [picks[0]]]) && !DownloadRules.offersSeasonPicks([]))
        #expect(DownloadRules.startingSeasons(picks, page: 1) == [1])
        // One already here, or no season on the page: every one that's left.
        #expect(DownloadRules.startingSeasons(picks, page: 2) == [1, 0] && DownloadRules.startingSeasons(picks, page: nil) == [1, 0])
        // Another server's copies aren't counted.
        #expect(DownloadRules.seasonPicks(merged, serverID: "b", covered: []).isEmpty)
        let fetched = DownloadRules.episodes(items.reversed(), seasons: [1, 2], serverID: "a", covered: ["a/s1e2"])
        #expect(fetched.map(\.id) == ["s1e1", "s2e1"])
    }

    @Test func aSeasonSkipsTheSameEpisodeFromAnotherServer() {
        let ep = MergedItem(id: "ep", copies: [
            ItemCopy(serverID: "a", item: episode(1)),
            ItemCopy(serverID: "b", item: episode(7))
        ])
        let covered = DownloadRules.coveredEpisodeIDs([ep], existingIDs: ["a/s4e1"])
        #expect(covered == ["a/s4e1", "b/s4e7"])
        #expect(DownloadRules.seasonDisabled(episodeIDs: ["b/s4e7"], existingIDs: covered))
    }

    @Test func keepToggleUsesTheDownloadsRuleAndSwitchesServers() async {
        let model = model(store: store())
        model.keepCount = 0
        let a = BaseItem(id: "a", name: "Harbour Lights", serverID: "one", type: "Series")
        let b = BaseItem(id: "b", name: "Harbour Lights", serverID: "two", type: "Series")
        let copies = [ItemCopy(serverID: "one", item: a), ItemCopy(serverID: "two", item: b)]
        await model.toggleKeep(true, show: a, serverID: "one", copies: copies)
        #expect(model.keeps(show: a.id, serverID: "one") && model.keptShows.map(\.count) == [3])
        await model.toggleKeep(true, show: b, serverID: "two", copies: copies)
        #expect(!model.keeps(show: a.id, serverID: "one") && model.keeps(show: b.id, serverID: "two"))
    }

    @Test func storageUsesTheSelectedQualityAndOffersSmallerOnlyWhenItWouldFit() {
        let storage = DownloadRules.Storage(original: 12, smaller: 5, available: 5)
        #expect(!storage.fits(.original))
        #expect(storage.fits(.smaller))
        #expect(storage.offersSmaller)
        #expect(!DownloadRules.Storage(original: 12, smaller: 5, available: 4).offersSmaller)
        #expect(!DownloadRules.Storage(original: 12, smaller: nil, available: 5).offersSmaller)
        #expect(!DownloadRules.Storage(original: 12, smaller: 5, available: 12).offersSmaller)
        #expect(DownloadRules.Storage(original: nil, smaller: nil, available: 5).fits(.original))
        #expect(DownloadRules.Storage(original: 0, smaller: 0, available: -5).fits(.original))
    }

    /// Freeing what the alert says has to be enough: rounded up, and with what is kept free made up first.
    @Test func theStorageAlertSaysWhatToFreeUp() {
        func alert(_ size: Int64, room: Int64) -> String {
            DownloadRules.Storage(original: size, smaller: nil, available: room).tooLittle(for: .original)
        }
        #expect(alert(4_400_000_000, room: 3_000_000_000) == "Free up 1.4 GB to download this.")
        #expect(alert(4_410_000_000, room: 3_000_000_000) == "Free up 1.5 GB to download this.")
        #expect(alert(4_400_000_000, room: -1_000_000_000) == "Free up 5.4 GB to download this.")
        #expect(alert(.max, room: .min).hasPrefix("Free up "))
        // A phone fuller than what is kept free is measured as that, not as merely full.
        let full = DownloadStore(root: FileManager.default.temporaryDirectory.appending(path: "kinofin-downloads-full-\(UUID())"),
            freeSpace: { DownloadStore.keepFree - 1_000_000_000 })
        #expect(model(store: full).storage(items: [episode(7)], serverID: "s").tooLittle(for: .original) == "Free up 3.1 GB to download this.")
    }

    /// A downloaded film, and a show with a downloaded episode, play with their server away: no tile greys them.
    @Test func whatIsDownloadedStaysBrightWhileItsServerIsAway() {
        let done = Download(manifest: DownloadManifest(itemID: "e7", serverID: "s", sourceID: "src", container: "mkv", total: 1, seriesID: "show"),
            bytes: 1, state: .done)
        let coming = Download(manifest: DownloadManifest(itemID: "film", serverID: "s", sourceID: "src", container: "mkv", total: 1),
            bytes: 0, state: .queued)
        let saved = Download.savedIDs([done, coming])
        let show = MergedItem(serverID: "s", item: BaseItem(id: "show", name: "Harbour Lights", serverID: "s", type: .series))
        let film = MergedItem(serverID: "s", item: BaseItem(id: "film", name: "Low Tide", serverID: "s", type: .movie))
        for (item, dimmed) in [(show, false), (film, true)] {
            #expect(LibraryPoster(item, servers: [], down: ["s"], saved: saved).dimmed == dimmed)
            #expect(SearchTitleRow(item, servers: [], down: ["s"], saved: saved).dimmed == dimmed)
            #expect(HomeTile(item: item, landscape: false, servers: [], down: ["s"], saved: saved).dimmed == dimmed)
            #expect(HomeHero(item: item, servers: [], down: ["s"], saved: saved).dimmed == dimmed)
            #expect(!HomeTile(item: item, landscape: false, servers: [], saved: saved).dimmed)
        }
    }

    @Test func qualityDefaultsToOriginalAndOverridesApplyToOneDownload() {
        let store = store()
        let defaults = testDefaults(suiteName: "kinofin-tests-quality-\(UUID())")!
        let model = TouchDownloads(store: store, defaults: defaults, configuration: .ephemeral)
        #expect(model.quality == .original)
        model.quality = .smaller
        model.add(items: [episode(1)], serverID: "s")
        model.add(items: [episode(2)], serverID: "s", copy: .original)
        #expect(model.downloads.map(\.manifest.convertedBitrate) == [DownloadRules.smallerBitrate, nil])
        #expect(TouchDownloads(store: store, defaults: defaults, configuration: .ephemeral).quality == .smaller)
    }
    @Test func smallerSizeIsAnEstimateAndMissingRuntimeStaysUnknown() {
        var item = episode(7)
        #expect(DownloadRules.bytes(item, source: item.mediaSources?.first, copy: .original) == 2_100_000_000)
        #expect(DownloadRules.bytes(item, source: item.mediaSources?.first, copy: .smaller) == 700_000_000)
        item.runTimeTicks = nil
        #expect(DownloadRules.bytes(item, source: nil, copy: .smaller) == nil)
        #expect(DownloadRules.bytes(item, source: nil, copy: .original) == nil)
    }
    @Test func originalAndSmallerRequestsLeaveNetworkPolicyToTheSession() throws {
        let manifest = DownloadManifest(itemID: "item", serverID: "s", sourceID: "alternate", container: "mp4", total: 0)
        let original = try TouchDownloads.request(manifest, client: client())
        #expect(original.url?.path == "/jellyfin/Items/alternate/Download")
        #expect(original.allowsCellularAccess && original.allowsExpensiveNetworkAccess && original.allowsConstrainedNetworkAccess)
        #expect(original.value(forHTTPHeaderField: "Authorization")?.contains("secret") == true)
        var smaller = manifest; smaller.convertedBitrate = DownloadRules.smallerBitrate
        let request = try TouchDownloads.request(smaller, client: client())
        #expect(request.url?.path == "/jellyfin/Videos/item/stream.mp4")
        let query = URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(query.contains(URLQueryItem(name: "Static", value: "false")))
        #expect(query.contains(URLQueryItem(name: "MediaSourceId", value: "alternate")))
        #expect(query.contains(URLQueryItem(name: "VideoCodec", value: "h264")))
        #expect(!query.contains { $0.name.lowercased().contains("apikey") })
        #expect(request.allowsCellularAccess && request.allowsExpensiveNetworkAccess && request.allowsConstrainedNetworkAccess)
    }
    @Test func oldManifestsDecodeAndConvertedChoiceSurvivesRelaunch() throws {
        let old = Data(#"{"itemID":"item","serverID":"s","sourceID":"src","container":"mp4","total":100,"addedAt":0,"paused":false}"#.utf8)
        #expect(try JSONDecoder().decode(DownloadManifest.self, from: old).convertedBitrate == nil)
        let store = store(); let model = model(store: store)
        model.add(items: [episode(7)], serverID: "s", copy: .smaller)
        let manifest = try #require(store.scan().first?.manifest)
        #expect(manifest.convertedBitrate == DownloadRules.smallerBitrate && manifest.container == "mp4")
        var partial = model.downloads[0]; partial.bytes = 120_000_000
        model.freeze([partial])
        model.pause("s/s4e7")
        #expect(store.scan().first?.manifest.paused == true)
        let relaunched = self.model(store: store)
        #expect(relaunched.downloads.first?.state == .paused && relaunched.downloads.first?.bytes == 120_000_000)
        relaunched.remove("s/s4e7")
        #expect(store.scan().isEmpty)
    }
    @Test func duplicatesDoNotOverwriteExistingDownloadAndUnknownIDsAreHarmless() {
        let store = store(); let model = model(store: store)
        model.add(items: [episode(7), episode(7)], serverID: "s", copy: .original)
        model.add(items: [episode(7)], serverID: "s", copy: .smaller)
        model.pause("missing"); model.resume("missing"); model.remove("missing")
        #expect(model.downloads.count == 1 && model.downloads[0].manifest.convertedBitrate == nil)
    }
    @Test func groupsJoinEpisodesWithinAServerAndExcludeIncompleteFiles() {
        let store = store(); let model = model(store: store)
        model.add(items: [episode(7), episode(8)], serverID: "s", copy: .original)
        var list = model.downloads
        for at in list.indices { list[at].state = .done; list[at].bytes = 100 }
        list.append(Download(manifest: DownloadManifest(itemID: "pending", serverID: "s", sourceID: "pending", container: "mp4", total: 200), bytes: 10, state: .paused))
        let groups = DownloadGroup.groups(list, item: model.item)
        #expect(groups.count == 1 && groups[0].downloads.count == 2 && groups[0].bytes == 200)
        #expect(groups[0].title == "Harbour Lights" && groups[0].detail == "2 Episodes" && groups[0].progress == nil)
    }
    /// A title's page is made anew by what comes in for that title, not at each beat of the others.
    @Test func aPageHearsOnlyOfItsOwnDownloads() {
        let store = store(); let model = model(store: store)
        model.add(items: [episode(7), episode(8)], serverID: "s", copy: .original)
        var other = BaseItem(id: "else", name: "Low Water", serverID: "s", type: "Episode")
        (other.seriesID, other.mediaSources) = ("else", episode(1).mediaSources)
        model.add(items: [other], serverID: "s", copy: .original)
        var list = model.downloads
        list[0].state = .done; list[0].bytes = 2_100_000_000
        for at in [1, 2] { list[at].state = .downloading; list[at].bytes = 5 }
        model.freeze(list)
        func page(_ id: String) -> MergedItem {
            let show = BaseItem(id: id, name: id, serverID: "s", type: "Series")
            return MergedItem(id: id, copies: [ItemCopy(serverID: "s", item: show)])
        }
        /// Whether a page of this title is made anew when `change` happens.
        func hears(_ id: String, _ change: () -> Void) -> Bool {
            let told = Mutex(false)
            withObservationTracking {
                _ = model.titleProgress(model.forTitle(page(id), prefer: "s"), isShow: true)
            } onChange: {
                told.withLock { $0 = true }
            }
            change()
            return told.withLock { $0 }
        }
        func beat(_ at: Int) { list[at].bytes += 1_000; model.freeze(list) }
        #expect(!hears("no download") { beat(1) } && !hears("no download") { beat(2) })
        #expect(hears("show") { beat(1) } && hears("else") { beat(2) })
        #expect(model.forTitle(page("show"), prefer: "s").map(\.bytes) == [2_100_000_000, 2_005])
        // All of it here: the page is quiet again, and still knows the sizes.
        list[1].state = .done; model.freeze(list)
        #expect(model.forTitle(page("show"), prefer: "s").isEmpty && !hears("show") { beat(2) })
        #expect(model.quiet.map(\.bytes) == [2_100_000_000, 2_005, 0])
    }
    @Test func theTabsRowsSummarizeAllEpisodes() {
        let store = store(); let model = model(store: store)
        model.add(items: [episode(7), episode(8)], serverID: "s", copy: .original)
        var movie = BaseItem(id: "m", name: "The Long Voyage", serverID: "s", type: "Movie"); movie.runTimeTicks = 173 * 600_000_000
        movie.mediaSources = [MediaSource(id: "m", container: "mp4", supportsDirectPlay: true, size: 9_400_000_000)]
        model.add(items: [movie], serverID: "s", copy: .original)
        var list = model.downloads
        list[0].state = .done; list[0].bytes = 2_100_000_000
        list[1].state = .downloading; list[1].bytes = 1_050_000_000
        list[2].state = .waiting(.wifi)
        let rows = DownloadGroup.groups(list, item: model.item, coming: true)
        #expect(rows.map(\.title) == ["Harbour Lights", "The Long Voyage"])
        #expect(rows[0].line(server: "Home") == "1 of 2 Episodes" && rows[0].progress == 0.75 && !rows[0].stopped)
        #expect(rows[0].line(server: "Home", rates: [list[1].id: 1_050_000_000 / 300]) == "1 of 2 Episodes, 5 min left")
        let caption = rows[0].rowCaption(server: "Home", rates: [list[1].id: 1_050_000_000 / 300])
        #expect(caption.leading == "1 of 2 Episodes" && caption.trailing == "5 min left")
        #expect(rows[1].detail == "2 hr 53 min" && rows[1].line(server: "Home") == "Waiting for Wi-Fi")
        model.freeze(list)
        #expect(model.titles.map(\.representative.id) == [list[0].manifest.itemID], "one still on its way counted as here")
        let show = BaseItem(id: "show", name: "Harbour Lights", serverID: "s", type: "Series")
        let merged = MergedItem(id: show.id, copies: [ItemCopy(serverID: "s", item: show)])
        let matched = model.forTitle(merged, prefer: "offline")
        #expect(matched.map(\.id) == Array(list.prefix(2)).map(\.id))
        #expect(model.titleProgress(matched, isShow: true)?.status == rows[0].line(server: "Home"))
        list[1].state = .paused
        #expect(DownloadGroup.groups(list, item: model.item, coming: true)[0].line(server: "Home") == "1 of 2 Episodes, Paused")
        #expect(DownloadGroup.groups(list, item: model.item, coming: true)[0].stopped)
        #expect(DownloadGroup.episodeLine(list[0], item: model.item(list[0]), server: "Home") == "S4, E7, 47 min, 2.1 GB")
        #expect(DownloadGroup.episodeCaption(list[0], item: model.item(list[0]), server: "Home") == CaptionFacts(["S4, E7", "47 min"], size: "2.1 GB"))
    }
    @Test func removeDownloadTakesEveryServersCopyOfATitle() {
        let model = model(store: store())
        let a = Download(manifest: DownloadManifest(itemID: "m1", serverID: "a", sourceID: "m1", container: "mp4", total: 1), bytes: 1, state: .done)
        let b = Download(manifest: DownloadManifest(itemID: "m2", serverID: "b", sourceID: "m2", container: "mp4", total: 1), bytes: 0, state: .paused)
        let other = Download(manifest: DownloadManifest(itemID: "m1", serverID: "b", sourceID: "m1", container: "mp4", total: 1), bytes: 1, state: .done)
        model.freeze([a, b, other])
        let merged = MergedItem(id: "m", copies: [ItemCopy(serverID: "a", item: BaseItem(id: "m1", name: "M", serverID: "a", type: "Movie")),
            ItemCopy(serverID: "b", item: BaseItem(id: "m2", name: "M", serverID: "b", type: "Movie"))])
        #expect(model.held(merged).map(\.id) == [a.id, b.id])
    }
    @Test func progressHandlesUnknownSizesAndNamesDownloadStates() {
        #expect(DownloadRules.fraction(bytes: 10, total: 0) == 0)
        #expect(DownloadRules.fraction(bytes: 300, total: 100) == 1)
        #expect(DownloadRules.fraction(bytes: -3, total: 100) == 0)
        let manifest = DownloadManifest(itemID: "e", serverID: "s", sourceID: "e", container: "mp4", total: 2_100_000_000)
        var running = Download(manifest: manifest, bytes: 1_350_000_000, state: .downloading)
        #expect(DownloadRules.status(running, server: "Home") == "1.4 of 2.1 GB")
        #expect(DownloadRules.status(running, server: "Home", rate: 6_250_000) == "1.4 of 2.1 GB, 2 min left")
        running.state = .paused
        #expect(DownloadRules.status(running, server: "Home") == "Paused, 64%")
        running.state = .queued
        #expect(DownloadRules.status(running, server: "Home") == "Queued")
        running.state = .stopped(.cantDownload)
        #expect(DownloadRules.status(running, server: "Home") == "Home Didn’t Send It, Tap to Try Again")
        // The Mac's row is not touched to try again: it says only what happened.
        #expect(DownloadRules.status(running, server: "Home", tapRetries: false) == "Home Didn’t Send It")
        // Each failure says what it is; a retry is offered only where one can work.
        running.state = .stopped(.cantSave)
        #expect(DownloadRules.status(running, server: "Home") == "Couldn’t Save It, Tap to Try Again")
        running.state = .stopped(.gone)
        #expect(DownloadRules.status(running, server: "Home") == "No Longer on Home, Tap to Try Again")
        running.state = .stopped(.signIn)
        #expect(DownloadRules.status(running, server: "Home") == "Sign In to Home Again")
        running.state = .stopped(.forbidden)
        #expect(DownloadRules.status(running, server: "Home") == "Downloads Not Allowed")
        running.state = .downloading
        running.bytes = 0
        running.manifest.convertedBitrate = DownloadRules.smallerBitrate
        #expect(DownloadRules.status(running, server: "Home") == "Preparing on Server…")
        running.manifest.total = 0
        running.bytes = 100_000_000
        #expect(DownloadRules.status(running, server: "Home", rate: 6_250_000) == "100 MB")
        let waiting = Download(manifest: manifest, bytes: 0, state: .waiting(.wifi))
        #expect(DownloadRules.status(waiting, server: "Home") == "Waiting for Wi-Fi")
    }
    @Test func sizesUseAtMostOneDecimal() {
        #expect(DownloadManifest.size(10_190_000_000) == "10.2 GB" && DownloadManifest.size(1_910_000_000) == "1.9 GB")
        #expect(DownloadManifest.size(112_000_000_000) == "112 GB" && DownloadManifest.size(700_000_000) == "700 MB")
        #expect(DownloadManifest.size(0) == "0 KB")
    }

    @Test func storageExhaustionHasARowStatus() {
        let manifest = DownloadManifest(itemID: "item", serverID: "s", sourceID: "src", container: "mp4", total: 100)
        let download = Download(manifest: manifest, bytes: 50, state: .waiting(.space(needed: 50, free: 0)))
        #expect(DownloadRules.status(download, server: "Home") == "Not Enough Storage")
        #expect(DownloadGroup.episodeLine(download, item: episode(7), server: "Home") == "S4, E7, Not Enough Storage")
        #expect(DownloadGroup.groups([download], item: { _ in episode(7) }, coming: true)[0].line(server: "Home") == "Not Enough Storage")
        #expect(download.state.isOutOfSpace && !DownloadState.paused.isOutOfSpace)
    }
    @Test func playbackSavesPositionAndRemovalIsOptIn() async throws {
        let store = store(); let model = model(store: store); let item = episode(7)
        model.add(items: [item], serverID: "s", copy: .original)
        let copy = PlayableCopy(serverID: "s", serverName: "Home", itemID: item.id, source: try #require(item.mediaSources?.first))
        await model.playbackClosed(copy: copy, user: nil, ticks: 1_000 * PlaybackClock.tick, runtime: 2_800 * PlaybackClock.tick, credits: nil)
        #expect(model.item(model.downloads[0])?.userData?.playbackPositionTicks == 1_000 * PlaybackClock.tick)
        await model.playbackClosed(copy: copy, user: nil, ticks: 2_700 * PlaybackClock.tick, runtime: 2_800 * PlaybackClock.tick, credits: nil)
        #expect(model.downloads.count == 1 && model.item(model.downloads[0])?.userData?.played == true)
        model.removeWatched = true
        await model.playbackClosed(copy: copy, user: nil, ticks: 2_700 * PlaybackClock.tick, runtime: 2_800 * PlaybackClock.tick, credits: nil)
        #expect(model.downloads.isEmpty && store.scan().isEmpty)
        #expect(model.removedWatched?.id == item.id)
    }
    /// Started again, a watched episode is still one that was watched; its place shows, as on its show's page. Left in its
    /// first moments it has none, as its server would have it.
    @Test func watchingAgainKeepsTheTick() async throws {
        let model = model(store: store()); let item = episode(7)
        model.add(items: [item], serverID: "s", copy: .original)
        let copy = PlayableCopy(serverID: "s", serverName: "Home", itemID: item.id, source: try #require(item.mediaSources?.first))
        func leave(at seconds: Int64) async -> UserData? {
            await model.playbackClosed(copy: copy, user: nil, ticks: seconds * PlaybackClock.tick, runtime: 2_800 * PlaybackClock.tick, credits: nil)
            return model.item(model.downloads[0])?.userData
        }
        #expect(await leave(at: 2_700)?.played == true)
        let half = await leave(at: 1_000)
        #expect(half?.played == false && half?.playbackPositionTicks == 1_000 * PlaybackClock.tick)
        let peek = await leave(at: 20)
        #expect(peek?.played == true && peek?.playbackPositionTicks == 0)
    }
    /// Watched further on another device, a film played from Downloads goes on there: its own older place, reported,
    /// took the server's away.
    @Test func aDownloadGoesOnWhereItWasLeftOnAnyDevice() async throws {
        let store = store(); var item = episode(7)
        item.userData = UserData(playbackPositionTicks: 100 * PlaybackClock.tick, lastPlayedDate: Date(timeIntervalSince1970: 1_000))
        model(store: store).add(items: [item], serverID: "s", copy: .original)
        let manifest = try #require(store.scan(tidy: false).first?.manifest)
        try Data([1]).write(to: store.partURL(manifest)); try store.finish(manifest)
        item.userData = UserData(playbackPositionTicks: 1_200 * PlaybackClock.tick, lastPlayedDate: Date(timeIntervalSince1970: 2_000))
        let data = try dated.encode(item)
        let server = SignedInServer(id: "s", name: "Home", client: client(FakeTransport { _ in (200, data) }))
        let playback = TouchPlayback(), downloads = model(store: store)
        playback.downloads = downloads
        await playback.play(try #require(downloads.merged(downloads.downloads[0])), explicit: nil, start: .resume(nil), servers: [server], down: [],
            display: .init(supportsHDR: true, maxHeight: 2160), preferDownload: true)
        #expect(playback.player?.localManifest != nil && playback.player?.time == 1_195)
        await playback.close()
    }
    /// Paused at home and never closed: iOS ends the app overnight, and on the plane the film goes on where it was. Only
    /// what the server didn't take was written down here.
    @Test func aDownloadKeepsItsPlaceUnderAPlayerThatWasNeverClosed() async throws {
        let store = store()
        var manifest = DownloadManifest(itemID: "s4e7", serverID: "s", sourceID: "s4e7", container: "mp4", total: 1)
        manifest.ownerUserID = "u"
        try store.create(manifest)
        try Data([1]).write(to: store.partURL(manifest))
        try store.finish(manifest)
        store.saveItem(episode(7), for: manifest)
        let server = SignedInServer(id: "s", name: "Home", client: client())
        let playback = TouchPlayback()
        let downloads = model(store: store)
        downloads.servers = [server]
        playback.downloads = downloads
        await playback.play(
            try #require(downloads.merged(downloads.downloads[0])), explicit: nil,
            start: .resume(2_400 * PlaybackClock.tick), servers: [server], down: [],
            display: .init(supportsHDR: true, maxHeight: 2160), preferDownload: true)
        let reporter = try #require(playback.player).reporter
        reporter.begin(
            session: "one", decision: .localFile(try store.fileURL(manifest)), engine: .avPlayer, streams: [],
            position: 0, playing: true)
        await reporter.announce()
        // In the credits, before 90%: the server has a place there, and calls nothing watched.
        playback.player?.session.use([MediaSegment(kind: .outro, start: 2_350, end: 2_800)])
        await reporter.progress()
        #expect(store.item(for: manifest)?.userData?.playbackPositionTicks == 2_395 * PlaybackClock.tick)
        #expect(store.item(for: manifest)?.userData?.played != true)
        await playback.close()
    }
    /// Closed away from home, its last report is on its way until the server is given up. Opened again meanwhile, the film
    /// goes on where it was left; watched to the end, it goes at once with Remove When Watched on.
    @Test(arguments: [false, true]) func aDownloadKnowsItsPlaceWhileItsServerIsBeingTold(watched: Bool) async throws {
        let store = store()
        var manifest = DownloadManifest(itemID: "s4e7", serverID: "s", sourceID: "s4e7", container: "mp4", total: 1)
        manifest.ownerUserID = "u"
        try store.create(manifest)
        try Data([1]).write(to: store.partURL(manifest))
        try store.finish(manifest)
        store.saveItem(episode(7), for: manifest)
        let gate = GatedTransport(FakeTransport { _ in throw JellyfinError.unreachable })
        let server = SignedInServer(
            id: "s", name: "Home",
            client: JellyfinClient(
                baseURL: URL(string: "https://home.invalid")!,
                identity: ClientIdentity(deviceID: "d", deviceName: "Phone"), token: "secret", userID: "u",
                transport: gate))
        let playback = TouchPlayback()
        let downloads = model(store: store)
        downloads.servers = [server]
        downloads.removeWatched = true
        playback.downloads = downloads
        var told = 0
        playback.reported = { _, _, waiting in if waiting != nil { told += 1 } }
        let title = try #require(downloads.merged(downloads.downloads[0]))
        func play(at seconds: Int64?) async throws -> TouchPlayerModel {
            await playback.play(
                title, explicit: nil, start: .resume(seconds.map { $0 * PlaybackClock.tick }), servers: [server],
                down: ["s"], display: .init(supportsHDR: true, maxHeight: 2160), preferDownload: true)
            return try #require(playback.player)
        }
        let player = try await play(at: watched ? 2_700 : 1_200)
        player.reporter.begin(
            session: "one", decision: .localFile(try store.fileURL(manifest)), engine: .avPlayer, streams: [],
            position: 0, playing: true)
        gate.hold { $0.url?.path.hasSuffix("/Stopped") == true }
        var isOver = false
        let closing = Task {
            await playback.close()
            isOver = true
        }
        await gate.untilHeld()
        if watched {
            #expect(downloads.downloads.isEmpty && downloads.removedWatched?.id == "s4e7")
        } else {
            #expect(store.item(for: manifest)?.userData?.playbackPositionTicks == 1_195 * PlaybackClock.tick)
            #expect(try await play(at: nil).time == 1_190)
        }
        // What asks the server where things stand still waits for the report.
        #expect(!isOver && told == 0)
        gate.open()
        await closing.value
        #expect(told == 1)
        await playback.close()
    }
    /// Only a download's place goes ahead of the report. A film from its server has the report first, as before.
    @Test(arguments: [true, false], [true, false]) func onlyADownloadsPlaceGoesAhead(onDevice: Bool, waits: Bool) async
    {
        let item = episode(7)
        let copy = PlayableCopy(serverID: "s", serverName: "Home", itemID: item.id, source: item.mediaSources![0])
        let player = TouchPlayerModel(copy: copy, item: item, client: client(), start: .exact(900 * PlaybackClock.tick))
        if onDevice {
            player.localManifest = DownloadManifest(
                itemID: item.id, serverID: "s", sourceID: item.id, container: "mp4", total: 1)
        }
        var order: [String] = []
        player.closed = { ticks, _, _ in order.append("place \(ticks / PlaybackClock.tick)") }
        player.reporter.reported = { _ in order.append("report") }
        player.reporter.begin(
            session: "one", decision: .localFile(URL(filePath: "/film.mp4")), engine: .avPlayer, streams: [],
            position: 0, playing: true)
        await player.stop(waits: waits)
        order.append("over")
        await player.reporter.boundary?.value
        #expect(
            order
                == (!waits
                    ? ["place 900", "over", "report"]
                    : onDevice ? ["place 900", "report", "over"] : ["report", "place 900", "over"]))
    }
    /// Watched further from another server that has the film, it goes on there too: its own server only knows the older place.
    @Test func aDownloadGoesOnWhereItWasLeftOnAnotherServer() async throws {
        let store = store(); var item = episode(7)
        item.userData = UserData(playbackPositionTicks: 1_200 * PlaybackClock.tick, lastPlayedDate: Date(timeIntervalSince1970: 2_000))
        model(store: store).add(items: [item], serverID: "s", copy: .original)
        let manifest = try #require(store.scan(tidy: false).first?.manifest)
        try Data([1]).write(to: store.partURL(manifest)); try store.finish(manifest)
        item.userData = UserData(playbackPositionTicks: 100 * PlaybackClock.tick, lastPlayedDate: Date(timeIntervalSince1970: 1_000))
        let data = try dated.encode(item)
        let server = SignedInServer(id: "s", name: "Home", client: client(FakeTransport { _ in (200, data) }))
        let playback = TouchPlayback(), downloads = model(store: store)
        playback.downloads = downloads
        await playback.play(try #require(downloads.merged(downloads.downloads[0])), explicit: nil, start: .resume(nil), servers: [server], down: [],
            display: .init(supportsHDR: true, maxHeight: 2160), preferDownload: true)
        #expect(playback.player?.localManifest != nil && playback.player?.time == 1_195)
        await playback.close()
    }
    /// Watched on another device, or from another server, a download has the tick too. What still waits for the server
    /// is newer than the server's answer, and so is a play that ended while it was being asked.
    @Test func downloadsLearnWhatWasWatchedElsewhere() async throws {
        let store = store(); let model = model(store: store)
        struct Page: Encodable { let Items: [BaseItem]; let TotalRecordCount: Int }
        var seen = episode(1); seen.userData = UserData(played: true, isFavorite: true, lastPlayedDate: Date(timeIntervalSince1970: 2_000))
        let waits = episode(2), untouched = episode(3)
        let answer = try dated.encode(Page(Items: [seen, waits, untouched], TotalRecordCount: 3))
        let transport = FakeTransport { request in request.url?.path.hasSuffix("/Items") == true ? (200, answer) : (404, Data()) }
        let server = SignedInServer(id: "s", name: "Home", client: client(transport))
        model.servers = [server]
        model.add(items: (1...3).map { episode($0) }, serverID: "s", copy: .original)
        for number in 1...2 {
            let copy = PlayableCopy(serverID: "s", serverName: "Home", itemID: "s4e\(number)", source: episode(number).mediaSources![0])
            await model.playbackClosed(copy: copy, user: "u", ticks: 900 * PlaybackClock.tick, runtime: 2_800 * PlaybackClock.tick, credits: nil)
        }
        model.pendingChanges = { [StateChange(kind: .progress(ticks: 900 * PlaybackClock.tick, at: .now, finished: false), itemID: "s4e2", serverID: "s")] }
        // The third is on another server too, and was finished there.
        var there = episode(3); there.serverID = "b"; there.userData = UserData(played: true, lastPlayedDate: Date(timeIntervalSince1970: 3_000))
        model.knownTitles = { [there] in [MergedItem(id: "e3", copies: [ItemCopy(serverID: "s", item: untouched), ItemCopy(serverID: "b", item: there)])] }
        await model.learnStates()
        func state(_ number: Int) -> UserData? { model.downloads.first { $0.manifest.itemID == "s4e\(number)" }.flatMap(model.item)?.userData }
        #expect(state(1)?.played == true && state(1)?.isFavorite == true)
        #expect(state(2)?.played == false && state(2)?.playbackPositionTicks == 900 * PlaybackClock.tick)
        #expect(state(3)?.played == true)
        #expect(transport.requests.filter { $0.url?.query?.contains("ids=s4e1,s4e3") == true || $0.url?.query?.contains("ids=s4e1%2Cs4e3") == true }.count == 1)
    }
    /// The server says who can't download before anything fails: no button for them, for either size, and somebody else
    /// on that server keeps theirs. A server that doesn't answer changes nothing.
    @Test func aServerThatRefusesDownloadsOffersNone() async {
        let model = model(store: store())
        let reply = Locked<(Int, String)>((200, #"{"Policy":{"EnableContentDownloading":false}}"#))
        let transport = FakeTransport { request in
            request.url?.lastPathComponent == "Me" ? (reply.value.0, Data(reply.value.1.utf8)) : (404, Data())
        }
        let film = MergedItem(id: "e", copies: [ItemCopy(serverID: "s", item: episode(7))])
        let server = SignedInServer(id: "s", name: "Home", client: client(transport))
        #expect(model.downloadOffer(film) == .available)
        await model.update(servers: [server])
        #expect(model.downloadOffer(film) == nil)
        let other = JellyfinClient(baseURL: server.client.baseURL, identity: server.client.identity, token: "secret", userID: "v", transport: transport)
        model.servers = [SignedInServer(id: "s", name: "Home", client: other)]
        #expect(model.downloadOffer(film) == .available)
        reply.value = (500, "")
        await model.update(servers: [server])
        #expect(model.downloadOffer(film) == nil)
        reply.value = (200, #"{"Policy":{"EnableContentDownloading":true}}"#)
        await model.update(servers: [server])
        #expect(model.downloadOffer(film) == .available)
    }
    /// Two people on one iPhone: what one has downloaded, the other is told about, with its real size and not 0 KB.
    @Test func whatSomebodyElseDownloadedIsSaidNotSkipped() throws {
        let store = store(); let taken = episode(7)
        var manifest = DownloadManifest(itemID: taken.id, serverID: "s", sourceID: taken.id, container: "mp4", total: 1)
        manifest.ownerUserID = "somebody"
        try store.create(manifest)
        let model = model(store: store)
        model.servers = [SignedInServer(id: "s", name: "Home", client: client())]
        #expect(model.storage(items: [taken], serverID: "s").original == 2_100_000_000)
        model.add(items: [taken], serverID: "s", copy: .original)
        #expect(model.issue == "Someone else who uses this iPhone has already downloaded this." && model.issueTitle == TouchDownloads.cantStart)
        model.add(items: [taken, episode(8)], serverID: "s", copy: .original)
        #expect(model.issue?.contains("some of these episodes") == true && model.issueTitle == "Not All Episodes Were Added")
        #expect(model.visible.map(\.manifest.itemID) == ["s4e8"])
        // A kept show's rule asks for nothing out loud.
        model.issue = nil
        model.add(items: [taken], serverID: "s", copy: .original, ruleID: "rule")
        #expect(model.issue == nil)
    }
    /// A file already smaller than a conversion is taken as it is, and no Smaller stands beside it.
    @Test func smallerIsNeverLarger() {
        var small = episode(7), large = episode(8)
        small.mediaSources = [MediaSource(id: "small", container: "mkv", size: 3_600_000)]
        large.mediaSources = [MediaSource(id: "large", container: "mkv", size: 2_100_000_000)]
        func manifest(_ item: BaseItem) -> DownloadManifest {
            DownloadRules.manifest(item: item, serverID: "s", source: item.mediaSources![0], quality: .smaller)
        }
        #expect(manifest(small).convertedBitrate == nil && manifest(small).container == "mkv" && manifest(small).total == 3_600_000)
        #expect(manifest(large).convertedBitrate == DownloadRules.smallerBitrate && manifest(large).total == 700_000_000)
        let model = model(store: store())
        #expect(!model.storage(items: [small], serverID: "s").hasSmaller && model.storage(items: [large], serverID: "s").hasSmaller)
        let copies = [ItemCopy(serverID: "a", item: large), ItemCopy(serverID: "b", item: small)]
        #expect(DownloadRules.serverChoices(copies, names: [:], excluding: [], copy: .smaller).isEmpty)
        #expect(DownloadRules.serverChoices(copies, names: [:], excluding: [], copy: .original).count == 2)
    }
    /// One show from two servers is two rows, each with its server; Play goes on with the episode its page would.
    @Test func aShowFromTwoServersSaysWhichIsWhich() {
        var watched = episode(1); watched.userData = UserData(played: true, lastPlayedDate: .now)
        let items = ["a/s4e1": watched, "a/s4e2": episode(2), "b/s4e3": episode(3)]
        let list = items.keys.sorted().map { id in
            Download(manifest: DownloadManifest(itemID: String(id.dropFirst(2)), serverID: String(id.prefix(1)), sourceID: "x", container: "mp4", total: 5, seriesID: "show"),
                bytes: 5, state: .done)
        }
        let groups = DownloadGroup.groups(list, item: { items[$0.id] }, coming: true)
        #expect(groups.map { $0.rowCaption(server: $0.id).parts } == [["a/show", "2 Episodes"], ["b/show", "1 Episode"]])
        #expect(DownloadGroup.groups(Array(list.prefix(2)), item: { items[$0.id] }).allSatisfy { !$0.namesServer })
        let next = DownloadGroup.next(list, merged: { d in items[d.id].map { MergedItem(id: d.id, copies: [ItemCopy(serverID: d.manifest.serverID, item: $0)]) } })
        #expect(next?.download.id == "a/s4e2" && PageRules.showPlayTitle(next?.title) == "Play S4, E2")
    }
    /// A download's file names its intro in its chapters, as the stream does: both skip it.
    @Test func aDownloadsNamedChaptersAreSkipped() async throws {
        let store = store(); var item = episode(7)
        item.chapters = [Chapter(startPositionTicks: 0, name: "Start"), Chapter(startPositionTicks: 12 * PlaybackClock.tick, name: "Intro"),
            Chapter(startPositionTicks: 32 * PlaybackClock.tick, name: "Act One")]
        model(store: store).add(items: [item], serverID: "s", copy: .original)
        let manifest = try #require(store.scan(tidy: false).first?.manifest)
        try Data([1]).write(to: store.partURL(manifest)); try store.finish(manifest)
        let copy = PlayableCopy(serverID: "s", serverName: "Home", itemID: item.id, source: item.mediaSources![0])
        let prefs = Preferences(defaults: testDefaults(suiteName: "kinofin-tests-local-intro-\(UUID())")!)
        prefs.defaults.set(false, forKey: Preferences.Key.skipIntros.rawValue)
        let player = TouchPlayerModel(copy: copy, item: item, client: client(), start: .exact(15 * PlaybackClock.tick), prefs: prefs,
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) }, makePlayer: { _ in StillPlayer() })
        player.localManifest = manifest; player.localStore = store
        await player.start()
        player.checkSegments()
        #expect(player.offer != nil)
        await player.stop()
    }
    /// A certificate that ran out, or a hotel's own, is a server away as much as one that has trouble: the place waits.
    @Test(arguments: [true, false]) func localPlaybackSkipsPlaybackInfoAndQueuesFailedReports(trusted: Bool) async throws {
        let transport = FakeTransport { _ in
            guard trusted else { throw JellyfinError.untrustedCertificate }
            return (503, Data())
        }
        let item = episode(7); let source = try #require(item.mediaSources?.first)
        let copy = PlayableCopy(serverID: "s", serverName: "Home", itemID: item.id, source: source)
        let store = store()
        let manifest = DownloadManifest(itemID: item.id, serverID: "s", sourceID: source.id!, container: "mp4", total: 0)
        try store.create(manifest); store.saveItem(item, for: manifest)
        try Data([0]).write(to: store.partURL(manifest)); try store.finish(manifest)
        let model = TouchPlayerModel(copy: copy, item: item, client: client(transport), start: .resume(600 * PlaybackClock.tick),
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) }, makePlayer: { url in
                #expect(url.isFileURL); return AVPlayer()
            })
        model.localManifest = manifest; model.localStore = store
        var waiting: [StateChange.Kind?] = []
        model.reporter.reported = { waiting.append($0) }
        await model.start(); await model.stop()
        #expect(model.method == .directPlay)
        guard case .progress(595_0000000, _, finished: false)? = waiting.last ?? nil else { Issue.record("\(waiting)"); return }
        #expect(!transport.requests.contains { $0.url?.path.contains("PlaybackInfo") == true })
    }
    @Test func downloadedFilmsHaveNoEpisodeQueueOrStreamingActions() async throws {
        let transport = FakeTransport { _ in (204, Data()) }
        let store = store()
        let prefs = Preferences(defaults: testDefaults(suiteName: "offline-movie-\(UUID())")!)
        prefs.rememberStreamRate(8_000_000, for: "s")
        let source = MediaSource(id: "src", container: "mp4", supportsDirectPlay: true, bitrate: 28_000_000)
        var films: [(BaseItem, DownloadManifest)] = []
        for id in ["film-one", "film-two"] {
            var item = BaseItem(id: id, name: id, serverID: "s", type: "Movie")
            item.runTimeTicks = 2_800 * PlaybackClock.tick
            let manifest = DownloadManifest(itemID: id, serverID: "s", sourceID: "src", container: "mp4", total: 1)
            try store.create(manifest)
            try Data([0]).write(to: store.partURL(manifest))
            try store.finish(manifest)
            store.saveItem(item, for: manifest)
            films.append((item, manifest))
        }
        for (item, manifest) in films {
            let copy = PlayableCopy(serverID: "s", serverName: "Home", itemID: item.id, source: source)
            let model = TouchPlayerModel(copy: copy, item: item, client: client(transport), start: .resume(nil),
                prefs: prefs, makePlayer: { _ in AVPlayer() })
            model.localManifest = manifest
            model.localStore = store
            await model.start()
            #expect(model.quality == .original && model.notice == nil)
            #expect(model.episodes.isEmpty && model.upNext == nil)
            #expect(!model.allowsQualityChange && !model.allowsSubtitleSearch)
            #expect(try await model.searchSubtitles(language: "eng").isEmpty)
            await model.stop()
        }
        #expect(!transport.requests.contains { $0.url?.path.contains("Subtitles") == true })
    }

    @Test func subtitleSidecarsParseTimestampsAndRejectMalformedCues() {
        let srt = "1\n00:00:01,500 --> 00:00:03,000\n<i>Keep the lamp lit.</i>\n\n2\nwrong --> 4\nNo\n"
        let cues = OfflineSubtitle.parse(srt, format: "srt")
        #expect(cues.count == 1 && cues[0].start == 1.5 && cues[0].end == 3 && cues[0].text == "Keep the lamp lit.")
        let vtt = OfflineSubtitle.parse("WEBVTT\n\n00:01.000 --> 00:02.000 align:start\nHello\n", format: "vtt")
        #expect(vtt.count == 1 && vtt[0].text == "Hello")
        let ass = OfflineSubtitle.parse("Dialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,{\\i1}One\\NTwo", format: "ass")
        #expect(ass.count == 1 && ass[0].text == "One\nTwo")
    }
    @Test func playbackInfoHasReasonsAndCodecDetailsEvenWithOneTrack() {
        #expect(PlayerInfoWords.track(MediaStream(type: "Audio", index: 0, codec: "eac3", language: "eng", channels: 6)) == "English, Dolby Digital Plus 5.1")
        #expect(PlayerInfoWords.track(MediaStream(type: "Subtitle", index: 2, codec: "subrip", language: "eng")) == "English, SRT")
        #expect(!PlayerInfoWords.why(method: .transcode, reasons: []).isEmpty)
        #expect(PlayerInfoWords.why(method: .directStream, reasons: ["AudioCodecNotSupported"]) == "The audio format")
        #expect(PlayerInfoWords.why(method: .directPlay, reasons: []) == "This iPhone plays the file as it is.")
        #expect(PlayerInfoWords.why(method: .directPlay, reasons: [], idiom: .pad) == "This iPad plays the file as it is.")
        #expect(PlayerInfoWords.why(method: .directStream, reasons: [], idiom: .pad) == "The server repackages the file for this iPad.")
        #expect(PlayerInfoWords.why(method: .transcode, reasons: [], idiom: .pad) == "The server converts the file for this iPad.")
    }
    @Test func aShowsRowSaysWhyItIsStillAndItsEpisodesKeepTheirNumbers() {
        let store = store(); let model = model(store: store)
        model.add(items: [episode(5), episode(6), episode(7)], serverID: "s", copy: .original)
        var list = model.downloads
        list[0].state = .done; list[0].bytes = 2_100_000_000
        list[1].state = .waiting(.wifi)
        list[2].state = .stopped(.cantDownload)
        #expect(DownloadGroup.groups(list, item: model.item, coming: true)[0].line(server: "Home") == "1 of 3 Episodes, Waiting for Wi-Fi")
        list[1].state = .queued
        #expect(DownloadGroup.groups(list, item: model.item, coming: true)[0].line(server: "Home") == "1 of 3 Episodes, Home Didn’t Send It")
        list[2].state = .downloading; list[2].bytes = 1_350_000_000
        #expect(DownloadGroup.episodeCaption(list[2], item: model.item(list[2]), server: "Home").parts == ["S4, E7", "1.4 of 2.1 GB"])
        // The one coming in on top, then the queue, then what's here, each in aired order.
        #expect(DownloadGroup.episodeOrder(list, item: model.item).map(\.manifest.itemID) == ["s4e7", "s4e6", "s4e5"])
    }
    @Test func theQueueRunsByTheNextDownloadAskedFor() {
        func download(_ id: String, added: TimeInterval) -> Download {
            Download(manifest: DownloadManifest(itemID: id, serverID: "s", sourceID: id, container: "mp4", total: 10,
                seriesID: id.hasPrefix("e") ? "show" : nil, addedAt: Date(timeIntervalSince1970: added)), bytes: 0, state: .queued)
        }
        var items: [String: BaseItem] = ["movie": BaseItem(id: "movie", name: "Low Tide", serverID: "s", type: "Movie")]
        for id in ["e1", "e2"] {
            var item = BaseItem(id: id, name: id, serverID: "s", type: "Episode"); item.seriesID = "show"; item.seriesName = "Harbour Lights"
            items[id] = item
        }
        // The show's first episode was asked for before the movie, its second after it.
        let groups = DownloadGroup.groups([download("movie", added: 20), download("e1", added: 5), download("e2", added: 50)],
            item: { items[$0.manifest.itemID] }, coming: true)
        #expect(DownloadsOrder.arranged(groups, filter: .all, sort: .downloaded, item: { items[$0.manifest.itemID] }).map(\.title)
            == ["Harbour Lights", "Low Tide"])
    }
    @Test func aPausedCellularTransferResumesInTheRestrictedSessionUnlessAskedToDownloadNow() throws {
        let store = store()
        let defaults = testDefaults(suiteName: "kinofin-network-\(UUID())")!
        let first = TouchDownloads(store: store, defaults: defaults, configuration: .ephemeral)
        first.wifiOnly = false
        first.add(items: [episode(7)], serverID: "s")
        let row = try #require(first.downloads.first)
        first.pause(row.id)
        let resume = try store.folder(row.manifest).appending(path: "resume.data")
        try Data("resume".utf8).write(to: resume)
        first.wifiOnly = true
        let restored = TouchDownloads(store: store, defaults: defaults, configuration: .ephemeral)
        #expect(!restored.transferSession(for: row.id).configuration.allowsCellularAccess)
        restored.freeze([Download(manifest: row.manifest, bytes: 100, state: .waiting(.wifi))])
        restored.downloadNow(row.id)
        #expect(restored.transferSession(for: row.id).configuration.allowsCellularAccess)
        #expect(!restored.transferSession(for: "another").configuration.allowsCellularAccess)
        #expect(try Data(contentsOf: resume) == Data("resume".utf8))
        // iOS closed the app meanwhile: it may still use cellular.
        let later = TouchDownloads(store: store, defaults: defaults, configuration: .ephemeral)
        #expect(later.transferSession(for: row.id).configuration.allowsCellularAccess)
    }

    @Test func turningWiFiOnlyOverKeepsWhatArrived() throws {
        let store = store(); let model = model(store: store)
        model.add(items: [episode(7)], serverID: "s", copy: .original)
        model.pause(model.downloads[0].id)
        var list = model.downloads; list[0].bytes = 700_000_000
        model.freeze(list)
        let resume = try store.folder(list[0].manifest).appending(path: "resume.data")
        try Data("resume".utf8).write(to: resume)
        model.wifiOnly.toggle(); model.wifiOnly.toggle()
        #expect(model.downloads[0].bytes == 700_000_000 && FileManager.default.fileExists(atPath: resume.path))
    }

    @Test func resettingWiFiOnlyReissuesAnActiveCellularCapableTask() async {
        let hold = Locked(true)
        let server = StubServer(handler: StubServer.file(Data(repeating: 7, count: 32_000),
            lastModified: "Wed, 21 Oct 2015 07:28:00 GMT", chunk: 1024, hold: hold))
        let defaults = testDefaults(suiteName: "kinofin-tests-reset-network-\(UUID())")!
        let model = TouchDownloads(store: store(), defaults: defaults, configuration: StubServer.configuration)
        model.wifiOnly = false
        model.servers = [account(server)]
        model.add(items: [episode(7)], serverID: "s", copy: .original)
        defer { if let id = model.downloads.first?.id { model.remove(id) } }
        await eventually { server.requests.count == 1 }

        model.restoreSettingDefaults()
        await eventually { server.requests.count == 2 }
        // Resume data retains the first request's flag. Check the session actually running the replacement.
        let restricted = model.transferSession(for: "s/s4e7")
        #expect(model.wifiOnly && !restricted.configuration.allowsCellularAccess)
        #expect(await restricted.allTasks.first?.originalRequest?.url == server.requests.last?.url)
    }

    @Test func downloadActivityFollowsUserStartsAndWiFiAvailability() async throws {
        let hold = Locked(true)
        let server = StubServer(
            handler: StubServer.file(Data(repeating: 7, count: 32_000),
                lastModified: "Wed, 21 Oct 2015 07:28:00 GMT", chunk: 1024, hold: hold))
        let model = TouchDownloads(
            store: store(), defaults: testDefaults(suiteName: "activity-\(UUID())")!,
            configuration: StubServer.configuration)
        let client = JellyfinClient(
            baseURL: server.baseURL, identity: ClientIdentity(deviceID: "d", deviceName: "Phone"),
            token: "t", transport: FakeTransport { _ in (404, Data()) })
        model.servers = [.init(id: "s", name: "Home", client: client)]
        var starts: [Set<String>] = []
        model.onUserDownloadStart = { starts.append($0) }
        model.setDownloadWiFiAvailable(false)
        model.add(items: [episode(7)], serverID: "s")
        let id = try #require(model.downloads.first?.id)
        defer { for download in model.downloads { model.remove(download.id) } }
        await eventually { model.downloads.first?.state == .waiting(.wifi) }
        #expect(starts == [[id]])

        model.setDownloadWiFiAvailable(true)
        #expect(model.downloads.first?.state == .downloading)
        #expect(starts == [[id]])
        await withCheckedContinuation { continuation in model.pause([id]) { continuation.resume() } }
        #expect(model.downloads.first?.state == .paused)
        #expect(model.store.manifest(serverID: "s", itemID: episode(7).id)?.paused == true)

        model.resume(id)
        model.add(items: [episode(8)], serverID: "s", ruleID: "keep")
        #expect(starts == [[id], [id]])
    }

    @Test func savingDownloadSidecarsInvalidatesShowArtwork() async throws {
        let store = store()
        let item = episode(7)
        let manifest = DownloadManifest(itemID: item.id, serverID: "s", sourceID: item.id, container: "mp4",
            total: 1, seriesID: "show", paused: true)
        try store.create(manifest)
        defer { store.remove(manifest) }
        store.saveItem(item, for: manifest)
        let model = model(store: store)
        let show = BaseItem(id: "show", name: "Harbour Lights", serverID: "s", type: "Series")
        let transport = FakeTransport { request in
            request.url?.lastPathComponent == show.id ? (200, try JSONEncoder().encode(show)) : (404, Data())
        }
        let id = "s/\(item.id)"
        #expect(model.artworkRevisions[id] == nil)
        await model.update(servers: [.init(id: "s", name: "Home", client: client(transport))])
        #expect(model.artworkRevisions[id] == 1 && store.series(for: manifest)?.id == show.id)
    }
    @Test func aDownloadFromASignedOutServerSaysSoAndGoesBackOnSigningIn() async {
        let store = store(); let model = model(store: store)
        model.servers = [.init(id: "other", name: "Cabin", client: client())]
        model.add(items: [episode(7)], serverID: "s", copy: .original)
        await eventually { model.downloads[0].state == .stopped(.signIn) }
        await model.update(servers: [.init(id: "s", name: "Home", client: client())])
        #expect(model.downloads[0].state != .stopped(.signIn))
    }
    /// Another person's download keeps its place while somebody else uses Kinofin, also from a server only they are on:
    /// it asked to sign in again. Out of sight meanwhile, it goes on once they are back.
    @Test func anotherPersonsDownloadWaitsForThemOnAnyServer() async {
        let server = StubServer { _ in .init(headers: ["Content-Type": "video/mp4", "Content-Length": "4"], body: Data("film".utf8)) }
        let model = TouchDownloads(store: store(), defaults: testDefaults(suiteName: "kinofin-tests-people-\(UUID())")!, configuration: StubServer.configuration)
        func signedIn(_ id: String, as user: String) -> SignedInServer {
            .init(id: id, name: id, client: JellyfinClient(baseURL: server.baseURL, identity: ClientIdentity(deviceID: "d", deviceName: "Phone"),
                token: "t", userID: user, transport: FakeTransport { _ in (404, Data()) }))
        }
        model.servers = [signedIn("s2", as: "alex")]
        model.add(items: [episode(7)], serverID: "s2", copy: .original)
        await model.update(servers: [signedIn("s1", as: "sam")])
        model.add(items: [episode(8)], serverID: "s1", copy: .original)
        await eventually { model.visible.map(\.state) == [.done] }
        #expect(model.downloads.map(\.state) == [.queued, .done] && model.visible.map(\.manifest.serverID) == ["s1"])
        await model.update(servers: [signedIn("s2", as: "alex")])
        await eventually { model.visible.map(\.state) == [.done] && model.visible.map(\.manifest.serverID) == ["s2"] }
    }
    /// Switch User closes the film: how far alex got is kept in alex's download, though sam is on that server too by then.
    @Test func aDownloadKeepsThePlaceOfWhoPlayedIt() async throws {
        let model = model(store: store()), item = episode(7)
        func signedIn(as user: String) -> SignedInServer {
            .init(id: "s", name: "Home", client: JellyfinClient(baseURL: URL(string: "https://s.example.com")!,
                identity: ClientIdentity(deviceID: "d", deviceName: "Phone"), token: "t", userID: user, transport: FakeTransport { _ in (404, Data()) }))
        }
        let copy = PlayableCopy(serverID: "s", serverName: "Home", itemID: item.id, source: try #require(item.mediaSources?.first))
        model.servers = [signedIn(as: "alex")]
        model.add(items: [item], serverID: "s", copy: .original)
        model.servers = [signedIn(as: "sam")]
        await model.playbackClosed(copy: copy, user: "alex", ticks: 1_000 * PlaybackClock.tick, runtime: 2_800 * PlaybackClock.tick, credits: nil)
        model.servers = [signedIn(as: "alex")]
        #expect(model.item(model.downloads[0])?.userData?.playbackPositionTicks == 1_000 * PlaybackClock.tick)
    }
    /// Away from home, and for a moment at every launch, a server has yet to say who it is: its queued download waits for
    /// it, sends nothing to whatever sits at its address, and goes on by itself.
    @Test func aDownloadWaitsForAServerThatHasntSaidWhoItIs() async {
        let server = StubServer { _ in .init(headers: ["Content-Type": "video/mp4", "Content-Length": "4"], body: Data("film".utf8)) }
        let model = TouchDownloads(store: store(), defaults: testDefaults(suiteName: "kinofin-tests-unverified-\(UUID())")!, configuration: StubServer.configuration)
        func home(token: String?) -> SignedInServer {
            .init(id: "s", name: "Home", client: JellyfinClient(baseURL: server.baseURL, identity: ClientIdentity(deviceID: "d", deviceName: "Phone"),
                token: token, transport: FakeTransport { _ in (404, Data()) }))
        }
        model.servers = [home(token: nil)]
        model.add(items: [episode(7)], serverID: "s", copy: .original)
        await eventually { model.downloads[0].state == .waiting(.unreachable) }
        #expect(server.requests.isEmpty)
        await model.update(servers: [home(token: "t")])
        await eventually { model.downloads[0].state == .done }
    }
    private func eventually(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
        let end = ContinuousClock.now + .seconds(20)
        while !condition() {
            if ContinuousClock.now > end { Issue.record("Download did not reach the expected state", sourceLocation: sourceLocation); return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
    @Test func downloadTaskWritesTheFileAndRestoresCompletedMetadata() async throws {
        let bytes = Data(repeating: 7, count: 32_000)
        let server = StubServer { _ in .init(headers: ["Content-Type": "video/mp4", "Content-Length": "32000"], body: bytes) }
        let store = store()
        let model = TouchDownloads(store: store, defaults: testDefaults(suiteName: "kinofin-tests-transfer-\(UUID())")!, configuration: StubServer.configuration)
        let client = JellyfinClient(baseURL: server.baseURL, identity: ClientIdentity(deviceID: "d", deviceName: "Phone"), token: "t", transport: FakeTransport { _ in (404, Data()) })
        model.servers = [.init(id: "s", name: "Home", client: client)]
        model.add(items: [episode(7)], serverID: "s", copy: .original)
        await eventually { model.downloads.first?.state == .done }
        let d = try #require(model.downloads.first)
        #expect(d.bytes == 32_000 && d.manifest.total == 32_000)
        #expect(try Data(contentsOf: store.fileURL(d.manifest)) == bytes)
        #expect(store.scan().first?.done == true)
        #expect(model.manualCompletion?.downloadID == d.id)
        let restored = self.model(store: store)
        #expect(restored.downloads.first?.state == .done)
        #expect(restored.manualCompletion == nil)
    }
    @Test func aServerErrorNeverBecomesACompletedFile() async throws {
        let server = StubServer { _ in .init(status: 403, headers: ["Content-Length": "4"], body: Data("nope".utf8)) }
        let model = TouchDownloads(store: store(), defaults: testDefaults(suiteName: "kinofin-tests-forbidden-\(UUID())")!, configuration: StubServer.configuration)
        let client = JellyfinClient(baseURL: server.baseURL, identity: ClientIdentity(deviceID: "d", deviceName: "Phone"), token: "t", transport: FakeTransport { $0.url?.path == "/Users/Me" ? (200, Data("{}".utf8)) : (404, Data()) })
        model.servers = [.init(id: "s", name: "Home", client: client)]
        model.add(items: [episode(7)], serverID: "s", copy: .original)
        await eventually { model.downloads.first?.state == .stopped(.forbidden) }
        #expect(model.finished.isEmpty && model.store.scan().first?.done == false)
        #expect(model.manualCompletion == nil)
    }
    @Test func aRefusedDownloadLetsTheNextOneFromItsServerStart() async throws {
        let bytes = Data(repeating: 7, count: 32_000)
        let server = StubServer { request in
            request.url?.path.contains("s4e7") == true ? .init(status: 403, headers: ["Content-Length": "4"], body: Data("nope".utf8))
                : .init(headers: ["Content-Type": "video/mp4", "Content-Length": "32000"], body: bytes)
        }
        let model = TouchDownloads(store: store(), defaults: testDefaults(suiteName: "kinofin-tests-next-\(UUID())")!, configuration: StubServer.configuration)
        let client = JellyfinClient(baseURL: server.baseURL, identity: ClientIdentity(deviceID: "d", deviceName: "Phone"), token: "t", transport: FakeTransport { $0.url?.path == "/Users/Me" ? (200, Data("{}".utf8)) : (404, Data()) })
        model.servers = [.init(id: "s", name: "Home", client: client)]
        model.add(items: [episode(7), episode(8)], serverID: "s", copy: .original)
        await eventually { model.downloads.map(\.state) == [.stopped(.forbidden), .done] }
    }
    @Test func aDroppedConnectionIsTriedAgainOnItsOwn() async throws {
        let bytes = Data(repeating: 7, count: 32_000)
        let dropped = Locked(true)
        let server = StubServer { _ in
            let first = dropped.value; dropped.value = false
            return first ? .init(error: URLError(.networkConnectionLost))
                : .init(headers: ["Content-Type": "video/mp4", "Content-Length": "32000"], body: bytes)
        }
        let model = TouchDownloads(store: store(), defaults: testDefaults(suiteName: "kinofin-tests-retry-\(UUID())")!,
            configuration: StubServer.configuration, retryAfter: .milliseconds(50))
        let client = JellyfinClient(baseURL: server.baseURL, identity: ClientIdentity(deviceID: "d", deviceName: "Phone"), token: "t", transport: FakeTransport { _ in (404, Data()) })
        model.servers = [.init(id: "s", name: "Home", client: client)]
        model.add(items: [episode(7)], serverID: "s", copy: .original)
        await eventually { model.downloads.first?.state == .done }
        #expect(server.requests.count == 2)
    }

    // MARK: A transfer that is interrupted

    private static let modified = "Wed, 02 Dec 2026 10:00:00 GMT"
    /// Made once: a suite's own property is made again for each of its tests.
    private static let film = Data((0..<1_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 1) })
    /// A server that says it is `id`, and knows nothing else.
    private func says(_ id: String) -> (Int, Data) { (200, Data(#"{"Id":"\#(id)","ServerName":"Home","Version":"12.4.0"}"#.utf8)) }
    private func account(_ server: StubServer, token: String = "t", api: FakeTransport? = nil,
        isThere: @escaping @Sendable () async -> Bool = { true }) -> SignedInServer {
        let itself = says("s")
        return .init(id: "s", name: "Home", client: JellyfinClient(baseURL: server.baseURL,
            identity: ClientIdentity(deviceID: "d", deviceName: "Phone"), token: token, transport: api ?? FakeTransport { request in
                request.url?.path == "/System/Info/Public" ? itself : (404, Data())
            }, isThere: isThere))
    }
    private func phone(_ account: SignedInServer, store: DownloadStore? = nil, retryAfter: Duration = .seconds(3_600)) -> TouchDownloads {
        let model = TouchDownloads(store: store ?? self.store(), defaults: testDefaults(suiteName: "kinofin-tests-part-\(UUID())")!,
            configuration: StubServer.configuration, retryAfter: retryAfter)
        model.servers = [account]
        return model
    }
    /// The first download, paused with part of it here: its ID and the resume data kept for it.
    private func pausedPart(_ model: TouchDownloads) async throws -> (id: String, resume: URL) {
        await eventually { model.downloads[0].bytes > 0 }
        let id = model.downloads[0].id
        await withCheckedContinuation { done in model.pause([id]) { done.resume() } }
        let resume = try model.store.folder(model.downloads[0].manifest).appending(path: "resume.data")
        try #require(FileManager.default.fileExists(atPath: resume.path) && model.downloads[0].state == .paused)
        return (id, resume)
    }
    private func ranges(_ server: StubServer) -> [Bool] { server.requests.map { $0.value(forHTTPHeaderField: "Range") != nil } }

    /// Swiped away in the app switcher, the app learns at its next launch that the system ended its transfers, with what
    /// arrived inside the error: the download goes on from there, and at once.
    @Test func swipedAwayADownloadGoesOnFromWhereItWas() async throws {
        let hold = Locked(true), ended = Locked(false)
        let serve = StubServer.file(Self.film, lastModified: Self.modified, chunk: 16 * 1024, hold: hold)
        let server = StubServer(handler: serve)
        let model = phone(account(server))
        model.add(items: [episode(7)], serverID: "s", copy: .original)
        let (id, resume) = try await pausedPart(model)
        let arrived = try Data(contentsOf: resume)
        try FileManager.default.removeItem(at: resume)
        hold.value = false
        server.answer { request in
            guard !ended.value else { return serve(request) }
            ended.value = true
            return .init(error: URLError(.cancelled, userInfo: [
                NSURLErrorBackgroundTaskCancelledReasonKey: NSURLErrorCancelledReasonUserForceQuitApplication,
                NSURLSessionDownloadTaskResumeData: arrived,
            ]))
        }
        model.resume(id)
        await eventually { model.downloads[0].state == .done }
        #expect(ranges(server) == [false, false, true])
        #expect(try Data(contentsOf: model.store.fileURL(model.downloads[0].manifest)) == Self.film)
    }

    /// A proxy answers for a server that is restarting, and a hotel's sign-in page answers for everyone. The system would
    /// put such an answer where the part was, so the part waits until the server itself answers. So does the film after
    /// it: asked for there, it would have the sign-in sent to whatever answered.
    @Test(arguments: [(503, "Service Unavailable"), (200, "<html>Sign in to our Wi-Fi</html>"), (200, #"{"Id":"other","ServerName":"Cabin","Version":"12.4.0"}"#)])
    func aPartWaitsWhileSomethingElseAnswers(status: Int, page: String) async throws {
        let hold = Locked(true), itself = Locked(false), right = says("s")
        let server = StubServer(handler: StubServer.file(Self.film, lastModified: Self.modified, chunk: 16 * 1024, hold: hold))
        let api = FakeTransport { _ in itself.value ? right : (status, Data(page.utf8)) }
        // Over plain http, back from another network, nothing else is sent there meanwhile (`SignedInAccounts.askAgain`).
        let model = phone(account(server, api: api, isThere: { itself.value }), retryAfter: .milliseconds(50))
        model.add(items: [episode(7)], serverID: "s", copy: .original)
        let (id, resume) = try await pausedPart(model)
        hold.value = false
        let bytes = model.downloads[0].bytes
        model.resume(id)
        // On its way again as far as the Live Activity goes, though no task runs while the server is asked.
        #expect(DownloadActivity.shouldSubmit(userStarted: [id], downloads: model.visible, restarting: model.downloadTaskIDs, hasTask: false))
        model.add(items: [episode(8)], serverID: "s", copy: .original)
        await eventually { model.downloads[0].state == .waiting(.unreachable) }
        #expect(server.requests.count == 1 && model.downloads[0].bytes == bytes)
        #expect(FileManager.default.fileExists(atPath: resume.path))
        itself.value = true
        await eventually { model.downloads.allSatisfy { $0.state == .done } }
        #expect(ranges(server) == [false, true, false])
    }

    /// Nothing answering does a part no harm: the system keeps it and goes on once the server is back, with or without
    /// the app.
    @Test func aPartGoesToTheSystemWhileNothingAnswers() async throws {
        let hold = Locked(true)
        let server = StubServer(handler: StubServer.file(Self.film, lastModified: Self.modified, chunk: 16 * 1024, hold: hold))
        let model = phone(account(server, api: FakeTransport { _ in throw JellyfinError.unreachable }))
        model.add(items: [episode(7)], serverID: "s", copy: .original)
        let (id, _) = try await pausedPart(model)
        hold.value = false
        model.resume(id)
        await eventually { model.downloads[0].state == .done }
        #expect(ranges(server) == [false, true])
    }

    /// A server that goes says nothing: the row stops promising a time and says who it waits for. Once the server answers
    /// again the transfer is started anew from what it has, not after the system's own minutes.
    @Test func aStalledDownloadSaysSoAndGoesOnWhenItsServerIsBack() async throws {
        let hold = Locked(true), away = Locked(false)
        let server = StubServer(handler: StubServer.file(Self.film, lastModified: Self.modified, chunk: 16 * 1024, hold: hold))
        let itself = says("s")
        let model = phone(account(server, api: FakeTransport { request in
            if away.value { throw JellyfinError.unreachable }
            return request.url?.path == "/System/Info/Public" ? itself : (404, Data())
        }))
        model.add(items: [episode(7)], serverID: "s", copy: .original)
        await eventually { model.downloads[0].bytes > 0 }
        away.value = true
        await model.checkStalled()
        #expect(model.downloads[0].state == .downloading)
        let later = Date.now.addingTimeInterval(DownloadSpeed.window + 1)
        await model.checkStalled(at: later)
        #expect(model.downloads[0].state == .waiting(.unreachable) && model.rates.isEmpty)
        await model.checkStalled(at: later)
        #expect(ranges(server) == [false])
        away.value = false
        // The old connection stays dead: only a new one brings the rest.
        server.answer(StubServer.file(Self.film, lastModified: Self.modified, chunk: 16 * 1024))
        await model.checkStalled(at: later)
        await eventually { model.downloads[0].state == .done }
        #expect(ranges(server) == [false, true])
    }
    /// With the app away for a while nothing was heard of what the system brought: each time it was opened that looked
    /// like a standstill, and a transfer that ran well was started again.
    @Test func timeAwayIsNoStandstill() async throws {
        let hold = Locked(true)
        let server = StubServer(handler: StubServer.file(Self.film, lastModified: Self.modified, chunk: 16 * 1024, hold: hold))
        let itself = says("s")
        let model = phone(account(server, api: FakeTransport { request in
            request.url?.path == "/System/Info/Public" ? itself : (404, Data())
        }))
        model.add(items: [episode(7)], serverID: "s", copy: .original)
        await eventually { model.downloads[0].bytes > 0 }
        let back = Date.now.addingTimeInterval(3_600)
        model.returned = back
        await model.checkStalled(at: back.addingTimeInterval(5))
        #expect(model.downloads[0].state == .downloading && ranges(server) == [false])
        await model.checkStalled(at: back.addingTimeInterval(DownloadSpeed.window))
        hold.value = false
        await eventually { model.downloads[0].state == .done }
        #expect(ranges(server) == [false, true])
    }
    /// The check that was asleep as iOS suspended the app goes on when it wakes, before the app is in front or without it
    /// ever being: it cut what ran well, and gave it to the system from the background, which puts that off.
    @Test func nothingIsStartedAgainFromTheBackground() async throws {
        let hold = Locked(true)
        let server = StubServer(handler: StubServer.file(Self.film, lastModified: Self.modified, chunk: 16 * 1024, hold: hold))
        let itself = says("s")
        let model = phone(account(server, api: FakeTransport { request in
            request.url?.path == "/System/Info/Public" ? itself : (404, Data())
        }))
        model.add(items: [episode(7)], serverID: "s", copy: .original)
        await eventually { model.downloads[0].bytes > 0 }
        model.inFront = false
        await model.checkStalled(at: .now.addingTimeInterval(3_600))
        #expect(model.downloads[0].state == .downloading)
        hold.value = false
        await eventually { model.downloads[0].state == .done }
        #expect(ranges(server) == [false])
    }
    /// Only a Smaller download that has begun is lost by a pause, and only that asks first.
    @Test func onlyAConvertedPartIsLostByAPause() {
        func download(_ bitrate: Int?, bytes: Int64, _ state: DownloadState = .downloading) -> Download {
            Download(manifest: DownloadManifest(itemID: "x", serverID: "s", sourceID: "x", container: "mp4", total: 9, convertedBitrate: bitrate), bytes: bytes, state: state)
        }
        #expect(DownloadRules.pauseLosesPart([download(nil, bytes: 5), download(1, bytes: 5)]))
        #expect(!DownloadRules.pauseLosesPart([download(nil, bytes: 5), download(1, bytes: 0), download(1, bytes: 5, .done), download(1, bytes: 5, .paused)]))
    }

    /// Resume data repeats the request it was made with, an old sign-in included. Refused for that, the download starts
    /// over with today's, rather than asking someone who has just signed in to sign in again.
    @Test func aPartFromAnEarlierSignInStartsOverWithTodays() async throws {
        let hold = Locked(true)
        let serve = StubServer.file(Self.film, lastModified: Self.modified, chunk: 16 * 1024, hold: hold)
        let server = StubServer(handler: serve)
        let model = phone(account(server, token: "old"))
        model.add(items: [episode(7)], serverID: "s", copy: .original)
        let (id, resume) = try await pausedPart(model)
        hold.value = false
        server.answer { request in
            request.value(forHTTPHeaderField: "Authorization")?.contains("old") == true
                ? .init(status: 401, headers: ["Content-Length": "4"], body: Data("nope".utf8)) : serve(request)
        }
        await model.update(servers: [account(server, token: "new")])
        model.resume(id)
        await eventually { model.downloads[0].state == .done }
        #expect(ranges(server) == [false, true, false])
        #expect(!FileManager.default.fileExists(atPath: resume.path))
    }

    /// A refusal takes the place of the part, so nothing is left to go on from: a retry asks for the whole file.
    @Test func aRefusedPartIsForgotten() async throws {
        let hold = Locked(true)
        let server = StubServer(handler: StubServer.file(Self.film, lastModified: Self.modified, chunk: 16 * 1024, hold: hold))
        let model = phone(account(server))
        model.add(items: [episode(7)], serverID: "s", copy: .original)
        let (id, resume) = try await pausedPart(model)
        server.answer { _ in .init(status: 404, headers: ["Content-Length": "4"], body: Data("nope".utf8)) }
        model.resume(id)
        await eventually { model.downloads[0].state == .stopped(.gone) }
        #expect(model.downloads[0].bytes == 0 && !FileManager.default.fileExists(atPath: resume.path))
    }

    /// Free space is asked for again once something is deleted: the figure before it is no use, however new.
    @Test func roomMadeByADeletionIsSeenAtOnce() async throws {
        let free = Locked<Int64>(20_000_000_000)
        let server = StubServer(handler: StubServer.file(Self.film, lastModified: Self.modified, hold: Locked(true)))
        let model = phone(account(server), store: DownloadStore(root: store().root, freeSpace: { free.value }))
        model.add(items: [episode(7), episode(8)], serverID: "s", copy: .original)
        await eventually { model.downloads.allSatisfy(\.state.isOutOfSpace) }
        var list = model.downloads; list[1].state = .done; list[1].bytes = 2_100_000_000
        model.freeze(list)
        free.value = 112_000_000_000
        model.remove(model.downloads[1].id)
        #expect(model.downloads.map(\.state) == [.downloading])
        model.remove(model.downloads[0].id)
    }

    /// The partial file in tmp/ that a part names.
    private func partialFile(_ part: URL) throws -> URL {
        let text = String(decoding: try Data(contentsOf: part), as: UTF8.self)
        let name = try #require(text.firstMatch(of: /CFNetworkDownload_\w+\.tmp/)?.output)
        let file = FileManager.default.temporaryDirectory.appending(path: String(name))
        try #require(FileManager.default.fileExists(atPath: file.path))
        return file
    }
    private func isGone(_ file: URL) async { await waitUntil { !FileManager.default.fileExists(atPath: file.path) } }

    /// What Pause was still collecting came to nobody, and as much as a whole film stayed on the disk.
    @Test func stoppedWhilePauseCollectsItsPartItLeavesNothingBehind() async throws {
        let server = StubServer(
            handler: StubServer.file(Self.film, lastModified: Self.modified, chunk: 16 * 1024, hold: Locked(true)))
        let model = phone(account(server))
        model.add(items: [episode(7)], serverID: "s", copy: .original)
        let (id, resume) = try await pausedPart(model)
        let left = try partialFile(resume)
        let had = model.downloads[0].bytes
        model.resume(id)
        await eventually { model.downloads[0].bytes > had }
        model.pause(id)
        model.remove(id)
        await isGone(left)
        #expect(model.downloads.isEmpty)
    }

    enum Ending: CaseIterable { case dropped, full }
    /// A transfer ends by itself, and `then` runs a moment later, before the main actor has heard of it.
    /// Returns the file it went on in too.
    private func ended(
        _ ending: Ending, then: (TouchDownloads, String) -> Void
    ) async throws -> (model: TouchDownloads, server: StubServer, file: URL) {
        let hold = Locked(true)
        let full = Locked(false)
        let isAsked = Locked(false)
        let serve = StubServer.file(Self.film, lastModified: Self.modified, chunk: 16 * 1024, hold: hold)
        let server = StubServer(handler: serve)
        // Asked off the main actor, for a transfer that runs, there is room until the test has the main actor.
        let store = DownloadStore(root: store().root) {
            guard full.value, !Thread.isMainThread else { return 112_000_000_000 }
            isAsked.value = true
            while hold.value { usleep(1_000) }
            return 0
        }
        let model = phone(account(server), store: store, retryAfter: .milliseconds(50))
        model.add(items: [episode(7)], serverID: "s", copy: .original)
        let (id, resume) = try await pausedPart(model)
        let file = try partialFile(resume)
        let had = model.downloads[0].bytes
        full.value = ending == .full
        if ending == .dropped {
            server.answer { request in
                var reply = serve(request)
                (reply.body, reply.error) = (reply.body.prefix(100_000), URLError(.networkConnectionLost))
                return reply
            }
        }
        model.resume(id)
        await eventually { ending == .full ? isAsked.value : model.downloads[0].bytes > had }
        server.answer(serve)
        hold.value = false
        usleep(300_000)
        full.value = false
        then(model, id)
        return (model, server, file)
    }

    /// Nor does one that is deleted as its transfer ends by itself.
    @Test(arguments: Ending.allCases) func deletedAsItsTransferEndsItLeavesNothingBehind(ending: Ending) async throws {
        let (model, _, file) = try await ended(ending) { model, id in model.remove(id) }
        await isGone(file)
        #expect(model.downloads.isEmpty)
    }

    /// Paused as the disk filled up, nobody takes the part of the room's cut. It names the same file as the saved one,
    /// and the next transfer goes on in that: it stays.
    @Test func aPartTheNextTransferUsesStays() async throws {
        let (model, server, file) = try await ended(.full) { model, id in model.pause(id) }
        let id = model.downloads[0].id
        await withCheckedContinuation { done in model.pause([id]) { done.resume() } }
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.downloads[0].state == .paused && FileManager.default.fileExists(atPath: file.path))
        model.resume(id)
        await eventually { model.downloads[0].state == .done }
        #expect(ranges(server) == [false, true, true])
        #expect(try Data(contentsOf: model.store.fileURL(model.downloads[0].manifest)) == Self.film)
    }

    /// Stopped by a disk that filled up while it ran, it looks again by itself.
    @Test func aDownloadStoppedForSpaceIsTriedAgainOnItsOwn() async throws {
        // Room when it starts, none by its first bytes.
        let free = Locked<Int64>(112_000_000_000), started = Locked(false)
        let serve = StubServer.file(Self.film, lastModified: Self.modified, pause: .milliseconds(5))
        let server = StubServer { request in
            if !started.value { started.value = true; free.value = 0 }
            return serve(request)
        }
        let store = DownloadStore(root: store().root, freeSpace: { free.value })
        let model = phone(account(server), store: store, retryAfter: .milliseconds(50))
        model.add(items: [episode(7)], serverID: "s", copy: .original)
        await eventually { model.downloads[0].state.isOutOfSpace }
        free.value = 112_000_000_000
        await eventually { model.downloads[0].state == .done }
        #expect(server.requests.count > 1)
    }

    /// Nor does one that never fitted need the app left and opened again, once something else made the room.
    @Test func roomMadeElsewhereIsFoundOnItsOwn() async throws {
        let free = Locked<Int64>(20_000_000_000)
        let server = StubServer(handler: StubServer.file(Self.film, lastModified: Self.modified, hold: Locked(true)))
        let model = phone(account(server), store: DownloadStore(root: store().root, freeSpace: { free.value }), retryAfter: .milliseconds(200))
        defer { model.remove(model.downloads[0].id) }
        model.add(items: [episode(7)], serverID: "s", copy: .original)
        await eventually { model.downloads[0].state.isOutOfSpace }
        free.value = 112_000_000_000
        await eventually { model.downloads[0].state == .downloading }
    }

    /// Its size not known, it can't be told how much is missing. On a disk already too full it waits all the same, and isn't
    /// started again and again only to be stopped at its first bytes.
    @Test func aDownloadOfUnknownSizeWaitsForRoomToo() async throws {
        let server = StubServer(handler: StubServer.file(Self.film, lastModified: Self.modified, hold: Locked(true)))
        let model = phone(account(server), store: DownloadStore(root: store().root, freeSpace: { 19_000_000_000 }))
        defer { model.remove(model.downloads[0].id) }
        var unsized = episode(7); unsized.mediaSources![0].size = nil
        model.add(items: [unsized], serverID: "s", copy: .original)
        await eventually { model.downloads[0].state.isOutOfSpace }
        #expect(server.requests.isEmpty)
    }

    // MARK: Leaving the app

    /// The first episode's first piece comes, then nothing. The others are asked for and send nothing yet, as those
    /// waiting their turn on one connection.
    private func oneConnection() -> StubServer {
        let hold = Locked(true)
        let first = StubServer.file(Self.film, lastModified: Self.modified, chunk: 16 * 1024, hold: hold)
        let later = StubServer.file(Self.film, lastModified: Self.modified, chunk: 0, hold: hold)
        return StubServer { $0.url?.path.contains("s4e1") == true ? first($0) : later($0) }
    }

    /// Started from the background, each next episode would wait longer, and none starts once iOS has closed the app. So
    /// the system gets the whole queue as the app is left; a pause or a removal takes one out of it, and the next goes on.
    @Test func leavingTheAppHandsOverTheWholeQueue() async throws {
        let server = oneConnection()
        let model = phone(account(server))
        defer { for download in model.downloads { model.remove(download.id) } }
        model.add(items: [episode(1), episode(2), episode(3), episode(4)], serverID: "s", copy: .original)
        await eventually { model.downloads[0].bytes > 0 }
        #expect(server.requests.count == 1 && model.isMoving())
        // Its task is still there, but nothing has come for a while: iOS may end the Live Activity, and that is no pause.
        #expect(!model.isMoving(at: .now.addingTimeInterval(DownloadSpeed.window)))

        model.inFront = false
        #expect(model.downloads.map(\.state) == [.downloading, .queued, .queued, .queued])
        await eventually { server.requests.count == 4 }
        // What keeps them in order on a real connection, which the stub doesn't have.
        #expect(model.transferSession(for: model.downloads[0].id).configuration.httpMaximumConnectionsPerHost == 1)
        model.pause(model.downloads[0].id)
        await eventually { model.downloads.map(\.state) == [.paused, .downloading, .queued, .queued] }
        model.remove(model.downloads[1].id)
        #expect(model.downloads.map(\.state) == [.paused, .downloading, .queued])
        await withCheckedContinuation { done in model.pause(model.downloads.map(\.id)) { done.resume() } }
        #expect(model.downloads.allSatisfy { $0.state == .paused } && !model.isMoving())
        #expect(server.requests.count == 4)
    }

    /// Out of Wi-Fi's reach the whole queue waits, so the Live Activity ends; Download Now passes the rest of it.
    @Test func aQueueHandedOverWaitsForWiFi() async throws {
        let model = phone(account(oneConnection()))
        defer { for download in model.downloads { model.remove(download.id) } }
        model.add(items: [episode(1), episode(2), episode(3)], serverID: "s", copy: .original)
        await eventually { model.downloads[0].bytes > 0 }
        model.inFront = false
        model.setDownloadWiFiAvailable(false)
        #expect(model.downloads.map(\.state) == [.waiting(.wifi), .queued, .queued])
        var activity = DownloadActivity()
        activity.includeUserStarts(Set(model.downloads.map(\.id)))
        #expect(activity.update(model.visible, restarting: model.downloadTaskIDs) { _ in nil }.completion == true)

        model.inFront = true
        model.downloadNow(model.downloads[0].id)
        await eventually { model.downloads.map(\.state) == [.downloading, .waiting(.wifi), .queued] }
        // Any network for all of them: they go on in the order they were asked for, one at a time.
        model.setDownloadWiFiAvailable(true)
        model.wifiOnly = false
        await eventually { model.downloads.map(\.state) == [.downloading, .queued, .queued] && model.downloadTaskIDs.isEmpty }
        let running = await model.transferSession(for: model.downloads[1].id).allTasks.compactMap(\.taskDescription)
        #expect(running.count == 1 && running[0].hasPrefix("s/s4e1|"))
    }

    /// What is handed over together has to fit together, beside the space kept free.
    @Test func aQueueHandedOverHasToFit() async throws {
        let store = DownloadStore(root: store().root, freeSpace: { 20_000_000_000 + 5_000_000_000 })
        let model = phone(account(oneConnection()), store: store)
        defer { for download in model.downloads { model.remove(download.id) } }
        model.add(items: [episode(1), episode(2), episode(3)], serverID: "s", copy: .original)
        await eventually { model.downloads[0].bytes > 0 }
        var list = model.downloads; list[0].manifest.total = 2_100_000_000
        model.freeze(list)
        model.inFront = false
        #expect(model.downloads.map(\.state.isOutOfSpace) == [false, false, true])
        // Room for it after all: back in front it says so at once, not when its turn comes.
        model.inFront = true
        model.remove(model.downloads[1].id)
        #expect(model.downloads.map(\.state) == [.downloading, .queued])
    }

    /// A server that speaks HTTP/2 answers everything it was handed at once, and would convert it all at once.
    @Test(arguments: [("https", 1), ("http", 3)]) func smallerDownloadsAreConvertedOneAtATime(scheme: String, handedOver: Int) async throws {
        let server = oneConnection()
        let client = JellyfinClient(baseURL: URL(string: "\(scheme)://\(server.host)")!, identity: ClientIdentity(deviceID: "d", deviceName: "Phone"),
            token: "t", transport: FakeTransport { _ in (404, Data()) })
        let model = phone(.init(id: "s", name: "Home", client: client))
        defer { for download in model.downloads { model.remove(download.id) } }
        model.add(items: [episode(1), episode(2), episode(3)], serverID: "s", copy: .smaller)
        await eventually { model.downloads[0].state == .downloading }
        model.inFront = false
        #expect(await model.transferSession(for: model.downloads[0].id).allTasks.count == handedOver)
    }

    /// Over HTTP/2 the system runs side by side what it was handed. Back in the app it is one at a time again, and the
    /// others keep what arrived.
    @Test func backInTheAppItIsOneAtATimeAgain() async throws {
        let server = StubServer(handler: StubServer.file(Self.film, lastModified: Self.modified, chunk: 500, pause: .milliseconds(10)))
        let api = FakeTransport { _ in (404, Data()) }, account = account(server, api: api)
        let model = phone(account)
        defer { for download in model.downloads { model.remove(download.id) } }
        model.add(items: [episode(1), episode(2), episode(3)], serverID: "s", copy: .original)
        model.inFront = false
        await eventually { model.downloads.allSatisfy { $0.state == .downloading } }
        // Launched by the system in the background, the app has no accounts: what it stopped it couldn't start again.
        model.servers = []
        model.inFront = true
        let bytes = model.downloads.map(\.bytes)
        await eventually { zip(model.downloads, bytes).allSatisfy { $0.bytes > $1 } }
        #expect(model.downloads.allSatisfy { $0.state == .downloading })
        model.servers = [account]
        await eventually { model.downloads.map(\.state) == [.downloading, .queued, .queued] && model.downloadTaskIDs.isEmpty }
        for download in model.downloads.dropFirst() {
            #expect(download.bytes > 0)
            #expect(FileManager.default.fileExists(atPath: try model.store.folder(download.manifest).appending(path: "resume.data").path))
        }
        // Left again, their parts go at once: the first is coming in, so nobody has to ask the server who it is.
        model.freeze(model.downloads, rates: [model.downloads[0].id: 100_000])
        model.inFront = false
        await eventually { model.downloads.allSatisfy { $0.state == .downloading } }
        #expect(!api.requests.contains { $0.url?.path == "/System/Info/Public" })
    }

    /// The others are in line at the system by now. Paused and resumed, the first still goes on after the one that took its
    /// place, not after them all.
    @Test func resumedItGoesBeforeThoseInLine() async throws {
        let model = phone(account(oneConnection()))
        defer { for download in model.downloads { model.remove(download.id) } }
        model.add(items: [episode(1), episode(2), episode(3)], serverID: "s", copy: .original)
        await eventually { model.downloads[0].bytes > 0 }
        model.inFront = false
        model.inFront = true
        model.pause(model.downloads[0].id)
        await eventually { model.downloads.map(\.state) == [.paused, .downloading, .queued] }
        model.resume(model.downloads[0].id)
        await eventually { model.downloads.map(\.state) == [.queued, .downloading, .queued] && model.downloadTaskIDs.isEmpty }
        model.remove(model.downloads[1].id)
        await eventually { model.downloads.map(\.state) == [.downloading, .queued] }
    }

    /// Several handed over can fail together. Once their server sends the first again, the others wait their turn, and
    /// don't still say it can't be reached.
    @Test func aQueueThatFailedTogetherGoesOnInOrder() async throws {
        let back = Locked(false), hold = Locked(true)
        let serve = StubServer.file(Self.film, lastModified: Self.modified, chunk: 16 * 1024, hold: hold)
        let server = StubServer { back.value ? serve($0) : .init(error: URLError(.networkConnectionLost)) }
        let model = phone(account(server), retryAfter: .milliseconds(300))
        defer { for download in model.downloads { model.remove(download.id) } }
        model.add(items: [episode(1), episode(2), episode(3)], serverID: "s", copy: .original)
        model.inFront = false
        await eventually { model.downloads.allSatisfy { $0.state == .waiting(.unreachable) } }
        model.inFront = true
        back.value = true
        await eventually { model.downloads.map(\.state) == [.downloading, .queued, .queued] }
    }

    /// Every return to the app asks about its downloads, but not again on the same day for one whose details all came. A
    /// server that is away, or has had too many requests for now, still has them.
    @Test(arguments: [nil, 429]) func comingBackAsksOnlyForWhatIsMissing(busy: Int?) async throws {
        let store = store(), away = Locked(true), item = episode(7)
        var manifest = DownloadManifest(itemID: item.id, serverID: "s", sourceID: item.id, container: "mp4", total: 1, paused: true)
        manifest.ownerUserID = "u"
        try store.create(manifest)
        defer { store.remove(manifest) }
        store.saveItem(item, for: manifest)
        let saved = try JSONEncoder().encode(item)
        let transport = FakeTransport { request in
            if away.value {
                guard let busy else { throw JellyfinError.unreachable }
                return (busy, Data())
            }
            return request.url?.lastPathComponent == item.id && request.url?.path.contains("/Items/") == true ? (200, saved) : (404, Data())
        }
        let servers = [SignedInServer(id: "s", name: "Home", client: client(transport))]
        let first = model(store: store)
        await first.update(servers: servers)
        away.value = false
        // Where each was left is asked at every return, in one question.
        func details() -> Int { transport.requests.filter { $0.url?.query?.contains("ids=") != true && $0.url?.lastPathComponent != "Me" }.count }
        var asked = details()
        let tiles = first.quiet
        await first.update(servers: servers)
        // Asking says nothing new to the tiles, which would each redraw for every download asked about.
        #expect(details() > asked && first.quiet == tiles && !tiles.isEmpty)
        asked = details()
        await first.update(servers: servers)
        await model(store: store).update(servers: servers)
        #expect(details() == asked)
    }

    @Test func watchedRemovalRefillsWithNextUnwatchedWithoutRedownloadingPendingProgress() async throws {
        let store = store(); let model = model(store: store)
        let episodes = (1...6).map { episode($0, played: $0 < 3) }
        struct Page: Encodable { let Items: [BaseItem]; let TotalRecordCount: Int }
        let payload = try JSONEncoder().encode(Page(Items: episodes, TotalRecordCount: episodes.count))
        let transport = FakeTransport { request in
            if request.url?.path.contains("Episodes") == true { return (200, payload) }
            return (404, Data())
        }
        model.servers = [.init(id: "s", name: "Home", client: client(transport))]
        var show = BaseItem(id: "show", name: "Harbour Lights", serverID: "s", type: "Series")
        show.childCount = 6
        model.quality = .smaller
        await model.toggleKeep(true, show: show, serverID: "s")
        #expect(model.downloads.map(\.manifest.itemID) == ["s4e3", "s4e4", "s4e5"])
        model.removeWatched = true
        let item = episodes[2]
        let copy = PlayableCopy(serverID: "s", serverName: "Home", itemID: item.id, source: item.mediaSources![0])
        let change = StateChange(kind: .progress(ticks: 0, at: .now, finished: true), itemID: item.id, serverID: "s")
        model.pendingChanges = { [change] }
        await model.playbackClosed(copy: copy, user: "u", ticks: 2_700 * PlaybackClock.tick, runtime: 2_800 * PlaybackClock.tick, credits: nil)
        // The refill runs after the close returns, so the next Play doesn't wait for it.
        await eventually { Set(model.downloads.map(\.manifest.itemID)) == ["s4e4", "s4e5", "s4e6"] }
        #expect(Set(model.downloads.map(\.manifest.itemID)) == ["s4e4", "s4e5", "s4e6"])
        #expect(model.downloads.allSatisfy { $0.manifest.convertedBitrate == DownloadRules.smallerBitrate })
        model.keepCount = 0
        await model.refill()
        #expect(model.downloads.count == 3)
    }
    /// A kept show's episode the person deletes or stops stays gone: refill leaves its place empty. Keep off and on
    /// again starts afresh.
    @Test func aKeptEpisodeDeletedByHandIsNotFetchedAgain() async throws {
        let store = store(); let model = model(store: store)
        let episodes = (1...6).map { episode($0) }
        struct Page: Encodable { let Items: [BaseItem]; let TotalRecordCount: Int }
        let payload = try JSONEncoder().encode(Page(Items: episodes, TotalRecordCount: episodes.count))
        model.servers = [.init(id: "s", name: "Home", client: client(FakeTransport { request in
            request.url?.path.contains("Episodes") == true ? (200, payload) : (404, Data())
        }))]
        let show = BaseItem(id: "show", name: "Harbour Lights", serverID: "s", type: "Series")
        await model.toggleKeep(true, show: show, serverID: "s")
        #expect(model.downloads.map(\.manifest.itemID) == ["s4e1", "s4e2", "s4e3"])
        model.remove("s/s4e2")
        await model.refill()
        #expect(model.downloads.map(\.manifest.itemID) == ["s4e1", "s4e3"])
        await model.toggleKeep(false, show: show, serverID: "s")
        await model.toggleKeep(true, show: show, serverID: "s")
        #expect(Set(model.downloads.map(\.manifest.itemID)) == ["s4e1", "s4e2", "s4e3"])
        // Up to build 38 a show had a count of its own. The one in Settings counts.
        store.saveRules(
            store.rules().map { rule in
                var rule = rule
                rule.count = 10
                return rule
            })
        await model.refill()
        #expect(model.downloads.count == 3)
    }
    /// Once a day every download's details are asked for again, one after another: what was watched elsewhere and Keep Next
    /// don't wait for them. A server that is away is asked nothing, and is once it is back.
    @Test func keepNextComesBeforeTheDaysDetailsAndAwayServersAreLeftAlone() async throws {
        let store = store()
        struct Page: Encodable { let Items: [BaseItem]; let TotalRecordCount: Int }
        let episodes = try JSONEncoder().encode(Page(Items: (1...6).map { episode($0) }, TotalRecordCount: 6))
        let there = FakeTransport { $0.url?.path.hasSuffix("Episodes") == true ? (200, episodes) : (404, Data()) }
        let asleep = FakeTransport { _ in throw JellyfinError.unreachable }
        for (server, item) in [("s", episode(1)), ("s", episode(2)), ("b", episode(7)), ("b", episode(8))] {
            var manifest = DownloadManifest(itemID: item.id, serverID: server, sourceID: item.id, container: "mp4", total: 1, seriesID: "show")
            (manifest.ownerUserID, manifest.detailsAt) = ("u", .now.addingTimeInterval(-90_000))
            try store.create(manifest)
            store.saveItem(item, for: manifest)
            try Data(count: 1).write(to: store.fileURL(manifest))
        }
        store.saveRules(["b", "s"].map { server in
            var rule = DownloadRule(serverID: server, show: BaseItem(id: "show", name: "Harbour Lights", serverID: server, type: .series), count: 3)
            rule.ownerUserID = "u"
            return rule
        })
        let phone = model(store: store)
        phone.away = ["b"]
        let servers = [SignedInServer(id: "b", name: "Cardiff", client: client(asleep)), SignedInServer(id: "s", name: "Bristol", client: client(there))]
        await phone.update(servers: servers)
        let paths = there.requests.compactMap { $0.url }.filter { $0.lastPathComponent != "Me" }
        let states = try #require(paths.firstIndex { $0.query?.contains("ids=") == true })
        let kept = try #require(paths.firstIndex { $0.path.hasSuffix("Episodes") })
        let details = try #require(paths.firstIndex { $0.path.hasSuffix("Items/s4e1") })
        #expect(states < kept && kept < details)
        #expect(asleep.requests.allSatisfy { $0.url?.lastPathComponent == "Me" })
        phone.away = []
        await phone.update(servers: servers)
        #expect(asleep.requests.contains { $0.url?.path.hasSuffix("Items/s4e7") == true })
    }
    /// A tile's Download, with the title on two servers and none picked, takes the copy Play would, not the first listed.
    @Test func aTilesDownloadTakesTheCopyPlayWould() async throws {
        let model = model(store: store())
        func movie(_ id: String, width: Int) throws -> Data {
            var item = BaseItem(id: id, name: "Signal Hill", serverID: "x", type: "Movie")
            item.mediaSources = [MediaSource(id: id, container: "mkv", supportsDirectPlay: true,
                mediaStreams: [MediaStream(type: "Video", index: 0, codec: "h264", width: width, height: width * 9 / 16)], size: 1)]
            return try JSONEncoder().encode(item)
        }
        // Both shorter than any screen this runs on: a copy too tall for the display loses, and GitHub's is under 1080.
        let (small, large) = (try movie("m-a", width: 640), try movie("m-b", width: 960))
        model.servers = [
            .init(id: "a", name: "A", client: client(FakeTransport { $0.url?.path.hasSuffix("/Items/m-a") == true ? (200, small) : (404, Data()) })),
            .init(id: "b", name: "B", client: client(FakeTransport { $0.url?.path.hasSuffix("/Items/m-b") == true ? (200, large) : (404, Data()) })),
        ]
        let listed = MergedItem(id: "m", copies: [
            ItemCopy(serverID: "a", item: BaseItem(id: "m-a", name: "Signal Hill", serverID: "a", type: "Movie")),
            ItemCopy(serverID: "b", item: BaseItem(id: "m-b", name: "Signal Hill", serverID: "b", type: "Movie")),
        ])
        let suite = "download-play-from-\(UUID())"
        let defaults = testDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = Preferences(defaults: defaults)
        func chosenServer() async -> String? {
            await model.downloadCopy(of: listed, prefer: CopyRule.playFromServer(prefs),
                excluding: [], servers: model.servers)?.serverID
        }
        #expect(await chosenServer() == "b")
        defaults.set("a", forKey: Preferences.Key.copyRule.rawValue)
        #expect(await chosenServer() == "a")
        defaults.set("b", forKey: Preferences.Key.playFrom.rawValue)
        #expect(await chosenServer() == "b")
        defaults.set(CopyRule.automatic, forKey: Preferences.Key.playFrom.rawValue)
        #expect(await chosenServer() == "b")
    }
    @Test func originalMKVUsesTheSharedEngineWithLocalTracksAndReports() async throws {
        let engine = FakeEngine(answers: true)
        let store = store()
        var item = episode(7)
        var subtitle = MediaStream(type: "Subtitle", index: 2, codec: "srt", language: "eng"); subtitle.isExternal = true
        let source = MediaSource(id: item.id, container: "mkv", mediaStreams: [
            MediaStream(type: "Audio", index: 0, codec: "eac3", language: "eng", channels: 6), subtitle])
        item.mediaSources = [source]
        let manifest = DownloadManifest(itemID: item.id, serverID: "s", sourceID: item.id, container: "mkv", total: 1)
        try store.create(manifest); store.saveItem(item, for: manifest)
        try Data([1]).write(to: store.partURL(manifest)); try store.finish(manifest)
        let subs = try store.folder(manifest).appending(path: "subs")
        try FileManager.default.createDirectory(at: subs, withIntermediateDirectories: false)
        try Data("1\n00:00:01,000 --> 00:00:02,000\nHello".utf8).write(to: subs.appending(path: "2.eng.srt"))
        // A picture track, which mpv opens no file of: it is in the film.
        try Data().write(to: subs.appending(path: "3.eng.sup"))
        let makeMPV: @MainActor (MPVMedia) -> any PlaybackEngine = { media in
            #expect(media.url.isFileURL)
            #expect(media.sidecars.mapValues(\.lastPathComponent) == [2: "2.eng.srt"])
            return engine
        }
        let transport = FakeTransport { _ in (503, Data()) }
        let model = TouchPlayerModel(copy: PlayableCopy(serverID: "s", serverName: "Home", itemID: item.id, source: source), item: item,
            client: client(transport), start: .resume(600 * PlaybackClock.tick),
            prefs: Preferences(defaults: testDefaults(suiteName: "kinofin-tests-local-engine-\(UUID())")!),
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) }, makePlayer: { _ in Issue.record("MKV must use mpv"); return AVPlayer() },
            makeMPV: makeMPV)
        model.localManifest = manifest; model.localStore = store
        await model.start()
        #expect(model.engine === engine && engine.startAt == 595 && model.avPlayer == nil)
        model.seek(to: 800); #expect(engine.currentTime == 800)
        model.togglePlayback(); #expect(!model.isPlaying)
        model.togglePlayback(); model.hold(true); #expect(engine.rate == 2)
        model.hold(false); model.setSubtitleOffset(0.5); #expect(engine.subtitleDelay == 0.5)
        model.select(subtitle: 2)
        await eventually { engine.selectedSubtitle == 2 }
        await model.stop()
        #expect(engine.closed && !transport.requests.contains { $0.url?.path.contains("PlaybackInfo") == true })
    }
    /// A download's sidecar subtitle is loaded wherever AVPlayer gets its item, not only on the first open: after mpv
    /// fails and AVPlayer takes the same title over, the chosen track still shows its lines.
    @Test func sidecarSubtitlesSurviveTheFallFromMPVToAVPlayer() async throws {
        let engine = FakeEngine(answers: true)
        let store = store()
        var item = episode(7)
        var subtitle = MediaStream(type: "Subtitle", index: 2, codec: "srt", language: "eng"); subtitle.isExternal = true
        let source = MediaSource(id: item.id, container: "mp4", mediaStreams: [
            MediaStream(type: "Audio", index: 0, codec: "aac", language: "eng", channels: 2), subtitle])
        item.mediaSources = [source]
        let manifest = DownloadManifest(itemID: item.id, serverID: "s", sourceID: item.id, container: "mp4", total: 1)
        try store.create(manifest); store.saveItem(item, for: manifest)
        try Data([1]).write(to: store.partURL(manifest)); try store.finish(manifest)
        let subs = try store.folder(manifest).appending(path: "subs")
        try FileManager.default.createDirectory(at: subs, withIntermediateDirectories: false)
        try Data("1\n00:00:00,000 --> 00:00:10,000\nHello".utf8).write(to: subs.appending(path: "2.eng.srt"))
        // Night audio sends an mp4 download to mpv first.
        let defaults = testDefaults(suiteName: "kinofin-tests-local-fall-\(UUID())")!
        defaults.set(true, forKey: Preferences.Key.nightAudio.rawValue)
        var players = 0
        let model = TouchPlayerModel(copy: PlayableCopy(serverID: "s", serverName: "Home", itemID: item.id, source: source), item: item,
            client: client(FakeTransport { _ in (503, Data()) }), start: .resume(nil), prefs: Preferences(defaults: defaults),
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) }, makePlayer: { _ in players += 1; return StillPlayer() },
            makeMPV: { _ in engine })
        model.localManifest = manifest; model.localStore = store
        model.requestedTracks = (nil, 2)
        await model.start()
        #expect(model.engine === engine && players == 0 && model.cues.isEmpty)
        engine.onEvent?(.failed)
        await eventually { model.avPlayer != nil }
        #expect(model.engine !== engine && players == 1 && model.subtitleIndex == 2)
        #expect(model.cues.map { String($0.text.characters) } == ["Hello"])
        await model.stop()
    }
    /// A downloaded MP4 with these tracks, resumed at ten minutes with the server away.
    private func startedMP4(_ streams: [MediaStream], mpv: FakeEngine) async throws -> TouchPlayerModel {
        let store = store(); var item = episode(7)
        let source = MediaSource(id: item.id, container: "mp4", mediaStreams: streams)
        item.mediaSources = [source]
        let manifest = DownloadManifest(itemID: item.id, serverID: "s", sourceID: item.id, container: "mp4", total: 1)
        try store.create(manifest); store.saveItem(item, for: manifest)
        try Data([1]).write(to: store.partURL(manifest)); try store.finish(manifest)
        let model = TouchPlayerModel(copy: PlayableCopy(serverID: "s", serverName: "Home", itemID: item.id, source: source), item: item,
            client: client(FakeTransport { _ in (503, Data()) }), start: .resume(600 * PlaybackClock.tick),
            prefs: Preferences(defaults: testDefaults(suiteName: "kinofin-tests-local-mp4-\(UUID())")!),
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) }, makePlayer: { _ in AVPlayer() }, makeMPV: { _ in mpv })
        model.localManifest = manifest; model.localStore = store
        await model.start()
        return model
    }
    /// MP3 in an MP4 plays as silence in Apple's player, with no error. The server checks a stream's codecs; a download
    /// went by its container alone.
    @Test func aDownloadedMP4ApplesPlayerCantPlayOpensInMPV() async throws {
        let video = MediaStream(type: "Video", index: 0, codec: "h264"), engine = FakeEngine(answers: true)
        let mp3 = try await startedMP4([video, MediaStream(type: "Audio", index: 1, codec: "mp3")], mpv: engine)
        #expect(mp3.engine === engine && mp3.avPlayer == nil)
        await mp3.stop()
        let aac = try await startedMP4([video, MediaStream(type: "Audio", index: 1, codec: "aac")], mpv: engine)
        #expect(aac.engineKind == .avPlayer && aac.avPlayer != nil)
        await aac.stop()
    }
    /// One that fails there after all goes to mpv, as a stream does. It ended with the server blamed for a file that was
    /// on the phone, and offline nothing would play it.
    @Test func aDownloadThatFailsInApplesPlayerGoesToMPV() async throws {
        let engine = FakeEngine(answers: true)
        let model = try await startedMP4([MediaStream(type: "Video", index: 0, codec: "h264")], mpv: engine)
        try #require(model.avPlayer != nil)
        model.engine?.onEvent?(.failed)
        await eventually { model.engine === engine || model.error != nil }
        #expect(model.engine === engine && model.error == nil && engine.startAt == 595)
        // mpv was the last to try.
        engine.onEvent?(.failed)
        #expect(model.error == "Couldn’t play the downloaded file.")
        await model.stop()
    }
    /// Over AirPlay there is no mpv to go to. The file is on the phone, so its server isn't blamed.
    @Test func aDownloadThatFailsOverAirPlayIsNotTheServersFault() async throws {
        let model = try await startedMP4([MediaStream(type: "Video", index: 0, codec: "h264")], mpv: FakeEngine(answers: true))
        await model.setAirPlayVideo(true)
        // It played there, then stopped: opened again once, then given up.
        model.session.played = true
        model.streamFailed()
        await eventually { !model.recovering }
        model.streamFailed()
        #expect(model.error == "Couldn’t play the downloaded file.")
        await model.stop()
    }
    @Test func phoneSidecarsExtractEmbeddedSubtitlesAndPreserveOfflineProgress() async throws {
        let store = store(); var item = episode(7)
        var source = item.mediaSources![0]
        source.mediaStreams = [MediaStream(type: "Subtitle", index: 2, codec: "srt", language: "eng")]
        item.mediaSources = [source]
        let manifest = DownloadManifest(itemID: item.id, serverID: "s", sourceID: item.id, container: "mp4", total: 1)
        try store.create(manifest)
        item.userData = UserData(playbackPositionTicks: 1_000 * PlaybackClock.tick)
        store.saveItem(item, for: manifest)
        var serverItem = item; serverItem.userData = UserData()
        let full = try JSONEncoder().encode(serverItem)
        let transport = FakeTransport { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/s4e7") { return (200, full) }
            if path.hasSuffix("Stream.srt") { return (200, Data("1\n00:00:01,000 --> 00:00:02,000\nHello".utf8)) }
            return (404, Data())
        }
        await store.saveSidecars(manifest, client: client(transport), preserveUserData: true, includeEmbeddedSubtitles: true, images: { _, _ in [] })
        #expect(store.item(for: manifest)?.userData?.playbackPositionTicks == 1_000 * PlaybackClock.tick)
        let subtitle = try store.folder(manifest).appending(path: "subs/2.eng.srt")
        #expect(FileManager.default.fileExists(atPath: subtitle.path))
        let phone = model(store: store)
        #expect(phone.item(phone.downloads[0])?.mediaSources?.first?.mediaStreams.first?.isExternal == true)
    }
    /// A Smaller download is shown with the tracks that are here. Playing it, or marking it watched, saves only that: a
    /// subtitle still to come stays in the list saved with it.
    @Test func aPlayLeavesTheSavedTracksAsTheyWere() async throws {
        let store = store(); var item = episode(7)
        item.mediaSources = [MediaSource(id: item.id, container: "mkv", mediaStreams: [
            MediaStream(type: "Subtitle", index: 2, codec: "srt", language: "eng"), MediaStream(type: "Subtitle", index: 3, codec: "srt", language: "spa")])]
        let manifest = DownloadManifest(itemID: item.id, serverID: "s", sourceID: item.id, container: "mp4", total: 1, convertedBitrate: DownloadRules.smallerBitrate)
        try store.create(manifest); store.saveItem(item, for: manifest)
        try Data([1]).write(to: store.partURL(manifest)); try store.finish(manifest)
        let model = model(store: store)
        let source = try #require(model.item(model.downloads[0])?.mediaSources?.first)
        #expect(source.mediaStreams.map(\.type) == [.video, .audio])
        await model.playbackClosed(copy: PlayableCopy(serverID: "s", serverName: "Home", itemID: item.id, source: source), user: nil, ticks: 1, runtime: 9, credits: nil)
        #expect(store.item(for: manifest)?.mediaSources == item.mediaSources)
        model.saveChange(server: "s", itemID: item.id, .played(true), includesEpisodes: false, at: .now)
        #expect(store.item(for: manifest)?.mediaSources == item.mediaSources && store.item(for: manifest)?.userData?.played == true)
    }
    @Test func normalPlayKeepsHDRWhilePlayingADownloadExplicitlyUsesItsSmallerCopy() async throws {
        let store = store(); let downloads = model(store: store)
        var item = episode(7)
        item.mediaSources = [MediaSource(id: item.id, container: "mkv", mediaStreams: [
            MediaStream(type: "Video", index: 0, codec: "hevc", videoRangeType: "HDR10", width: 3840, height: 2160)], size: 9_000_000_000)]
        downloads.add(items: [item], serverID: "s", copy: .smaller)
        let manifest = downloads.downloads[0].manifest
        try Data([1]).write(to: store.partURL(manifest)); try store.finish(manifest)
        let restored = self.model(store: store)
        let data = try JSONEncoder().encode(item)
        let server = SignedInServer(id: "s", name: "Home", client: client(FakeTransport { _ in (200, data) }))
        let playback = TouchPlayback(); playback.downloads = restored
        playback.pendingChanges = { [StateChange(kind: .progress(ticks: 1_200 * PlaybackClock.tick, at: .now, finished: false), itemID: item.id, serverID: "s")] }
        let merged = MergedItem(id: item.id, copies: [ItemCopy(serverID: "s", item: item)])
        await playback.play(merged, explicit: nil, start: .resume(nil), servers: [server], down: [], display: .init(supportsHDR: true, maxHeight: 2160))
        #expect(playback.player?.copy.isHDR == true && playback.player?.localManifest == nil)
        await playback.player?.start()
        #expect(playback.player?.time == 1_195)
        await playback.play(merged, explicit: nil, start: .resume(0), servers: [server], down: [], display: .init(supportsHDR: true, maxHeight: 2160), preferDownload: true)
        #expect(playback.player?.copy.isHDR == false && playback.player?.localManifest?.convertedBitrate == DownloadRules.smallerBitrate)
        await playback.close()
    }
    /// A server numbers a title's tracks anew once it gains a subtitle file. The subtitles saved with a download go by the
    /// old numbers, so from its title's page too it plays with the tracks it was saved with.
    @Test func aDownloadPlaysWithTheTracksItWasSavedWith() async throws {
        let store = store()
        func film(_ subtitles: [String]) -> BaseItem {
            var item = episode(7)
            item.mediaSources = [MediaSource(id: item.id, container: "mkv", mediaStreams: subtitles.enumerated().map {
                MediaStream(type: "Subtitle", index: $0.offset + 1, codec: "subrip", language: $0.element)
            }, size: 1)]
            return item
        }
        let saved = film(["eng", "spa"]), now = film(["fre", "eng", "spa"])
        model(store: store).add(items: [saved], serverID: "s", copy: .original)
        let manifest = try #require(store.scan(tidy: false).first?.manifest)
        try Data([1]).write(to: store.partURL(manifest)); try store.finish(manifest)
        let subs = try store.folder(manifest).appending(path: "subs")
        try FileManager.default.createDirectory(at: subs, withIntermediateDirectories: false)
        try Data([1]).write(to: subs.appending(path: "1.eng.srt"))
        let playback = TouchPlayback(); playback.downloads = model(store: store)
        func play(_ item: BaseItem, picked: Bool) async throws -> MediaSource? {
            let data = try JSONEncoder().encode(item)
            let server = SignedInServer(id: "s", name: "Home", client: client(FakeTransport { _ in (200, data) }))
            let copy = PlayableCopy(serverID: "s", serverName: "Home", itemID: item.id, source: item.mediaSources![0])
            await playback.play(MergedItem(id: item.id, copies: [ItemCopy(serverID: "s", item: item)]), explicit: picked ? copy : nil, start: .resume(0),
                servers: [server], down: [], display: .init(supportsHDR: true, maxHeight: 2160))
            #expect(playback.player?.localManifest != nil)
            return playback.player?.copy.source
        }
        #expect(try await play(now, picked: false)?.mediaStreams.map(\.language) == ["eng", "spa"])
        #expect(try await play(now, picked: true)?.mediaStreams.map(\.language) == ["eng", "spa"])
        // Numbered as before, the file's own tracks stay the pick: Picture in Picture and AirPlay show only those.
        #expect(try await play(saved, picked: true) == saved.mediaSources?[0])
        await playback.close()
    }
    @Test func downloadsIsATabNotALibraryList() {
        #expect(LibraryLink(.downloads).symbol == "arrow.down.circle")
        #expect(LibraryDestination.link(.downloads) == .downloads)
        #expect(!LibraryLink.Group.allCases.flatMap(\.kinds).contains(.downloads))
    }
}

/// An AVPlayer with no item reads an invalid time, which no cue is due at; a parked one reads zero.
private final class StillPlayer: AVPlayer {
    override func currentTime() -> CMTime { .zero }
}

extension PhoneDownloadsTests {
    @Test func theWordsChangeSlowly() {
        #expect(DownloadRules.progressSize(2_000_000_000, of: 4_000_000_000) == "2.0 of 4.0 GB")
        #expect(DownloadRules.progressSize(340_400_000, of: 2_100_000_000) == "340 MB of 2.1 GB")
        #expect(DownloadRules.progressSize(12_345_678, of: 0) == "12 MB")
        #expect(DownloadRules.timeLeft(seconds: 59) == "1 min left")
        #expect(DownloadRules.timeLeft(seconds: 130) == "2 min left")
        #expect(DownloadRules.timeLeft(seconds: 4_800) == "1 hr 20 min left")
        #expect(DownloadRules.timeLeft(seconds: 7_200) == "2 hr left")
        #expect(DownloadRules.timeLeft(seconds: .infinity) == nil)
    }
    @Test func progressReachesTheScreenOnABeat() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        #expect(DownloadBeat.due(since: nil, now: start, every: DownloadBeat.progress))
        #expect(!DownloadBeat.due(since: start, now: start.addingTimeInterval(0.4), every: DownloadBeat.progress))
        #expect(DownloadBeat.due(since: start, now: start.addingTimeInterval(1), every: DownloadBeat.progress))
        #expect(!DownloadBeat.due(since: start, now: start.addingTimeInterval(4), every: DownloadBeat.estimate))
    }
    @Test func theSpeedIsTheLastFifteenSecondsAndWaitsForTen() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        var speed = DownloadSpeed(at: start, bytes: 0)
        // Fast for the first twenty seconds, then slow: the window forgets the fast part.
        for second in 1...9 { speed.add(Int64(second) * 10_000_000, at: start.addingTimeInterval(Double(second))) }
        #expect(speed.rate == nil)
        for second in 10...20 { speed.add(Int64(second) * 10_000_000, at: start.addingTimeInterval(Double(second))) }
        #expect(speed.rate == 10_000_000)
        for second in 21...40 { speed.add(200_000_000 + Int64(second - 20) * 1_000_000, at: start.addingTimeInterval(Double(second))) }
        #expect(speed.rate == 1_000_000)
    }
    /// iOS ends the Live Activity of downloads that stall; those are not paused for it.
    @Test func aDownloadThatStallsIsNotMoving() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        var speed = DownloadSpeed(at: start, bytes: 0)
        speed.add(5_000_000, at: start.addingTimeInterval(5))
        #expect(speed.isMoving(at: start.addingTimeInterval(19)) && !speed.isMoving(at: start.addingTimeInterval(20)))
    }
    @Test func aFinishedDownloadSaysWhatItIs() {
        let video = MediaStream(type: "Video", index: 0, codec: "hevc", width: 3840, height: 2160)
        let source = MediaSource(id: "m", container: "mkv", supportsDirectPlay: true, mediaStreams: [video], size: 10_200_000_000)
        #expect(DownloadRules.finishedLine(lead: "1 hr 48 min", source: source, bytes: 2_100_000_000) == "1 hr 48 min, 4K, 2.1 GB")
        #expect(DownloadRules.downloadedHeader(source: source, bytes: 2_100_000_000) == "Downloaded, 4K, 2.1 GB")
        // Saved before its picture's size was: no quality.
        #expect(DownloadRules.finishedLine(lead: "1 hr 48 min", source: MediaSource(id: "m", container: "mkv"), bytes: 2_100_000_000) == "1 hr 48 min, 2.1 GB")
        // A Smaller download's saved details carry the 720p it was converted to.
        let saved = self.store(); let model = self.model(store: saved)
        var movie = BaseItem(id: "m", name: "Signal Hill", serverID: "s", type: "Movie"); movie.runTimeTicks = 108 * 60 * PlaybackClock.tick
        movie.mediaSources = [source]
        model.add(items: [movie], serverID: "s", copy: .smaller)
        var list = model.downloads; list[0].state = .done; list[0].bytes = 1_600_000_000
        model.freeze(list)
        let row = DownloadGroup.groups(list, item: model.item)[0]
        #expect(row.rowLine(server: "Home") == "1 hr 48 min, 720p, 1.6 GB")
        #expect(row.rowCaption(server: "Home") == CaptionFacts(["1 hr 48 min", "720p"], size: "1.6 GB"))
    }
    @Test func downloadFromListsEachServerBestFirst() {
        func copy(_ server: String, width: Int, size: Int64, id: String? = nil) -> ItemCopy {
            var item = BaseItem(id: id ?? "m-\(server)", name: "Signal Hill", serverID: server, type: "Movie"); item.runTimeTicks = 108 * 60 * PlaybackClock.tick
            item.mediaSources = [MediaSource(id: item.id, container: "mkv", supportsDirectPlay: true,
                mediaStreams: [MediaStream(type: "Video", index: 0, codec: "hevc", width: width, height: width * 9 / 16)], size: size)]
            return ItemCopy(serverID: server, item: item)
        }
        let copies = [copy("bristol", width: 1920, size: 2_100_000_000), copy("edinburgh", width: 3840, size: 10_200_000_000)]
        let names = ["bristol": "Bristol", "edinburgh": "Edinburgh"]
        let rows = DownloadRules.serverChoices(copies, names: names, excluding: [], copy: .original)
        #expect(rows.map(\.name) == ["Edinburgh", "Bristol"])
        #expect(rows.map(\.detail) == ["4K, 10.2 GB", "1080p, 2.1 GB"])
        #expect(DownloadRules.serverChoices(copies, names: names, excluding: [], copy: .smaller).first?.detail == "720p, stereo, one audio language, 1.6 GB")
        // Two versions on one server are two rows.
        let both = copies + [copy("edinburgh", width: 1920, size: 3_000_000_000, id: "m-hd")]
        #expect(DownloadRules.serverChoices(both, names: names, excluding: ["bristol"], copy: .original).map(\.detail) == ["4K, 10.2 GB", "1080p, 3 GB"])
        // One server answering: Download starts with a tap.
        #expect(DownloadRules.serverChoices(copies, names: names, excluding: ["edinburgh"], copy: .original).isEmpty)
        // The version picked on the page is what its row describes, as it is what that row downloads.
        let fourK = MediaSource(id: "4k", container: "mkv", supportsDirectPlay: true,
            mediaStreams: [MediaStream(type: "Video", index: 0, codec: "hevc", width: 3840, height: 2160)], size: 9_000_000_000)
        let picked = PlayableCopy(serverID: "bristol", serverName: "Bristol", itemID: "m-bristol", source: fourK)
        #expect(DownloadRules.serverChoices(copies, names: names, excluding: [], copy: .original, picked: picked).map(\.detail)
            == ["4K, 9 GB", "4K, 10.2 GB"])
    }
}
