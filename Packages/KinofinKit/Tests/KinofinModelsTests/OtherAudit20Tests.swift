import Foundation
@testable import KinofinKit
@testable import KinofinModels
import KinofinTestSupport
import Testing

@MainActor @Suite struct OtherAudit20Tests {
    private func copy(_ server: String, _ id: String, type: String = "Movie") -> ItemCopy {
        ItemCopy(serverID: server, item: BaseItem(id: id, name: "Film", serverID: server, type: ItemKind(rawValue: type)))
    }

    @Test func aShortcutOpensTheCopyOnAServerThatAnswers() {
        let item = MergedItem(id: "a", copies: [copy("down", "a"), copy("up", "b")])
        #expect(CopyRule.reachable(item, down: ["down"])?.serverID == "up")
        #expect(CopyRule.reachable(item, down: [])?.serverID == "down")
        #expect(CopyRule.reachable(item, down: ["down", "up"])?.serverID == "down")
    }

    @Test func preferencesReadTheSkipDefaultsAndSavedValues() {
        let suite = "skip-\(UUID())"
        let defaults = testDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let player = Preferences(defaults: defaults)
        #expect(player.seekStep == 5 && player.bigSeekStep == 20)
        defaults.set(15, forKey: Preferences.Key.seekStep.rawValue)
        defaults.set(30, forKey: Preferences.Key.bigSeekStep.rawValue)
        #expect(player.seekStep == 15 && player.bigSeekStep == 30)
        #expect(PlaybackSettingsPresentation.bigStep(player.bigSeekStep, step: player.seekStep) == 30)
    }

    @Test func theShiftStepIsNeverSmallerThanThePlainOne() {
        #expect(PlaybackSettingsPresentation.bigStep(20, step: 10) == 20)
        #expect(PlaybackSettingsPresentation.bigStep(20, step: 30) == 60)
    }

    @Test func aMissedFetchPlaysTheChosenCopysOwnItemNotItsServersFirst() async throws {
        let transport = FakeTransport { _ in (404, Data()) }
        let client = JellyfinClient(baseURL: URL(string: "https://example.com")!, identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"),
            token: "token", userID: "user", transport: transport)
        let merged = MergedItem(id: "a", copies: [copy("s", "a"), copy("s", "b")])
        let picked = PlayableCopy(serverID: "s", serverName: "Server", itemID: "b",
            source: MediaSource(id: "b", container: "mp4", supportsDirectPlay: true))
        let playback = TouchPlayback()
        await playback.play(merged, explicit: picked, start: .resume(0), servers: [SignedInServer(id: "s", name: "Server", client: client)],
            down: [], display: .init(supportsHDR: false, maxHeight: 1080))
        #expect(try #require(playback.player).item.id == "b")
        await playback.close()
    }

    @Test func aHiddenSynopsisNamesAnEpisodeWithNoNumber() {
        var episode = BaseItem(id: "e9", name: "Later", serverID: "s", type: "Episode")
        episode.parentIndexNumber = 4; episode.indexNumber = 9
        var next = BaseItem(id: "e7", name: "Don’t Do Anything Rash", serverID: "s", type: "Episode")
        next.parentIndexNumber = 4
        #expect(Spoilers.touchSynopsis(for: episode, next: next) == "Synopsis hidden until you watch “Don’t Do Anything Rash”")
        next.indexNumber = 7
        #expect(Spoilers.touchSynopsis(for: episode, next: next) == Spoilers.synopsis(for: episode, next: next))
    }

    @Test func aWatchedStopWaitsWhenTheTokenExpiredOffline() async throws {
        let token = TraktToken(accessToken: "a", refreshToken: "r", expiresAt: Date().addingTimeInterval(-60), username: "expired-test")
        let secret = String(data: try JSONEncoder().encode(token), encoding: .utf8)!
        let folder = FileManager.default.temporaryDirectory.appending(path: "scrobble-\(UUID())")
        let trakt = TraktModel(app: TraktApp(clientID: "app", redirectURI: "kinofin://trakt"), secret: { secret }, setSecret: { _ in },
            transport: FakeTransport { _ in (503, Data()) }, servers: { [] }, defaults: testDefaults(suiteName: "scrobble-\(UUID())")!,
            queueFolder: folder)
        await trakt.load()
        var movie = BaseItem(id: "movie", name: "Movie", serverID: "s", type: "Movie")
        movie.providerIDs = ["Tmdb": "42"]
        trakt.scrobbler(for: movie, serverID: "s", userID: nil, offline: true)(.stop, 95)
        let file = folder.appending(path: "trakt-stops-\(Data("expired-test".utf8).base64EncodedString()).json")
        await waitUntil { FileManager.default.fileExists(atPath: file.path) }
        let pending = try JSONDecoder().decode([TraktScrobble].self, from: Data(contentsOf: file))
        #expect(pending.count == 1 && pending[0].progress == 95 && trakt.signedIn)
    }

