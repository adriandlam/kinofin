import Foundation
@testable import KinofinKit
import KinofinTestSupport
import Testing

// Hand-written sessions fixtures; replace with captures from the throwaway server in dev/jellyfin.
private func sessions(_ name: String) throws -> [RemoteSessionInfo] {
    try JellyfinJSON.decoder.decode([RemoteSessionInfo].self, from: Fixture.data(name))
}

private func servers() throws -> [ServerSessions] {
    [
        ServerSessions(serverID: "bristol", userID: "u1", sessions: try sessions("sessions-bristol.json")),
        ServerSessions(serverID: "edinburgh", userID: "u2", sessions: try sessions("sessions-edinburgh.json")),
    ]
}

private func mac() throws -> RemoteTarget {
    try #require(SessionClient.merge(try servers(), deviceID: "phone-1").first { $0.deviceID == "mac-1" })
}

private func title() -> MergedItem {
    var bristol = BaseItem(id: "bristol-item", name: "The Long Voyage", serverID: "bristol", type: "Movie")
    bristol.userData = UserData(playbackPositionTicks: 100, lastPlayedDate: Date(timeIntervalSince1970: 10))
    var edinburgh = BaseItem(id: "edinburgh-item", name: bristol.name, serverID: "edinburgh", type: "Movie")
    edinburgh.userData = UserData(playbackPositionTicks: 200, lastPlayedDate: Date(timeIntervalSince1970: 20))
    return MergedItem(id: "title", copies: [
        ItemCopy(serverID: "bristol", item: bristol), ItemCopy(serverID: "edinburgh", item: edinburgh),
    ])
}

@Suite struct SessionClientTests {
    @Test func oneDeviceOnTwoServersBecomesOneTarget() throws {
        let targets = SessionClient.merge(try servers(), deviceID: "phone-1")
        #expect(targets.map(\.deviceID) == ["mac-1", "tv-1", "web-1", "ipad-1"])
        let target = try mac()
        #expect(target.name == "Den Mac" && target.kind == .mac)
        #expect(target.sessions.map(\.serverID) == ["bristol", "edinburgh"])
        #expect(target.servingServerID == "edinburgh")
        #expect(target.playState?.positionTicks == 1_200_000_000)
        #expect(target.nowPlayingItem?.name == "Arrival")
        #expect(targets.first { $0.deviceID == "tv-1" }?.kind == .tv)
        #expect(targets.last?.kind == .iPad)
        #expect(targets.first { $0.kind == .other }?.name == "Safari on MacBook")
    }

    @Test func aServerDownStillLeavesTheOtherServersTargets() throws {
        let targets = SessionClient.merge([try servers()[0]], deviceID: "phone-1")
        #expect(targets.map(\.deviceID) == ["mac-1", "tv-1", "web-1"])
        #expect(targets.first?.sessions.map(\.serverID) == ["bristol"])
        #expect(targets.first?.servingServerID == nil)
        #expect(SessionClient.merge([], deviceID: "phone-1").isEmpty)
    }

    @Test func aTargetSignedInToOnlyOneServerKeepsThatSession() throws {
        let tv = try #require(SessionClient.merge(try servers(), deviceID: "phone-1").first { $0.kind == .tv })
        #expect(tv.sessions.count == 1 && tv.sessions[0].serverID == "bristol")
        let route = try #require(SessionClient.playRoute(to: tv, item: title(), unreachable: []))
        #expect(route.destination.serverID == "bristol" && route.play.itemID == "bristol-item")
        #expect(SessionClient.playRoute(to: tv, item: title(), unreachable: ["bristol"]) == nil)
    }

    @Test func otherUsersThisDeviceAndPhonesNeverBecomeTargets() throws {
        let targets = SessionClient.merge(try servers(), deviceID: "mac-1")
        #expect(targets.map(\.deviceID) == ["tv-1", "web-1", "ipad-1"])
        var server = try servers()[0]
        server.sessions[0].deviceID = ""
        server.sessions[1].userID = nil
        server.sessions[2].supportsRemoteControl = nil
        #expect(SessionClient.merge([server], deviceID: "phone-1").isEmpty)
    }

