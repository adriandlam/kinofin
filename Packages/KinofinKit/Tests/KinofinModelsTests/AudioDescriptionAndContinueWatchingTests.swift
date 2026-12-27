import Foundation
import KinofinKit
@testable import KinofinModels
import KinofinTestSupport
import Testing

@Suite struct AudioDescriptionTests {
    @Test(arguments: ["Audio Description", "English (described)", "Descriptive Audio", "ENG – aD"])
    func matchesWholeWordsInEitherTitle(_ title: String) {
        var stream = MediaStream(type: "Audio", index: 1, displayTitle: title)
        #expect(AudioDescription.matches(stream))
        stream.displayTitle = "English"
        stream.title = title
        #expect(AudioDescription.matches(stream))
    }

    @Test(arguments: ["Canadian", "ADPCM", "Sad", "Undescribed", "Nondescriptive", "Audio Descriptions"])
    func ignoresPartialMatches(_ title: String) {
        #expect(!AudioDescription.matches(MediaStream(type: "Audio", index: 1, displayTitle: title)))
    }

    @Test func preferenceFollowsTheSystemUntilAnOverrideIsSaved() {
        let suite = "audio-description-\(UUID())"
        let defaults = testDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = Preferences(defaults: defaults)
        #expect(prefs.preferAudioDescription == Preferences.systemAudioDescription)
        defaults.set(false, forKey: Preferences.Key.preferAudioDescription.rawValue)
        #expect(!prefs.preferAudioDescription)
        defaults.set(true, forKey: Preferences.Key.preferAudioDescription.rawValue)
        #expect(prefs.preferAudioDescription)
    }

    @Test func prioritizesLanguageAndUsesTheOtherKindWhenNeeded() {
        let englishAD = MediaStream(type: "Audio", index: 1, codec: "aac", language: "eng", displayTitle: "AD", isDefault: true)
        let english = MediaStream(type: "Audio", index: 2, codec: "dts", language: "eng", displayTitle: "English")
        let frenchAD = MediaStream(type: "Audio", index: 3, codec: "aac", language: "fre", displayTitle: "Audio Description")
        let french = MediaStream(type: "Audio", index: 4, codec: "aac", language: "fre", displayTitle: "French")
        let audio = [englishAD, english, frenchAD, french]

        #expect(AudioDescription.preferredIndex(audio, language: "fre", enabled: true) == 3)
        #expect(AudioDescription.preferredIndex(audio, language: "fre", enabled: false) == 4)
        #expect(AudioDescription.preferredIndex(audio, language: "eng", enabled: false) == 2)
        #expect(AudioDescription.preferredIndex(audio, language: nil, enabled: false) == 2)
        #expect(AudioDescription.preferredIndex([englishAD, french], language: "fre", enabled: true) == 4)
        #expect(AudioDescription.preferredIndex([englishAD, french], language: "eng", enabled: false) == 1)
        #expect(AudioDescription.preferredIndex([], language: "eng", enabled: true) == nil)
    }
}

@Suite struct ContinueWatchingMenuTests {
    @Test func theActionTargetsTheCopyThatSuppliedTheResumePoint() {
        let old = copy(type: "Movie", server: "old", ticks: 100, lastPlayed: 10)
        let recent = copy(type: "Movie", server: "recent", ticks: 20, lastPlayed: 20)
        let finished = copy(type: "Movie", server: "finished", ticks: 0, lastPlayed: 30)
        #expect(TouchItemMenu.resumeCopy(for: MergedItem(id: "movie", copies: [old, recent, finished])) == recent)
    }

    @Test func unstartedNextUpDoesNotOfferRemovalButAnInProgressEpisodeDoes() {
        let next = copy(type: "Episode", server: "server", ticks: 0)
        let resumed = copy(type: "Episode", server: "server", ticks: 100)
        let series = copy(type: "Series", server: "server", ticks: 100)
        #expect(TouchItemMenu.resumeCopy(for: MergedItem(id: "next", copies: [next])) == nil)
        #expect(TouchItemMenu.resumeCopy(for: MergedItem(id: "episode", copies: [resumed])) == resumed)
        #expect(TouchItemMenu.resumeCopy(for: MergedItem(id: "show", copies: [series])) == nil)
    }

