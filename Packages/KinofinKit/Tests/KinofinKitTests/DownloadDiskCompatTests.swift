import Foundation
@testable import KinofinKit
import KinofinTestSupport
import Testing

// Downloads already on someone's disk, as each of today's engines wrote them (`Fixtures/downloads/README.txt`), read
// by the store and by the Mac's engine. What the iPhone's engine makes of the same folders is in
// KinofinModelsTests/DownloadEngineContractTests.swift. These pin today's reading: a later step that moves the engines
// must still load every one of these, show the same bytes and state, and go on without asking for the file from its
// first byte.

private let modified = "Wed, 02 Dec 2026 10:00:00 GMT"

private func pattern(_ count: Int) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 1) }) }

@MainActor private func eventually(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
    let end = ContinuousClock.now + .seconds(10)
    while !condition() {
        guard ContinuousClock.now < end else {
            Issue.record("Timed out waiting", sourceLocation: sourceLocation)
            return
        }
        try? await Task.sleep(for: .milliseconds(5))
    }
}

@MainActor private func macEngine(_ root: URL, server: StubServer? = nil) -> Downloader {
    let client = server.map {
        JellyfinClient(
            baseURL: $0.baseURL, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T",
            transport: FakeTransport { _ in (500, Data()) })
    }
    return Downloader(
        store: DownloadStore(root: root), configuration: StubServer.configuration, freeSpace: { 1_000_000_000_000 },
        retryDelays: [.seconds(3_600)], client: { _ in client })
}

// MARK: What the store reads

@Test func theStoreReadsAMacPartial() throws {
    let root = try Fixture.downloads("mac-partial")
    defer { try? FileManager.default.removeItem(at: root) }
    let found = DownloadStore(root: root).scan()
    let download = try #require(found.first)
    #expect(found.count == 1 && !download.done && download.bytes == 1_024)
    let m = download.manifest
    #expect(m.itemID == "dune" && m.serverID == "s1" && m.sourceID == "ms-dune" && m.container == "mkv" && m.total == 4_096)
    #expect(m.lastModified == modified && m.ownerUserID == nil && m.receivedBytes == nil && m.notificationBatch == nil)
    #expect(m.addedAt == Date(timeIntervalSinceReferenceDate: 818_000_000) && !m.paused && m.ruleID == nil && m.convertedBitrate == nil)
    #expect(DownloadStore(root: root).item(for: m)?.name == "Dune")
}

@Test func theStoreReadsAMacFinishedFile() throws {
    let root = try Fixture.downloads("mac-finished")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = DownloadStore(root: root)
    let download = try #require(store.scan().first)
    #expect(download.done && download.bytes == 4_096 && download.manifest.total == 4_096 && download.manifest.lastModified == modified)
    #expect(try Data(contentsOf: store.fileURL(download.manifest)) == pattern(4_096))
}

/// The iPhone's part is an empty placeholder: the store sees no bytes in it. The count is in the manifest, and the
/// scan's tidying leaves resume.data where it is.
@Test func theStoreReadsAPhonePartial() throws {
    let root = try Fixture.downloads("phone-partial")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = DownloadStore(root: root)
    let download = try #require(store.scan().first)
    #expect(!download.done && download.bytes == 0)
    let m = download.manifest
    #expect(m.itemID == "s4e7" && m.sourceID == "ms-s4e7" && m.container == "mp4" && m.total == 4_096 && m.paused)
    #expect(m.receivedBytes == 2_048 && m.ownerUserID == "u1" && m.lastModified == nil)
    #expect(m.seriesID == "show" && m.ruleID == "s1/show")
    #expect(m.notificationBatch?.title == "Harbour Lights" && m.notificationBatch?.seasons == [4] && m.notificationBatch?.episodeCount == 2)
    #expect(m.notificationBatch?.id == UUID(uuidString: "9C5AB9A6-B10E-40A7-A768-AFC26BA950D6"))
    #expect(try Data(contentsOf: store.folder(m).appending(path: "resume.data")) == Data("resume".utf8))
    #expect(store.item(for: m)?.seriesName == "Harbour Lights")
}

@Test func theStoreReadsAPhoneFinishedFile() throws {
    let root = try Fixture.downloads("phone-finished")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = DownloadStore(root: root)
    let download = try #require(store.scan().first)
    #expect(download.done && download.bytes == 4_096 && download.manifest.total == 4_096)
    #expect(download.manifest.ownerUserID == "u1" && download.manifest.receivedBytes == 4_096 && download.manifest.lastModified == nil)
    #expect(try Data(contentsOf: store.fileURL(download.manifest)) == pattern(4_096))
}

