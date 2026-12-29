import Foundation
import KinofinKit
@testable import KinofinModels
import Testing

private func entry(
    _ id: String = "device", name: String = "Den", kind: RemoteTarget.Kind = .mac,
    open: Bool = true, item: RemoteNowPlayingItem? = nil, client: String = "Kinofin", deviceName: String? = nil,
    serverID: String = "server", plays: [String] = ["Video"], supportedCommands: [String] = []
) -> RememberedTargetEntry {
    if !open {
        return RememberedTargets.join([
            RememberedTarget(name: name, deviceID: id, kind: kind, lastSeen: Date(timeIntervalSince1970: 0)),
        ], live: [])[0]
    }
    let session = RemoteSessionInfo(
        id: "session-\(id)", userID: "owner", deviceID: id, deviceName: deviceName ?? name, client: client,
        playableMediaTypes: plays, supportedCommands: supportedCommands, nowPlayingItem: item)
    let target = RemoteTarget(name: name, deviceID: id, kind: kind, sessions: [TargetSession(serverID: serverID, session: session)])
    return RememberedTargets.join([], live: [target])[0]
}

@Suite struct DeviceSheetTests {
    @Test func movingPlaybackUsesDeviceSpecificRowsAndExplainsUnavailableTargets() {
        let mac = entry("mac", name: "Living Room", supportedCommands: ["Play"])
        let tv = entry("tv", name: "Living Room", kind: .tv, open: false)
        let web = entry("web", name: "Kitchen", kind: .other, client: "Jellyfin Web")
        let music = entry("music", name: "Study", kind: .other, client: "Finamp", plays: ["Audio"])
        let rows = DeviceSheetPresentation.moveRows(targets: [mac, tv, web, music], item: nil, serverName: "Home")
        #expect(rows.map(\.name) == ["Living Room, Mac", "Living Room, Apple TV", "Kitchen", "Study"])
        #expect(rows.map(\.glyph) == ["desktopcomputer", "appletv", "tv", "tv"])
        #expect(rows.map(\.isOtherPlayer) == [false, false, true, true])
        #expect(rows.map(\.isEnabled) == [true, false, true, false])
        let status = ["Idle", "Kinofin isn’t open", "Jellyfin Web, idle", "Can’t start playback on this device"]
        #expect(rows.map(\.status) == status)
        #expect(DeviceSheetPresentation.moveRows(targets: [], item: nil, serverName: "Home").isEmpty)
    }

    @Test func aPlayingEpisodeNamesItsShowSeasonAndEpisode() {
        let episode = RemoteNowPlayingItem(
            id: "episode", name: "Trojan's Horse", seriesName: "Severance", parentIndexNumber: 2, indexNumber: 5)
        #expect(DeviceSheetPresentation.status(for: entry(item: episode)) == "Playing Severance, S2, E5")
    }

    @Test func aPlayingFilmUsesItsTitle() {
        #expect(DeviceSheetPresentation.status(for: entry(item: RemoteNowPlayingItem(id: "film", name: "Arrival"))) == "Playing Arrival")
    }

    @Test func anOpenTargetWithoutPlaybackIsIdle() {
        #expect(DeviceSheetPresentation.status(for: entry()) == "Idle")
    }

    @Test func aClosedTVSaysKinofinIsNotOpenToo() {
        #expect(DeviceSheetPresentation.status(for: entry(kind: .tv, open: false)) == "Kinofin isn’t open")
    }

    @Test func aClosedMacOrIPadSaysKinofinIsNotOpen() {
        for kind in [RemoteTarget.Kind.mac, .iPad] {
            #expect(DeviceSheetPresentation.status(for: entry(kind: kind, open: false)) == "Kinofin isn’t open")
        }
    }

