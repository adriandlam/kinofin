// This Mac as a remote's target: a Play resolved across both servers, commands routed to the player, and
// the reports a remote's controls follow.
import AVFoundation
import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

@testable import KinofinUI

private let bristol = Account(
    serverID: "s1", serverName: "bristol", baseURL: URL(string: "https://a.example.com")!, userID: "u1",
    userName: "alex",
    primaryImageTag: nil)
private let edinburgh = Account(
    serverID: "s2", serverName: "edinburgh", baseURL: URL(string: "https://b.example.com")!, userID: "u9",
    userName: "alex",
    primaryImageTag: nil)

private let hdr = DisplayCapabilities(supportsHDR: true, maxHeight: 2160)
private let sdr = DisplayCapabilities(supportsHDR: false, maxHeight: 1080)

private struct Page: Encodable {
    let items: [BaseItem]
    var total: Int { items.count }
    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(items, forKey: .items)
        try c.encode(total, forKey: .total)
    }
    enum CodingKeys: String, CodingKey {
        case items = "Items"
        case total = "TotalRecordCount"
    }
}

private func video(hdr: Bool) -> MediaStream {
    hdr
        ? MediaStream(type: "Video", index: 0, videoRange: "HDR", videoRangeType: "HDR10", width: 3840, height: 2160)
        : MediaStream(type: "Video", index: 0, videoRange: "SDR", videoRangeType: "SDR", width: 1920, height: 1080)
}

private let tracks = [
    MediaStream(type: "Audio", index: 1, codec: "eac3", language: "eng"),
    MediaStream(type: "Audio", index: 2, codec: "ac3", language: "fre"),
    MediaStream(type: "Subtitle", index: 3, codec: "subrip", language: "eng"),
]

/// A title on one server: one file, 4K HDR or 1080p SDR.
private func title(
    _ id: String, _ name: String, type: String = "Movie", server: String, hdr: Bool, ids: [String: String]
) -> BaseItem {
    var item = BaseItem(id: id, name: name, serverID: server, type: ItemKind(rawValue: type))
    item.productionYear = 2024
    item.providerIDs = ids
    item.userData = UserData(playbackPositionTicks: 12 * minute, lastPlayedDate: .now)
    if type != "Series" {
        item.mediaSources = [
            MediaSource(
                id: "ms-\(id)", container: "mkv", supportsDirectPlay: true, mediaStreams: [video(hdr: hdr)] + tracks)
        ]
    }
    return item
}

/// Two servers by host: an item by ID, a search by type, a show's episodes. Everything else isn't there.
private func servers(_ held: [String: [BaseItem]]) -> FakeTransport {
    FakeTransport { request in
        let items = held[request.url?.host() ?? ""] ?? []
        let path = request.url?.path ?? ""
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if path == "/Items" {
            let type = query.first { $0.name == "includeItemTypes" }?.value
            return (200, json(Page(items: items.filter { $0.type.rawValue == type })))
        }
        if path.hasPrefix("/Shows/"), path.hasSuffix("/Episodes") {
            let show = path.split(separator: "/")[1]
            return (200, json(Page(items: items.filter { $0.seriesID == String(show) })))
        }
        if path.hasPrefix("/Items/"), let item = items.first(where: { path == "/Items/\($0.id)" }) {
            return (200, json(item))
        }
        return (path.hasPrefix("/Sessions") ? 204 : 404, Data())
    }
}

@MainActor private func library(_ transport: any HTTPTransport, folder: URL, display: DisplayCapabilities = hdr) async
    -> LibraryModel
{
    let store = AccountStore(
        file: folder.appending(path: "accounts.json"),
        credentials: CredentialStore(keychain: FakeKeychain(), service: "t"))
    for account in [bristol, edinburgh] { await store.add(account, token: "T-\(account.serverID)") }
    let library = makeLibrary(
        accounts: store, identity: ClientIdentity(deviceID: "D1", deviceName: "Den"), transport: transport,
        cache: HomeCache(file: folder.appending(path: "home.json")),
        imageCache: DiskImageCache(directory: folder.appending(path: "images")))
    library.display = { display }
    await library.loadAccounts()
    return library
}

