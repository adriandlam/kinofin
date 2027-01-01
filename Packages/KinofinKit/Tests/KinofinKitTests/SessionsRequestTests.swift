import Foundation
@testable import KinofinKit
import KinofinTestSupport
import Testing

private func client(_ transport: FakeTransport, userID: String? = "u1") -> JellyfinClient {
    JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com/jellyfin")!,
        identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "token", userID: userID,
        transport: transport)
}

private func query(_ request: URLRequest) -> [String: String] {
    Dictionary(uniqueKeysWithValues: (URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? [])
        .map { ($0.name, $0.value ?? "") })
}

// Hand-written sessions/time fixtures; replace with captures from the throwaway server in dev/jellyfin.
private func sessionFixture(_ name: String) -> Data { Fixture.data(name) }

@Suite struct SessionsRequestTests {
    @Test func unusableSessionsAreSkippedWithoutLosingTheGoodOnes() async throws {
        let good = try #require(JSONSerialization.jsonObject(
            with: sessionFixture("sessions-edinburgh.json")) as? [[String: Any]])
        var entries: [Any] = [good[0]]
        for key in ["Id", "Client", "DeviceId", "DeviceName"] {
            var bad = good[0]
            bad[key] = NSNull()
            entries.append(bad)
            bad.removeValue(forKey: key)
            entries.append(bad)
            bad[key] = " "
            entries.append(bad)
        }
        entries.append(NSNull())
        entries.append(42)
        entries.append(good[1])
        let body = try JSONSerialization.data(withJSONObject: entries)
        let server = FakeTransport { _ in (200, body) }
        let sessions = try await client(server).sessions()
        #expect(sessions.map(\.deviceID) == ["mac-1", "ipad-1"])
        #expect(sessions[0].nowPlayingItem?.name == "Arrival")
    }

    @Test func sessionsAreRequestedForThisUserAndDecodeTheRemoteState() async throws {
        let server = FakeTransport { _ in (200, sessionFixture("sessions-edinburgh.json")) }
        let sessions = try await client(server).sessions()
        let session = try #require(sessions.first)
        #expect(session.id == "66666666666666666666666666666666")
        #expect(session.userID == "u2" && session.deviceID == "mac-1")
        #expect(session.deviceName == "Den Mac" && session.client == "Kinofin")
        #expect(session.supportsRemoteControl == true && session.supportedCommands.contains("SetVolume"))
        #expect(session.nowPlayingItem == RemoteNowPlayingItem(
            id: "3f2a9c1e7b6d4e8fa0b1c2d3e4f5a6b7", name: "Arrival", seriesName: "The Long Voyage",
            parentIndexNumber: 2, indexNumber: 3, runTimeTicks: 36_000_000_000))
        #expect(session.playState == RemotePlayState(
            positionTicks: 1_200_000_000, isPaused: false, isMuted: true, volumeLevel: 40, canSeek: true,
            audioStreamIndex: 2, subtitleStreamIndex: -1, mediaSourceID: "5b4c1e3a9d8f6a0bc2d3e4f5a6b7c8d9"))
        #expect(session.lastPlaybackCheckIn == JellyfinJSON.parseDate("2026-12-06T20:00:00.123Z"))
        #expect(sessions[1].nowPlayingItem == nil && sessions[1].playState == nil)
        let request = try #require(server.requests.first)
        #expect(request.httpMethod == "GET" && request.url?.path == "/jellyfin/Sessions")
        // With a limit in seconds a TV that stood at its Home for longer is left out, though a Play still reaches it.
        #expect(query(request) == ["controllableByUserId": "u1"])
        #expect(request.httpBody == nil)
        #expect(request.value(forHTTPHeaderField: "Authorization") == client(server).identity.authorization(token: "token"))
    }

    @Test func aSessionWithoutOptionalPlaybackFieldsStillDecodes() throws {
        struct Envelope: Decodable { let Data: [RemoteSessionInfo] }
        let sessions = try JellyfinJSON.decoder.decode(Envelope.self, from: sessionFixture("socket-sessions.json")).Data
        let session = try #require(sessions.first)
        #expect(session.client == "Jellyfin Web" && session.deviceName == "Firefox")
        #expect(session.supportedCommands.isEmpty && session.nowPlayingItem == nil)
        #expect(session.playState?.positionTicks == nil && session.lastPlaybackCheckIn == nil)
        #expect(SessionClient.controls(for: session) == [.play, .playPause, .nextTrack, .previousTrack, .stop])
    }

    @Test func sessionsAreNeverRequestedWithoutASignedInUser() async {
        let server = FakeTransport { _ in (200, Data("[]".utf8)) }
        await #expect(throws: JellyfinError.unauthorized) { try await client(server, userID: nil).sessions() }
        #expect(server.requests.isEmpty)
    }

    @Test func theUtcEndpointDecodesBothServerTimesAndMeasuresAnOffset() async throws {
        let server = FakeTransport { _ in (200, sessionFixture("session-utc-time.json")) }
        let time = try await client(server).utcTime()
        #expect(time.requestReceptionTime == JellyfinJSON.parseDate("2026-12-06T20:00:10.123Z"))
        #expect(time.responseTransmissionTime == JellyfinJSON.parseDate("2026-12-06T20:00:10.223Z"))
        let before = Date()
        let offset = try await client(server).clockOffset()
        let after = Date()
        let midpoint = time.requestReceptionTime.addingTimeInterval(time.responseTransmissionTime.timeIntervalSince(time.requestReceptionTime) / 2)
        #expect(offset >= midpoint.timeIntervalSince(after) && offset <= midpoint.timeIntervalSince(before))
        #expect(server.requests.count == 2)
        #expect(server.requests.allSatisfy {
            $0.httpMethod == "GET" && $0.url?.path == "/jellyfin/GetUtcTime" && query($0).isEmpty && $0.httpBody == nil
        })
    }

    @Test func playSendsOnlyTheItemAndResumeUnlessASourceWasPicked() async throws {
        let server = FakeTransport { _ in (204, Data()) }
        try await client(server).play(sessionID: "target", play: RemotePlay(itemIDs: ["item"], startPositionTicks: 900))
        try await client(server).play(sessionID: "target", play: RemotePlay(
            itemIDs: ["first", "episode"], startIndex: 1, startPositionTicks: 1200, mediaSourceID: "source",
            audioStreamIndex: 2, subtitleStreamIndex: -1))
        #expect(server.requests.count == 2)
        #expect(query(server.requests[0]) == ["playCommand": "PlayNow", "itemIds": "item", "startPositionTicks": "900"])
        #expect(query(server.requests[1]) == [
            "playCommand": "PlayNow", "itemIds": "episode", "startPositionTicks": "1200", "mediaSourceId": "source",
            "audioStreamIndex": "2", "subtitleStreamIndex": "-1", "startIndex": "0",
        ])
        // The copy alone says that it was picked, too.
        try await client(server).play(sessionID: "target", play: RemotePlay(itemIDs: ["item"], mediaSourceID: "source"))
        #expect(query(server.requests[2]) == [
            "playCommand": "PlayNow", "itemIds": "item", "startPositionTicks": "0", "mediaSourceId": "source", "startIndex": "0",
        ])
        #expect(server.requests.allSatisfy {
            $0.httpMethod == "POST" && $0.url?.path == "/jellyfin/Sessions/target/Playing" && $0.httpBody == nil
        })
    }

    @Test func everyPlaystateControlSendsItsPostAndSeekIsAbsolute() async throws {
        let server = FakeTransport { _ in (204, Data()) }
        let client = client(server)
        try await client.playPause(sessionID: "target")
        try await client.seek(sessionID: "target", ticks: 12_345_670_000)
        try await client.nextTrack(sessionID: "target")
        try await client.previousTrack(sessionID: "target")
        try await client.stop(sessionID: "target")
        #expect(server.requests.map { $0.url!.path } == ["PlayPause", "Seek", "NextTrack", "PreviousTrack", "Stop"].map {
            "/jellyfin/Sessions/target/Playing/\($0)"
        })
        for (index, request) in server.requests.enumerated() {
            #expect(request.httpMethod == "POST" && request.httpBody == nil)
            #expect(query(request) == (index == 1 ? ["seekPositionTicks": "12345670000"] : [:]))
        }
    }

    @Test func tracksAndVolumeSendStringArgumentsAndMuteUsesItsCommandPath() async throws {
        let server = FakeTransport { _ in (204, Data()) }
        let client = client(server)
        try await client.setAudioStream(sessionID: "target", index: 2)
        try await client.setSubtitleStream(sessionID: "target", index: 5)
        try await client.setSubtitleStream(sessionID: "target", index: nil)
        try await client.setVolume(sessionID: "target", volume: 40)
        try await client.toggleMute(sessionID: "target")
        let expected: [(String, [String: String])] = [
            ("SetAudioStreamIndex", ["Index": "2"]), ("SetSubtitleStreamIndex", ["Index": "5"]),
            ("SetSubtitleStreamIndex", ["Index": "-1"]), ("SetVolume", ["Volume": "40"]),
        ]
        for (request, command) in zip(server.requests, expected) {
            #expect(request.httpMethod == "POST" && request.url?.path == "/jellyfin/Sessions/target/Command")
            #expect(query(request).isEmpty)
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            let body = try #require(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? NSDictionary)
            #expect(body == ["Name": command.0, "Arguments": command.1] as NSDictionary)
        }
        let mute = try #require(server.requests.last)
        #expect(mute.httpMethod == "POST" && mute.url?.path == "/jellyfin/Sessions/target/Command/ToggleMute")
        #expect(query(mute).isEmpty && mute.httpBody == nil)
    }

    @Test func viewingAndMessagesCarryTheTitleAndTheNote() async throws {
        let server = FakeTransport { _ in (204, Data()) }
        try await client(server).view(sessionID: "target", itemType: "Movie", itemID: "item", itemName: "A & B?")
        try await client(server).message(sessionID: "target", header: "Moved to the TV", text: "Playing in the living room.")
        let view = server.requests[0]
        #expect(view.httpMethod == "POST" && view.url?.path == "/jellyfin/Sessions/target/Viewing")
        #expect(query(view) == ["itemType": "Movie", "itemId": "item", "itemName": "A & B?"])
        #expect(view.httpBody == nil)
        let note = server.requests[1]
        #expect(note.httpMethod == "POST" && note.url?.path == "/jellyfin/Sessions/target/Message")
        #expect(query(note).isEmpty)
        let body = try #require(JSONSerialization.jsonObject(with: note.httpBody ?? Data()) as? [String: String])
        #expect(body == ["Header": "Moved to the TV", "Text": "Playing in the living room."])
    }

    @Test func sessionRequestsKeepIdsInOnePathSegmentAndPropagateFailures() async throws {
        let server = FakeTransport { _ in (401, Data()) }
        await #expect(throws: JellyfinError.unauthorized) { try await client(server).stop(sessionID: "a/b?c") }
        #expect(server.requests.first?.url?.absoluteString == "https://jellyfin.example.com/jellyfin/Sessions/a%2Fb%3Fc/Playing/Stop")
        let broken = FakeTransport { _ in (200, Data("not json".utf8)) }
        await #expect(throws: JellyfinError.decoding) { try await client(broken).sessions() }
        let refused = FakeTransport { _ in (503, Data()) }
        await #expect(throws: JellyfinError.server(status: 503)) { try await client(refused).playPause(sessionID: "target") }
    }
}
