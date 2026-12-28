import AVFoundation
import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit
@testable import KinofinModels

/// What an open page reads of its film before Play (`FilmIndex`).
@MainActor @Suite(.serialized) struct FilmIndexTests {
    private let prefs = Preferences(defaults: testDefaults(suiteName: "film-index-\(UUID())")!)

    private func film(_ container: String = "mov,mp4,m4a,3gp,3g2,mj2", video: String = "h264", tag: String? = nil)
        -> PlayableCopy
    {
        var source = MediaSource(id: "file", container: container, supportsDirectPlay: true)
        source.bitrate = 8_000_000
        var stream = MediaStream(type: .video, index: 0, codec: video)
        stream.codecTag = tag
        source.mediaStreams = [stream]
        return PlayableCopy(serverID: "s", serverName: "Bristol", itemID: "film", source: source)
    }

    /// Part way through, so that its page doesn't wait.
    private var started: MergedItem {
        var item = BaseItem(id: "film", name: "Film", serverID: "s", type: .movie)
        item.userData = UserData()
        item.userData?.playbackPositionTicks = 60 * PlaybackClock.tick
        return MergedItem(serverID: "s", item: item)
    }

    private func client(_ address: String = "https://server.invalid/films", token: String? = "t") -> JellyfinClient {
        JellyfinClient(
            baseURL: URL(string: address)!, identity: ClientIdentity(deviceID: "d", deviceName: "Device"), token: token,
            userID: "u", transport: FakeTransport { _ in (204, Data()) })
    }

