import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

@MainActor @Suite struct OtherAudit18Tests {
    private func copy(_ server: String, _ item: String, source: String = "src", external: Bool = false) -> PlayableCopy {
        var subtitle = MediaStream(type: "Subtitle", index: 2, language: "eng")
        subtitle.isExternal = external
        return PlayableCopy(serverID: server, serverName: server, itemID: item,
            source: MediaSource(id: source, container: "mkv", mediaStreams: [subtitle]))
    }

    @Test func aDownloadedTitlesTwinIsNeitherPickedForItNorAFallback() {
        let server = copy("s", "i")
        let saved = copy("s", "i", external: true)
        let other = copy("t", "j")
        #expect(server.id == saved.id && server != saved)
        #expect(CopyRule.listed(saved, in: [server, saved, other]) == saved)
        #expect(CopyRule.listed(copy("s", "i", source: "src"), in: [server, saved]) == server)
        #expect(TouchPlayback.alternatives(to: server, in: [server, saved, other]) == [other])
    }

    @Test func aMoveSendsTheCopyThatIsPlayingFirst() {
        func item(_ id: String) -> ItemCopy { ItemCopy(serverID: "s", item: BaseItem(id: id, name: id, serverID: "s", type: "Movie")) }
        let merged = MergedItem(id: "m", copies: [item("hd"), item("uhd"), ItemCopy(serverID: "t", item: BaseItem(id: "x", name: "x", serverID: "t", type: "Movie"))])
        let moved = TouchPlayback.moving(merged, playing: copy("s", "uhd"))
        #expect(moved.copies.map(\.item.id) == ["uhd", "hd", "x"])
    }

    @Test func aPlaysTrackNumbersHoldOnlyForTheCopyItNamed() {
        let request = RemotePlay(itemIDs: ["i"], audioStreamIndex: 2, subtitleStreamIndex: 3)
        #expect(TargetPlayback.takesTracks(copy("s", "i"), of: request, from: "s"))
        #expect(!TargetPlayback.takesTracks(copy("t", "i"), of: request, from: "s"))
        #expect(!TargetPlayback.takesTracks(copy("s", "other"), of: request, from: "s"))
        let named = RemotePlay(itemIDs: ["i"], mediaSourceID: "4k", audioStreamIndex: 2)
        #expect(!TargetPlayback.takesTracks(copy("s", "i", source: "hd"), of: named, from: "s"))
        #expect(TargetPlayback.takesTracks(copy("s", "i", source: "4k"), of: named, from: "s"))
    }

    @Test func nextAndPreviousStepPastASecondFileOfTheSameEpisode() {
        func episode(_ id: String, _ number: Int) -> BaseItem {
            var e = BaseItem(id: id, name: id, serverID: "s", type: "Episode")
            e.parentIndexNumber = 1; e.indexNumber = number
            return e
        }
        let episodes = [episode("e1", 1), episode("e2", 2), episode("e2-4k", 2), episode("e3", 3)]
        let steps = PlayerPolicy.episodeCopies(episodes, current: episodes[1])
        #expect(UpNext.next(after: episodes[1], in: steps)?.id == "e3")
        #expect(UpNext.previous(before: episodes[1], in: steps)?.id == "e1")
        #expect(UpNext.next(after: episodes[2], in: PlayerPolicy.episodeCopies(episodes, current: episodes[2]))?.id == "e3")
    }

    @Test func approvedSaysSoAndTheQuestionNamesDeviceAndServers() {
        let person = FirstRunPerson(id: "alex", name: "Alex")
        var values = ApprovePresentation(name: "Living Room", kind: .tv, person: person,
            rows: [.init(id: "s", name: "Bristol", code: "123456")])
        #expect(values.question == "Sign in Living Room to Bristol?")
        values.phase = .done
        #expect(values.question == "Living Room is signed in." && values.glyph == "checkmark.circle.fill")
        #expect(ApprovePresentation(name: "Living Room", kind: .tv, person: person, rows: []).unknownServerHint != nil)
        #expect(ApproveOutcome.rejected.line(server: "Bristol") == "Bristol didn’t accept the code.")
    }

    @Test func touchWordsForSkippedAndShowOn() {
        #expect(SkipLabels.skipped(.intro) == "Intro skipped")
        #expect(SkipLabels.skipped(.outro) == "Credits skipped")
        #expect(NowPlayingMenuItem.showOn("Living Room").label == "Show Details on Living Room")
        #expect(NowPlayingMenuItem.watched(true).symbol != NowPlayingMenuItem.watched(false).symbol)
    }

    @Test func skippedRecapNamesTheRecap() {
        #expect(SkipLabels.skipped(.recap) == "Recap skipped")
        #expect(SkipLabels.next(BaseItem(id: "e", name: "E", serverID: "s", type: "Episode")) == "Next Episode")
        #expect(SkipLabels.next(BaseItem(id: "m", name: "M", serverID: "s", type: "Movie")) == "Play Next")
    }

    private func trakt(_ transport: FakeTransport) -> TraktModel {
        let token = TraktToken(accessToken: "a", refreshToken: "r", expiresAt: .distantFuture, username: "audit-18")
        let secret = String(data: try! JSONEncoder().encode(token), encoding: .utf8)!
        return TraktModel(app: TraktApp(clientID: "app", redirectURI: "kinofin://trakt"), secret: { secret }, setSecret: { _ in },
            transport: transport, servers: { [] }, defaults: testDefaults(suiteName: "audit18-\(UUID())")!,
            queueFolder: FileManager.default.temporaryDirectory.appending(path: "audit18-\(UUID())"))
    }

    @Test func aWatchlistThatNeverLoadedIsNotReplacedByOneTitle() async {
        let transport = FakeTransport { request in
            request.url?.path == "/sync/watchlist" && request.httpMethod == "POST"
                ? (201, Data(#"{"existing":{"movies":1}}"#.utf8)) : (200, Data("[]".utf8))
        }
        let model = trakt(transport)
        await model.load()
        let title = TraktTitle(kind: .movie, title: "Dune", year: 2021, ids: TraktIDs(tmdb: 438631))
        #expect(model.watchlist == nil && model.onWatchlist(title) == nil)
        #expect(await model.setWatchlist(title, true) == nil)
        // Asked again from Trakt, not made of the one title.
        #expect(model.watchlist == [])
        #expect(transport.requests.contains { $0.url?.path == "/sync/watchlist" && $0.httpMethod == "GET" })
    }

    @Test func anEpisodeWatchedWithItsServerAwayScrobblesFromTheSavedShow() async {
        let transport = FakeTransport { _ in (201, Data()) }
        let model = trakt(transport)
        await model.load()
        var show = BaseItem(id: "show", name: "Show", serverID: "s", type: "Series")
        show.providerIDs = ["Tvdb": "81189"]
        model.offlineSeries = { server, id in server == "s" && id == "show" ? show : nil }
        var episode = BaseItem(id: "ep", name: "Ep", serverID: "s", type: "Episode")
        episode.seriesID = "show"; episode.parentIndexNumber = 1; episode.indexNumber = 2
        model.scrobbler(for: episode, serverID: "s", userID: nil, offline: true)(.stop, 95)
        await waitUntil { !transport.requests.isEmpty }
        #expect(transport.requests.compactMap { $0.url?.path } == ["/scrobble/stop"])
    }
}
