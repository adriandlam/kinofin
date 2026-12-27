import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

private func copy(_ server: String, _ id: String) -> ItemCopy {
    ItemCopy(serverID: server, item: BaseItem(id: id, name: "The Long Voyage", serverID: server, type: "Movie"))
}

private final class Sent: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [StateChange] = []
    func add(_ change: StateChange) { lock.withLock { list.append(change) } }
    var all: [StateChange] { lock.withLock { list } }
}

private func queueFile() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "kinofin-queue-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appending(path: "queue.json")
}

@Test func writesEveryCopy() async throws {
    let queue = StateQueue(file: try queueFile())
    let sent = Sent()
    let failed = await queue.apply(.favorite(true), to: [copy("s1", "a"), copy("s2", "b")]) { sent.add($0) }
    #expect(failed.isEmpty)
    #expect(sent.all == [StateChange(kind: .favorite(true), itemID: "a", serverID: "s1"), StateChange(kind: .favorite(true), itemID: "b", serverID: "s2")])
}

/// A server that can't be reached gets the change later: it waits in a file, so a restart doesn't lose it.
@Test func queuesUnreachable() async throws {
    let file = try queueFile()
    let queue = StateQueue(file: file)
    let failed = await queue.apply(.played(true), to: [copy("s1", "a"), copy("s2", "b")]) { change in
        if change.serverID == "s2" { throw JellyfinError.unreachable }
    }
    #expect(failed.map(\.serverID) == ["s2"])
    #expect(await StateQueue(file: file).pending == [StateChange(kind: .played(true), itemID: "b", serverID: "s2")])
}

@Test func flushSendsQueued() async throws {
    let queue = StateQueue(file: try queueFile())
    _ = await queue.apply(.played(true), to: [copy("s2", "b")]) { _ in throw JellyfinError.unreachable }
    // A certificate it can't trust: not its server's no, so the change goes on waiting.
    await queue.flush(server: "s2") { _ in throw JellyfinError.untrustedCertificate }
    let sent = Sent()
    await queue.flush(server: "s2") { sent.add($0) }
    #expect(sent.all == [StateChange(kind: .played(true), itemID: "b", serverID: "s2")])
    #expect(await queue.pending.isEmpty)
}

/// Favourite then unfavourite while the server's away: only the last word is sent.
@Test func laterChangeWins() async throws {
    let queue = StateQueue(file: try queueFile())
    _ = await queue.apply(.favorite(true), to: [copy("s2", "b")]) { _ in throw JellyfinError.unreachable }
    _ = await queue.apply(.favorite(false), to: [copy("s2", "b")]) { _ in throw JellyfinError.unreachable }
    let sent = Sent()
    await queue.flush(server: "s2") { sent.add($0) }
    #expect(sent.all == [StateChange(kind: .favorite(false), itemID: "b", serverID: "s2")])
}

/// A server that refuses (signed out, item gone) isn't retried forever.
@Test func refusalIsNotQueued() async throws {
    let queue = StateQueue(file: try queueFile())
    _ = await queue.apply(.played(true), to: [copy("s2", "b")]) { _ in throw JellyfinError.server(status: 404) }
    #expect(await queue.pending.isEmpty)
}

/// A 401 is about the sign-in, never about the title: what waited from a flight went with the first refresh.
@Test func aRefusedSignInKeepsWhatWaits() async throws {
    let queue = StateQueue(file: try queueFile())
    _ = await queue.apply(.played(true), to: [copy("s2", "a"), copy("s2", "b")]) { _ in throw JellyfinError.unreachable }
    await queue.flush(server: "s2") { _ in throw JellyfinError.unauthorized }
    #expect(await queue.pending.map(\.itemID) == ["a", "b"])
}

