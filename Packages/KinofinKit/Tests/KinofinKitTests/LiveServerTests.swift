import Foundation
import KinofinKit
import Testing

/// Uses the disposable user and library made by scripts/live-server.sh.
@Suite(.enabled(if: ["KINOFIN_LIVE_SERVER", "KINOFIN_LIVE_USER", "KINOFIN_LIVE_PASSWORD"].allSatisfy {
    ProcessInfo.processInfo.environment[$0]?.isEmpty == false
}))
struct LiveServerTests {
    @MainActor @Test func appAPI() async throws {
        let environment = ProcessInfo.processInfo.environment
        let address = try ServerAddress(userInput: #require(environment["KINOFIN_LIVE_SERVER"]))
        let username = try #require(environment["KINOFIN_LIVE_USER"])
        let password = try #require(environment["KINOFIN_LIVE_PASSWORD"])
        // The run through scripts/login-proxy.py: known before the first request, as after signing in.
        if let header = environment["KINOFIN_LIVE_HEADER"], let certificate = environment["KINOFIN_LIVE_CERTIFICATE"] {
            ServerAccess.setHeaders([ServerHeader(name: "X-Live-Test", value: header)], at: address.baseURL)
            ServerAccess.trust(certificate, at: address.baseURL)
        }
        let identity = ClientIdentity(deviceID: UUID().uuidString, deviceName: "Kinofin Live Tests")
        let transport = URLSessionTransport()
        let guest = JellyfinClient(baseURL: address.baseURL, identity: identity, transport: transport)
        let info = try await guest.publicInfo()
        #expect(try checkedServer(info) == info)
        #expect(!info.id.isEmpty && !info.serverName.isEmpty)
        #expect(try await guest.quickConnectEnabled())
        let users = try await guest.publicUsers()

        let session = try await guest.authenticate(username: username, password: password)
        let client = JellyfinClient(baseURL: address.baseURL, identity: identity, token: session.token,
            userID: session.userID, transport: transport)
        let (connections, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let target = RemoteSession(serverID: info.id, client: client, open: URLSessionSocket.open, role: .target { command in
            if command == .connected { continuation.yield(()) }
        })
        do {
            #expect(session.serverID == info.id && session.userName == username)
            #expect(!session.userID.isEmpty)
            #expect(users.contains { $0.id == session.userID })
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(10)
            await target.start()
            let connected = try await withThrowingTaskGroup(of: Bool.self) { group in
                group.addTask {
                    var iterator = connections.makeAsyncIterator()
                    return await iterator.next() != nil
                }
                group.addTask {
                    try await clock.sleep(until: deadline)
                    return false
                }
                defer { group.cancelAll() }
                return try await group.next() ?? false
            }
            try #require(connected, "Jellyfin remote target did not connect within 10 seconds")
            let sessions = try await client.sessions()
            let ownSession = sessions.first { $0.deviceID == identity.deviceID }
            #expect(ownSession?.supportedCommands.contains("SetVolume") == true)
            try await checkLibrary(client)
            // In the app's order: closed while the server ended its session, this socket took Jellyfin 10.10.7 down.
            try await client.logout()
            await target.stop()
        } catch {
            if (try? await client.logout()) == nil { Issue.record("Could not clean up the live test session") }
            await target.stop()
            throw error
        }
        await #expect(throws: JellyfinError.unauthorized) { try await client.views() }
    }

    private func checkLibrary(_ client: JellyfinClient) async throws {
        let views = try await client.views()
        let movies = try #require(views.first { $0.collectionType == "movies" })
        let shows = try #require(views.first { $0.collectionType == "tvshows" })
        let sorted = ItemQuery(parentID: movies.id, types: ["Movie"], sortBy: .title, ascending: true)
        let page = try await client.items(sorted)
        #expect(page.totalRecordCount == 2)
        #expect(page.items.map(\.name) == ["Amber Harbour", "Winter Harbour"])
        let amber = try #require(page.items.first { $0.name == "Amber Harbour" })
        let winter = try #require(page.items.first { $0.name == "Winter Harbour" })
        var filtered = sorted
        filtered.genres = ["Mystery"]
        filtered.filter = .unwatched
        let filteredPage = try await client.items(filtered)
        #expect(filteredPage.totalRecordCount == 1 && filteredPage.items.map(\.id) == [amber.id])

        #expect(try await client.items(ids: [amber.id]).map(\.id) == [amber.id])
        let movie = try await client.item(id: amber.id)
        #expect(movie.id == amber.id && movie.type == "Movie")
        #expect(movie.genres?.contains("Mystery") == true)
        #expect(movie.people?.contains { $0.name == "Harbour Actor" } == true)
        let latest = try await client.latest(parentID: movies.id, limit: 10)
        #expect(Set(latest.map(\.id)) == [amber.id, winter.id])
        #expect(try await client.similarItems(id: amber.id).map(\.id) == [winter.id])
        #expect(try await client.search(term: "Amber Harbour").map(\.id) == [amber.id])
        #expect(try await client.people(term: "Harbour Actor").map(\.name) == ["Harbour Actor"])
        let genres = try await client.genres(types: ["Movie"], parentID: movies.id)
        #expect(Set(genres) == ["Drama", "Mystery"])

        let seriesPage = try await client.items(ItemQuery(parentID: shows.id, types: ["Series"]))
        let series = try #require(seriesPage.items.first { $0.name == "Harbour Stories" })
        let seasons = try await client.seasons(seriesID: series.id)
        #expect(seasons.map(\.indexNumber) == [1])
        let season = try #require(seasons.first)
        let episodes = try await client.episodes(seriesID: series.id, seasonID: season.id, files: true)
        #expect(episodes.map(\.indexNumber) == [1, 2, 3])
        #expect(episodes.allSatisfy { $0.seriesID == series.id && $0.mediaSources?.count == 1 })
        let first = try #require(episodes.first { $0.indexNumber == 1 })
        let second = try #require(episodes.first { $0.indexNumber == 2 })
        // These files have no segment provider data.
        #expect(try await client.segments(itemID: first.id).isEmpty)

        try await checkUserState(
            client, movie: movie, firstEpisode: first, nextEpisodeID: second.id, filtered: filtered)
        try await checkPlaylist(client, firstID: amber.id, secondID: winter.id)
    }

    private func checkUserState(
        _ client: JellyfinClient, movie: BaseItem, firstEpisode: BaseItem, nextEpisodeID: String, filtered: ItemQuery
    ) async throws {
        try #require(movie.userData?.played == false && movie.userData?.isFavorite == false)
        try #require(movie.userData?.playbackPositionTicks == 0 && firstEpisode.userData?.played == false)
        #expect(try await client.resume(limit: 10).isEmpty)

        do {
            try await checkPlayback(client, movie: movie)
            try await client.setPlayed(true, itemID: movie.id)
            #expect(try await client.item(id: movie.id).userData?.played == true)
            #expect(try await client.items(filtered).items.isEmpty)
            try await client.setPlayed(false, itemID: movie.id)
            #expect(try await client.item(id: movie.id).userData?.played == false)
            #expect(try await client.items(filtered).items.map(\.id) == [movie.id])
            try await client.clearResumePosition(itemID: movie.id)
            #expect(try await client.resume(limit: 10).isEmpty)

            try await client.setFavorite(true, itemID: movie.id)
            #expect(try await client.item(id: movie.id).userData?.isFavorite == true)
            try await client.setFavorite(false, itemID: movie.id)
            #expect(try await client.item(id: movie.id).userData?.isFavorite == false)

            try await client.setPlayed(true, itemID: firstEpisode.id)
            #expect(try await client.nextUp(limit: 10).first?.id == nextEpisodeID)
            try await client.setPlayed(false, itemID: firstEpisode.id)
            #expect(try await client.item(id: firstEpisode.id).userData?.played == false)

            // Undo of a season's marks: the place and the day it was left on, then the tick on the day it was watched.
            let day = Date(timeIntervalSince1970: 1_796_083_200)
            for before in [UserData(playbackPositionTicks: 600_000_000, lastPlayedDate: day), UserData(played: true, lastPlayedDate: day)] {
                // A mark leaves its own time, by which its Undo knows it.
                let made = Date()
                try await client.setPlayed(!before.played, itemID: firstEpisode.id, on: before.played ? nil : made)
                try await client.restore(before, itemID: firstEpisode.id, at: made)
                let restored = try await client.item(id: firstEpisode.id).userData
                #expect(restored?.playbackPositionTicks == before.playbackPositionTicks && restored?.played == before.played)
                #expect(restored?.lastPlayedDate == day)
                // Its date is another than the mark left: it was played since, and stays as it is.
                try await client.restore(UserData(), itemID: firstEpisode.id, at: made)
                #expect(try await client.item(id: firstEpisode.id).userData?.lastPlayedDate == day)
            }
            try await client.setPlayed(false, itemID: firstEpisode.id)
        } catch {
            // Try each reversal even if one request fails.
            _ = try? await client.setPlayed(false, itemID: movie.id)
            _ = try? await client.clearResumePosition(itemID: movie.id)
            _ = try? await client.setFavorite(false, itemID: movie.id)
            _ = try? await client.setPlayed(false, itemID: firstEpisode.id)
            throw error
        }
    }

    private func checkPlayback(_ client: JellyfinClient, movie: BaseItem) async throws {
        let source = try #require(movie.mediaSources?.first)
        let sourceID = try #require(source.id)
        let audioIndex = source.mediaStreams.first { $0.type == "Audio" }?.index
        let info = try await client.playbackInfo(itemID: movie.id, mediaSourceID: sourceID, audioIndex: audioIndex,
            startTicks: 0, profile: .standard(av1: false))
        #expect(!info.playSessionID.isEmpty)
        let direct = try #require(info.mediaSources.first { $0.id == sourceID })
        let token = try #require(client.token)
        let method = PlaybackDecision.decide(direct, itemID: movie.id, baseURL: client.baseURL, token: token)?.method
        try #require(method == .directPlay)

        var report = PlaybackReport(itemID: movie.id, mediaSourceID: sourceID, playSessionID: info.playSessionID,
            positionTicks: 0, isPaused: false, playMethod: .directPlay, audioStreamIndex: audioIndex)
        do {
            try await client.report(.started(report))
            report.positionTicks = 1_200_000_000 // Two minutes into the ten-minute fixture.
            try await client.report(.progress(report))
            try await client.report(.stopped(report))
        } catch {
            _ = try? await client.report(.stopped(report))
            throw error
        }
        let resume = try await client.resume(limit: 10)
        let saved = try #require(resume.first { $0.id == movie.id })
        #expect(saved.userData?.playbackPositionTicks == report.positionTicks)
        #expect(saved.userData?.played == false)
    }

    private func checkPlaylist(_ client: JellyfinClient, firstID: String, secondID: String) async throws {
        let name = "Kinofin Live \(UUID().uuidString)"
        let id = try await client.createPlaylist(name: name, itemIDs: [firstID])
        do {
            #expect(!id.isEmpty)
            #expect(try await client.item(id: id).name == name)
            try await client.addToPlaylist(playlistID: id, itemIDs: [secondID])
            let contents = try await client.playlistItems(playlistID: id)
            #expect(contents.map(\.id) == [firstID, secondID])
            try await client.deletePlaylist(playlistID: id)
        } catch {
            if (try? await client.deletePlaylist(playlistID: id)) == nil {
                Issue.record("Could not clean up the live test playlist")
            }
            throw error
        }
        #expect(try await client.items(ids: [id]).isEmpty)
    }
}