    private func copy(type: String, server: String, ticks: Int64, lastPlayed: TimeInterval = 0) -> ItemCopy {
        var item = BaseItem(id: "test", name: "Test", serverID: server, type: ItemKind(rawValue: type))
        item.userData = UserData(playbackPositionTicks: ticks, lastPlayedDate: Date(timeIntervalSince1970: lastPlayed))
        return ItemCopy(serverID: server, item: item)
    }
}

@MainActor @Suite struct ContinueWatchingWriteTests {
    /// 204 takes it, 400 refuses it, 503 is a server that's away and 403 one that lets the account have nothing now: the
    /// change waits for those two and nobody is told off.
    @Test(arguments: [204, 400, 403, 503])
    func removesImmediatelyAndRestoresOnlyOnRefusal(_ status: Int) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = HomeCache(file: folder.appending(path: "home.json"))
        var episode = BaseItem(id: "episode", name: "Episode", serverID: "server", type: "Episode")
        episode.userData = UserData(playbackPositionTicks: 100, played: false, isFavorite: true)
        episode.userData?.lastPlayedDate = Date(timeIntervalSince1970: 100)
        var other = episode
        other.userData?.lastPlayedDate = Date(timeIntervalSince1970: 50)
        let item = MergedItem(id: "episode", copies: [
            ItemCopy(serverID: "server", item: episode), ItemCopy(serverID: "other", item: other),
        ])
        cache.save(HomeSnapshot(hero: [], continueWatching: [item], nextUp: [], recentMovies: [], recentShows: [], savedAt: .now))

        let transport = ResumeWriteTransport()
        let client = JellyfinClient(baseURL: URL(string: "https://example.com")!,
            identity: ClientIdentity(deviceID: "phone", deviceName: "iPhone"), userID: "alex", transport: transport)
        let server = SignedInServer(id: "server", name: "Server", client: client)
        let servers = [server, SignedInServer(id: "other", name: "Other Server", client: client)]
        let now = Date(timeIntervalSince1970: 1000)
        let home = HomeModel(cache: cache, now: { now })
        await home.replaceServers(servers)
        let queue = home.titles.queue(server)
        await queue.wait(.progress(ticks: 100, at: now, finished: false), itemID: episode.id, serverID: server.id)
        let write = Task { await home.removeFromContinueWatching(item) }
        let request = await transport.request()
        await queue.flush(server: server.id) { change in
            Issue.record("Sent \(change) while clearing its resume position")
            throw JellyfinError.unreachable
        }
        #expect(home.projectContinueWatching(item) == nil)
        #expect(home.projectedSnapshot?.continueWatching.isEmpty == true)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path() == "/UserItems/episode/UserData")
        #expect(URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?.queryItems == [URLQueryItem(name: "userId", value: "alex")])
        let body = try JSONSerialization.jsonObject(with: #require(request.httpBody)) as? [String: Int64]
        #expect(body == ["PlaybackPositionTicks": 0])
        await transport.finish(status)
        await write.value

        let succeeded = status != 400
        #expect(home.projectedSnapshot?.continueWatching.isEmpty == succeeded)
        #expect((home.watchedIssue != nil) == !succeeded)
        let pending = await queue.pending
        switch status {
        case 204: #expect(pending.isEmpty)
        case 403, 503: #expect(pending == [StateChange(kind: .cleared(at: now), itemID: episode.id, serverID: server.id)])
        default: #expect(pending == [StateChange(kind: .progress(ticks: 100, at: now, finished: false), itemID: episode.id, serverID: server.id)])
        }
        if !succeeded {
            #expect(home.watchedIssueTitle == "Couldn’t Remove from Continue Watching")
            #expect(home.watchedIssue == "Server didn’t save the change.")
        }
        let projected = home.projectWatched(item)
        #expect(projected.representative.userData?.isFavorite == true)
        #expect(projected.representative.userData?.playbackPositionTicks == (succeeded ? 0 : 100))
        #expect(projected.copies.last?.item.userData?.playbackPositionTicks == 100)

        // A restart still hides a stale Next Up episode, and new playback can show it again.
        let restarted = HomeModel(cache: cache)
        await restarted.replaceServers(servers)
        #expect(restarted.projectedSnapshot?.continueWatching.isEmpty == succeeded)
        episode.userData?.lastPlayedDate = now.addingTimeInterval(60)
        #expect(restarted.projectWatched(episode, server: "server").userData?.playbackPositionTicks == 100)

        var snapshot = try #require(cache.load())
        snapshot.continueWatching = [MergedItem(id: item.id, copies: [ItemCopy(serverID: "other", item: other)])]
        cache.save(snapshot)
        let withOneCopy = HomeModel(cache: cache)
        await withOneCopy.replaceServers(servers)
        #expect(withOneCopy.projectedSnapshot?.continueWatching.isEmpty == succeeded)

        snapshot.continueWatching = [MergedItem(id: item.id, copies: [ItemCopy(serverID: "server", item: episode)])]
        cache.save(snapshot)
        let afterReplay = HomeModel(cache: cache)
        await afterReplay.replaceServers(servers)
        #expect(afterReplay.projectedSnapshot?.continueWatching.count == 1)
    }
}