private let film = ["Tmdb": "603"]
private let bristolFilm = title("t1", "The Long Voyage", server: "s1", hdr: false, ids: film)
private let edinburghFilm = title("v1", "The Long Voyage", server: "s2", hdr: true, ids: film)

/// The acceptance case: a Play through the 1080p server plays the 4K HDR copy on an HDR Mac, from where it was sent.
@MainActor @Test func aPlayThroughThe1080pServerPlaysThe4KHDRCopy() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = servers(["a.example.com": [bristolFilm], "b.example.com": [edinburghFilm]])
    let library = await library(transport, folder: folder)
    await library.playRemote(RemotePlay(itemIDs: ["t1"], startPositionTicks: 30 * minute), from: "s1")
    let playing = try #require(library.playing)
    #expect(playing.copy.serverID == "s2" && playing.copy.isHDR)
    #expect(playing.start == .resume(30 * minute))
    #expect(playing.copies.count == 2 && playing.audio == nil && playing.subtitle == nil)
}

/// Without a start sent, the beginning: jellyfin-web's Play from Beginning sends none (it drops a 0), and Jellyfin's
/// own players start at 0 then. A resume is always sent with its position.
@MainActor @Test func aPlayWithoutAStartStartsAtTheBeginning() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = await library(
        servers(["a.example.com": [bristolFilm], "b.example.com": [edinburghFilm]]), folder: folder)
    await library.playRemote(RemotePlay(itemIDs: ["t1"]), from: "s1")
    let playing = try #require(library.playing)
    #expect(playing.copy.isHDR && playing.start == .resume(0))
    await library.playRemote(RemotePlay(itemIDs: ["t1"], mediaSourceID: "ms-t1"), from: "s1")
    #expect(library.playing?.start == .resume(0))
}

/// jellyfin-web's page sends its Version menu's value, and its track menus', with every Play, even when the title has
/// one file and there was nothing to pick: that is no pick, and the 4K HDR copy plays with this Mac's own tracks.
@MainActor @Test func jellyfinWebsOnlyVersionIsNotAPick() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = await library(
        servers(["a.example.com": [bristolFilm], "b.example.com": [edinburghFilm]]), folder: folder)
    await library.playRemote(
        RemotePlay(
            itemIDs: ["t1"], startPositionTicks: 30 * minute, mediaSourceID: "ms-t1", audioStreamIndex: 1,
            subtitleStreamIndex: -1),
        from: "s1")
    let playing = try #require(library.playing)
    #expect(playing.copy.serverID == "s2" && playing.copy.isHDR && playing.start == .resume(30 * minute))
    #expect(playing.audio == nil && playing.subtitle == nil)
}

@MainActor @Test func anSDRMacPlaysTheSDRCopy() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = await library(
        servers(["a.example.com": [bristolFilm], "b.example.com": [edinburghFilm]]), folder: folder, display: sdr)
    await library.playRemote(RemotePlay(itemIDs: ["v1"]), from: "s2")
    #expect(library.playing?.copy.serverID == "s1")
}

/// A copy picked on the remote, from a title with versions to pick from, is played exactly, with the tracks picked
/// with it.
@MainActor @Test func anExplicitCopyIsObeyed() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    var versions = bristolFilm
    versions.mediaSources = (versions.mediaSources ?? []) + [
        MediaSource(id: "ms-t1-b", container: "mkv", supportsDirectPlay: true, mediaStreams: [video(hdr: false)] + tracks)
    ]
    let library = await library(
        servers(["a.example.com": [versions], "b.example.com": [edinburghFilm]]), folder: folder)
    library.quality = .limit(8_000_000)
    await library.playRemote(
        RemotePlay(
            itemIDs: ["t1"], startPositionTicks: 0, mediaSourceID: "ms-t1", audioStreamIndex: 2, subtitleStreamIndex: -1
        ),
        from: "s1")
    let playing = try #require(library.playing)
    #expect(playing.copy.serverID == "s1" && playing.copy.source.id == "ms-t1" && playing.start == .resume(0))
    #expect(playing.audio == 2 && playing.subtitle == -1 && library.quality == nil)
}

/// The other server doesn't hold it: what was sent plays.
@MainActor @Test func aMissedMergePlaysTheItemAsSent() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = await library(servers(["a.example.com": [bristolFilm]]), folder: folder)
    await library.playRemote(RemotePlay(itemIDs: ["t1"]), from: "s1")
    #expect(library.playing?.copy.serverID == "s1")
}