/// Jellyfin failing on one title doesn't hold up another's place or favourite for good. Behind a mark places wait: a
/// show's reaches its episodes, and sent after the place reached since, it cleared it. The third time the mark goes.
@Test func aMarkItsServerFailsOnHoldsThePlacesReachedSince() async throws {
    let queue = StateQueue(file: try queueFile())
    let place = StateChange.Kind.progress(ticks: 900, at: .now, finished: false)
    _ = await queue.apply(.played(false), to: [copy("s2", "show")]) { _ in throw JellyfinError.unreachable }
    await queue.wait(place, itemID: "episode", serverID: "s2")
    _ = await queue.apply(.favorite(true), to: [copy("s2", "film")]) { _ in throw JellyfinError.unreachable }
    let sent = Sent()
    for time in 1...3 {
        await queue.flush(server: "s2") { change in
            if change.itemID == "show" { throw JellyfinError.server(status: 500) }
            sent.add(change)
        }
        #expect(sent.all.map(\.itemID) == (time < 3 ? ["film"] : ["film", "episode"]))
        #expect(await queue.pending.map(\.itemID) == (time < 3 ? ["show", "episode"] : []))
    }
    // A place its server fails on waits, and holds up nothing.
    await queue.wait(place, itemID: "a", serverID: "s2")
    await queue.wait(place, itemID: "b", serverID: "s2")
    await queue.flush(server: "s2") { if $0.itemID == "a" { throw JellyfinError.server(status: 500) } }
    #expect(await queue.pending.map(\.itemID) == ["a"])
}

@Test func playedAndFavoriteRequests() async throws {
    let transport = FakeTransport { _ in (200, Data("{}".utf8)) }
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: transport)
    try await client.setPlayed(true, itemID: "m1")
    try await client.setFavorite(false, itemID: "m1")
    let requests = transport.requests.map { "\($0.httpMethod ?? "") \($0.url?.path ?? "")" }
    #expect(requests == ["POST /UserPlayedItems/m1", "DELETE /UserFavoriteItems/m1"])
    #expect(transport.requests.allSatisfy { $0.url?.query()?.contains("userId=u1") == true })
    // A long show's mark is saved an episode at a time: ten seconds weren't enough, and it was sent again for ever.
    #expect(transport.requests.first?.timeoutInterval == 300)
}

/// Hotel Wi-Fi's sign-in page, or a proxy's, or the way to either: nothing reached the server, so the change waits. What
/// is at the address is still told apart from silence.
@Test(arguments: [(200, ["Content-Type": "text/html; charset=utf-8"]), (302, ["Location": "https://portal.example.com/login"])])
func aPageInFrontOfTheServerIsNotItsAnswer(status: Int, headers: [String: String]) async throws {
    let client = JellyfinClient(
        baseURL: URL(string: "http://nas.local:8096")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T", userID: "u1",
        transport: FakeTransport(headers: headers) { _ in (status, Data("<html>Sign in to the Wi-Fi</html>".utf8)) })
    let queue = StateQueue(file: try queueFile())
    let failed = await queue.apply(.played(true), to: [copy("s1", "a")]) { try await client.setPlayed(true, itemID: $0.itemID) }
    #expect(failed.count == 1)
    #expect(await queue.pending == [StateChange(kind: .played(true), itemID: "a", serverID: "s1")])
    await #expect(throws: status == 200 ? JellyfinError.notJellyfin : .server(status: 302)) { try await client.publicInfo() }
}

/// A busy server or a proxy in front of a server that's down leaves the change queued.
@Test(arguments: [429, 502]) func serverErrorWaits(status: Int) async throws {
    let queue = StateQueue(file: try queueFile())
    _ = await queue.apply(.played(true), to: [copy("s2", "b")]) { _ in throw JellyfinError.server(status: status) }
    #expect(await queue.pending == [StateChange(kind: .played(true), itemID: "b", serverID: "s2")])
}

/// Saved before anything is sent: quitting during a slow send doesn't lose the change.
@Test func savedBeforeSending() async throws {
    let file = try queueFile()
    let queue = StateQueue(file: file)
    let onDisk = Sent()
    _ = await queue.apply(.favorite(true), to: [copy("s2", "b")]) { change in
        let saved = (try? JSONDecoder().decode([StateChange].self, from: Data(contentsOf: file))) ?? []
        saved.forEach(onDisk.add)
    }
    #expect(onDisk.all == [StateChange(kind: .favorite(true), itemID: "b", serverID: "s2")])
    #expect(await queue.pending.isEmpty)
}

// MARK: Positions reached with no server to tell

private let noon = Date(timeIntervalSince1970: 1_796_000_000)
private let second: Int64 = 10_000_000

