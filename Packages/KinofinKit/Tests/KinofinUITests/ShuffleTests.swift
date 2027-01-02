import AVFoundation
import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

@testable import KinofinUI

private struct ListPage: Encodable {
    let items: [BaseItem]
    enum CodingKeys: String, CodingKey { case items = "Items", total = "TotalRecordCount" }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(items, forKey: .items)
        try c.encode(items.count, forKey: .total)
    }
}

/// Home's server, with Harbour Lights' third season playable too and a collection "box1" holding three films.
private let server = FakeTransport { request in
    let path = request.url?.path ?? ""
    let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
    if path == "/Items/h3e1" {
        var e = episode("h3e1", show: "Harbour Lights", season: 3, number: 1, minutes: 48)
        e.mediaSources = [MediaSource(id: "ms-h3e1", container: "mp4", supportsDirectPlay: true)]
        return (200, json(e))
    }
    if path == "/Items", query.contains(where: { $0.name == "parentId" && $0.value == "box1" }) {
        return (200, json(ListPage(items: Array(movies.prefix(3)))))
    }
    return try homeServer.handle(request)
}

/// Home's server, and in Edinburgh another that holds the collection too.
private struct TwoServers: HTTPTransport {
    let home = FakeTransport { try server.handle($0) }
    let edinburgh: any HTTPTransport

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await (request.url?.host() == "edinburgh.example.com" ? edinburgh : home).send(request)
    }
}

@MainActor private func library(_ two: TwoServers? = nil) async throws -> LibraryModel {
    let folder = try scratchFolder()
    let store = AccountStore(
        file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain(), service: "t"))
    await store.add(
        Account(
            serverID: "s1", serverName: "home", baseURL: URL(string: "https://jellyfin.example.com")!, userID: "u1",
            userName: "alex", primaryImageTag: nil), token: "T1")
    if two != nil {
        await store.add(
            Account(
                serverID: "s2", serverName: "edinburgh", baseURL: URL(string: "https://edinburgh.example.com")!,
                userID: "u1", userName: "alex", primaryImageTag: nil), token: "T2")
    }
    let library = makeLibrary(
        accounts: store, identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"), transport: two ?? server,
        cache: HomeCache(file: folder.appending(path: "home.json")),
        imageCache: DiskImageCache(directory: folder.appending(path: "images")))
    if two == nil { await library.refreshHome() }
    return library
}

private func ids(_ items: [MergedItem]) -> [String] { items.map(\.representative.id) }

/// Shuffle plays a show's every episode once, in an order of its own, from the beginning: the first now, the rest
/// queued for Up Next. Specials stay out.
@MainActor @Test func shuffleAShowPlaysEveryEpisodeOnce() async throws {
    let library = try await library()
    let show = try #require(library.home?.recentShows.first { $0.title == "Harbour Lights" })
    let all = Set((1...10).map { "h4e\($0)" } + ["h3e1"])
    var orders: Set<[String]> = []
    for _ in 0..<4 {
        library.queue = nil
        library.playing = nil
        await library.shuffle(show)
        let playing = try #require(library.playing)
        let queue = try #require(library.queue)
        #expect(playing.start == .resume(nil))
        let order = [playing.item.id] + ids(queue)
        #expect(order.count == all.count && Set(order) == all)
        orders.insert(order)
    }
    // Four shuffles of eleven in one order would be one chance in billions; nor is it the show's own order.
    #expect(orders.count > 1)
}

/// A collection shuffles its films; Up Next takes them off the queue as they play, never one twice. Asked for twice while
/// it is looked for, once more by the title it took over from, or not found, one leaves the rest where it was.
@MainActor @Test func shuffleACollectionAndPlayOn() async throws {
    let library = try await library()
    let box = MergedItem(id: "box", copies: [ItemCopy(serverID: "s1", item: BaseItem(id: "box1", name: "Lighthouse Films", serverID: "s1", type: "BoxSet"))])
    await library.shuffle(box)
    let first = try #require(library.playing?.item.id)
    let queue = try #require(library.queue)
    #expect(Set([first] + ids(queue)) == ["m1", "m2", "m3"])
    let request = try #require(library.playing)
    library.playNext(BaseItem(id: "gone", name: "Gone", serverID: "s1", type: "Movie"), after: request, fromStart: false, unattended: 0)
    await waitUntil { !library.cards.cards.isEmpty }
    #expect(library.playing?.id == request.id && library.queue == queue)
    let next = try #require(queue.first).representative
    for _ in 0..<2 { library.playNext(next, after: request, fromStart: false, unattended: 0) }
    await waitUntil { library.playing?.item.id == next.id }
    #expect(library.playing?.start == .resume(nil) && library.queue == Array(queue.dropFirst()))
    let took = library.playing
    library.playNext(next, after: request, fromStart: false, unattended: 0)
    try await Task.sleep(for: .milliseconds(100))
    #expect(library.playing == took && library.queue == Array(queue.dropFirst()))
}

/// A collection plays its films by year, from the first not yet watched, the later ones queued.
@MainActor @Test func aCollectionPlaysInOrder() async throws {
    let library = try await library()
    let box = MergedItem(serverID: "s1", item: BaseItem(id: "box1", name: "Lighthouse Films", serverID: "s1", type: "BoxSet"))
    await library.play(box)
    #expect(library.playing?.item.id == "m3" && library.queue.map(ids) == ["m2", "m1"])
}