/// Siri and Shortcuts on iPhone and iPad resume the first title Home lists. They went by the servers' own list, which has an
/// episode taken off it again as Next Up, and one just watched until it is asked for again.
@MainActor @Test func whatSiriResumesIsWhatHomeLists() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let cache = HomeCache(file: folder.appending(path: "home.json"))
    let episodes = ["removed", "watched", "left"].map { id in
        var episode = BaseItem(id: id, name: id, serverID: "s1", type: .episode)
        episode.userData = UserData(playbackPositionTicks: 100, lastPlayedDate: Date(timeIntervalSince1970: 100))
        return MergedItem(id: id, copies: [ItemCopy(serverID: "s1", item: episode)])
    }
    cache.save(
        HomeSnapshot(
            hero: [], continueWatching: episodes, nextUp: [], recentMovies: [], recentShows: [], savedAt: .now))
    let home = HomeModel(cache: cache, fetch: { $0.map { .init(serverID: $0.id, outcome: .unreachable) } })
    let client = JellyfinClient(
        baseURL: URL(string: "https://bristol.example.com")!,
        identity: ClientIdentity(deviceID: "phone", deviceName: "iPhone"), token: "token", userID: "alex",
        transport: FakeTransport { _ in throw JellyfinError.unreachable })
    await home.replaceServers([SignedInServer(id: "s1", name: "Bristol", client: client)])
    #expect(home.continueWatching?.map(\.id) == ["removed", "watched", "left"])
    await home.removeFromContinueWatching(episodes[0])
    await home.markWatched(episodes[1], true)
    #expect(home.continueWatching?.map(\.id) == ["left"] && home.snapshot?.continueWatching.count == 3)
    let shelf = home.shelfPage(.upNext, preferences: BrowsePreferences(), visibility: LibraryVisibility())
    #expect(shelf.tiles?.map(\.id) == ["left"])
}

private actor ResumeWriteTransport: HTTPTransport {
    private var captured: URLRequest?
    private var requested: CheckedContinuation<URLRequest, Never>?
    private var response: CheckedContinuation<Int, Never>?

    func request() async -> URLRequest {
        if let captured { return captured }
        return await withCheckedContinuation { requested = $0 }
    }

    func finish(_ status: Int) {
        response?.resume(returning: status)
        response = nil
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        // After the write comes the question whether a refusal stands: an account outside its hours is refused there too.
        let status = await captured != nil ? 403 : withCheckedContinuation {
            response = $0
            captured = request
            requested?.resume(returning: request)
            requested = nil
        }
        return (Data(), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}