/// An episode's copies come through its show: the 4K HDR one on the other server plays.
@MainActor @Test func anEpisodeResolvesThroughItsShow() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    func episode(_ id: String, server: String, show: String, hdr: Bool) -> BaseItem {
        var e = title(id, "The Second Tide", type: "Episode", server: server, hdr: hdr, ids: ["Tvdb": "e-1002"])
        (e.seriesID, e.seriesName, e.parentIndexNumber, e.indexNumber) = (show, "Harbour Lights", 1, 2)
        return e
    }
    let show = ["Tmdb": "1399"]
    let transport = servers([
        "a.example.com": [
            title("show1", "Harbour Lights", type: "Series", server: "s1", hdr: false, ids: show),
            episode("e1", server: "s1", show: "show1", hdr: false),
        ],
        "b.example.com": [
            title("show2", "Harbour Lights", type: "Series", server: "s2", hdr: true, ids: show),
            episode("e9", server: "s2", show: "show2", hdr: true),
        ],
    ])
    let library = await library(transport, folder: folder)
    await library.playRemote(RemotePlay(itemIDs: ["e1"]), from: "s1")
    let playing = try #require(library.playing)
    #expect(playing.copy.serverID == "s2" && playing.copy.itemID == "e9" && playing.copy.isHDR)
}

/// A sleep that never ends until cancelled: nothing runs on a timer.
private let forever: @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .seconds(3600)) }