/// A queue file written before positions waited in it still reads: a decode failure would drop every waiting mark.
@Test func oldQueueFileStillDecodes() async throws {
    let file = try queueFile()
    try Data(#"[{"kind":{"played":{"_0":true}},"itemID":"b","serverID":"s2"},{"kind":{"favorite":{"_0":false}},"itemID":"c","serverID":"s1"}]"#.utf8)
        .write(to: file)
    #expect(await StateQueue(file: file).pending == [
        StateChange(kind: .played(true), itemID: "b", serverID: "s2"), StateChange(kind: .favorite(false), itemID: "c", serverID: "s1"),
    ])
}

/// Only the latest position waits for a copy, a report that landed leaves nothing waiting, and it survives a restart.
@Test func laterProgressSupersedes() async throws {
    let file = try queueFile()
    let queue = StateQueue(file: file)
    await queue.wait(.progress(ticks: 600 * second, at: noon, finished: false), itemID: "b", serverID: "s2")
    await queue.wait(.progress(ticks: 900 * second, at: noon + 300, finished: false), itemID: "b", serverID: "s2")
    #expect(await StateQueue(file: file).pending == [
        StateChange(kind: .progress(ticks: 900 * second, at: noon + 300, finished: false), itemID: "b", serverID: "s2")
    ])
    await queue.wait(nil, itemID: "b", serverID: "s2")
    #expect(await StateQueue(file: file).pending.isEmpty)
}

/// Marked watched or unwatched after watching part of it offline: the mark is the last word, the position goes.
@Test func markDropsEarlierProgress() async throws {
    let queue = StateQueue(file: try queueFile())
    await queue.wait(.progress(ticks: 600 * second, at: noon, finished: false), itemID: "b", serverID: "s2")
    _ = await queue.apply(.played(false), to: [copy("s2", "b")]) { _ in throw JellyfinError.unreachable }
    #expect(await queue.pending == [StateChange(kind: .played(false), itemID: "b", serverID: "s2")])
}

/// Jellyfin's own defaults: under 5% keeps nothing, nor does a runtime under 5 minutes keep a place; 90%, or into the
/// credits, is watched, however short it is.
@Test func thresholds() {
    let hour = 3600 * second
    func kind(_ ticks: Int64, runtime: Int64 = hour, credits: Int64? = nil) -> StateChange.Kind? {
        .afterPlaying(ticks: ticks, runtime: runtime, credits: credits, at: noon)
    }
    #expect(kind(hour * 4 / 100) == nil)
    #expect(kind(hour / 2) == .progress(ticks: hour / 2, at: noon, finished: false))
    #expect(kind(hour * 95 / 100) == .progress(ticks: 0, at: noon, finished: true))
    #expect(kind(hour * 85 / 100, credits: hour * 80 / 100) == .progress(ticks: 0, at: noon, finished: true))
    #expect(kind(100 * second, runtime: 200 * second) == nil)
    #expect(kind(195 * second, runtime: 200 * second) == .progress(ticks: 0, at: noon, finished: true))
    #expect(kind(600 * second, runtime: 0) == nil)
}

/// A server's runtime or position can be any number: the thresholds hold without overflowing.
@Test func thresholdsTakeAnyNumber() {
    #expect(StateChange.Kind.afterPlaying(ticks: .max, runtime: .max, credits: nil, at: noon) == .progress(ticks: 0, at: noon, finished: true))
    #expect(StateChange.Kind.afterPlaying(ticks: 1, runtime: .max, credits: nil, at: noon) == nil)
    #expect(StateChange.Kind.afterPlaying(ticks: .max, runtime: 3600 * second, credits: nil, at: noon) == .progress(ticks: 0, at: noon, finished: true))
    // The edges stay where they were: exactly 5% keeps the position, exactly 90% is watched.
    let hour = 3600 * second
    #expect(StateChange.Kind.afterPlaying(ticks: hour / 20, runtime: hour, credits: nil, at: noon) == .progress(ticks: hour / 20, at: noon, finished: false))
    #expect(StateChange.Kind.afterPlaying(ticks: hour / 20 - 1, runtime: hour, credits: nil, at: noon) == nil)
    #expect(StateChange.Kind.afterPlaying(ticks: hour * 9 / 10, runtime: hour, credits: nil, at: noon) == .progress(ticks: 0, at: noon, finished: true))
}

