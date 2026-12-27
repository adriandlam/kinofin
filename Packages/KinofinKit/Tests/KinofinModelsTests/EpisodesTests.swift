import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

private func episode(_ season: Int, _ number: Int, played: Bool = false) -> BaseItem {
    var item = BaseItem(id: "s\(season)e\(number)", name: "Episode \(number)", serverID: "s", type: "Episode")
    item.seriesID = "show"; item.seriesName = "Harbour Lights"
    item.parentIndexNumber = season; item.indexNumber = number; item.userData = UserData(played: played)
    item.runTimeTicks = 51 * 600_000_000
    return item
}

@Suite struct EpisodesTests {
    @Test func theSharedSpoilerRuleKeepsPlayedAndEarlierEpisodesVisibleAndSpecialsLast() {
        let current = episode(4, 7)
        #expect(!Spoilers.hidden(episode(4, 8, played: true), next: current, on: true))
        #expect(!Spoilers.hidden(episode(4, 6), next: current, on: true))
        #expect(Spoilers.hidden(episode(4, 8), next: current, on: true))
        #expect(Spoilers.hidden(episode(0, 1), next: current, on: true))
        #expect(!Spoilers.hidden(episode(5, 1), next: episode(0, 1), on: true))
        #expect(EpisodesPresentation.orderedSeasons([0, 4, 1, 4]) == [1, 4, 0])
    }

    @Test func theStripOpensWithTheEpisodeBeforeThePlayingOrFirstUnwatchedOne() {
        let items = [episode(4, 5, played: true), episode(4, 6), episode(4, 7)]
        #expect(EpisodesPresentation.scrollTarget(episodes: items, playingID: "s4e7", initial: true) == "s4e6")
        #expect(EpisodesPresentation.scrollTarget(episodes: items, playingID: "s4e7", initial: false) == "s4e5")
        #expect(EpisodesPresentation.scrollTarget(episodes: items, playingID: "s4e5", initial: true) == "s4e5")
        #expect(EpisodesPresentation.scrollTarget(episodes: [items[1], items[2]], playingID: nil, initial: false) == "s4e6")
        #expect(EpisodesPresentation.scrollTarget(episodes: [], playingID: nil, initial: true) == nil)
        #expect(EpisodesPresentation.itemToPlay(items[2], playingID: "s4e7") == nil)
    }

    /// Files the server couldn't number were nowhere in the players' panels, though the show's page lists them.
    @Test func thePlayersPanelHasAnEntryForEpisodesWithNoSeasonNumber() {
        let bonus = BaseItem(id: "bonus", name: "Behind the Scenes", serverID: "s", type: "Episode")
        let all = [bonus, episode(0, 1), episode(4, 8), episode(4, 7)]
        let panel = EpisodesPresentation.panel(all, playing: episode(4, 7), picked: nil)
        #expect(panel.seasons.map(EpisodesPresentation.seasonLabel) == ["Season 4", "Specials", "Unknown Season"])
        #expect(panel.shown == 4 && panel.episodes.map(\.id) == ["s4e7", "s4e8"])
        #expect(EpisodesPresentation.panel(all, playing: episode(4, 7), picked: panel.seasons.last).episodes.map(\.id) == ["bonus"])
        // Playing one, the panel opens on it.
        #expect(EpisodesPresentation.panel(all, playing: bonus, picked: nil).episodes.map(\.id) == ["bonus"])
    }

    @Test func episodeRowsHaveRuntimeProgressMarksAndOneSpokenLabel() {
        let current = episode(4, 7)
        let playing = EpisodeRow(item: current, current: current, position: 25 * 600_000_000, hideSpoilers: true, client: nil)
        #expect(playing.title == "7. Episode 7" && playing.detail == "Now Playing")
        #expect(playing.progress > 0.48 && playing.progress < 0.50)
        let future = EpisodeRow(item: episode(4, 8), current: current, position: 0, hideSpoilers: true, client: nil)
        #expect(future.detail == "51 min" && future.hidden)
        #expect(future.accessibilityLabel == "Episode 8, Episode 8, 51 minutes, Hidden to avoid spoilers")
        #expect(!EpisodeRow(item: episode(4, 8), current: current, position: 0, hideSpoilers: false, client: nil).hidden)
    }

    /// Started and left: the player's Episodes and the remote's say so, as the show's page does.
    @Test func anEpisodeLeftHalfWatchedShowsHowFarAndSaysTheTimeLeft() {
        var left = episode(4, 6)
        left.userData?.playbackPositionTicks = 30 * 600_000_000
        let row = EpisodeRow(item: left, current: episode(4, 7), position: 5 * 600_000_000, hideSpoilers: true, client: nil)
        #expect(row.detail == "21 min left" && row.progress > 0.58 && row.progress < 0.60)
        #expect(row.accessibilityLabel == "Episode 6, Episode 6, 21 min left")
        left.userData?.played = true
        let watched = EpisodeRow(item: left, current: episode(4, 7), position: 0, hideSpoilers: true, client: nil)
        #expect(watched.detail == "51 min" && watched.progress == 0)
    }
}