    @Test func theLatestPlaybackCheckInChoosesTheServingServer() throws {
        var target = try mac()
        target.sessions[0].session.nowPlayingItem = target.nowPlayingItem
        target.sessions[0].session.lastPlaybackCheckIn = target.sessions[1].session.lastPlaybackCheckIn?.addingTimeInterval(1)
        #expect(target.servingServerID == "bristol")
        target.sessions[0].session.lastPlaybackCheckIn = target.sessions[1].session.lastPlaybackCheckIn
        #expect(target.servingServerID == "bristol", "ties keep account order")
    }

    @Test func playUsesTheServingServersItemAndTheMergedResumePoint() throws {
        let route = try #require(SessionClient.playRoute(to: try mac(), item: title(), unreachable: []))
        #expect(route.destination.serverID == "edinburgh")
        #expect(route.play == RemotePlay(itemIDs: ["edinburgh-item"], startPositionTicks: 200))
    }

    @Test func playFallsBackInAccountOrderToAReachableSessionWithACopy() throws {
        var target = try mac()
        target.sessions.insert(TargetSession(serverID: "no-copy", session: target.sessions[0].session), at: 0)
        let route = try #require(SessionClient.playRoute(to: target, item: title(), unreachable: ["edinburgh"]))
        #expect(route.destination.serverID == "bristol" && route.play.itemID == "bristol-item")
        target.sessions[1].session.nowPlayingItem = nil
        target.sessions[2].session.nowPlayingItem = nil
        #expect(SessionClient.playRoute(to: target, item: title(), unreachable: [])?.destination.serverID == "bristol")
        #expect(SessionClient.playRoute(to: target, item: title(), unreachable: ["bristol", "edinburgh"]) == nil)
        let onlyBristol = MergedItem(id: "title", copies: [title().copies[0]])
        #expect(SessionClient.playRoute(to: try mac(), item: onlyBristol, unreachable: [])?.destination.serverID == "bristol")
    }

