import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit
@testable import KinofinModels

/// A disk that sleeps takes 6 to 20 s to start: it does while a title's page is read, not once Play is pressed.
@MainActor @Suite struct WakeDiskTests {
    private func film(watched: Int64) -> MergedItem {
        var film = BaseItem(id: "film", name: "Harbor Lights", serverID: "s1", type: .movie)
        film.userData = UserData(playbackPositionTicks: watched, lastPlayedDate: .now)
        return MergedItem(id: "film", copies: [ItemCopy(serverID: "s1", item: film)])
    }
    private func copy(size: Int64?) -> PlayableCopy {
        PlayableCopy(
            serverID: "s1", serverName: "Bristol", itemID: "film",
            source: MediaSource(id: "file", container: "mkv", size: size, runTimeTicks: 1000))
    }
    /// What the server is asked for.
    private func asked(
        size: Int64?, watched: Int64 = 0, sleep: @Sendable (Duration) async throws -> Void = { _ in }
    ) async -> [URLRequest] {
        let transport = FakeTransport { _ in (206, Data([0])) }
        let client = JellyfinClient(
            baseURL: URL(string: "https://s1.example.com/jellyfin")!,
            identity: ClientIdentity(deviceID: "phone", deviceName: "iPhone"), token: "token", userID: "alex", transport: transport)
        await TitlePageModel(film(watched: watched)).wakeDisk(
            of: copy(size: size), servers: [SignedInServer(id: "s1", name: "Bristol", client: client)], sleep: sleep)
        return transport.requests
    }

    /// The beginning and the part last watched may be in the server's memory, which wakes nothing.
    @Test(arguments: [(0, 500_000), (400, 700_000), (1000, 999_999)])
    func oneByteOfWhatIsStillToBeSeenIsAskedFor(watched: Int64, place: Int) async {
        let asked = await asked(size: 1_000_000, watched: watched)
        #expect(asked.count == 1 && asked.first?.url?.path == "/jellyfin/Videos/film/stream")
        #expect(asked.first?.url?.query?.contains("mediaSourceId=file") == true)
        #expect(asked.first?.value(forHTTPHeaderField: "Range") == "bytes=\(place)-\(place)")
    }

    /// Its size unknown, it isn't on a disk of the server's: a live channel, a link to another service.
    @Test func whatHasNoSizeIsNotAskedFor() async {
        #expect(await asked(size: nil).isEmpty)
    }

    /// Looking through pages wakes nothing: one left within its second asks for nothing.
    @Test func aPageLeftAtOnceAsksForNothing() async {
        #expect(await asked(size: 1_000_000, sleep: { _ in throw CancellationError() }).isEmpty)
    }
}