private final class EpisodeAnswers: @unchecked Sendable {
    private let lock = NSLock()
    private var failing = true
    func recover() { lock.withLock { failing = false } }
    func fail() { lock.withLock { failing = true } }
    func handle(_ request: URLRequest) throws -> (Int, Data) {
        if request.url?.path.hasSuffix("/Seasons") == true {
            return (200, Data(#"{"Items":[{"Id":"specials","Name":"Specials","ServerId":"s","Type":"Season","IndexNumber":0},{"Id":"season4","Name":"Season 4","ServerId":"s","Type":"Season","IndexNumber":4}],"TotalRecordCount":2}"#.utf8))
        }
        if lock.withLock({ failing }) { return (500, Data()) }
        var body = Data("{\"Items\":".utf8)
        body.append(try JSONEncoder().encode([episode(4, 7), episode(4, 8)]))
        body.append(Data(",\"TotalRecordCount\":2}".utf8))
        return (200, body)
    }
}

@MainActor @Suite struct EpisodesModelTests {
    @Test func theServingClientsDataIsCachedAndAFailedSeasonCanBeRetried() async throws {
        let answers = EpisodeAnswers()
        let transport = FakeTransport(answers.handle)
        let client = JellyfinClient(baseURL: URL(string: "https://serving.example.com")!, identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "serving-token", userID: "owner", transport: transport)
        let source = EpisodesSource(serverID: "serving", itemID: "s4e7", season: 4, client: client, item: episode(4, 7))
        let model = EpisodesModel()
        await model.prepare(source)
        #expect(model.presentation(position: 0, hideSpoilers: true).failure == "Couldn’t Load Episodes")
        #expect(model.presentation(position: 0, hideSpoilers: true).state == .failed)
        answers.recover()
        await model.retry(source)
        let values = model.presentation(position: 0, hideSpoilers: true)
        #expect(values.state == .ready && values.seasons == [4, 0] && values.scrollID == "s4e7")
        #expect(values.rows.allSatisfy { $0.item.serverID == "serving" })
        let count = transport.requests.count
        answers.fail()
        await model.selectSeason(4)
        #expect(transport.requests.count == count + 1)
        let cached = model.presentation(position: 0, hideSpoilers: true)
        #expect(cached.state == .ready && cached.rows.map(\.id) == values.rows.map(\.id))
        #expect(transport.requests.allSatisfy { $0.url?.host() == "serving.example.com" && $0.value(forHTTPHeaderField: "Authorization")?.contains("serving-token") == true })
        #expect(transport.requests.last?.url?.query()?.contains("seasonId=season4") == true)
        let query = transport.requests.last?.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems
        #expect(query?.first { $0.name == "fields" }?.value?.contains("MediaSources") == true)
    }

    /// Jellyfin's Season Unknown has no number and neither have its episodes: they stand after Specials, as on the title's
    /// page, and the sheet opens there while one of them plays elsewhere.
    @Test func aDevicesEpisodeWithNoSeasonNumberHasItsSeason() async throws {
        func stray(_ id: String) -> BaseItem {
            var item = BaseItem(id: id, name: "Stray", serverID: "s", type: "Episode")
            item.seriesID = "show"
            return item
        }
        let strays = try JSONEncoder().encode([stray("a"), stray("b")])
        let transport = FakeTransport { request in
            guard request.url?.path.hasSuffix("/Seasons") == true else {
                return (200, Data("{\"Items\":".utf8) + strays + Data(",\"TotalRecordCount\":2}".utf8))
            }
            return (200, Data(#"{"Items":[{"Id":"u","Name":"Season Unknown","ServerId":"s","Type":"Season"},{"Id":"one","Name":"Season 1","ServerId":"s","Type":"Season","IndexNumber":1}],"TotalRecordCount":2}"#.utf8))
        }
        let client = JellyfinClient(
            baseURL: URL(string: "https://serving.example.com")!, identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"),
            token: "token", userID: "owner", transport: transport)
        let model = EpisodesModel()
        await model.prepare(EpisodesSource(serverID: "s", itemID: "a", season: 1, client: client, item: stray("a")))
        let values = model.presentation(position: 0, hideSpoilers: false)
        #expect(values.seasons == [1, EpisodesPresentation.unknownSeason] && values.title == "Unknown Season")
        #expect(values.rows.map(\.id) == ["a", "b"] && values.rows.map(\.playing) == [true, false])
        #expect(transport.requests.last?.url?.query()?.contains("seasonId=u") == true)
    }
}