/// End to end: both servers' sockets open with capabilities; a Play on either is played and the window brought forward;
/// a message is a corner card; Stop closes the player.
@MainActor @Test func commandsFromEitherSocketReachTheLibrary() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let sent = title("4a3b0d2f8c7e5f9ab1c2d3e4f5a6b7c8", "The Long Voyage", server: "s1", hdr: false, ids: film)
    let transport = servers(["a.example.com": [sent], "b.example.com": [edinburghFilm]])
    let library = await library(transport, folder: folder)
    let sockets = FakeSockets()
    var raised = 0
    let remote = RemoteControl(open: sockets.open, sleep: forever) { raised += 1 }
    remote.library = library
    remote.sync(library.remoteClients)
    await waitUntil { sockets.opened.count == 2 }
    #expect(Set(sockets.opened.compactMap { $0.request.url?.host() }) == ["a.example.com", "b.example.com"])
    for socket in sockets.opened {
        socket.push(String(decoding: Fixture.data("socket-forcekeepalive.json"), as: UTF8.self))
    }
    await waitUntil { transport.requests.filter { $0.url?.path == "/Sessions/Capabilities/Full" }.count == 2 }

    let throughBristol = try #require(sockets.opened.first { $0.request.url?.host() == "a.example.com" })
    throughBristol.push(String(decoding: Fixture.data("socket-play.json"), as: UTF8.self))
    await waitUntil { library.playing != nil && raised == 1 }
    #expect(library.playing?.copy.serverID == "s2")

    let asked = { transport.requests.filter { $0.url?.path == "/UserItems/Resume" }.count }
    let before = asked()
    // Heard while something plays here, a change waits for the end, when Home asks again anyway.
    throughBristol.push(#"{"MessageType":"UserDataChanged","Data":{"UserId":"u1","UserDataList":[]}}"#)
    throughBristol.push(String(decoding: Fixture.data("socket-general-message.json"), as: UTF8.self))
    await waitUntil { !library.cards.cards.isEmpty }
    #expect(library.cards.cards.last?.title == "Moved to the TV")
    try await Task.sleep(for: .milliseconds(50))
    #expect(asked() == before)

    let throughEdinburgh = try #require(sockets.opened.first { $0.request.url?.host() == "b.example.com" })
    throughEdinburgh.push(#"{"MessageType":"Playstate","Data":{"Command":"Stop"}}"#)
    await waitUntil { library.playing == nil && asked() == before + 2 }

    // Watched on another device: Home asks again.
    await library.homeModel.settled()
    throughBristol.push(#"{"MessageType":"UserDataChanged","Data":{"UserId":"u1","UserDataList":[]}}"#)
    await waitUntil { asked() == before + 4 }

    // Watched here: Home was asked as the player closed, and the server's word of the same title asks nothing.
    await library.homeModel.settled()
    await library.titles.wait(nil, itemID: sent.id, server: try #require(library.detailServers.first { $0.id == "s1" }))
    await library.refreshHome()
    #expect(asked() == before + 6)
    throughBristol.push(#"{"MessageType":"UserDataChanged","Data":{"UserId":"u1","UserDataList":[{"ItemId":"\#(sent.id)"}]}}"#)
    throughBristol.push(#"{"MessageType":"UserDataChanged","Data":{"UserId":"u1","UserDataList":[{"ItemId":"another"}]}}"#)
    await waitUntil { asked() == before + 8 }
    await library.homeModel.settled()
    #expect(asked() == before + 8)

    // Kept for a channel after Switch User, a connection is the last person's: their remotes have no say here.
    let last = JellyfinClient(
        baseURL: URL(string: "https://a.example.com")!, identity: ClientIdentity(deviceID: "D1", deviceName: "Den"),
        token: "T", userID: "another", transport: transport)
    remote.sync([("s1", last)])
    await waitUntil { sockets.opened.count == 3 }
    let cards = library.cards.cards.map(\.id)
    sockets.opened.last?.push(String(decoding: Fixture.data("socket-general-message.json"), as: UTF8.self))
    try await Task.sleep(for: .milliseconds(50))
    #expect(library.cards.cards.map(\.id) == cards)

    remote.sync([])
    await waitUntil { sockets.opened.allSatisfy(\.isClosed) }
    #expect(!remote.isRunning)
}

// MARK: The player

private let copy = PlayableCopy(
    serverID: "s1", serverName: "bristol", itemID: "i1",
    source: MediaSource(id: "m1", container: "mkv", mediaStreams: [video(hdr: false)] + tracks))

@MainActor private func player(
    picked: (audio: Int?, subtitle: Int?) = (nil, nil), prefs: Preferences? = nil,
    sleep: @escaping @Sendable (Duration) async throws -> Void = forever
) async throws
    -> (PlayerModel, FakeTransport)
{
    let transport = FakeTransport { request in
        if request.url?.path.hasSuffix("/PlaybackInfo") == true {
            return (200, Fixture.data("playbackinfo-remux.json"))
        }
        return (204, Data())
    }
    let client = JellyfinClient(
        baseURL: URL(string: "https://a.example.com")!, identity: ClientIdentity(deviceID: "D1", deviceName: "Den"),
        token: "T",
        userID: "u1", transport: transport)
    let prefs =
        try prefs ?? Preferences(defaults: #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)")))
    let model = PlayerModel(
        copy: copy, client: client, start: .resume(nil), prefs: prefs, tracks: picked, sleep: sleep,
        makePlayer: { _ in AVPlayer() })
    await model.start()
    #expect(model.player != nil)
    return (model, transport)
}

private func progress(_ transport: FakeTransport) -> [[String: Any]] {
    transport.requests.filter { $0.url?.path == "/Sessions/Playing/Progress" }.compactMap {
        try? JSONSerialization.jsonObject(with: $0.httpBody ?? Data()) as? [String: Any]
    }
}

/// Every change is reported at once, with the volume and mute a remote shows; a burst settles into its last state.
@MainActor @Test func changesAreReportedAtOnce() async throws {
    let (model, transport) = try await player()
    let started = try #require(
        transport.requests.first { $0.url?.path == "/Sessions/Playing" }.flatMap {
            try JSONSerialization.jsonObject(with: $0.httpBody ?? Data()) as? [String: Any]
        })
    #expect(
        started["CanSeek"] as? Bool == true && started["IsMuted"] as? Bool == false
            && started["VolumeLevel"] as? Int == 100)
    #expect(progress(transport).isEmpty)
    model.remote(.setVolume(40), from: "s1")
    await waitUntil { progress(transport).last?["VolumeLevel"] as? Int == 40 }
    model.remote(.mute, from: "s2")
    await waitUntil { progress(transport).last?["IsMuted"] as? Bool == true }
    model.remote(.pause, from: "s1")
    await waitUntil { progress(transport).last?["IsPaused"] as? Bool == true }
    #expect(!model.isPlaying && model.muted && model.volume == 0.4)
    model.remote(.toggleMute, from: "s1")
    model.remote(.volumeUp, from: "s1")
    await waitUntil {
        progress(transport).last?["IsMuted"] as? Bool == false && progress(transport).last?["VolumeLevel"] as? Int == 45
    }
    await model.stop()
}

/// Seek is absolute; Rewind and FastForward move by Settings' step.
@MainActor @Test func seeksLand() async throws {
    let (model, _) = try await player()
    model.remote(.seek(ticks: 600 * PlaybackClock.tick), from: "s2")
    #expect(model.time == 600)
    model.remote(.rewind, from: "s1")
    #expect(model.time == 595)
    model.remote(.fastForward, from: "s1")
    model.remote(.fastForward, from: "s1")
    #expect(model.time == 605)
    await model.stop()
}

/// Track indexes belong to the copy's server: the same command through the other server is not this copy's.
@MainActor @Test func tracksComeOnlyThroughTheServingServer() async throws {
    let (model, transport) = try await player(picked: (1, nil),
        sleep: { if $0 != PlayerModel.trackSettle { try await forever($0) } })
    let before = model.audioIndex
    model.remote(.audio(2), from: "s2")
    #expect(model.audioIndex == before)
    model.remote(.audio(2), from: "s1")
    func opens() -> [URLRequest] { transport.requests.filter { $0.url?.path.hasSuffix("/PlaybackInfo") == true } }
    await waitUntil { opens().count == 2 && model.audioIndex == 2 }
    let body = try #require(opens().last?.httpBody)
    #expect((try JSONSerialization.jsonObject(with: body) as? [String: Any])?["AudioStreamIndex"] as? Int == 2)
    model.remote(.subtitle(3), from: "s1")
    #expect(model.subtitleIndex == 3)
    model.remote(.subtitle(nil), from: "s1")
    #expect(model.subtitleIndex == nil)
    await model.stop()
}

/// Tracks picked on the remote with a copy win over the defaults; -1 is subtitles off.
@MainActor @Test func pickedTracksWinOverTheDefaults() async throws {
    let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)")))
    prefs.subtitlesOn = true
    prefs.subtitleLanguage = "eng"
    let (defaults, _) = try await player(prefs: prefs)
    #expect(defaults.subtitleIndex == 3 && defaults.audioIndex != 2)
    await defaults.stop()
    let (picked, _) = try await player(picked: (2, -1), prefs: prefs)
    #expect(picked.audioIndex == 2 && picked.subtitleIndex == nil)
    await picked.stop()
}

/// PreviousTrack restarts past 5 s; within them, the episode before, when there is one.
@Test func previousTrackRule() {
    func episode(_ id: String, _ number: Int) -> BaseItem {
        var e = BaseItem(id: id, name: id, serverID: "s1", type: "Episode")
        (e.parentIndexNumber, e.indexNumber) = (1, number)
        return e
    }
    let episodes = [episode("e1", 1), episode("e2", 2)]
    #expect(PlayerPolicy.previous(at: 3, item: episodes[1], episodes: episodes)?.id == "e1")
    #expect(PlayerPolicy.previous(at: 40, item: episodes[1], episodes: episodes) == nil)
    #expect(PlayerPolicy.previous(at: 3, item: episodes[0], episodes: episodes) == nil)
    #expect(
        PlayerPolicy.previous(at: 3, item: BaseItem(id: "m", name: "m", serverID: "s1", type: "Movie"), episodes: [])
            == nil)
}

/// A title added to a server comes onto Home by itself, and only its own server is asked. Not behind another app, where
/// nobody sees it: Home asks as Kinofin comes to the front, however lately it was asked. Nor under a film: it asks as
/// that goes into Picture in Picture, and then Home is there beside it.
@MainActor @Test func aTitleAddedHasHomeAskAgain() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = FakeTransport { request in
        let isHome = ["/UserItems/Resume", "/Shows/NextUp", "/UserViews"].contains(request.url?.path)
        return isHome ? (200, json(Page(items: []))) : (404, Data())
    }
    let library = await library(transport, folder: folder)
    let remote = RemoteControl(open: FakeSockets().open, sleep: forever) {}
    remote.library = library
    await library.refreshHome()
    let asked = { transport.requests.filter { $0.url?.path == "/UserItems/Resume" }.count }
    let before = asked()
    remote.handle(.libraryChanged, from: "s1")
    try await Task.sleep(for: .milliseconds(50))
    #expect(asked() == before)
    library.health.setForeground(true)
    for _ in 0..<2 {
        await library.refreshHome(unlessFresh: true)
        #expect(asked() == before + 2)
    }
    remote.handle(.libraryChanged, from: "s1")
    await waitUntil { asked() == before + 3 }

    library.playing = LibraryModel.PlayRequest(
        item: BaseItem(id: "i1", name: "x", serverID: "s1", type: "Movie"), copy: copy, start: .resume(nil))
    remote.handle(.libraryChanged, from: "s1")
    try await Task.sleep(for: .milliseconds(50))
    #expect(asked() == before + 3)
    library.playerMinimized = true
    await waitUntil { asked() == before + 5 }
    await library.homeModel.settled()
    remote.handle(.libraryChanged, from: "s1")
    await waitUntil { asked() == before + 6 }
}

/// The router hands playback commands to the player on screen, from either server; with nothing playing, nothing.
@MainActor @Test func theRouterDrivesThePlayerOnScreen() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = await library(servers([:]), folder: folder)
    let (model, _) = try await player()
    let remote = RemoteControl(open: FakeSockets().open, sleep: forever) {}
    remote.library = library
    library.activePlayer = model
    remote.handle(.setVolume(30), from: "s2")
    #expect(model.volume == 1, "nothing is playing in the library")
    library.playing = LibraryModel.PlayRequest(
        item: BaseItem(id: "i1", name: "x", serverID: "s1", type: "Movie"), copy: copy, start: .resume(nil))
    remote.handle(.setVolume(30), from: "s2")
    #expect(abs(model.volume - 0.3) < 0.001)
    // A Play that isn't found leaves this one to close at its end, as before.
    await library.playRemote(RemotePlay(itemIDs: ["gone"]), from: "s1")
    #expect(library.cards.cards.count == 1 && !model.session.findsNext)
    await model.stop()
}