/// Edinburgh has the collection too, and is off: Play and Shuffle waited its ten seconds out, though home had every
/// film at once. From a page that has just come, nothing is asked again.
@MainActor @Test func aCollectionStartsWithoutAServerThatDoesNotAnswer() async throws {
    let box = MergedItem(
        id: "box",
        copies: ["s1", "s2"].map {
            ItemCopy(serverID: $0, item: BaseItem(id: "box1", name: "Lighthouse Films", serverID: $0, type: "BoxSet"))
        })
    let asleep = SilentTransport(for: .seconds(30))
    let model = try await library(TwoServers(edinburgh: asleep))
    await Waits.$pace.withValue(0.1) {
        await model.play(box)
        #expect(model.playing?.item.id == "m3" && model.queue.map(ids) == ["m2", "m1"])
        model.playing = nil
        await model.shuffle(box)
        #expect(Set([model.playing?.item.id ?? ""] + ids(model.queue ?? [])) == ["m1", "m2", "m3"])
    }
    #expect(asleep.waitedOut == 0)

    let both = TwoServers(edinburgh: FakeTransport { try server.handle($0) })
    let opened = try await library(both)
    await opened.load(opened.grid(.collection(box)))
    func lists() -> Int { both.home.requests.count { $0.url?.query()?.contains("parentId=box1") == true } }
    let asked = lists()
    await opened.play(box)
    #expect(asked > 0 && lists() == asked && opened.playing?.item.id == "m3")
}

/// A collection with nothing in it says that, not that its files can't be played.
@MainActor @Test func anEmptyCollectionSaysSo() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let empty = FakeTransport { request in
        if request.url?.query()?.contains("parentId=box1") == true { return (200, json(ListPage(items: []))) }
        return try homeServer.handle(request)
    }
    let (_, library) = try await signedIn(folder, server: empty)
    await library.play(MergedItem(serverID: "s1", item: BaseItem(id: "box1", name: "Lighthouse Films", serverID: "s1", type: "BoxSet")))
    #expect(library.playing == nil && library.cards.cards.map(\.detail) == ["There’s nothing in it to play."])
}

/// While shuffling, Up Next offers the queue's next title, not the episode after this one; at the queue's end,
/// nothing.
@MainActor @Test func upNextFollowsTheShuffle() {
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: FakeTransport { _ in (204, Data()) })
    let copy = PlayableCopy(serverID: "s1", serverName: "home", itemID: "e7", source: MediaSource(id: "m1", container: "mp4"))
    let e2 = BaseItem(id: "e2", name: "E2", serverID: "s1", type: "Episode")
    let shuffled = PlayerModel(copy: copy, client: client, start: .resume(nil), queue: [e2], makePlayer: { _ in AVPlayer() })
    #expect(shuffled.next?.id == "e2" && shuffled.shuffling)
    let last = PlayerModel(copy: copy, client: client, start: .resume(nil), queue: [], makePlayer: { _ in AVPlayer() })
    #expect(last.next == nil && last.shuffling)
}

/// Shuffle is in a show's and a collection's menus (a season's is its tab's), after Play.
@Test func shuffleInTheMenus() {
    func entries(_ type: String) -> [ItemMenuEntry] {
        let item = MergedItem(id: "x", copies: [ItemCopy(serverID: "s1", item: BaseItem(id: "x", name: "X", serverID: "s1", type: ItemKind(rawValue: type)))])
        return ItemMenuRule.entries(for: item, copies: [], hasTrailer: false, omit: []).first ?? []
    }
    #expect(entries("Series") == [.play, .shuffle])
    #expect(entries("BoxSet") == [.play, .shuffle])
    #expect(!entries("Movie").contains(.shuffle) && !entries("Episode").contains(.shuffle))
    #expect(ItemMenuRule.title(.shuffle) == "Shuffle")
}

/// A title picked by hand while a shuffle played on (in Picture in Picture) starts fresh: no queue, no sleep timer,
/// no Quality pick. Up Next carrying on through the shuffle keeps them.
@MainActor @Test func aTitlePickedByHandLeavesTheShuffle() async throws {
    let library = try await library()
    let box = MergedItem(id: "box", copies: [ItemCopy(serverID: "s1", item: BaseItem(id: "box1", name: "Lighthouse Films", serverID: "s1", type: "BoxSet"))])
    await library.shuffle(box)
    library.sleepTimer = SleepTimer(choice: .minutes(30), until: Date().addingTimeInterval(1800))
    library.quality = .limit(8_000_000)
    let next = try #require(library.queue?.first)
    let rest = Array(try #require(library.queue).dropFirst())
    await library.play(next, fromStart: true, queue: rest, continuing: true)
    #expect(library.queue?.count == rest.count && library.sleepTimer != nil && library.quality == .limit(8_000_000))
    let show = try #require(library.home?.recentShows.first { $0.title == "Harbour Lights" })
    await library.play(show)
    #expect(library.queue == nil && library.sleepTimer == nil && library.quality == nil)

    // A film's page has its copies: its Play opens one at once, with nothing looked for.
    (library.queue, library.quality) = (rest, .limit(8_000_000))
    library.sleepTimer = SleepTimer(choice: .minutes(30), until: Date().addingTimeInterval(1800))
    let page = library.detail(try #require(library.home?.recentMovies.first))
    await page.load()
    await page.play()
    #expect(library.playing?.item.id == page.item.id)
    #expect(library.queue == nil && library.sleepTimer == nil && library.quality == nil)
}
