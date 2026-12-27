import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

/// Many changes at once, a season's episodes, and their undo on the way to a server.
@Suite struct StateQueueManyTests {
    private static func played(_ item: String, on server: String = "s1", _ played: Bool = true) -> StateChange {
        StateChange(kind: .played(played), itemID: item, serverID: server)
    }
    private let season = ["e1", "e2", "e3"].map { played($0) }
    private let day = Date(timeIntervalSince1970: 1_796_083_200)

    private func file() throws -> URL { try scratchFolder().appending(path: "queue.json") }

    /// All of them are in the file before the first is sent, and each leaves it as it goes: quitting midway neither loses
    /// the rest nor sends one twice, which Jellyfin's Trakt plugin would count twice. So too when they waited for a server.
    @Test(arguments: [false, true]) func quittingMidwayLosesNothingAndRepeatsNothing(waited: Bool) async throws {
        let file = try file(), queue = StateQueue(file: file)
        let found = Locked<[[String]]>([])
        let send: @Sendable (StateChange) async throws -> Void = { _ in found.value.append(StateQueue.read(file).map(\.itemID)) }
        if waited {
            await queue.keep(season)
            await queue.flush(server: "s1", send: send)
        } else {
            #expect(await queue.apply(season, send: send).isEmpty)
        }
        #expect(found.value == [["e1", "e2", "e3"], ["e2", "e3"], ["e3"]] && StateQueue.read(file).isEmpty)
    }

    /// One that can't be reached, or whose sign-in ran out, is asked once: two hundred episodes don't wait for two hundred
    /// timeouts. The last keeps no marks for later, the others all. Their Undo is kept by each: nothing else has the places.
    @Test(arguments: [JellyfinError.unreachable, .server(status: 503), .unauthorized], [false, true])
    func aServerThatTakesNothingIsAskedOnce(_ error: JellyfinError, undoing: Bool) async throws {
        let queue = StateQueue(file: try file()), asked = Locked<[String]>([]), at = day
        let season = undoing ? season.map { StateChange(kind: .restored(UserData(), at: at), itemID: $0.itemID, serverID: $0.serverID) } : season
        let there = Self.played("e1", on: "s2"), changes = season + [there]
        let waiting = await queue.apply(changes) { change in
            asked.value.append(change.serverID + change.itemID)
            if change.serverID == "s1" { throw error }
        }
        #expect(asked.value == ["s1e1", "s2e1"])
        #expect(waiting == (error == .unauthorized && !undoing ? [] : season))
        #expect(await queue.pending == waiting)
    }

    /// A server that fails on one episode takes the others all the same. That one's undo then waits as a mark does: ahead of
    /// the places reached since, and given up the third time.
    @Test func anEpisodeTheServerFailsOnHoldsBackNoOther() async throws {
        let queue = StateQueue(file: try file()), asked = Locked<[String]>([])
        let send: @Sendable (StateChange) async throws -> Void = { change in
            asked.value.append(change.itemID)
            if change.itemID == "e2" { throw JellyfinError.server(status: 500) }
        }
        #expect(await queue.apply(season, send: send) == [season[1]] && asked.value == ["e1", "e2", "e3"])
        await queue.keep(StateChange(kind: .restored(UserData(), at: day), itemID: "e2", serverID: "s1"))
        await queue.wait(.progress(ticks: 900, at: day, finished: false), itemID: "e9", serverID: "s1")
        for time in 1...3 {
            asked.value = []
            await queue.flush(server: "s1", send: send)
            #expect(asked.value == (time < 3 ? ["e2"] : ["e2", "e9"]))
        }
        #expect(await queue.pending.isEmpty)
    }

    /// Undone while the first is on its way: the rest are never sent, and what was put in their place stays.
    @Test func whatWasReplacedMeanwhileIsNotSent() async throws {
        let queue = StateQueue(file: try file()), asked = Locked<[String]>([]), at = day
        let undo = season.map { StateChange(kind: .restored(UserData(), at: at), itemID: $0.itemID, serverID: $0.serverID) }
        await queue.keep(season)
        let waiting = await queue.apply(season, kept: true) { change in
            asked.value.append(change.itemID)
            await queue.keep(undo)
        }
        #expect(asked.value == ["e1"] && waiting.isEmpty)
        #expect(await queue.pending == undo)
    }