    @Test func anEpisodeWithoutBothNumbersUsesJustItsShowName() {
        let episode = RemoteNowPlayingItem(id: "episode", name: "Pilot", seriesName: "Severance", indexNumber: 1)
        #expect(DeviceSheetPresentation.status(for: entry(item: episode)) == "Playing Severance")
    }

    @Test func anOtherPlayerNamesTheDeviceAndPutsItsAppAndIdleStateBelow() {
        let target = entry(
            name: "Kitchen", kind: .other,
            client: "Jellyfin for Android TV", deviceName: "Kitchen", supportedCommands: ["Play"])
        let rows = DeviceSheetPresentation.rows(targets: [target], destination: .phone, idiom: .phone)
        #expect(rows[1].name == "Kitchen")
        #expect(rows[1].status == "Jellyfin for Android TV, idle")
        #expect(rows[1].glyph == "tv")
    }

    @Test func anOtherPlayerPutsItsAppAndPlayingEpisodeOnTheSecondLine() {
        let episode = RemoteNowPlayingItem(id: "episode", name: "Pilot", seriesName: "Severance", parentIndexNumber: 2, indexNumber: 5)
        let target = entry(
            name: "Kitchen", kind: .other, item: episode,
            client: "Jellyfin Web", deviceName: "Kitchen", supportedCommands: ["Play"])
        #expect(DeviceSheetPresentation.status(for: target) == "Jellyfin Web, playing Severance, S2, E5")
        let rows = DeviceSheetPresentation.rows(targets: [target], destination: .phone, idiom: .phone)
        #expect(rows[1].statusCaption?.leading == "Jellyfin Web, playing Severance")
        #expect(rows[1].statusCaption?.trailing == "S2, E5")
        #expect(DeviceSheetPresentation.name(for: target.target, among: [target]) == "Kitchen")
    }

    @Test func onlySameNamedTargetsGetTheirKindAsASuffix() {
        let mac = entry("mac", name: "Living Room")
        let tv = entry("tv", name: "Living Room", kind: .tv, open: false)
        let ipad = entry("ipad", name: "Kitchen", kind: .iPad)
        let targets = [mac, tv, ipad]
        #expect(DeviceSheetPresentation.name(for: mac.target, among: targets) == "Living Room, Mac")
        #expect(DeviceSheetPresentation.name(for: tv.target, among: targets) == "Living Room, Apple TV")
        let caption = DeviceSheetPresentation.nameCaption(for: tv.target, among: targets)
        #expect(caption.leading == "Living Room" && caption.trailing == "Apple TV")
        #expect(DeviceSheetPresentation.name(for: ipad.target, among: targets) == "Kitchen")
        #expect(DeviceSheetPresentation.name(for: mac.target, among: [mac, ipad]) == "Living Room")
    }

    @Test func emptyRowsOfferOnlyThisIPhoneAndKeepItSelected() {
        let rows = DeviceSheetPresentation.rows(targets: [], destination: .phone, idiom: .phone)
        #expect(rows.count == 1 && rows[0].name == "This iPhone")
        #expect(rows[0].destination == .phone && rows[0].isSelected)
        #expect(rows[0].status == nil && !rows[0].isOtherPlayer)
    }

    @Test func emptyRowsUseThisIPadAndItsGlyphOnAnIPad() {
        let rows = DeviceSheetPresentation.rows(targets: [], destination: .phone, idiom: .pad)
        #expect(rows.count == 1 && rows[0].name == "This iPad" && rows[0].glyph == "ipad")
        #expect(rows[0].isSelected)
    }

    /// A closed device chosen before stays checked, though it can't be chosen now.
    @Test func closedTargetsStayCheckedAndOtherPlayersKeepTheirOwnNames() {
        let tv = entry("tv", name: "Living Room", kind: .tv, open: false)
        let web = entry("web", name: "Kitchen", kind: .other, client: "Jellyfin Web", deviceName: "Kitchen")
        let rows = DeviceSheetPresentation.rows(targets: [tv, web], destination: .target(deviceID: "tv"), idiom: .phone)
        #expect(!rows[0].isSelected)
        #expect(rows[1].destination == .target(deviceID: "tv") && rows[1].isSelected && !rows[1].isEnabled)
        #expect(rows[2].name == "Kitchen" && rows[2].isOtherPlayer)
        #expect(Set(rows.map(\.id)).count == rows.count)
    }
}

