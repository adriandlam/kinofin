import Foundation
import KinofinModels
import KinofinTestSupport
import Testing

@testable import KinofinKit

@Suite struct AwayPlaybackTests {
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func timelineClampsAndUsesExpectedEnd() throws {
        let state = AwayPlayback(deviceID: "mac", title: "Film", detail: "on Den", position: 40, duration: 100, paused: false, sampledAt: date)
        #expect(state.interval.lowerBound == date.addingTimeInterval(-40))
        #expect(state.expectedEnd == date.addingTimeInterval(60))
        #expect(state.fraction == 0.4)
        #expect(state.step == 10)
        #expect(try JSONDecoder().decode(AwayPlayback.self, from: JSONEncoder().encode(state)) == state)
        let invalid = AwayPlayback(deviceID: "mac", title: "", detail: "", position: .infinity, duration: .nan, paused: true, sampledAt: date)
        #expect(invalid.position == 0 && invalid.duration == 1)
        #expect(AwayPlayback(deviceID: "mac", title: "", detail: "", position: 200, duration: 100, paused: true, sampledAt: date).fraction == 1)
    }
    @Test func systemTilesAndTVsNeverGetDuplicateActivities() {
        #expect(AwayPlayback.permitsActivity(kind: .mac))
        #expect(AwayPlayback.permitsActivity(kind: .iPad))
        #expect(!AwayPlayback.permitsActivity(kind: .tv))
        #expect(!AwayPlayback.permitsActivity(kind: .other))
    }
    /// The server moves a playing device's place on by itself: the time since the last report is in it already.
    @Test func aPlayingTargetIsWhereTheServerSaysAndNotFurther() {
        let session = RemoteSessionInfo(id: "s", userID: "u", deviceID: "mac", deviceName: "Den", client: "Kinofin",
            nowPlayingItem: RemoteNowPlayingItem(id: "film", name: "Film", runTimeTicks: 1_000_000_000),
            playState: RemotePlayState(positionTicks: 400_000_000, isPaused: false), lastPlaybackCheckIn: date.addingTimeInterval(-8))
        let target = RemoteTarget(name: "Den", deviceID: "mac", kind: .mac, sessions: [TargetSession(serverID: "server", session: session)])
        #expect(AwayPlayback(target, at: date)?.position == 40)
        #expect(AwayPlayback(target, at: date, position: 480_000_000)?.position == 48)
    }
    /// It was a film of one second: a full bar, 0:01, and a card that was stale nearly all the time.
    @Test func aChannelHasNoLength() throws {
        let sessions = try JellyfinJSON.decoder.decode(
            [RemoteSessionInfo].self, from: Fixture.data("livetv-sessions-playing.json"))
        let session = TargetSession(serverID: "server", session: try #require(sessions.first))
        let target = RemoteTarget(name: "Den", deviceID: "mac", kind: .mac, sessions: [session])
        let state = try #require(AwayPlayback(target, at: date))
        #expect(state.title == "Harbour News" && !state.hasLength && state.expectedEnd == nil)
        #expect(try JSONDecoder().decode(AwayPlayback.self, from: JSONEncoder().encode(state)) == state)
        let film = AwayPlayback(
            deviceID: "mac", title: "Film", detail: "", position: 4, duration: 10, paused: false, sampledAt: date)
        #expect(film.hasLength)
    }
    /// A `.strm` file's card lost its skip buttons with the channel's, though its device can skip.
    @Test(arguments: [nil, "TV"]) func onlyAChannelHasNothingToSkipIn(channelType: String?) throws {
        let item = RemoteNowPlayingItem(id: "title", name: "Title", channelType: channelType)
        let session = RemoteSessionInfo(
            id: "s", userID: "u", deviceID: "mac", deviceName: "Den", client: "Kinofin", supportsRemoteControl: true,
            nowPlayingItem: item, playState: RemotePlayState(positionTicks: 0, canSeek: channelType == nil))
        let target = RemoteTarget(
            name: "Den", deviceID: "mac", kind: .mac, sessions: [TargetSession(serverID: "server", session: session)])
        let state = try #require(AwayPlayback(target, at: date))
        #expect(!state.hasLength && state.skips == (channelType == nil))
    }
    @Test func stoppedTargetsHaveNoDisplayState() {
        let target = RemoteTarget(name: "Den", deviceID: "mac", kind: .mac, sessions: [])
        #expect(AwayPlayback(target, at: date) == nil)
    }
    @Test func nowPlayingLinksRoundTripReservedCharacters() {
        let id = "Den / + ? & # 日本語"
        let url = NowPlayingLink.url(deviceID: id)
        #expect(url.scheme == "kinofin")
        #expect(NowPlayingLink.matches(url))
        #expect(NowPlayingLink.deviceID(url) == id)
        #expect(NowPlayingLink.matches(NowPlayingLink.url()))
        #expect(NowPlayingLink.deviceID(NowPlayingLink.url()) == nil)
        #expect(!NowPlayingLink.matches(URL(string: "https://now-playing")!))
        #expect(!NowPlayingLink.matches(URL(string: "kinofin://now-playing/extra")!))
        #expect(KinofinLink(url: url) == nil)
    }
    @Test func titleMatchKeepsMacLinkAndWords() {
        var item = BaseItem(id: "ep", name: "Night", serverID: "server", type: "Episode")
        item.seriesName = "Harbour Lights"; item.parentIndexNumber = 4; item.indexNumber = 7
        let match = TitleMatch(ItemCopy(serverID: "server", item: item))
        #expect(match.name == "Harbour Lights")
        #expect(match.detail == "S4, E7")
        #expect(match.link.url.absoluteString == "kinofin://item/server/ep")
    }
    /// Paused already, it is sent nothing: a TV that takes every Pause as Play/Pause would start.
    @Test(arguments: [false, true]) func pausePostsThenRefreshesWithoutAForegroundSocket(paused: Bool) async throws {
        let data = Data("""
            [{"Id":"session","UserId":"owner","DeviceId":"mac","DeviceName":"Den","Client":"Kinofin","SupportsRemoteControl":true,"Capabilities":{"SupportedCommands":["PlayState"]},"NowPlayingItem":{"Id":"film","Name":"Film","RunTimeTicks":1000000000},"PlayState":{"PositionTicks":400000000,"IsPaused":\(paused),"CanSeek":true}}]
            """.utf8)
        let transport = FakeTransport { request in
            request.httpMethod == "GET" ? (200, data) : (204, Data())
        }
        let client = JellyfinClient(baseURL: URL(string: "https://server.invalid")!, identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "token", userID: "owner", transport: transport)
        let result = try await AwayRemote.perform(.pause, deviceID: "mac", servers: [.init(id: "server", name: "Server", client: client)], step: 10)
        #expect(result?.id == "mac")
        #expect(transport.requests.map(\.httpMethod) == (paused ? ["GET", "GET"] : ["GET", "POST", "GET"]))
        #expect(paused || transport.requests[1].url?.path == "/Sessions/session/Playing/Pause")
    }
    /// The card may be old: Play sent to a device that is playing already would pause it. And a skip goes from where
    /// the film is once every server was asked: it plays on while one that is asleep is waited for. From there too
    /// where its server gives its length as 0 (`length`), which it doesn't know: both skips went to the start.
    @Test(arguments: [AwayCommand.back, .forward, .play], [(false, 100), (true, 100), (true, 0)])
    func transportButtonsUseTheConfiguredStep(_ command: AwayCommand, film: (paused: Bool, length: Int)) async throws {
        let (paused, length) = film
        struct Asleep: HTTPTransport {
            let other: FakeTransport
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                while other.requests.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
                try await Task.sleep(for: .milliseconds(500))
                throw JellyfinError.unreachable
            }
        }
        let data = Data("""
            [{"Id":"session","UserId":"owner","DeviceId":"mac","DeviceName":"Den","Client":"Kinofin","SupportsRemoteControl":true,"LastPlaybackCheckIn":"2026-12-06T20:00:00Z","Capabilities":{"SupportedCommands":["PlayState"]},"NowPlayingItem":{"Id":"film","Name":"Film","RunTimeTicks":\(length * 10_000_000)},"PlayState":{"PositionTicks":400000000,"IsPaused":\(paused),"CanSeek":true}}]
            """.utf8)
        let transport = FakeTransport { request in request.httpMethod == "GET" ? (200, data) : (204, Data()) }
        func server(_ id: String, _ transport: any HTTPTransport) -> SignedInServer {
            let phone = ClientIdentity(deviceID: "phone", deviceName: "Phone")
            let url = URL(string: "https://\(id).invalid")!
            let client = JellyfinClient(baseURL: url, identity: phone, token: "token", userID: "owner", transport: transport)
            return .init(id: id, name: id, client: client)
        }
        let servers = [server("bristol", transport), server("leeds", Asleep(other: transport))]
        _ = try await AwayRemote.perform(command, deviceID: "mac", servers: servers, step: 10)
        let sent = command != .play || paused
        #expect(transport.requests.map(\.httpMethod) == (sent ? ["GET", "POST", "GET"] : ["GET", "GET"]))
        guard let post = transport.requests.first(where: { $0.httpMethod == "POST" }) else { return }
        if command == .play { #expect(post.url?.path == "/Sessions/session/Playing/PlayPause") }
        else {
            #expect(post.url?.path == "/Sessions/session/Playing/Seek")
            let ticks = URLComponents(url: post.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "seekPositionTicks" }?.value
            let playedOn = try #require(ticks.flatMap { Int64($0) }) - (command == .back ? 300_000_000 : 500_000_000)
            #expect(paused ? playedOn == 0 : (1_000_000..<100_000_000).contains(playedOn))
        }
    }
    /// A press on the Lock Screen waited for every server in turn, ten seconds for one that is asleep.
    @Test(.timeLimit(.minutes(1))) func aServerThatIsAsleepDoesNotHoldUpAPress() async throws {
        struct Asleep: HTTPTransport {
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                try await Task.sleep(for: .seconds(3600))
                throw JellyfinError.unreachable
            }
        }
        func server(_ id: String, _ transport: any HTTPTransport) -> SignedInServer {
            .init(
                id: id, name: id,
                client: JellyfinClient(
                    baseURL: URL(string: "https://\(id).invalid")!,
                    identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "token", userID: "owner",
                    transport: transport))
        }
        @Sendable func session(_ playing: String) -> Data {
            Data(
                #"[{"Id":"session","UserId":"owner","DeviceId":"mac","DeviceName":"Den","Client":"Kinofin","SupportsRemoteControl":true,"Capabilities":{"SupportedCommands":["PlayState"]},\#(playing)"PlayState":{"PositionTicks":400000000,"IsPaused":false,"CanSeek":true}}]"#
                    .utf8)
        }
        // The Mac is signed in to both, and plays from one of them.
        let idle = FakeTransport { _ in (200, session("")) }
        let playing = FakeTransport {
            (
                $0.httpMethod == "GET" ? 200 : 204,
                session(#""NowPlayingItem":{"Id":"film","Name":"Film","RunTimeTicks":1000000000},"#)
            )
        }
        let servers = [server("cardiff", Asleep()), server("leeds", idle), server("bristol", playing)]
        let result = try await AwayRemote.perform(.pause, deviceID: "mac", servers: servers, step: 10)
        #expect(result?.nowPlayingItem?.name == "Film")
        #expect(playing.requests.map(\.httpMethod) == ["GET", "POST", "GET"])
        #expect(idle.requests.map(\.httpMethod) == ["GET"])
        // Servers that were away are brought back only when none that is there has the Mac playing, and nobody is asked twice.
        let again = try await AwayRemote.perform(.pause, deviceID: "mac", servers: [servers[2]], step: 10) {
            Issue.record("asked for the servers that were away")
            return servers
        }
        #expect(again?.id == "mac")
        let late = try await AwayRemote.perform(.pause, deviceID: "mac", servers: [servers[1]], step: 10) { servers }
        #expect(late?.nowPlayingItem?.name == "Film")
        #expect(idle.requests.map(\.httpMethod) == ["GET", "GET"])
        #expect(playing.requests.count == 9)
    }
    @Test func unreachableTargetDoesNotPost() async {
        let transport = FakeTransport { _ in (200, Data("[]".utf8)) }
        let client = JellyfinClient(baseURL: URL(string: "https://server.invalid")!, identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "token", userID: "owner", transport: transport)
        await #expect(throws: AwayError.self) {
            try await AwayRemote.perform(.pause, deviceID: "missing", servers: [.init(id: "server", name: "Server", client: client)], step: 10)
        }
        #expect(transport.requests.count == 1)
    }
}
