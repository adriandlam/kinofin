import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit
@testable import KinofinModels

/// How much of a download under way is here, for the next launch: with its server away the system says none until bytes
/// come again, and the row said "0 KB" of a film that was a third here.
@MainActor @Suite struct SeenBytesTests {
    private let store = DownloadStore(root: temporaryDirectory(), freeSpace: { 1_000_000_000_000 })
    private let isAway = Locked(false)
    /// The first piece of the film comes, then nothing.
    private let server = StubServer(
        handler: StubServer.file(
            Data(count: 1_000_000), lastModified: "Wed, 02 Dec 2026 10:00:00 GMT", chunk: 16 * 1024, hold: Locked(true)
        ))

    /// Kinofin as it starts, over the downloads of its last run.
    private func phone() -> TouchDownloads {
        TouchDownloads(
            store: store, defaults: testDefaults(suiteName: "seen-bytes-\(UUID())")!,
            configuration: StubServer.configuration)
    }
    private var signedIn: [SignedInServer] {
        let who = FakeTransport { [isAway] _ in
            if isAway.value { throw JellyfinError.unreachable }
            return (200, Data(#"{"Id":"s1","ServerName":"Bristol","Version":"12.4.0"}"#.utf8))
        }
        let client = JellyfinClient(
            baseURL: server.baseURL, identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "T",
            userID: "u1", transport: who)
        return [SignedInServer(id: "s1", name: "Bristol", client: client)]
    }

    /// Noted as the app is left, and as its server is found to be away: once, and nothing else changes by it.
    @Test(arguments: [false, true]) func theNextLaunchStartsFromWhatIsHere(serverGoes: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: store.root) }
        let model = phone()
        model.servers = signedIn
        var film = BaseItem(id: "film", name: "Low Tide", serverID: "s1", type: .movie)
        film.mediaSources = [MediaSource(id: "film", container: "mkv", supportsDirectPlay: true, size: 1_000_000)]
        model.add(items: [film], serverID: "s1", copy: .original)
        // Its details are saved a moment later, which writes the file this looks at once more.
        await waitUntil { (model.downloads.first?.bytes ?? 0) > 0 && model.artworkRevisions["s1/film"] != nil }
        let (bytes, tiles) = (model.downloads[0].bytes, model.quiet.map(\.manifest))
        func note() async {
            if serverGoes {
                await model.checkStalled(at: .now.addingTimeInterval(DownloadSpeed.window))
            } else {
                model.inFront = true
                model.inFront = false
            }
        }
        isAway.value = serverGoes
        await note()
        // The same transfer still runs, and no tile draws again for the note.
        #expect(server.requests.count == 1 && model.downloads[0].bytes == bytes)
        #expect(model.quiet.map(\.manifest) == tiles)
        // It began with nothing: a line about it in the log doesn't say "from a part".
        #expect(model.downloads[0].manifest.receivedBytes == 0)
        let file = try store.folder(model.downloads[0].manifest).appending(path: "download.json").path
        let longAgo = Date(timeIntervalSince1970: 0)
        try FileManager.default.setAttributes([.modificationDate: longAgo], ofItemAtPath: file)
        await note()
        #expect(try FileManager.default.attributesOfItem(atPath: file)[.modificationDate] as? Date == longAgo)

        let next = phone()
        #expect(next.downloads.map(\.bytes) == [bytes])
        // The system has nothing of it any more: it starts over, and what was here counts for nothing.
        isAway.value = false
        await next.update(servers: signedIn)
        await waitUntil { server.requests.count == 2 }
        #expect(store.scan(tidy: false).first?.manifest.seenBytes == nil)
    }
}
