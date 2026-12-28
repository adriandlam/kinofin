import AVFoundation
import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit
@testable import KinofinModels

/// Another sound, or a subtitle that is a picture, in a film mpv plays from its server. mpv threw away all it had
/// loaded and read it again, and the picture stood still for seconds: a second player opens the film with it instead.
@MainActor @Suite(.serialized) struct TrackBesideTests {
    private static let streams = """
        {"Type":"Video","Index":0,"Codec":"h264"},{"Type":"Audio","Index":1,"Codec":"aac","Language":"eng"},
        {"Type":"Audio","Index":2,"Codec":"aac","Language":"fra"},{"Type":"Subtitle","Index":3,"Codec":"pgssub","Language":"eng"},
        {"Type":"Subtitle","Index":4,"Codec":"subrip","Language":"eng"},
        {"Type":"Subtitle","Index":5,"Codec":"subrip","Language":"fra","IsExternal":true}
        """

    private var asked = 0
    /// Between the player and `server`.
    private var gate: GatedTransport?

    @MainActor private final class Players {
        var media: [MPVMedia] = []
        var made: [FakeEngine] = []
        var holdsLanding = false
        func make(_ film: MPVMedia) -> FakeEngine {
            media.append(film)
            made.append(FakeEngine(answers: true))
            made[made.count - 1].holdsLanding = holdsLanding
            return made[made.count - 1]
        }
    }

    private func asks(_ server: FakeTransport) -> Int { server.requests.filter(Fixture.isPlaybackInfo).count }