    @Test func aDeviceNameWithNoLatinLettersIsSentAsTheClientsName() {
        let identity = ClientIdentity(deviceID: "d", deviceName: "爸爸的手机")
        #expect(identity.authorization(token: nil).contains(#"Device="\#(identity.clientName)""#))
        #expect(ClientIdentity(deviceID: "d", deviceName: "Alex’s Mac").authorization(token: nil).contains(#"Device="Alex's Mac""#))
    }

    @Test func soundReadsOneWayForEveryChannelCount() {
        func sound(_ channels: Int?, layout: String? = nil, codec: String = "dts") -> String? {
            var track = MediaStream(type: "Audio", index: 1, codec: codec, channels: channels)
            track.channelLayout = layout
            return NowPlayingVersion.sound(track)
        }
        #expect(sound(5, layout: "5.0(side)") == "DTS 5.0")
        #expect(sound(3, codec: "aac") == "AAC 2.1")
        #expect(sound(6, codec: "ac3") == "Dolby Digital 5.1")
        #expect(sound(4) == "DTS 4 Channels")
        #expect(sound(nil, layout: "5.1(side)") == "DTS 5.1")
    }

    @Test func tracksThatReadTheSameLanguageAreToldApart() {
        let audio = [MediaStream(type: "Audio", index: 1, language: "und"), MediaStream(type: "Audio", index: 2)]
        #expect(Set(audio.map { TrackLabels.label($0, among: audio) }).count == 2)
        let subtitles = [MediaStream(type: "Subtitle", index: 3, language: "fre"), MediaStream(type: "Subtitle", index: 4, language: "fra")]
        #expect(Set(subtitles.map { TrackLabels.label($0, among: subtitles) }).count == 2)
    }

    @Test func aFlushSkipsAChangeSupersededWhileItWasSending() async throws {
        let queue = StateQueue(file: FileManager.default.temporaryDirectory.appending(path: "queue-\(UUID()).json"))
        let first = copy("s", "one"), second = copy("s", "two")
        _ = await queue.apply(.favorite(true), to: [first, second]) { _ in throw JellyfinError.unreachable }
        let sent = Sent()
        await queue.flush(server: "s") { change in
            sent.add(change)
            // The heart turned off while the flush was still on the first title.
            if change.itemID == "one" { _ = await queue.apply(.favorite(false), to: [second]) { sent.add($0) } }
        }
        #expect(sent.changes.map { "\($0.itemID) \($0.kind)" } == ["one favorite(true)", "two favorite(false)"])
        #expect(await queue.pending.isEmpty)
    }

    @Test func aTilesMenuStopsADownloadComingInAndNamesForgetShort() {
        let item = MergedItem(id: "a", copies: [copy("s", "a")])
        for state: DownloadState in [.downloading, .queued, .paused] {
            let entries = TouchItemMenu.groups(for: item, place: .tile, facts: .init(download: .existing(state))).flatMap(\.entries)
            #expect(entries.contains(.stopDownload))
            #expect(!TouchItemMenu.groups(for: item, place: .page, facts: .init(download: .existing(state))).flatMap(\.entries).contains(.stopDownload))
        }
        #expect(TouchItemMenu.title(.forgetTracks) == "Forget Track Choices")
        #expect(ItemMenuRule.title(.forgetTracks) == "Forget Track Choices for This Show")
    }

    @Test func aScrubsEndsAreEdgesAndItsChaptersAreNot() {
        #expect(ScrubDetents.isEdge(0, duration: 100) && ScrubDetents.isEdge(100, duration: 100))
        #expect(!ScrubDetents.isEdge(40, duration: 100))
    }
}

private final class Sent: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [StateChange] = []
    func add(_ change: StateChange) { lock.withLock { list.append(change) } }
    var changes: [StateChange] { lock.withLock { list } }
}