    /// A mark and its Undo, both refused: only the place the mark was made over waits again. The mark did too, and went once
    /// the server took changes again.
    @Test func aRefusedUndoDoesntBringTheMarkBack() async throws {
        let queue = StateQueue(file: try file()), undone = Self.played("e1", false)
        await queue.wait(.progress(ticks: 900, at: day, finished: false), itemID: "e1", serverID: "s1")
        let before = await queue.pending
        await queue.keep(season[0])
        await queue.keep(undone)
        await queue.forget(season[0])
        #expect(await queue.pending == [undone])
        await queue.forget(undone)
        #expect(await queue.pending == before && before.count == 1)
    }

    /// One the full disk takes no more leaves what waited as it was: also a place reached after an earlier mark, which was
    /// lost as that mark came back.
    @Test func whatCantBeKeptChangesNothing() async throws {
        let file = try file(), queue = StateQueue(file: file), folder = file.deletingLastPathComponent().path
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder) }
        await queue.keep(season[0])
        await queue.wait(.progress(ticks: 900, at: day, finished: false), itemID: "e1", serverID: "s1")
        let before = await queue.pending
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        let late = Self.played("e1", false)
        await queue.keep(late)
        #expect(await queue.pending == [late])
        #expect(await queue.saved([late]).isEmpty)
        #expect(await queue.pending == before && before.count == 2)
    }

    /// The ways a mark goes back: the tick the way the server's Trakt plugin hears, on its own day, and only if it changed;
    /// then the place and the date, which that takes off.
    @Test func whatAnUndoAsksOfTheServer() async throws {
        let minutes = Int64(12 * 600_000_000)
        func requests(from now: UserData, to before: UserData) async throws -> [String] {
            let title = MergedItem(id: "e1", copies: [ItemCopy(serverID: "s1", item: {
                var item = BaseItem(id: "e1", name: "Pilot", serverID: "s1", type: .episode)
                item.userData = now
                return item
            }())])
            let server = StateServer("s1", [title])
            let client = JellyfinClient(baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
                token: "T", userID: "u1", transport: server.transport)
            // The mark was made on that day too, and left that date.
            try await client.restore(before, itemID: "e1", at: day)
            return server.transport.requests.map { request in
                ([request.httpMethod, request.url?.path] + [request.url?.query()?.contains("datePlayed") == true ? "dated" : nil]).compactMap(\.self).joined(separator: " ")
                    + (request.httpBody.map { " " + String(decoding: $0, as: UTF8.self) } ?? "")
            }
        }
        let ask = "GET /UserItems/e1/UserData", tell = "POST /UserItems/e1/UserData"
        let marked = UserData(played: true, lastPlayedDate: day)
        let begun = try await requests(from: marked, to: UserData(playbackPositionTicks: minutes, lastPlayedDate: day))
        #expect(begun.prefix(2) == [ask, "DELETE /UserPlayedItems/e1"] && begun.count == 3)
        #expect(begun[2].hasPrefix(tell) && begun[2].contains("7200000000") && begun[2].contains("2026-12-01T00:00:00Z"))
        #expect(try await requests(from: marked, to: UserData()) == [ask, "DELETE /UserPlayedItems/e1"])
        let ticked = try await requests(from: UserData(), to: UserData(played: true, lastPlayedDate: day))
        #expect(ticked.prefix(2) == [ask, "POST /UserPlayedItems/e1 dated"] && ticked.count == 3)
        // Never sent, or watched since on another device, by whatever clock: nothing to take back.
        #expect(try await requests(from: UserData(), to: UserData()) == [ask])
        for since in [day + 60, day - 3_600] { #expect(try await requests(from: UserData(played: true, lastPlayedDate: since), to: UserData()) == [ask]) }
    }

    /// What an earlier version left waiting still reads, and an undo comes back from the file as it was.
    @Test func theFileKeepsItsShape() throws {
        let file = try file()
        try Data(#"[{"kind":{"played":{"_0":true}},"itemID":"e1","serverID":"s1"}]"#.utf8).write(to: file)
        #expect(StateQueue.read(file) == [season[0]])
        let undo = StateChange(kind: .restored(UserData(playbackPositionTicks: 900, played: true, lastPlayedDate: day), at: .now), itemID: "e1", serverID: "s1")
        let dated = StateChange(kind: .played(true), itemID: "e2", serverID: "s1", date: .now)
        #expect(JSONFile<[StateChange]>(file).save([undo, dated]) && StateQueue.read(file) == [undo, dated])
    }
}