/// iOS writes a paused transfer's request, sign-in and all, in its resume data. That goes as the download finishes, or at
/// the next launch for one that finished before 2026-12-24.
@Test func aFinishedDownloadKeepsNoRequest() throws {
    let root = try Fixture.downloads("phone-partial")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = DownloadStore(root: root)
    let m = try #require(store.scan().first).manifest
    let request = try store.folder(m).appending(path: "resume.data")
    #expect(FileManager.default.fileExists(atPath: request.path))
    try store.finish(m)
    #expect(!FileManager.default.fileExists(atPath: request.path))

    try Data("resume".utf8).write(to: request)
    #expect(store.scan().first?.done == true && !FileManager.default.fileExists(atPath: request.path))
}

/// rules.json as each platform writes it: the Mac names no owner, the iPhone does. Both load, and the show's server
/// is the rule's.
@Test(arguments: [("rules-without-owners", String?.none), ("rules-with-owners", "u1")])
func theStoreReadsRulesWithAndWithoutAnOwner(fixture: String, owner: String?) throws {
    let root = try Fixture.downloads(fixture)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = DownloadStore(root: root)
    // The scan leaves the rules' file alone.
    #expect(store.scan().isEmpty)
    let rules = store.rules()
    let rule = try #require(rules.first)
    #expect(rules.count == 1 && rule.id == "s1/show" && rule.serverID == "s1" && rule.count == 3 && rule.ownerUserID == owner)
    #expect(rule.show.id == "show" && rule.show.name == "Harbour Lights" && rule.show.serverID == "s1" && rule.show.type == .series)
    #expect(rule.show.imageTags?["Primary"] == "tag")
}

// MARK: What the Mac's engine makes of them

/// Its own partial: the bytes in the part are the bytes shown, and it goes on from them. The request asks for the rest
/// (`Range` from the part's size, `If-Range` with the manifest's Last-Modified), never for the file from its first byte.
@Test @MainActor func theMacEngineGoesOnFromItsOwnPartial() async throws {
    let root = try Fixture.downloads("mac-partial")
    defer { try? FileManager.default.removeItem(at: root) }
    // No account for the server yet: what is on disk is shown as it is.
    let idle = macEngine(root)
    #expect(idle.downloads.map(\.id) == ["s1/dune"] && idle.downloads[0].bytes == 1_024)
    #expect(idle.downloads[0].state == .waiting(.unreachable))

    let server = StubServer(handler: StubServer.file(pattern(4_096), lastModified: modified))
    let engine = macEngine(root, server: server)
    await eventually { engine.downloads.first?.state == .done }
    #expect(server.requests.count == 1)
    #expect(server.requests.first?.value(forHTTPHeaderField: "Range") == "bytes=1024-")
    #expect(server.requests.first?.value(forHTTPHeaderField: "If-Range") == modified)
    let download = try #require(engine.downloads.first)
    #expect(download.bytes == 4_096)
    #expect(try Data(contentsOf: DownloadStore(root: root).fileURL(download.manifest)) == pattern(4_096))
}

@Test @MainActor func theMacEngineShowsItsFinishedFileAndAsksNothing() async throws {
    let root = try Fixture.downloads("mac-finished")
    defer { try? FileManager.default.removeItem(at: root) }
    let server = StubServer(handler: StubServer.file(pattern(4_096), lastModified: modified))
    let engine = macEngine(root, server: server)
    #expect(engine.downloads.map(\.state) == [.done] && engine.downloads[0].bytes == 4_096)
    try await Task.sleep(for: .milliseconds(50))
    #expect(server.requests.isEmpty)
}

/// The two engines can't read each other's partial. Today the Mac's engine sees the iPhone's as a paused download
/// with no bytes: the count in the manifest (`receivedBytes`) and resume.data mean nothing to it.
@Test @MainActor func theMacEngineSeesNoBytesInAPhonePartial() async throws {
    let root = try Fixture.downloads("phone-partial")
    defer { try? FileManager.default.removeItem(at: root) }
    let engine = macEngine(root)
    #expect(engine.downloads.map(\.id) == ["s1/s4e7"])
    #expect(engine.downloads[0].state == .paused && engine.downloads[0].bytes == 0)
    #expect(engine.downloads[0].manifest.receivedBytes == 2_048 && engine.downloads[0].manifest.ownerUserID == "u1")
}

/// A finished file is a finished file whoever fetched it: the Mac's engine shows the iPhone's as done.
@Test @MainActor func theMacEngineShowsAPhoneFinishedFile() async throws {
    let root = try Fixture.downloads("phone-finished")
    defer { try? FileManager.default.removeItem(at: root) }
    let engine = macEngine(root)
    #expect(engine.downloads.map(\.state) == [.done] && engine.downloads[0].bytes == 4_096)
}