@Suite struct DestinationTests {
    @Test func thisIPhoneHasItsOwnGlyphAndAnAccessibleDestinationLabel() {
        let button = DestinationPresentation(destination: .phone, targets: [entry()], idiom: .phone)
        #expect(button.glyph == "iphone" && button.label == "Playing on This iPhone")
    }

    @Test func thisIPadHasItsOwnGlyphAndAnAccessibleDestinationLabel() {
        let button = DestinationPresentation(destination: .phone, targets: [], idiom: .pad)
        #expect(button.glyph == "ipad" && button.label == "Playing on This iPad")
    }

    @Test func eachTargetKindHasItsGlyphAndItsNameInTheLabel() {
        let cases: [(RemoteTarget.Kind, String, String)] = [
            (.mac, "desktopcomputer", "Den Mac"), (.tv, "appletv", "Living Room"), (.iPad, "ipad", "Kitchen"),
            (.other, "tv", "Kitchen"),
        ]
        for (kind, glyph, name) in cases {
            let target = entry(name: name, kind: kind)
            let button = DestinationPresentation(destination: .target(deviceID: target.id), targets: [target], idiom: .phone)
            #expect(button.glyph == glyph && button.label == "Playing on \(name)")
        }
    }

    @Test func theDestinationLabelDisambiguatesSameNamedTargetsToo() {
        let targets = [entry("mac", name: "Living Room"), entry("tv", name: "Living Room", kind: .tv)]
        let button = DestinationPresentation(destination: .target(deviceID: "tv"), targets: targets, idiom: .phone)
        #expect(button.label == "Playing on Living Room, Apple TV")
    }

    /// Another player leaves no trace once it's off: Play plays here, so here is what's ticked and named.
    @Test func aChosenPlayerThatIsGoneLeavesThisDeviceTicked() {
        let gone = RemoteModel.Destination.target(deviceID: "missing")
        let rows = DeviceSheetPresentation.rows(targets: [entry()], destination: gone, idiom: .pad)
        #expect(rows.map(\.isSelected) == [true, false])
        let button = DestinationPresentation(destination: gone, targets: [entry()], idiom: .pad)
        #expect(button.glyph == "ipad" && button.label == "Playing on This iPad")
    }
}


@Suite struct DeviceSheetMoveTests {
    private let item = MergedItem(id: "film", copies: [ItemCopy(
        serverID: "server", item: BaseItem(id: "film", name: "Arrival", serverID: "server", type: "Movie"))])

    @Test func closedTargetsKeepTheirOpenKinofinReasonAndCannotBeChosenForAMove() {
        let source = entry("mac", item: RemoteNowPlayingItem(id: "film", name: "Arrival")).target
        let tv = entry("tv", kind: .tv, open: false)
        let mac = entry("other-mac", open: false)
        let rows = DeviceSheetPresentation.rows(
            targets: [tv, mac], destination: .phone, idiom: .phone, source: source, item: item, servingServerName: "Bristol")
        #expect(rows[1].status == "Kinofin isn’t open" && !rows[1].isEnabled)
        #expect(rows[2].status == "Kinofin isn’t open" && !rows[2].isEnabled)
        #expect(rows[0].isEnabled)
    }

    @Test func anOpenTargetWithoutACopyServerNamesTheSourcesServingServer() {
        let source = entry("mac", item: RemoteNowPlayingItem(id: "film", name: "Arrival")).target
        let ipad = entry("ipad", kind: .iPad, serverID: "other-server", supportedCommands: ["Play"])
        let row = DeviceSheetPresentation.rows(
            targets: [ipad], destination: .phone, idiom: .phone, source: source, item: item, servingServerName: "Bristol")[1]
        #expect(!row.isEnabled && row.status == "Not signed in to Bristol")
    }