    @Test func anExplicitSourceAndItsTracksStayOnTheirServer() throws {
        let source = try JellyfinJSON.decoder.decode(MediaSource.self, from: Data(#"{"Id":"source","MediaStreams":[]}"#.utf8))
        let pick = PlayableCopy(serverID: "bristol", serverName: "Bristol", itemID: "bristol-item", source: source)
        let route = try #require(SessionClient.playRoute(
            to: try mac(), item: title(), unreachable: [], explicit: pick, audioStreamIndex: 2, subtitleStreamIndex: -1))
        #expect(route.destination.serverID == "bristol")
        #expect(route.play == RemotePlay(
            itemIDs: ["bristol-item"], startPositionTicks: 200, mediaSourceID: "source", audioStreamIndex: 2,
            subtitleStreamIndex: -1))
        #expect(SessionClient.playRoute(to: try mac(), item: title(), unreachable: ["bristol"], explicit: pick) == nil)
    }

    @Test func otherPlayersGetTheBestKnownSourceWithHDRFirst() throws {
        var target = try mac()
        target.kind = .other
        var item = title()
        var copy = item.copies[1].item
        copy.mediaSources = try JellyfinJSON.decoder.decode([MediaSource].self, from: Data(#"""
        [
            {"Id":"4k-sdr","MediaStreams":[{"Type":"Video","Index":0,"Width":3840,"Height":2160}]},
            {"Id":"1080-hdr","MediaStreams":[{"Type":"Video","Index":0,"Width":1920,"Height":1080,"VideoRange":"HDR"}]}
        ]
        """#.utf8))
        item.copies[1] = ItemCopy(serverID: "edinburgh", item: copy)
        #expect(SessionClient.playRoute(to: target, item: item, unreachable: [])?.play.mediaSourceID == "1080-hdr")
        #expect(SessionClient.playRoute(to: target, item: title(), unreachable: []) == nil, "fetch sources first")
    }

    @Test func otherPlayersChooseHDRFromTheSecondReachableServer() throws {
        var target = try mac()
        target.kind = .other
        target.sessions[0].session.nowPlayingItem = target.nowPlayingItem
        target.sessions[0].session.lastPlaybackCheckIn = target.sessions[1].session.lastPlaybackCheckIn?.addingTimeInterval(1)
        var item = title()
        for index in item.copies.indices {
            var copy = item.copies[index].item
            copy.mediaSources = [MediaSource(
                id: index == 0 ? "4k-sdr" : "1080-hdr", container: "mkv",
                mediaStreams: [MediaStream(
                    type: "Video", index: 0, videoRange: index == 0 ? "SDR" : "HDR",
                    width: index == 0 ? 3840 : 1920, height: index == 0 ? 2160 : 1080)])]
            item.copies[index] = ItemCopy(serverID: copy.serverID, item: copy)
        }
        #expect(target.servingServerID == "bristol")
        let route = try #require(SessionClient.playRoute(to: target, item: item, unreachable: []))
        #expect(route.destination.serverID == "edinburgh")
        #expect(route.play.itemID == "edinburgh-item" && route.play.mediaSourceID == "1080-hdr")
        #expect(SessionClient.playRoute(to: target, item: item, unreachable: ["edinburgh"])?.destination.serverID == "bristol")
        target.sessions[1].session.playableMediaTypes = ["Audio"]
        #expect(SessionClient.playRoute(to: target, item: item, unreachable: [])?.destination.serverID == "bristol")
        target.sessions.removeLast()
        #expect(SessionClient.playRoute(to: target, item: item, unreachable: [])?.destination.serverID == "bristol")
    }

    @Test func aChannelGoesByItsID() throws {
        let copies = title().copies.map { copy in
            var item = BaseItem(id: copy.item.id, name: "Harbour News", serverID: copy.serverID, type: .channel)
            item.userData = copy.item.userData
            return ItemCopy(serverID: copy.serverID, item: item)
        }
        let channel = MergedItem(id: "channel", copies: copies)
        var target = try mac()
        for kind in [RemoteTarget.Kind.mac, .other] {
            target.kind = kind
            let route = SessionClient.playRoute(to: target, item: channel, unreachable: [], startPositionTicks: 600)
            #expect(route?.destination.serverID == "bristol")
            #expect(route?.play == RemotePlay(itemIDs: ["bristol-item"], startPositionTicks: 0))
            let other = SessionClient.playRoute(to: target, item: channel, unreachable: ["bristol"])
            #expect(other?.destination.serverID == "edinburgh" && other?.play.itemIDs == ["edinburgh-item"])
            #expect(SessionClient.playRoute(to: target, item: channel, unreachable: ["bristol", "edinburgh"]) == nil)
        }
        let onlyEdinburgh = MergedItem(id: "channel", copies: [copies[1]])
        let route = SessionClient.playRoute(to: target, item: onlyEdinburgh, unreachable: [])
        #expect(route?.play.itemIDs == ["edinburgh-item"] && route?.destination.serverID == "edinburgh")
    }

    @Test func aStartPositionOverridesResumeForAutomaticAndExplicitPlay() throws {
        let target = try mac()
        let source = MediaSource(id: "source", container: "mkv")
        let pick = PlayableCopy(serverID: "bristol", serverName: "Bristol", itemID: "bristol-item", source: source)
        #expect(title().resumeTicks == 200)
        for start in [Int64(0), 600] {
            let automatic = try #require(SessionClient.playRoute(
                to: target, item: title(), unreachable: [], startPositionTicks: start))
            let explicit = try #require(SessionClient.playRoute(
                to: target, item: title(), unreachable: [], explicit: pick, startPositionTicks: start))
            #expect(automatic.play.startPositionTicks == start && explicit.play.startPositionTicks == start)
        }
    }

    @Test func playstateFallsBackButTrackCommandsStayWithTheServingSource() throws {
        let target = try mac()
        for control in [TargetControl.playPause, .seek, .nextTrack, .previousTrack, .stop, .audio, .subtitle] {
            #expect(SessionClient.commandRoute(to: target, control: control, unreachable: [])?.serverID == "edinburgh")
        }
        for control in [TargetControl.playPause, .seek, .nextTrack, .previousTrack, .stop] {
            #expect(SessionClient.commandRoute(to: target, control: control, unreachable: ["edinburgh"])?.serverID == "bristol")
        }
        for control in [TargetControl.audio, .subtitle] {
            #expect(SessionClient.commandRoute(to: target, control: control, unreachable: ["edinburgh"]) == nil)
        }
        #expect(SessionClient.commandRoute(to: target, control: .stop, unreachable: ["bristol", "edinburgh"]) == nil)
        var idle = target
        idle.sessions[1].session.nowPlayingItem = nil
        #expect(SessionClient.commandRoute(to: idle, control: .audio, unreachable: []) == nil)
    }

    /// The lists are what each app sends (SocketHandler.kt, dashboard.js and playon_service.dart, read 2026-12-28).
    @Test func jellyfinsOwnAppsArePlayedOnAndPausedThoughTheyDontListIt() {
        func controls(_ types: [String]?, _ commands: [String], canSeek: Bool = true) -> Set<TargetControl> {
            let session = RemoteSessionInfo(
                id: "s", userID: "u1", deviceID: "d", deviceName: "Living Room", client: "Jellyfin Android TV",
                playableMediaTypes: types, supportedCommands: commands, playState: RemotePlayState(canSeek: canSeek))
            return SessionClient.controls(for: session)
        }
        let transport: Set<TargetControl> = [.playPause, .nextTrack, .previousTrack, .stop, .seek]
        let androidTV = ["DisplayContent", "SetSubtitleStreamIndex", "SetAudioStreamIndex", "DisplayMessage"]
        let onTV: Set<TargetControl> = [.play, .audio, .subtitle, .displayContent, .displayMessage]
        #expect(controls(["Video", "Audio"], androidTV) == transport.union(onTV))
        #expect(controls(["Video", "Audio"], androidTV, canSeek: false).isDisjoint(with: [.seek, .volume]))
        let web = ["ToggleMute", "SetVolume", "SetAudioStreamIndex", "SetSubtitleStreamIndex", "PlayMediaSource"]
        let onWeb: Set<TargetControl> = [.play, .audio, .subtitle, .volume, .toggleMute]
        #expect(controls(["Audio", "Video"], web) == transport.union(onWeb))
        let finamp = controls(["Audio"], ["Play", "PlayState", "SetVolume"])
        #expect(finamp == transport.union([.volume]), "it plays music only")
        for unsaid in [nil, []] as [[String]?] { #expect(controls(unsaid, []) == transport.union([.play])) }
    }

    @Test func onlyAdvertisedControlsAreOfferedAndSeekingAlsoNeedsCanSeek() throws {
        var target = try mac()
        #expect(target.controls == Set(TargetControl.allCases))
        let tv = try #require(SessionClient.merge(try servers(), deviceID: "phone-1").first { $0.kind == .tv })
        #expect(tv.controls == [.play, .playPause, .nextTrack, .previousTrack, .stop, .displayContent])
        target.sessions[1].session.capabilities = nil
        #expect(target.controls == [.play, .playPause, .nextTrack, .previousTrack, .stop, .seek])
        target.sessions[0].session.capabilities = .init(supportedCommands: ["ToggleMute"])
        #expect(SessionClient.commandRoute(to: target, control: .volume, unreachable: []) == nil)
        var session = target.sessions[0].session
        session.supportsRemoteControl = false
        #expect(SessionClient.controls(for: session).isEmpty)
    }

    /// The time of the last report plays no part: the server moves the place on between two of them.
    @Test func playingPositionsCountFromWhenTheirListCameAndPausedOnesStayPut() throws {
        var session = try #require((try mac()).servingSession?.session)
        let checkIn = try #require(session.lastPlaybackCheckIn)
        func position(_ seconds: TimeInterval) -> Int64? {
            let arrival = checkIn.addingTimeInterval(8)
            return SessionClient.positionTicks(for: session, since: arrival, at: arrival.addingTimeInterval(seconds))
        }
        #expect(position(0) == 1_200_000_000 && position(5) == 1_250_000_000)
        #expect(position(-5) == 1_150_000_000, "a tap just before the list came")
        #expect(position(10_000) == 36_000_000_000 && position(-10_000) == 0)
        session.playState?.isPaused = true
        #expect(position(5) == 1_200_000_000)
        session.playState?.positionTicks = nil
        #expect(position(5) == nil)
    }

    @Test func theClockOffsetUsesBothServerTimesAndTheLocalRoundTrip() {
        let sent = Date(timeIntervalSince1970: 100)
        let time = ServerUtcTime(requestReceptionTime: sent.addingTimeInterval(31), responseTransmissionTime: sent.addingTimeInterval(32))
        #expect(SessionClient.clockOffset(time, sent: sent, received: sent.addingTimeInterval(3)) == 30)
    }
}
