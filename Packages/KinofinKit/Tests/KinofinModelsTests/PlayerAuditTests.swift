import AVFoundation
import Foundation
@testable import KinofinKit
@testable import KinofinModels
import KinofinTestSupport
import Synchronization
import Testing

@MainActor @Suite struct PlayerAuditTests {
    private func client(_ transport: any HTTPTransport) -> JellyfinClient {
        JellyfinClient(baseURL: URL(string: "https://server.invalid")!, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"),
            token: "t", userID: "u", transport: transport)
    }
    private func film(_ id: String, server: String, played: Bool = false) -> BaseItem {
        var item = BaseItem(id: id, name: id, serverID: server, type: "Movie")
        item.mediaSources = [MediaSource(id: id, container: "mp4", supportsDirectPlay: true)]
        if played { item.userData = UserData(played: true) }
        return item
    }
    private func encoded(_ item: BaseItem) throws -> Data { try JSONEncoder().encode(item) }
    /// `items` downloaded whole.
    private func downloaded(_ items: [BaseItem], from server: String = "s") throws -> TouchDownloads {
        let store = DownloadStore(
            root: FileManager.default.temporaryDirectory.appending(path: "kinofin-downloads-player-\(UUID())"), freeSpace: { 112_000_000_000 })
        func downloads() -> TouchDownloads {
            TouchDownloads(store: store, defaults: testDefaults(suiteName: "kinofin-tests-downloads-\(UUID())")!, configuration: .ephemeral)
        }
        let adding = downloads()
        adding.add(items: items, serverID: server, copy: .original)
        for download in adding.downloads {
            try Data([1]).write(to: store.partURL(download.manifest))
            try store.finish(download.manifest)
        }
        return downloads()
    }

    @Test func aPickedTrackIsFoundOnTheOtherCopysFileByLanguage() {
        let here = [MediaStream(type: "Audio", index: 1, language: "eng"), MediaStream(type: "Audio", index: 2, language: "fre"),
            MediaStream(type: "Subtitle", index: 3, language: "fre", isForced: true), MediaStream(type: "Subtitle", index: 4, language: "fre")]
        let there = [MediaStream(type: "Audio", index: 7, language: "fra"), MediaStream(type: "Audio", index: 8, language: "eng"),
            MediaStream(type: "Subtitle", index: 9, language: "fre"), MediaStream(type: "Subtitle", index: 10, language: "fre", isForced: true)]
        #expect(PlayerPolicy.carried(2, type: "Audio", from: here, to: there) == 7)
        #expect(PlayerPolicy.carried(1, type: "Audio", from: here, to: there) == 8)
        #expect(PlayerPolicy.carried(3, type: "Subtitle", from: here, to: there) == 10)
        #expect(PlayerPolicy.carried(4, type: "Subtitle", from: here, to: there) == 9)
        #expect(PlayerPolicy.carried(nil, type: "Subtitle", from: here, to: there) == -1)
        #expect(PlayerPolicy.carried(nil, type: "Audio", from: here, to: there) == nil)
        #expect(PlayerPolicy.carried(1, type: "Audio", from: here, to: []) == nil)
    }

    @Test func onlyTheNearestSheetsAreKept() {
        #expect(PlayerPolicy.sheetsToDrop([0, 1, 2, 3, 9], near: 9, keep: 4) == [0])
        #expect(PlayerPolicy.sheetsToDrop([4, 5], near: 5, keep: 4).isEmpty)
        #expect(Set(PlayerPolicy.sheetsToDrop(Array(0...10), near: 5, keep: 4)).isDisjoint(with: [4, 5, 6]))
    }

    @Test func theNextEpisodeKeepsItsCopiesOnOtherServers() {
        func episode(_ id: String, _ server: String, season: Int, number: Int) -> ItemCopy {
            var item = BaseItem(id: id, name: id, serverID: server, type: "Episode")
            item.parentIndexNumber = season; item.indexNumber = number; item.seriesID = "show-\(server)"
            return ItemCopy(serverID: server, item: item)
        }
        let next = episode("a2", "a", season: 1, number: 2)
        let lists = ["b": [episode("b1", "b", season: 1, number: 1), episode("b2", "b", season: 1, number: 2)],
            "c": [episode("c2", "c", season: 2, number: 2)]]
        #expect(TouchPlayback.sameEpisode(next, in: lists).copies.map(\.item.id) == ["a2", "b2"])
    }

    @Test(arguments: ["Playlist", "BoxSet"]) func aPlaylistOrCollectionPlaysOnThroughItsEntries(type: String) async throws {
        let entries = [film("a", server: "s", played: true), film("b", server: "s"), film("c", server: "s")]
        let page = Data(#"{"Items":\#(String(decoding: try JSONEncoder().encode(entries), as: UTF8.self)),"TotalRecordCount":3}"#.utf8)
        let b = try encoded(entries[1])
        let transport = FakeTransport { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/Playlists/p/Items") || path == "/Items" { return (200, page) }
            if path.hasSuffix("/Items/b") { return (200, b) }
            return (404, Data())
        }
        let playlist = BaseItem(id: "p", name: "Mix", serverID: "s", type: ItemKind(rawValue: type))
        let playback = TouchPlayback()
        await playback.play(MergedItem(id: "p", copies: [ItemCopy(serverID: "s", item: playlist)]), explicit: nil, start: .resume(0),
            servers: [SignedInServer(id: "s", name: "Home", client: client(transport))], down: [], display: .init(supportsHDR: false, maxHeight: 1080))
        let player = try #require(playback.player)
        #expect(player.item.id == "b" && player.queue?.map(\.id) == ["c"])
        await playback.close()
    }

    /// "Can’t be played right now" sent people to try again.
    @Test func aPlaylistWithNothingInItSaysSo() async {
        let transport = FakeTransport { _ in (200, Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8)) }
        let playback = TouchPlayback()
        await playback.play(MergedItem(serverID: "s", item: BaseItem(id: "p", name: "Mix", serverID: "s", type: "Playlist")), explicit: nil,
            start: .resume(0), servers: [SignedInServer(id: "s", name: "Home", client: client(transport))], down: [],
            display: .init(supportsHDR: false, maxHeight: 1080))
        #expect(playback.player == nil && playback.problem == "There’s nothing in “Mix” to play.")
    }