/// A Stop sent while a Play is still finding its copies wins: the title doesn't start after it.
@MainActor @Test func aStopDuringAPlaysLookupWins() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let gate = GatedTransport(servers(["a.example.com": [bristolFilm], "b.example.com": [edinburghFilm]]))
    let library = await library(gate, folder: folder)
    gate.hold { $0.url?.host() == "b.example.com" }
    let play = Task { await library.playRemote(RemotePlay(itemIDs: ["t1"], startPositionTicks: 30 * minute), from: "s1") }
    await gate.untilHeld()
    library.closePlayer()
    gate.open()
    await play.value
    #expect(library.playing == nil)
}

/// Two Plays close together: the later one plays, though the earlier one's lookups land after it.
@MainActor @Test func theLaterOfTwoPlaysWins() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let other = title("t2", "Quiet Harbour", server: "s1", hdr: false, ids: ["Tmdb": "604"])
    let gate = GatedTransport(servers(["a.example.com": [bristolFilm, other], "b.example.com": [edinburghFilm]]))
    let library = await library(gate, folder: folder)
    gate.hold { $0.url?.host() == "b.example.com" }
    let first = Task { await library.playRemote(RemotePlay(itemIDs: ["t1"]), from: "s1") }
    await gate.untilHeld()
    gate.hold { _ in false }
    await library.playRemote(RemotePlay(itemIDs: ["t2"]), from: "s1")
    #expect(library.playing?.item.id == "t2")
    gate.open()
    await first.value
    #expect(library.playing?.item.id == "t2")
}

/// Sockets reconnect only on a move to another network, never on the system's other reports about the same one.
@Test func onlyAnotherNetworkReconnects() {
    let home = NetworkState(up: true, network: "en0 wifi,192.0.2.1")
    #expect(!RemoteControl.moved(from: nil, to: home), "the network it starts on")
    #expect(!RemoteControl.moved(from: home, to: home))
    #expect(!RemoteControl.moved(from: home, to: NetworkState(up: false, network: "")))
    #expect(RemoteControl.moved(from: home, to: NetworkState(up: true, network: "en1 wiredEthernet,198.51.100.1")))
}