    @Test func theSourceStaysCheckedAndItsOwnRowDoesNothing() {
        let source = entry("mac", item: RemoteNowPlayingItem(id: "film", name: "Arrival"))
        let row = DeviceSheetPresentation.rows(
            targets: [source], destination: .phone, idiom: .phone, source: source.target, item: item, servingServerName: "Bristol")[1]
        #expect(row.isSelected && row.isSource && row.isEnabled)
    }

    @Test func anEnabledCopyServerOrAnUnresolvedTitleCanBeChosen() {
        let source = entry("mac", item: RemoteNowPlayingItem(id: "film", name: "Arrival")).target
        let ipad = entry("ipad", kind: .iPad, supportedCommands: ["Play"])
        #expect(DeviceSheetPresentation.disabledReason(for: ipad, source: source, item: item, servingServerName: "Bristol") == nil)
        #expect(DeviceSheetPresentation.disabledReason(for: ipad, source: source, item: nil, servingServerName: "Bristol") == nil)
    }

    /// Home's device sheet, with nothing playing, treats a closed device as the title page's Play On does.
    @Test func aClosedDeviceCantBeChosenFromHomeEither() {
        let closed = entry("tv", kind: .tv, open: false)
        let row = DeviceSheetPresentation.rows(targets: [closed], destination: .phone, idiom: .phone)[1]
        #expect(!row.isEnabled && row.status == "Kinofin isn’t open")
    }

    /// A music player can't be chosen, with nothing playing too.
    @Test func aPlayerThatCantBeSentTitlesCantBeChosen() {
        let music = entry("music", kind: .other, client: "Finamp", plays: ["Audio"], supportedCommands: ["Play"])
        let row = DeviceSheetPresentation.rows(targets: [music], destination: .phone, idiom: .phone)[1]
        #expect(!row.isEnabled && row.status == "Can’t start playback on this device")
    }

    /// Each way a device can't take the title, in its own words.
    @Test func aMissingRouteSaysWhy() {
        let ipad = entry("ipad", kind: .iPad, supportedCommands: ["Play"])
        #expect(DeviceSheetPresentation.routeProblem(ipad.target, item: item, unreachable: [], serverName: "Bristol") == nil)
        #expect(DeviceSheetPresentation.routeProblem(ipad.target, item: item, unreachable: ["server"], serverName: "Bristol")
            == "Can’t reach Bristol")
        let elsewhere = entry("ipad", kind: .iPad, serverID: "other-server", supportedCommands: ["Play"])
        #expect(DeviceSheetPresentation.routeProblem(elsewhere.target, item: item, unreachable: [], serverName: "Bristol")
            == "Not signed in to Bristol")
        let noPlay = entry("ipad", kind: .iPad, plays: ["Audio"])
        #expect(DeviceSheetPresentation.routeProblem(noPlay.target, item: item, unreachable: [], serverName: "Bristol")
            == "Can’t start playback on this device")
        // Another player is sent a copy's own source, which this title's copy doesn't have.
        let web = entry("web", kind: .other, client: "Jellyfin Web", supportedCommands: ["Play"])
        #expect(DeviceSheetPresentation.routeProblem(web.target, item: item, unreachable: [], serverName: "Bristol")
            == "Can’t play this title from Bristol")
        let source = entry("mac", item: RemoteNowPlayingItem(id: "film", name: "Arrival")).target
        #expect(DeviceSheetPresentation.disabledReason(for: ipad, source: source, item: item, servingServerName: "Bristol",
            unreachable: ["server"]) == "Can’t reach Bristol")
        #expect(DeviceSheetPresentation.emptyMessage.contains("other Jellyfin players"))
    }
}