    /// At the switch the next title was asked for, then how fast the line is, up to five seconds each time. Its card is up for
    /// seconds before that. Only the title on the card goes by what was asked for then.
    @Test func theNextTitleIsAskedForWhileItsCardIsUp() async throws {
        let entries = ["a", "b", "c"].map { film($0, server: "s") }
        let answers = Dictionary(uniqueKeysWithValues: try entries.map { ("/Items/\($0.id)", try encoded($0)) })
        let transport = FakeTransport { request in (200, answers[request.url?.path ?? ""] ?? Data("{}".utf8)) }
        func asked(_ id: String) -> Int { transport.requests.count { $0.url?.path == "/Items/\(id)" } }
        let playback = TouchPlayback()
        await playback.play(
            MergedItem(id: "a", copies: [ItemCopy(serverID: "s", item: entries[0])]), explicit: nil, start: .resume(0),
            servers: [SignedInServer(id: "s", name: "Home", client: client(transport))], down: [],
            display: DisplayCapabilities(supportsHDR: false, maxHeight: 1080))
        let first = try #require(playback.player)
        #expect(asked("a") == 1)
        first.session.onUpNext?(entries[1])
        await waitUntil { asked("b") == 1 }
        first.playEpisode?(entries[1], false, 0)
        await waitUntil { playback.player?.item.id == "b" }
        #expect(asked("b") == 1)

        let second = try #require(playback.player)
        second.session.onUpNext?(entries[2])
        second.playEpisode?(entries[0], false, 0)
        await waitUntil { playback.player?.item.id == "a" }
        #expect(asked("a") == 2, "picked by hand, not the one on the card")
        await playback.close()
    }

    /// The server was found at another address since Play: the next entry is asked for there. Of two picks the last one
    /// plays. Closed while the server is looked for, the player doesn't open again.
    @Test func theNextEntryIsAskedForWhereTheServerIsNow() async throws {
        let entries = [film("a", server: "s"), film("b", server: "s")]
        let a = try encoded(entries[0]), b = try encoded(entries[1])
        let transport = FakeTransport { request in (200, request.url?.path.hasSuffix("/Items/b") == true ? b : a) }
        let away = JellyfinClient(
            baseURL: URL(string: "https://away.example.com")!,
            identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "t", userID: "u", transport: transport)
        let playback = TouchPlayback()
        let display = DisplayCapabilities(supportsHDR: false, maxHeight: 1080)
        func open() async throws -> TouchPlayerModel {
            await playback.play(
                MergedItem(id: "a", copies: [ItemCopy(serverID: "s", item: entries[0])]), explicit: nil,
                start: .resume(0), servers: [SignedInServer(id: "s", name: "Home", client: client(transport))],
                down: [], display: display)
            return try #require(playback.player)
        }
        let first = try await open()
        var asked: [String?] = []
        playback.currentServers = {
            asked.append($0)
            return [SignedInServer(id: "s", name: "Home", client: away)]
        }
        first.playEpisode?(entries[1], false, 0)
        await waitUntil { playback.player?.item.id == "b" }
        #expect(playback.player?.artworkClient.baseURL == away.baseURL && asked == ["s"])
        #expect(await first.session.currentClient?(false)?.baseURL == away.baseURL && asked == ["s", nil])
        let next = try #require(playback.player)
        next.playEpisode?(entries[1], false, 0)
        next.playEpisode?(entries[0], false, 0)
        await waitUntil { playback.player?.item.id == "a" }

        let second = try await open()
        let (looking, found) = AsyncStream.makeStream(of: Void.self)
        playback.currentServers = { _ in
            for await _ in looking {}
            return [SignedInServer(id: "s", name: "Home", client: away)]
        }
        second.playEpisode?(entries[1], false, 0)
        for _ in 0..<20 { await Task.yield() }
        await playback.close()
        found.finish()
        for _ in 0..<50 { await Task.yield() }
        #expect(playback.player == nil && playback.phase == .idle)
    }

    /// Of two films tapped the last one plays, though the first one's server says only afterwards who it is. That one
    /// closed it and played instead, with nobody touching anything.
    @Test func theLastTapPlaysThoughTheFirstOnesServerAnswersLater() async throws {
        let films = [film("a", server: "s"), film("b", server: "s")]
        let (a, b) = (try encoded(films[0]), try encoded(films[1]))
        let transport = FakeTransport { request in (200, request.url?.path.hasSuffix("/Items/b") == true ? b : a) }
        let servers = [SignedInServer(id: "s", name: "Home", client: client(transport))]
        let playback = TouchPlayback()
        let (asleep, wakes) = AsyncStream.makeStream(of: Void.self)
        func tap(_ film: BaseItem, _ answers: @escaping @MainActor () async -> Void) {
            let title = MergedItem(id: film.id, copies: [ItemCopy(serverID: "s", item: film)])
            playback.open(title) {
                await answers()
                return servers
            } play: { servers, _ in
                await playback.play(
                    title, explicit: nil, start: .resume(0), servers: servers, down: [],
                    display: DisplayCapabilities(supportsHDR: false, maxHeight: 1080))
            }
        }
        tap(films[0]) { for await _ in asleep {} }
        #expect(playback.phase != .idle, "it opens at once, loading")
        tap(films[1]) {}
        await waitUntil { playback.player?.item.id == "b" }
        let playing = playback.player
        wakes.finish()
        for _ in 0..<50 { await Task.yield() }
        #expect(playback.player === playing && playing != nil)
        await playback.close()
    }