    /// The page works it out alone, and the player is told by the server: they have to come to the same address.
    @Test func thePlayerAsksForTheAddressThePageRead() throws {
        let film = film()
        let client = client()
        let answer = PlaybackInfo(mediaSources: [film.source], playSessionID: "play")
        let plays = try #require(
            PlayerPolicy.stream(
                answer, copy: film, baseURL: client.baseURL, token: "t", engine: .avPlayer, audio: nil,
                original: false))
        #expect(FilmIndex.address(of: film, on: client, prefs: prefs) == plays.1.url)
    }

    @Test func onlyAFilmApplesPlayerPlaysAsItIs() {
        #expect(FilmIndex.address(of: film("mkv"), on: client(), prefs: prefs) == nil)
        #expect(FilmIndex.address(of: film(video: "hevc", tag: "hev1"), on: client(), prefs: prefs) == nil)
        #expect(FilmIndex.address(of: film(video: "hevc", tag: "hvc1"), on: client(), prefs: prefs) != nil)
        #expect(FilmIndex.address(of: film(), on: client(token: nil), prefs: prefs) == nil)
        #expect(FilmIndex.address(of: film(), on: client(), prefs: prefs) != nil)
        prefs.defaults.set(true, forKey: Preferences.Key.nightAudio.rawValue)
        #expect(FilmIndex.address(of: film(), on: client(), prefs: prefs) == nil)
    }

    /// A server that takes the call and says nothing, so that the index stays on its way.
    private func silentServer() throws -> (address: String, socket: Int32) {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        var here = sockaddr_in()
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        (here.sin_family, here.sin_addr.s_addr) = (sa_family_t(AF_INET), inet_addr("127.0.0.1"))
        try withUnsafeMutablePointer(to: &here) {
            try $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                try #require(
                    bind(listener, $0, size) == 0 && listen(listener, 8) == 0 && getsockname(listener, $0, &size) == 0)
            }
        }
        return ("http://127.0.0.1:\(UInt16(bigEndian: here.sin_port))", listener)
    }

    private func assetOfAPlayer(for url: URL) -> AVAsset? { AVPlayer.opening(url).currentItem?.asset }

    @Test func theFirstPlayerTakesItAndTheNextReadsAnew() async throws {
        let server = try silentServer()
        let client = client(server.address)
        defer { close(server.socket) }
        let url = try #require(FilmIndex.address(of: film(), on: client, prefs: prefs))
        let page = Task { await FilmIndex.hold(film(), of: started, from: client, prefs: prefs, isFree: { true }) }
        while FilmIndex.held.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        let held = try #require(FilmIndex.held.first { $0.url == url })
        #expect(assetOfAPlayer(for: URL(string: "http://127.0.0.1/other")!) !== held)
        #expect(assetOfAPlayer(for: url) === held)
        #expect(assetOfAPlayer(for: url) !== held && FilmIndex.held.isEmpty)
        held.cancelLoading()
        page.cancel()
        await page.value
    }

    /// Its page stands on below the player, and kept a two-hour film's index, 35 MB, after the player had closed.
    @Test func aClosedPlayerLeavesNothing() async throws {
        let film = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).mp4")
        try Fixture.data("subtitles.mp4").write(to: film)
        defer { try? FileManager.default.removeItem(at: film) }
        let page = Task { await FilmIndex.hold(film) }
        while FilmIndex.held.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        // To its end, and then a player that is gone at once.
        _ = try await FilmIndex.held.first?.load(.tracks)
        weak let index = FilmIndex.film(at: film)
        for _ in 0..<400 where index != nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(index == nil)
        page.cancel()
        await page.value
    }

    /// Home's first card was read anew each time somebody came back from a title's page. That page's film and Home's stay,
    /// and none before them.
    @Test func whatWasReadIsThereWhenItsPageComesBack() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let films = ["home", "one", "two"].map { folder.appending(path: "\($0).mp4") }
        for film in films { try Fixture.data("subtitles.mp4").write(to: film) }
        await FilmIndex.hold(films[0])
        let home = try #require(FilmIndex.held.first)
        for film in films.dropFirst() {
            await FilmIndex.hold(film)
            #expect(FilmIndex.held.map(\.url) == [films[0], film])
            await FilmIndex.hold(films[0])
            #expect(FilmIndex.held.map(\.url) == [film, films[0]] && FilmIndex.held.last === home)
        }
        FilmIndex.shrink()
        #expect(FilmIndex.held.map(\.url) == [films[0]])
        #expect(assetOfAPlayer(for: films[0]) === home && FilmIndex.held.isEmpty)
    }

    @Test func aFilmNotReadToItsEndGoesWithThePage() async throws {
        let server = try silentServer()
        let client = client(server.address)
        defer { close(server.socket) }
        let page = Task { await FilmIndex.hold(film(), of: started, from: client, prefs: prefs, isFree: { true }) }
        while FilmIndex.held.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        page.cancel()
        await page.value
        #expect(FilmIndex.held.isEmpty)
    }

    /// On another network a plain address may be another machine's. The film's own carries the sign-in, so it waits for the
    /// server's word as every request does.
    @Test func aMachineThatMayNotBeTheServerIsAskedForNoFilm() async throws {
        let server = try silentServer()
        defer { close(server.socket) }
        let unsure = JellyfinClient(
            baseURL: URL(string: server.address)!, identity: client().identity, token: "t", userID: "u",
            transport: FakeTransport { _ in (204, Data()) }, isThere: { false })
        let page = Task { await FilmIndex.hold(film(), of: started, from: unsure, prefs: prefs, isFree: { true }) }
        #expect(await page.value(within: .seconds(5)) != nil && FilmIndex.held.isEmpty, "it was read from there")
    }

    /// The page below the player finds the next episode as one ends, and that one plays by then.
    @Test func aFilmThatPlaysIsNotReadAgain() async throws {
        let client = client("http://127.0.0.1:9")
        let player = AVPlayer.opening(try #require(FilmIndex.address(of: film(), on: client, prefs: prefs)))
        await FilmIndex.hold(film(), of: started, from: client, prefs: prefs) {
            Issue.record("Went on to read it")
            return false
        }
        withExtendedLifetime(player) {}
    }

    @Test func nothingIsReadWhereBytesCost() async {
        await FilmIndex.hold(film(), of: started, from: client(), prefs: prefs, isFree: { false })
        #expect(FilmIndex.held.isEmpty)
    }
}