private func userDataClient(lastPlayed: String?) -> (JellyfinClient, FakeTransport) {
    let transport = FakeTransport { request in
        guard request.httpMethod == "GET" else { return (200, Data("{}".utf8)) }
        let date = lastPlayed.map { #","LastPlayedDate":"\#($0)""# } ?? ""
        return (200, Data(#"{"PlaybackPositionTicks":0,"Played":false,"IsFavorite":false\#(date)}"#.utf8))
    }
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: transport)
    return (client, transport)
}

private func posted(_ transport: FakeTransport) throws -> [String: Any]? {
    guard let post = transport.requests.first(where: { $0.httpMethod == "POST" }) else { return nil }
    #expect(post.url?.path == "/UserItems/m1/UserData" && post.url?.query()?.contains("userId=u1") == true)
    return try JSONSerialization.jsonObject(with: post.httpBody ?? Data()) as? [String: Any]
}

/// Another device played it after this Mac did (the TV, while the laptop was on a plane): the server's word stands.
@Test func serverNewerWins() async throws {
    let (client, transport) = userDataClient(lastPlayed: "2026-12-06T20:00:00.0000000Z")
    try await client.syncPosition(.progress(ticks: 600 * second, at: noon, finished: false), itemID: "m1")
    #expect(transport.requests.map { "\($0.httpMethod ?? "") \($0.url?.path ?? "")" } == ["GET /UserItems/m1/UserData"])
    #expect(try posted(transport) == nil)
}

@Test func partialSendsPositionAndDate() async throws {
    let (client, transport) = userDataClient(lastPlayed: "2020-01-01T00:00:00.0000000Z")
    try await client.syncPosition(.progress(ticks: 600 * second, at: noon, finished: false), itemID: "m1")
    let body = try #require(try posted(transport))
    #expect(body["PlaybackPositionTicks"] as? Int == 6_000_000_000 && body["Played"] == nil)
    let date = try #require(body["LastPlayedDate"] as? String)
    #expect(ISO8601DateFormatter().date(from: date) == noon)
}

/// Remove from Continue Watching, sent late: the position goes, and the date stays as nothing was played.
@Test func clearedSendsOnlyThePosition() async throws {
    let (client, transport) = userDataClient(lastPlayed: "2020-01-01T00:00:00.0000000Z")
    try await client.syncPosition(.cleared(at: noon), itemID: "m1")
    let body = try #require(try posted(transport))
    #expect(body["PlaybackPositionTicks"] as? Int == 0 && body.count == 1)
}

@Test func finishSendsPlayed() async throws {
    let (client, transport) = userDataClient(lastPlayed: nil)
    try await client.syncPosition(.progress(ticks: 0, at: noon, finished: true), itemID: "m1")
    let body = try #require(try posted(transport))
    #expect(body["Played"] as? Bool == true && body["PlaybackPositionTicks"] as? Int == 0 && body["LastPlayedDate"] != nil)
}

/// Tiles, the hero and Resume show the position waiting to be sent, over the one the server last gave; a later play
/// the server knows of (another device) shows instead, as it will win when the change is sent.
@Test func waitingPositionShows() {
    func movie(lastPlayed: Date) -> MergedItem {
        var item = BaseItem(id: "b", name: "The Long Voyage", serverID: "s2", type: "Movie")
        item.userData = UserData(playbackPositionTicks: 60 * second, lastPlayedDate: lastPlayed)
        return MergedItem(id: "tmdb:1", copies: [ItemCopy(serverID: "s2", item: item)])
    }
    let waiting = [StateChange(kind: .progress(ticks: 900 * second, at: noon, finished: false), itemID: "b", serverID: "s2")]
    #expect(movie(lastPlayed: noon - 3600).overlaying(waiting).resumeTicks == 900 * second)
    #expect(movie(lastPlayed: noon + 3600).overlaying(waiting).resumeTicks == 60 * second)
    let finished = [StateChange(kind: .progress(ticks: 0, at: noon, finished: true), itemID: "b", serverID: "s2")]
    let done = movie(lastPlayed: noon - 3600).overlaying(finished)
    #expect(done.isPlayed && done.resumeTicks == nil)
    // Another server's copy with the same item ID is another item.
    let elsewhere = [StateChange(kind: .progress(ticks: 900 * second, at: noon, finished: false), itemID: "b", serverID: "s1")]
    #expect(movie(lastPlayed: noon - 3600).overlaying(elsewhere).resumeTicks == 60 * second)
}