    /// "a" playing with "b" after it, whose server is looked for until `found` finishes.
    private func lookingForTheNext() async throws -> (TouchPlayback, TouchPlayerModel, found: AsyncStream<Void>.Continuation) {
        let entries = [film("a", server: "s"), film("b", server: "s")]
        let a = try encoded(entries[0]), b = try encoded(entries[1])
        let servers = [SignedInServer(id: "s", name: "Home", client: client(FakeTransport { request in
            (200, request.url?.path.hasSuffix("/Items/b") == true ? b : a)
        }))]
        let playback = TouchPlayback()
        await playback.play(
            MergedItem(id: "a", copies: [ItemCopy(serverID: "s", item: entries[0])]), explicit: nil, start: .resume(0),
            servers: servers, down: [], display: DisplayCapabilities(supportsHDR: false, maxHeight: 1080),
            queue: [ItemCopy(serverID: "s", item: entries[1])])
        let (looking, found) = AsyncStream.makeStream(of: Void.self)
        playback.currentServers = { _ in
            for await _ in looking {}
            return servers
        }
        return (playback, try #require(playback.player), found)
    }

    /// Play on the Up Next card in a title's last moment: the title ends, or its stream fails, while the next one is
    /// still looked for. The player closed at that, and with it the next one was called off.
    @Test func theNextTitlePlaysThoughThisOneEndsBeforeItIsFound() async throws {
        let (playback, first, found) = try await lookingForTheNext()
        first.freeze(time: 2_999, duration: 3_000, buffered: 3_000, chapters: [], playing: true, stops: false)
        first.session.tick(held: false, speed: 1)
        #expect(first.upNext?.id == "b" && first.countingDown)
        first.session.play()
        first.session.tick(held: false, speed: 1)
        #expect(first.upNext == nil && first.session.holdsAtEnd())
        first.streamFailed()
        #expect(!playback.gaveUp(try #require(first.error)) && playback.problem == nil)
        found.finish()
        await waitUntil { playback.player?.item.id == "b" }
        #expect(playback.player?.session.holdsAtEnd() == false)
        await playback.close()
    }

    /// A quality picked and a sleep timer set while the next title is looked for hold for it. A timer that ran out in
    /// that time goes along too, and pauses it as it opens.
    @Test(arguments: [false, true]) func theNextTitleTakesWhatWasSetWhileItWasLookedFor(ranOut: Bool) async throws {
        let (playback, first, found) = try await lookingForTheNext()
        let timer = SleepTimer(choice: .minutes(15), until: .now + 900)
        if ranOut { first.inherit(quality: nil, timer: timer) }
        first.playEpisode?(film("b", server: "s"), false, 0)
        if ranOut {
            first.session.checkSleep(now: .distantFuture)
            #expect(first.session.asleep && first.session.sleepTimer == nil)
        } else {
            first.inherit(quality: .limit(8_000_000), timer: timer)
        }
        found.finish()
        await waitUntil { playback.player?.session.sleepTimer != nil && playback.player !== first }
        #expect(playback.player?.item.id == "b" && playback.player?.session.sleepTimer == timer)
        #expect(playback.player?.manualQuality == (ranOut ? nil : .limit(8_000_000)))
        await playback.close()
    }

    /// An episode left at 25 minutes and started from the player goes on there, as on the Mac; one not begun starts at 0,
    /// and so does one whose Play from Beginning was picked.
    @Test func anEpisodeStartedFromThePlayerGoesOnWhereItStopped() async throws {
        let minutes = 60 * PlaybackClock.tick
        func episode(_ number: Int, left: Int64 = 0) -> BaseItem {
            var item = BaseItem(id: "e\(number)", name: "Episode \(number)", serverID: "s", type: "Episode")
            (item.seriesID, item.parentIndexNumber, item.indexNumber, item.runTimeTicks) = ("show", 1, number, 50 * minutes)
            item.mediaSources = [MediaSource(id: item.id, container: "mp4", supportsDirectPlay: true)]
            item.userData = UserData(playbackPositionTicks: left, played: false)
            return item
        }
        let season = [episode(1), episode(2, left: 25 * minutes), episode(3)]
        let answers = try season.map(encoded)
        let transport = FakeTransport { request in
            guard let number = Int(request.url?.path.split(separator: "/").last?.dropFirst() ?? "") else { return (404, Data()) }
            return (200, answers[number - 1])
        }
        let playback = TouchPlayback(), prefs = Preferences(defaults: testDefaults(suiteName: "player-resume-\(UUID())")!)
        await playback.play(MergedItem(id: "e1", copies: [ItemCopy(serverID: "s", item: season[0])]), explicit: nil, start: .resume(nil),
            servers: [SignedInServer(id: "s", name: "Home", client: client(transport))], down: [],
            display: DisplayCapabilities(supportsHDR: false, maxHeight: 1080), prefs: prefs)
        for (picked, fromStart, seconds) in [(season[1], false, 25.0 * 60 - 5), (season[2], false, 0), (season[1], true, 0)] {
            playback.player?.playEpisode?(picked, fromStart, 0)
            await waitUntil { playback.player?.item.id == picked.id }
            #expect(playback.player?.time == seconds)
        }
        await playback.close()
    }

    /// A downloaded episode is followed by the next one's download, and by what else its servers know of it: what isn't
    /// downloaded may be on another. On Wi-Fi that stops leading anywhere, neither the last episode's report nor a
    /// server that doesn't answer is waited out, and once none answered, none is asked again.
    @Test func theNextDownloadDoesNotWaitForItsServer() async throws {
        func episode(_ number: Int, server: String) -> BaseItem {
            var item = BaseItem(id: "\(server)\(number)", name: "Episode \(number)", serverID: server, type: "Episode")
            (item.seriesID, item.parentIndexNumber, item.indexNumber) = ("show-\(server)", 1, number)
            // The stream has the better picture, which Play picks when nothing else is asked for.
            let video = MediaStream(type: .video, index: 0, codec: "h264", width: server == "t" ? 3840 : 1920, height: server == "t" ? 2160 : 1080)
            item.mediaSources = [MediaSource(id: item.id, container: "mp4", supportsDirectPlay: true, mediaStreams: [video])]
            return item
        }
        let season = (1...4).map { episode($0, server: "s") }
        let transports = try ["s", "t"].map { server in
            let episodes = try (1...4).map { try encoded(episode($0, server: server)) }
            let list = Data(#"{"Items":["#.utf8) + Data(episodes.joined(separator: Data(",".utf8))) + Data(#"],"TotalRecordCount":4}"#.utf8)
            return FadingTransport(FakeTransport { request in
                let path = request.url?.path ?? ""
                if path == "/Shows/show-\(server)/Episodes" { return (200, list) }
                guard path.hasPrefix("/Items/\(server)"), let number = Int(path.dropFirst("/Items/\(server)".count)) else { return (204, Data()) }
                return (200, episodes[number - 1])
            })
        }
        let playback = TouchPlayback()
        playback.downloads = try downloaded(season)
        let here = PlayableCopy(serverID: "s", serverName: "Home", itemID: "s1", source: try #require(season[0].mediaSources?.first))
        await playback.play(
            MergedItem(id: "one", copies: [ItemCopy(serverID: "s", item: season[0]), ItemCopy(serverID: "t", item: episode(1, server: "t"))]),
            explicit: here, start: .resume(0),
            servers: [
                SignedInServer(id: "s", name: "Home", client: client(transports[0])),
                SignedInServer(id: "t", name: "B", client: client(transports[1])),
            ], down: [], display: DisplayCapabilities(supportsHDR: false, maxHeight: 2160))
        /// Opens the title playing, then picks the episode after it.
        func next(_ number: Int) async throws -> TouchPlayerModel {
            let player = try #require(playback.player)
            Task { await player.start() }
            await waitUntil { player.engine != nil }
            player.playEpisode?(season[number - 1], false, 0)
            await waitUntil { playback.player?.item.id == "s\(number)" }
            return try #require(playback.player)
        }

        let second = try await next(2)
        #expect(second.localManifest != nil && second.moveItem?.copies.map(\.serverID).sorted() == ["s", "t"])
        transports.forEach { $0.fade() }
        // Each wait is given up once its server has been asked, not three real seconds later. A third would never end.
        let silent = [(1, "/Shows/show-t/Episodes"), (0, "/Items/s3")]
        let waits = Mutex(0)
        playback.sleep = { _ in
            let wait = waits.withLock { count in defer { count += 1 }; return count }
            guard wait < silent.count else { return try await Task.sleep(for: .seconds(3_600)) }
            while !transports[silent[wait].0].asked(silent[wait].1) { try await Task.sleep(for: .milliseconds(1)) }
        }
        #expect(try await next(3).localManifest != nil)
        #expect(transports[1].asked("/Shows/show-t/Episodes") && transports[0].asked("/Items/s3"))
        #expect(try await next(4).localManifest != nil)
        #expect(!transports[0].asked("/Items/s4"))
    }

    /// Episodes 1, 2 and 4 are downloaded. The second leads to the third, which streams from the server. While the server
    /// doesn't answer it leads nowhere, never on to the fourth, and the downloads are the list, with no error.
    @Test(arguments: [true, false]) func noEpisodeIsSteppedOverAfterADownload(answers: Bool) async throws {
        let season = (1...4).map { number in
            var item = BaseItem(id: "e\(number)", name: "Episode \(number)", serverID: "s", type: "Episode")
            (item.seriesID, item.parentIndexNumber, item.indexNumber) = ("show", 1, number)
            item.mediaSources = [MediaSource(id: item.id, container: "mp4", supportsDirectPlay: true)]
            return item
        }
        let list = Data(#"{"Items":["#.utf8) + Data(try season.map(encoded).joined(separator: Data(",".utf8))) + Data(#"],"TotalRecordCount":4}"#.utf8)
        let transport = FakeTransport { request in
            guard request.url?.path == "/Shows/show/Episodes" else { return (204, Data()) }
            return answers ? (200, list) : (503, Data())
        }
        let downloads = try downloaded([season[0], season[1], season[3]])
        let model = TouchPlayerModel(
            copy: PlayableCopy(serverID: "s", serverName: "Home", itemID: "e2", source: try #require(season[1].mediaSources?.first)),
            item: season[1], client: client(transport), start: .resume(nil),
            prefs: Preferences(defaults: testDefaults(suiteName: "player-gap-\(UUID())")!),
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) }, makePlayer: { _ in AVPlayer() }, makeMPV: nil)
        model.localManifest = downloads.finished.first { $0.manifest.itemID == "e2" }?.manifest
        (model.localStore, model.localDownloads) = (downloads.store, downloads)
        await model.start()
        await waitUntil { transport.requests.contains { $0.url?.path == "/Shows/show/Episodes" } }
        if answers { await waitUntil { model.episodes.count == 4 } } else { for _ in 0..<50 { await Task.yield() } }
        #expect(model.nextEpisode?.id == (answers ? "e3" : nil))
        #expect(model.episodes.map(\.id) == (answers ? ["e1", "e2", "e3", "e4"] : ["e1", "e2", "e4"]))
        #expect(!model.episodesLoading && !model.episodesFailed)
        await model.stop()
    }

    /// Its server was down when the download was played, and has listed the show since: what follows streams from there.
    @Test func whatFollowsADownloadStreamsFromAServerThatIsBack() async throws {
        let season = (1...2).map { number in
            var item = BaseItem(id: "e\(number)", name: "Episode \(number)", serverID: "s", type: "Episode")
            (item.seriesID, item.parentIndexNumber, item.indexNumber) = ("show", 1, number)
            item.mediaSources = [MediaSource(id: item.id, container: "mp4", supportsDirectPlay: true)]
            return item
        }
        let list = Data(#"{"Items":["#.utf8) + Data(try season.map(encoded).joined(separator: Data(",".utf8))) + Data(#"],"TotalRecordCount":2}"#.utf8)
        let second = try encoded(season[1])
        let transport = FakeTransport { request in
            switch request.url?.path {
            case "/Shows/show/Episodes": (200, list)
            case "/Items/e2": (200, second)
            default: (204, Data())
            }
        }
        let playback = TouchPlayback()
        playback.downloads = try downloaded([season[0]])
        await playback.play(MergedItem(id: "e1", copies: [ItemCopy(serverID: "s", item: season[0])]), explicit: nil, start: .resume(nil),
            servers: [SignedInServer(id: "s", name: "Home", client: client(transport))], down: ["s"],
            display: DisplayCapabilities(supportsHDR: false, maxHeight: 1080), preferDownload: true)
        let first = try #require(playback.player)
        Task { await first.start() }
        await waitUntil { first.nextEpisode != nil }
        first.playEpisode?(try #require(first.nextEpisode), false, 0)
        await waitUntil { playback.player !== first && playback.phase != .preparing("Episode 2") }
        #expect(first.localManifest != nil && playback.player?.item.id == "e2" && playback.player?.localManifest == nil)
        #expect(playback.problem == nil)
        await playback.close()
    }

    /// A download closed by hand still waits for its last report: Home asks the server where things stand next.
    @Test func aDownloadClosedByHandWaitsForItsReport() async throws {
        let item = film("a", server: "s"), full = try encoded(item)
        let gate = GatedTransport(FakeTransport { $0.httpMethod == "GET" ? (200, full) : (204, Data()) })
        let playback = TouchPlayback()
        playback.downloads = try downloaded([item])
        await playback.play(
            MergedItem(id: "a", copies: [ItemCopy(serverID: "s", item: item)]), explicit: nil, start: .resume(0),
            servers: [SignedInServer(id: "s", name: "Home", client: client(gate))], down: [],
            display: DisplayCapabilities(supportsHDR: false, maxHeight: 1080))
        await playback.player?.start()
        gate.hold { $0.url?.path == "/Sessions/Playing/Stopped" }
        var closed = false
        let closing = Task { await playback.close(); closed = true }
        await gate.untilHeld()
        for _ in 0..<50 { await Task.yield() }
        #expect(!closed)
        gate.open()
        await closing.value
    }

    private func hdrFilm(_ id: String, server: String) -> BaseItem {
        var item = film(id, server: server)
        item.mediaSources = [MediaSource(id: id, container: "mkv", supportsDirectPlay: true,
            mediaStreams: [MediaStream(type: .video, index: 0, codec: "hevc", videoRangeType: "HDR10", width: 3_840, height: 2_160)])]
        return item
    }

    /// Only mpv opens a downloaded MKV, and HDR may look wrong there: asked once, and Play Anyway is kept for that title.
    @Test func aDownloadsHDRQuestionIsAskedOnce() async throws {
        let items = [hdrFilm("a", server: "s"), hdrFilm("b", server: "s")]
        let downloads = try downloaded(items)
        let prefs = Preferences(defaults: testDefaults(suiteName: "hdr-once-\(UUID())")!)
        func open(_ item: BaseItem) async throws -> TouchPlayerModel {
            let copy = PlayableCopy(serverID: "s", serverName: "Home", itemID: item.id, source: try #require(item.mediaSources?.first))
            let model = TouchPlayerModel(copy: copy, item: item, client: client(FakeTransport { _ in (204, Data()) }), start: .resume(nil),
                prefs: prefs, sleep: { _ in try await Task.sleep(for: .seconds(3600)) }, makePlayer: { _ in AVPlayer() },
                makeMPV: { _ in FakeEngine(answers: true) })
            (model.localManifest, model.localStore) = (downloads.local(copy), downloads.store)
            await model.start()
            return model
        }
        let declined = try await open(items[0])
        #expect(declined.question?.contains("Play Anyway?") == true && declined.engine == nil)
        declined.declineSDR()
        let accepted = try await open(items[0])
        #expect(accepted.question != nil)
        await accepted.acceptSDR()
        #expect(accepted.engineKind == .mpv && accepted.engine != nil)
        await accepted.stop()

        let again = try await open(items[0])
        #expect(again.question == nil && again.engine != nil)
        await again.stop()
        #expect(try await open(items[1]).question != nil)
    }

    /// With its server there, that film streams, in HDR. Away, or played from Downloads, it plays from its file.
    @Test func anHDRDownloadStreamsWhileItsServerAnswers() async throws {
        let item = hdrFilm("a", server: "s"), full = try encoded(item)
        let prefs = Preferences(defaults: testDefaults(suiteName: "hdr-streams-\(UUID())")!)
        let playback = TouchPlayback()
        playback.downloads = try downloaded([item])
        func playsFile(down: Set<String> = [], preferDownload: Bool = false) async throws -> Bool {
            await playback.play(
                MergedItem(id: "a", copies: [ItemCopy(serverID: "s", item: item)]), explicit: nil, start: .resume(0),
                servers: [SignedInServer(id: "s", name: "Home", client: client(FakeTransport { $0.httpMethod == "GET" ? (200, full) : (204, Data()) }))],
                down: down, display: DisplayCapabilities(supportsHDR: true, maxHeight: 2_160), prefs: prefs, preferDownload: preferDownload)
            return try #require(playback.player).localManifest != nil
        }
        #expect(try await !playsFile())
        #expect(try await playsFile(down: ["s"]))
        #expect(try await playsFile(preferDownload: true))
        await playback.close()
    }

    /// What is on this device plays from it, or says why it can't: another server's stream doesn't take its place unless
    /// the person picks it. A stream can still fall back on the download.
    @Test func aDownloadIsNotSwappedForAStream() async throws {
        let (here, there) = (film("a", server: "s"), film("b", server: "t"))
        let playback = TouchPlayback()
        playback.downloads = try downloaded([here])
        func play(explicit: PlayableCopy? = nil) async throws -> TouchPlayerModel {
            func server(_ id: String, _ item: BaseItem) throws -> SignedInServer {
                let full = try encoded(item)
                return SignedInServer(id: id, name: id, client: client(FakeTransport { $0.httpMethod == "GET" ? (200, full) : (204, Data()) }))
            }
            await playback.play(
                MergedItem(id: "a", copies: [ItemCopy(serverID: "s", item: here), ItemCopy(serverID: "t", item: there)]), explicit: explicit,
                start: .resume(0), servers: [try server("s", here), try server("t", there)], down: [],
                display: DisplayCapabilities(supportsHDR: true, maxHeight: 2_160))
            return try #require(playback.player)
        }
        let download = try await play()
        #expect(download.localManifest != nil && download.alternatives.isEmpty)
        download.streamFailed()
        #expect(download.error == "Couldn’t play the downloaded file.")

        let source = try #require(there.mediaSources?.first)
        let stream = try await play(explicit: PlayableCopy(serverID: "t", serverName: "t", itemID: "b", source: source))
        #expect(stream.localManifest == nil && Set(stream.alternatives.map(\.itemID)) == ["a"])
        await playback.close()
    }

    /// Try Again opens the title whose player gave up where it stopped, with the quality and the sleep timer it had. A
    /// title that never opened offers none: its own Play is there.
    @Test func tryAgainOpensTheTitleWhereItStopped() async throws {
        let item = film("a", server: "s"), full = try encoded(item)
        let transport = FakeTransport { $0.httpMethod == "GET" ? (200, full) : (500, Data()) }
        let servers = [SignedInServer(id: "s", name: "Home", client: client(transport))]
        let title = MergedItem(id: "a", copies: [ItemCopy(serverID: "s", item: item)])
        let playback = TouchPlayback()
        func play(on servers: [SignedInServer]) async {
            await playback.play(title, explicit: nil, start: .exact(1_200 * PlaybackClock.tick), servers: servers, down: [],
                display: DisplayCapabilities(supportsHDR: false, maxHeight: 1080))
        }
        await play(on: servers)
        let first = try #require(playback.player)
        first.inherit(quality: .limit(8_000_000), timer: SleepTimer(choice: .endOfTitle, until: nil))
        await first.start()
        let error = try #require(first.error)
        playback.gaveUp(error)
        await playback.close()
        #expect(playback.problem == error && playback.phase == .idle)

        let retry = try #require(playback.retry)
        playback.problem = nil
        retry()
        // The player opens at once, loading, as for any Play.
        #expect(playback.phase == .preparing("a") && playback.retry == nil)
        await waitUntil { playback.player != nil }
        let second = try #require(playback.player)
        #expect(second !== first && second.time == 1_200 && second.manualQuality == .limit(8_000_000))
        #expect(second.session.sleepTimer?.choice == .endOfTitle)

        await play(on: [])
        #expect(playback.problem != nil && playback.retry == nil)
    }

    /// Its server gave no answer: the alert says why, and Try Again asks the servers as they are by then.
    @Test func aPlayNoServerAnswersCanBeTriedAgain() async throws {
        let item = film("m", server: "a"), full = try encoded(item)
        let there = Mutex(false)
        let servers = [SignedInServer(id: "a", name: "A", client: client(FakeTransport { _ in
            guard there.withLock({ $0 }) else { throw JellyfinError.unreachable }
            return (200, full)
        }))]
        let playback = TouchPlayback()
        playback.whyItCantPlay = { _ in ("Can’t reach A.", true) }
        await playback.play(MergedItem(id: "m", copies: [ItemCopy(serverID: "a", item: BaseItem(id: "m", name: "m", serverID: "a", type: "Movie"))]),
            explicit: nil, start: .resume(nil), servers: servers, down: ["a"], display: DisplayCapabilities(supportsHDR: false, maxHeight: 1080))
        #expect(playback.problem?.hasSuffix("Can’t reach A.") == true)
        let retry = try #require(playback.retry)
        there.withLock { $0 = true }
        playback.problem = nil
        retry()
        await waitUntil { playback.player != nil }
        #expect(playback.player != nil && playback.problem == nil)
        await playback.close()
    }

    /// Try Again opens the player at once, loading, while the title's server is looked for: that can take a while. A film
    /// started meanwhile plays on, and a player closed meanwhile stays closed.
    @Test(arguments: [false, true]) func whatIsPressedAfterTryAgainWins(closes: Bool) async throws {
        let lost = try encoded(film("lost", server: "s")), other = try encoded(film("other", server: "s"))
        let servers = [SignedInServer(id: "s", name: "Home", client: client(FakeTransport { request in
            (200, request.url?.path.hasSuffix("/Items/other") == true ? other : lost)
        }))]
        let playback = TouchPlayback()
        playback.whyItCantPlay = { _ in ("Can’t reach Home.", true) }
        func play(_ id: String, down: Set<String> = []) async {
            await playback.play(MergedItem(id: id, copies: [ItemCopy(serverID: "s", item: BaseItem(id: id, name: id, serverID: "s", type: "Movie"))]),
                explicit: nil, start: .resume(nil), servers: servers, down: down, display: DisplayCapabilities(supportsHDR: false, maxHeight: 1080))
        }
        await play("lost", down: ["s"])
        let retry = try #require(playback.retry)
        let (looking, found) = AsyncStream.makeStream(of: Void.self)
        var looked = false
        playback.currentServers = { _ in
            for await _ in looking {}
            looked = true
            return servers
        }
        playback.problem = nil
        retry()
        #expect(playback.phase == .preparing("lost"))
        if closes { await playback.close() } else { await play("other") }
        found.finish()
        await waitUntil { looked }
        for _ in 0..<50 { await Task.yield() }
        #expect(playback.player?.item.id == (closes ? nil : "other"))
        #expect(playback.preparing == nil && playback.problem == nil)
        await playback.close()
    }

    /// What another device sends is looked for first, for seconds while a server sleeps. A film started here meanwhile plays
    /// on and a player closed stays closed, with no alert about the other either when it isn't found.
    @Test(arguments: [false, true], [200, 500]) func whatIsStartedHereAfterASentPlayWins(closes: Bool, answer: Int) async {
        let sent = SentPlay(answer: answer), playback = TouchPlayback()
        await sent.play("before", in: playback)
        let arriving = await sent.arrive(in: playback)
        if closes { await playback.close() } else { await sent.play("here", in: playback) }
        let here = playback.player
        #expect(here?.item.id == (closes ? nil : "here"))
        sent.gate.open()
        await arriving.value
        #expect(playback.player === here && playback.preparing == nil && playback.problem == nil)
        await playback.close()
    }

    /// What plays neither ends nor goes on to its next episode by itself before the sent title is there: either would have
    /// called it off. When it isn't found the player goes on as it was.
    @Test(arguments: [200, 500]) func whatPlaysWaitsForWhatWasSent(answer: Int) async throws {
        let sent = SentPlay(answer: answer), older = SentPlay(answer: answer), playback = TouchPlayback()
        await sent.play("before", in: playback)
        let before = try #require(playback.player)
        // One that a newer one replaced leaves what plays to that one.
        let replaced = await older.arrive(in: playback)
        replaced.cancel()
        let arriving = await sent.arrive(in: playback)
        older.gate.open()
        await replaced.value
        #expect(before.session.findsNext && before.session.holdsAtEnd() && !playback.gaveUp("Couldn’t play."))
        sent.gate.open()
        await arriving.value
        #expect(playback.player?.item.id == (answer == 200 ? "sent" : "before") && playback.player?.session.findsNext == false)
        #expect((playback.problem == nil) == (answer == 200))
        await playback.close()
    }

    /// The next episode was being looked for as it came: that one opens, and makes way for what was sent after it.
    @Test func aSentPlayComesAfterWhatWasBeingLookedFor() async throws {
        let sent = SentPlay(answer: 200), playback = TouchPlayback()
        await sent.play("before", in: playback)
        let before = try #require(playback.player), (looking, found) = AsyncStream.makeStream(of: Void.self)
        playback.currentServers = { _ in
            for await _ in looking {}
            return sent.servers
        }
        before.playEpisode?(film("next", server: "s"), false, 0)
        let arriving = await sent.arrive(in: playback)
        found.finish()
        await waitUntil { playback.player?.item.id == "next" }
        #expect(playback.player?.item.id == "next")
        sent.gate.open()
        await arriving.value
        #expect(playback.player?.item.id == "sent")
        await playback.close()
    }

    /// A device signed in to one server, which holds back what it says of the title another device sent.
    @MainActor private struct SentPlay {
        let gate: GatedTransport
        let servers: [SignedInServer]
        private let display = DisplayCapabilities(supportsHDR: false, maxHeight: 1080)

        /// `answer`: the status that title is answered with.
        init(answer: Int) {
            gate = GatedTransport(FakeTransport { request in
                let id = request.url?.lastPathComponent ?? ""
                var item = BaseItem(id: id, name: id, serverID: "s", type: .movie)
                item.mediaSources = [MediaSource(id: id, container: "mp4", supportsDirectPlay: true)]
                return (id == "sent" ? answer : 200, try JSONEncoder().encode(item))
            })
            servers = [SignedInServer(id: "s", name: "Bristol", client: JellyfinClient(baseURL: URL(string: "https://bristol.example.com")!,
                identity: ClientIdentity(deviceID: "pad", deviceName: "iPad"), token: "T", userID: "alex", transport: gate))]
        }
        func play(_ id: String, in playback: TouchPlayback) async {
            await playback.play(MergedItem(serverID: "s", item: BaseItem(id: id, name: id, serverID: "s", type: .movie)), explicit: nil,
                start: .resume(nil), servers: servers, down: [], display: display)
        }
        /// Returns once its title is asked for.
        func arrive(in playback: TouchPlayback) async -> Task<Void, Never> {
            gate.hold { $0.url?.lastPathComponent == "sent" }
            let arriving = Task { await playback.receive(RemotePlay(itemIDs: ["sent"]), from: "s", servers: servers, display: display) }
            await gate.untilHeld()
            return arriving
        }
    }

    @Test func aFallbackNeverOffersACopyAlreadyTried() async throws {
        let a = try encoded(film("m", server: "a")), b = try encoded(film("m", server: "b"))
        let servers = [SignedInServer(id: "a", name: "A", client: client(FakeTransport { _ in (200, a) })),
            SignedInServer(id: "b", name: "B", client: client(FakeTransport { _ in (200, b) }))]
        let merged = MergedItem(id: "m", copies: [ItemCopy(serverID: "a", item: film("m", server: "a")), ItemCopy(serverID: "b", item: film("m", server: "b"))])
        let onA = PlayableCopy(serverID: "a", serverName: "A", itemID: "m", source: MediaSource(id: "m", container: "mp4", supportsDirectPlay: true))
        let onB = PlayableCopy(serverID: "b", serverName: "B", itemID: "m", source: MediaSource(id: "m", container: "mp4", supportsDirectPlay: true))
        let playback = TouchPlayback()
        let display = DisplayCapabilities(supportsHDR: false, maxHeight: 1080)
        await playback.play(merged, explicit: onA, start: .resume(0), servers: servers, down: [], display: display)
        #expect(playback.player?.alternatives.map(\.serverID) == ["b"])
        await playback.play(merged, explicit: onA, start: .resume(0), servers: servers, down: [], display: display, tried: [onB.id])
        #expect(playback.player?.alternatives.isEmpty == true)
        // A server that's down is no fallback either.
        await playback.play(merged, explicit: onA, start: .resume(0), servers: servers, down: ["b"], display: display)
        #expect(playback.player?.alternatives.isEmpty == true)
        await playback.close()
    }

    /// The next copy to play is one whose server answers, not the first in line. Nobody pressed Play for it, so what the
    /// person set holds: a pause, the quality and the sleep timer.
    @Test func aTitleGoesOnFromAServerThatAnswers() async throws {
        let away = Mutex<Set<String>>([])
        let servers = try ["a", "b", "c"].map { id in
            let full = try encoded(film("m", server: id))
            let info = try JSONEncoder().encode(PublicSystemInfo(id: id, serverName: id, version: "10.11.0"))
            return SignedInServer(id: id, name: id, client: client(FakeTransport { request in
                if away.withLock({ $0.contains(id) }) { throw JellyfinError.unreachable }
                return (200, request.url?.path == "/System/Info/Public" ? info : full)
            }))
        }
        let copies = ["a", "b", "c"].map { ItemCopy(serverID: $0, item: film("m", server: $0)) }
        let playback = TouchPlayback()
        await playback.play(MergedItem(id: "m", copies: copies), explicit: nil, start: .exact(700 * PlaybackClock.tick), servers: servers, down: [],
            display: DisplayCapabilities(supportsHDR: false, maxHeight: 1080))
        let first = try #require(playback.player)
        #expect(first.copy.serverID == "a" && first.alternatives.map(\.serverID) == ["b", "c"])
        away.withLock { $0 = ["a", "b", "c"] }
        #expect(await first.session.otherPlays?() == false)
        away.withLock { $0 = ["a", "b"] }
        #expect(await first.session.otherPlays?() == true)

        first.inherit(quality: .limit(8_000_000), timer: SleepTimer(choice: .endOfTitle, until: nil))
        await first.start()
        // Paused, and its stream failing again, while the other copy is looked for.
        first.inherit(quality: .limit(8_000_000), timer: nil, plays: false)
        first.streamFailed()
        #expect(!playback.gaveUp(try #require(first.error)))
        await waitUntil { playback.player != nil && playback.player !== first }
        let second = try #require(playback.player)
        #expect(second.copy.serverID == "c" && second.time == 700 && second.manualQuality == .limit(8_000_000))
        #expect(second.session.sleepTimer?.choice == .endOfTitle && !second.playsOn)
        await playback.close()
    }

    @Test func aCopyThatWontOpenHandsOverToAnotherServerOnce() async {
        let transport = FakeTransport { _ in (500, Data()) }
        let source = MediaSource(id: "m", container: "mp4", supportsDirectPlay: true, mediaStreams: [
            MediaStream(type: "Audio", index: 1, language: "eng"), MediaStream(type: "Subtitle", index: 2, language: "spa")])
        let copy = PlayableCopy(serverID: "a", serverName: "A", itemID: "m", source: source)
        let other = PlayableCopy(serverID: "b", serverName: "B", itemID: "m", source: MediaSource(id: "m", container: "mp4", mediaStreams: [
            MediaStream(type: "Subtitle", index: 5, language: "spa"), MediaStream(type: "Audio", index: 6, language: "eng")]))
        let prefs = Preferences(defaults: testDefaults(suiteName: "failover-\(UUID())")!)
        func model() -> TouchPlayerModel {
            TouchPlayerModel(copy: copy, item: film("m", server: "a"), client: client(transport), start: .resume(nil), prefs: prefs,
                sleep: { _ in try await Task.sleep(for: .seconds(3_600)) }, makePlayer: { _ in AVPlayer() })
        }
        let first = model()
        first.alternatives = [PlayableCopy(serverID: "a", serverName: "A", itemID: "m2", source: source), other]
        first.requestedTracks = (1, 2)
        var handed: [(PlayableCopy, Int?, Int?)] = []
        first.fallback = { copy, _, _, tracks in handed.append((copy, tracks.audio, tracks.subtitle)) }
        await first.start()
        #expect(handed.count == 1 && handed.first?.0 == other && handed.first?.1 == 6 && handed.first?.2 == 5 && first.error == nil)
        first.streamFailed()
        #expect(handed.count == 1)
        await first.stop()
        // Nothing left to try: the error shows.
        let last = model()
        last.fallback = { _, _, _, _ in Issue.record("no copy left to fall back to") }
        await last.start()
        #expect(last.error != nil)
        await last.stop()
    }

    /// A search can take a minute: another language's doesn't wait for it, and what it finds late stays out.
    @Test func anotherLanguageDoesNotWaitForTheLastSearch() async throws {
        func found(_ id: String) throws -> [RemoteSubtitle] { try JSONDecoder().decode([RemoteSubtitle].self, from: Data(#"[{"Id":"\#(id)"}]"#.utf8)) }
        let (late, new) = (try found("late"), try found("new"))
        let search = SubtitleSearch(language: "eng")
        let (held, go) = AsyncStream<Void>.makeStream()
        let old = Task { await search.search { _ in for await _ in held {}; return late } }
        await waitUntil { search.working }
        search.language = "fre"
        #expect(!search.working)
        await search.search { _ in new }
        go.finish()
        await old.value
        #expect(search.results.map(\.id) == ["new"] && !search.working)
    }

    @Test func subtitleSearchSharesResultsErrorsAndTheDownloadedTitleRule() async throws {
        let subtitle = try JSONDecoder().decode(
            RemoteSubtitle.self, from: Data(#"{"Id":"x","Name":"English","ProviderName":"Provider","Format":"srt","IsHashMatch":true}"#.utf8))
        let search = SubtitleSearch(language: nil)
        #expect(search.language == "eng")
        await search.search { language in
            #expect(language == "eng")
            return [subtitle]
        }
        #expect(search.results.map(\.id) == ["x"])
        #expect(SubtitleSearch.facts(subtitle).text == "Provider, SRT, Exact match")

        search.language = "fre"
        #expect(search.results.isEmpty)
        await search.search { _ in [] }
        #expect(search.message == "No subtitles found.")
        await search.search { _ in throw JellyfinError.decoding }
        #expect(search.error == "Couldn’t search for subtitles. Check the server’s subtitle providers and try again.")
        #expect(search.message == nil)

        let failed = await search.download(subtitle) { _ in throw JellyfinError.decoding }
        #expect(!failed && search.error == "Couldn’t download these subtitles. Try again.")
        // The server took the request, so it isn't asked to do it over.
        let late = await search.download(subtitle) { _ in throw SubtitleSearch.NotAddedYet() }
        #expect(!late && search.error == "The server hasn’t added these subtitles yet. Open this title again later, or try another result.")
        let saved = await search.download(subtitle) { #expect($0.id == "x") }
        #expect(saved && search.error == nil)
    }

    /// The new file is found when the server has it, by what it is and not by a number the old one had, and the tracks
    /// picked before are found again where they moved.
    @Test func subtitleDownloadReturnsTheNewTrackOnThePlayingSource() async throws {
        let (server, copy) = Fixture.subtitleServer()
        let result = try JSONDecoder().decode(RemoteSubtitle.self, from: Data(#"{"Id":"sub"}"#.utf8))
        let before = copy.source.mediaStreams
        let added = try await SubtitleSearch.addedTrack(
            result, client: client(server), copy: copy, streams: before, sleep: { _ in }, while: { true })
        #expect(added.index == 0 && added.streams.map(\.language) == ["eng", "fre", nil, "eng", "eng"])
        #expect([nil, 0, 2, 3].map { SubtitleSearch.moved($0, from: before, by: added) } == [nil, 1, 3, 4])
    }

    @Test func aSubtitleDownloadThatAddsNoTrackIsNotASuccess() async throws {
        let item = film("m", server: "a")
        let full = try encoded(item)
        let transport = FakeTransport { request in request.httpMethod == "POST" ? (204, Data()) : (200, full) }
        let copy = PlayableCopy(serverID: "a", serverName: "A", itemID: "m", source: MediaSource(id: "m", container: "mp4", supportsDirectPlay: true))
        let model = TouchPlayerModel(copy: copy, item: item, client: client(transport), start: .resume(nil),
            prefs: Preferences(defaults: testDefaults(suiteName: "subs-\(UUID())")!), sleep: { _ in }, makePlayer: { _ in AVPlayer() })
        let subtitle = try JSONDecoder().decode(RemoteSubtitle.self, from: Data(#"{"Id":"x"}"#.utf8))
        await #expect(throws: SubtitleSearch.NotAddedYet.self) { try await model.downloadSubtitle(subtitle) }
        #expect(model.subtitleIndex == nil)
    }
}

/// A server that answers until `fade`: from then on a request waits until it is called off.
private final class FadingTransport: HTTPTransport {
    private let inner: FakeTransport
    private let faded = Mutex(false)
    private let unanswered = Mutex<[String]>([])

    init(_ inner: FakeTransport) { self.inner = inner }

    func fade() { faded.withLock { $0 = true } }
    /// Whether `path` was asked for since.
    func asked(_ path: String) -> Bool { unanswered.withLock { $0.contains(path) } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if faded.withLock({ $0 }) {
            unanswered.withLock { $0.append(request.url?.path ?? "") }
            try await Task.sleep(for: .seconds(3_600))
        }
        return try await inner.send(request)
    }
}