    /// The film playing in mpv, as its server has it. `asked`: how often it was asked for by then. `over`: the waits that
    /// end.
    private mutating func playing(over: [Duration] = []) async throws -> (TouchPlayerModel, Players, FakeTransport) {
        let answer = Data(
            #"""
            {"MediaSources":[{"Id":"src","Container":"mkv","Bitrate":7900000,"SupportsDirectPlay":true,
            "MediaStreams":[\#(Self.streams)]}],"PlaySessionId":"ps"}
            """#.utf8)
        let source = try #require(JSONDecoder().decode(PlaybackInfo.self, from: answer).mediaSources.first)
        let server = FakeTransport { Fixture.isPlaybackInfo($0) ? (200, answer) : (204, Data()) }
        let players = Players()
        let gate = GatedTransport(server)
        self.gate = gate
        let model = TouchPlayerModel(
            copy: PlayableCopy(serverID: "s1", serverName: "Bristol", itemID: "i1", source: source),
            item: BaseItem(id: "i1", name: "Film", serverID: "s1", type: "Movie"),
            client: JellyfinClient(
                baseURL: URL(string: "https://bristol.example.com")!,
                identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "T", userID: "u1",
                transport: gate),
            start: .resume(nil),
            prefs: Preferences(defaults: try #require(testDefaults(suiteName: "beside-\(UUID())"))),
            sleep: {
                try await Task.sleep(for: over.contains($0) ? .milliseconds(1) : .seconds(3_600))
            }, makePlayer: { _ in AVPlayer() },
            makeMPV: { players.make($0) })
        await model.start()
        await waitUntil { players.made.first?.playCount ?? 0 > 0 }
        players.made[0].send(.time(700, duration: 3_000, buffered: 760))
        #expect(players.media[0].picked?.audio == model.audioIndex && model.method == .directPlay)
        asked = asks(server)
        return (model, players, server)
    }

    private func pick(_ track: Int, in model: TouchPlayerModel) {
        if track == 2 { model.select(audio: 2) } else { model.select(subtitle: track) }
    }

    @Test(arguments: [2, 3]) mutating func anotherTrackComesInASecondPlayer(track: Int) async throws {
        let (model, players, server) = try await playing()
        let first = players.made[0]
        players.holdsLanding = true
        pick(track, in: model)
        await waitUntil { players.made.count == 2 && players.made[1].started != nil }
        // The film plays on in the first until the second has a picture, at the same address and with the pick.
        #expect(!first.closed && model.engine === first && players.made[1].started == 700)
        #expect(players.media[1].url == players.media[0].url)
        // Without a sound of its own yet: closed before it takes over, it would turn off the first one's.
        #expect(!players.media[0].opensSilently && players.media[1].opensSilently)
        #expect((track == 2 ? players.media[1].picked?.audio : players.media[1].picked?.subtitle) == track)
        players.made[1].send(.landed)
        await waitUntil { model.engine === players.made[1] && !model.isSwitching }
        #expect(first.closed && !players.made[1].closed && model.time == 700)
        #expect((track == 2 ? model.audioIndex : model.subtitleIndex) == track)
        // For the server it is the same showing: asked for once, begun once, never stopped.
        await model.reporter.progress()
        let said = server.requests.compactMap { $0.url?.path }
        #expect(asks(server) == asked)
        #expect(said.filter { $0 == "/Sessions/Playing" }.count == 1 && !said.contains("/Sessions/Playing/Stopped"))
        await model.stop()
    }

    /// Sought to where the film is by then, the second one lands there: a jump made in that moment was lost, and the film
    /// went back.
    @Test mutating func aJumpWhileTheSecondPlayerLandsIsKept() async throws {
        let (model, players, _) = try await playing()
        players.holdsLanding = true
        model.select(audio: 2)
        await waitUntil { players.made.count == 2 && players.made[1].started != nil }
        let second = players.made[1]
        second.holdsSeeks = true
        players.made[0].send(.time(702, duration: 3_000, buffered: 760))
        second.send(.landed)
        await waitUntil { second.seeks == [702] }
        model.seek(to: 2_000)
        second.send(.time(702, duration: 3_000, buffered: 760))
        second.send(.jumped)
        await waitUntil { model.engine === second }
        #expect(second.seeks == [702, 2_000] && !second.played && model.time == 2_000)
        second.send(.jumped)
        await waitUntil { second.played }
        #expect(model.audioIndex == 2)
        await model.stop()
    }

    /// Its window belongs to the player it shows: that one changes the sound itself.
    @Test mutating func pictureInPictureKeepsItsPlayer() async throws {
        let (model, players, _) = try await playing()
        model.pictureInPicture = true
        model.select(audio: 2)
        await waitUntil { model.audioIndex == 2 }
        #expect(players.made.count == 1 && players.made[0].selected?.audio == 2 && !model.isSwitching)
        await model.stop()
    }

    /// The app is left while the second player loads, and Picture in Picture opens with the first: the change is made in
    /// that one, which stays. The words in the film are waited for from the server.
    @Test(arguments: [2, 3, 4], [false, true])
    mutating func pictureInPictureKeepsThePlayerItOpenedWith(track: Int, lands: Bool) async throws {
        let (model, players, _) = try await playing(over: [PlayerPolicy.servedSubtitleWait])
        let first = players.made[0]
        players.holdsLanding = true
        pick(track, in: model)
        await waitUntil { players.made.count == 2 && players.made[1].started != nil }
        model.pictureInPicture = true
        if lands { players.made[1].send(.landed) }
        await waitUntil { players.made[1].closed && !model.isSwitching }
        #expect(players.made.count == 2 && model.engine === first && !first.closed && model.notice == nil)
        first.subtitleLoads = [4: true]
        await waitUntil { track == 2 ? first.selected?.audio == 2 : first.selectedSubtitle == track }
        #expect((track == 2 ? model.audioIndex : model.subtitleIndex) == track && !first.closed)
        await model.stop()
    }

    /// Picked as the second player takes over, in the moment the first needs to end: that one is gone, so a pick can't be
    /// left to it. Off was, and the film stood still for good. `fails`: the player for that pick finds no way.
    @Test(arguments: [nil, 3, 5], [false, true])
    mutating func aPickWhileTheFirstEndsOpensAnother(track: Int?, fails: Bool) async throws {
        let (model, players, _) = try await playing(over: [PlayerPolicy.servedSubtitleWait])
        players.holdsLanding = true
        model.select(subtitle: 4)
        await waitUntil { players.made.count == 2 && players.made[1].started != nil }
        players.made[0].whileEnding = {
            players.made[0].whileEnding = nil
            model.select(subtitle: track)
        }
        players.made[1].send(.landed)
        await waitUntil { players.made.count == 3 && players.made[2].started != nil }
        try #require(players.made.count == 3)
        players.made[2].send(fails ? .failed : .landed)
        await waitUntil { model.engine === players.made[2] && !model.isSwitching }
        #expect(!players.made[2].closed && players.made[0].closed && players.made[1].closed)
        #expect(model.subtitleIndex == track && model.error == nil)
        await model.stop()
    }

    /// Picked while a lower quality is asked for: that question went with the old sound, and its answer brought it back
    /// under the new one's tick. It is asked again with both.
    @Test(arguments: [2, 3]) mutating func aPickWhileAQualityIsAskedForGoesWithIt(track: Int) async throws {
        let (model, players, server) = try await playing()
        let gate = try #require(gate)
        gate.hold(Fixture.isPlaybackInfo)
        let quality = Task { await model.chooseQuality(.limit(4_000_000)) }
        await gate.untilHeld()
        pick(track, in: model)
        await waitUntil { gate.held == 2 }
        #expect(gate.held == 2 && players.made[0].selected?.audio != 2 && players.made[0].selectedSubtitle != 3)
        gate.open()
        let name = track == 2 ? "AudioStreamIndex" : "SubtitleStreamIndex"
        func asksForBoth(_ request: URLRequest) -> Bool {
            let body = try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
            return Fixture.limit(asked: request) == 4_000_000 && body?[name] as? Int == track
        }
        await waitUntil { server.requests.contains(where: asksForBoth) }
        #expect(server.requests.contains(where: asksForBoth))
        await model.stop()
        await quality.value
    }

    /// Words come as a file of their own, and Off needs nothing: the player that plays shows them.
    @Test mutating func wordsAndOffStayInThePlayer() async throws {
        let (model, players, _) = try await playing()
        players.made[0].subtitleLoads = [4: true]
        for track in [4, nil] {
            model.select(subtitle: track)
            await waitUntil { players.made[0].subtitlePicks.last == .some(track) }
        }
        #expect(players.made.count == 1 && model.engine === players.made[0])
        await model.stop()
    }

    /// The first time, the server reads the whole film to take its text out, and for a large one the words came minutes
    /// later. They are in the film mpv plays: with no file after a second, or none to be had (`refused`), a second player
    /// opens with them.
    @Test(arguments: [false, true]) mutating func wordsInTheFilmDontWaitForTheServer(refused: Bool) async throws {
        let (model, players, server) = try await playing(over: refused ? [] : [PlayerPolicy.servedSubtitleWait])
        if refused { players.made[0].subtitleLoads = [4: false] }
        model.select(subtitle: 4)
        await waitUntil { players.made.count == 2 && model.engine === players.made[1] }
        #expect(players.media.last?.picked?.subtitle == 4 && players.made[0].closed)
        #expect(!players.made[0].subtitlePicks.contains(4) && players.made[0].addedSubtitles[4] != nil)
        #expect(model.subtitleIndex == 4 && model.notice == nil && asks(server) == asked)
        await model.stop()
    }

    /// The server's file came while the second player opened, or Off was picked: the one playing has it, and plays on.
    @Test(arguments: [4, nil]) mutating func theSecondPlayerGoesWhenTheFirstHasIt(shows: Int?) async throws {
        let (model, players, server) = try await playing(over: [PlayerPolicy.servedSubtitleWait])
        players.holdsLanding = true
        model.select(subtitle: 4)
        await waitUntil { players.made.count == 2 && players.made[1].started != nil }
        if shows == nil { model.select(subtitle: nil) } else { players.made[0].subtitleLoads = [4: true] }
        await waitUntil { players.made[1].closed && players.made[0].subtitlePicks.last == .some(shows) }
        #expect(players.made.count == 2 && model.engine === players.made[0] && !players.made[0].closed)
        #expect(model.subtitleIndex == shows && !model.isSwitching && model.notice == nil && asks(server) == asked)
        await model.stop()
    }

    /// The server lets only one player in, or a second isn't ready in time (`slow`): the server's file is waited for, as
    /// another track in the film stops the picture.
    @Test(arguments: [false, true]) mutating func withNoSecondPlayerTheServersFileIsWaitedFor(slow: Bool) async throws {
        let (model, players, _) = try await playing(
            over: [PlayerPolicy.servedSubtitleWait] + (slow ? [KeepUpOffer.stallLimit] : []))
        players.holdsLanding = true
        model.select(subtitle: 4)
        await waitUntil { players.made.count == 2 && players.made[1].started != nil }
        if !slow { players.made[1].send(.failed) }
        await waitUntil { players.made[1].closed && !model.isSwitching }
        #expect(!players.made[0].subtitlePicks.contains(4) && model.subtitleIndex == 4)
        players.made[0].subtitleLoads = [4: true]
        await waitUntil { players.made[0].selectedSubtitle == 4 }
        #expect(players.made.count == 2 && model.engine === players.made[0] && model.notice == nil)
        await model.stop()
    }

    /// Only words inside the film: a picture is asked for there at once, and a file beside it isn't in there.
    @Test mutating func whichWordsAreInTheFilm() async throws {
        let (model, _, _) = try await playing()
        #expect([nil, 1, 3, 4, 5].filter { PlayerPolicy.isTextInFilm($0, in: model.streams) } == [4])
        await model.stop()
    }

    /// Picked again while one loads: that one goes, and the next has both picks. The server isn't asked.
    @Test mutating func aSecondPickReplacesTheOneLoading() async throws {
        let (model, players, server) = try await playing()
        players.holdsLanding = true
        for (track, count) in [(2, 2), (3, 3)] {
            pick(track, in: model)
            await waitUntil { players.made.count == count && players.made[count - 1].started != nil }
        }
        await waitUntil { players.made[1].closed }
        #expect(players.media[2].picked?.audio == 2 && players.media[2].picked?.subtitle == 3)
        players.made[2].send(.landed)
        await waitUntil { model.engine === players.made[2] }
        #expect(players.made[0].closed && model.audioIndex == 2 && model.subtitleIndex == 3)
        #expect(asks(server) == asked)
        await model.stop()
    }

    /// The server lets only one player in: the one that plays changes the track itself.
    @Test mutating func withNoSecondConnectionThePlayerChangesItItself() async throws {
        let (model, players, _) = try await playing()
        players.holdsLanding = true
        model.select(audio: 2)
        await waitUntil { players.made.count == 2 && players.made[1].started != nil }
        players.made[1].send(.failed)
        await waitUntil { players.made[0].selected?.audio == 2 && !model.isSwitching }
        #expect(players.made[1].closed && !players.made[0].closed && model.engine === players.made[0])
        #expect(model.audioIndex == 2 && model.error == nil && model.notice == nil)
        await model.stop()
    }
}
