import Foundation
import KinofinKit
import KinofinModels
import Testing

@Suite struct OtherAudit19Tests {
    private func target(_ item: RemoteNowPlayingItem) -> RemoteTarget {
        let session = RemoteSessionInfo(id: "s", userID: "u", deviceID: "mac", deviceName: "Den", client: "Kinofin",
            nowPlayingItem: item, playState: RemotePlayState(positionTicks: 0, isPaused: true))
        return RemoteTarget(name: "Den", deviceID: "mac", kind: .mac, sessions: [TargetSession(serverID: "server", session: session)])
    }

    @Test func theLiveActivitysLineIsASentenceAndItsPauseNamesTheDevice() throws {
        let movie = try #require(AwayPlayback(target(RemoteNowPlayingItem(id: "f", name: "Film", runTimeTicks: 1)), at: Date()))
        #expect(movie.detail == "On Den" && movie.deviceName == "Den")
        let episode = try #require(AwayPlayback(target(RemoteNowPlayingItem(id: "e", name: "Ep", seriesName: "Show",
            parentIndexNumber: 4, indexNumber: 7, runTimeTicks: 1)), at: Date()))
        #expect(episode.detail == "S4, E7 on Den" && episode.title == "Show")
    }

    @Test func aStoredActivityStateWithoutADeviceNameStillDecodes() throws {
        let old = AwayPlayback(deviceID: "mac", title: "Film", detail: "On Den", position: 1, duration: 2, paused: true, sampledAt: Date())
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        json["deviceName"] = nil
        let decoded = try JSONDecoder().decode(AwayPlayback.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.deviceName == nil && decoded.detail == "On Den")
    }

    @Test func aCollectionOneServerHoldsTwiceAsksForBothOfItsMembers() {
        let box = MergedItem(id: "box", copies: ["a", "b"].map {
            ItemCopy(serverID: "s", item: BaseItem(id: $0, name: "Box", serverID: "s", type: "BoxSet"))
        } + [ItemCopy(serverID: "t", item: BaseItem(id: "c", name: "Box", serverID: "t", type: "BoxSet"))])
        let base = ItemQuery(types: ["Movie"])
        #expect(GridRules.queries(for: "s", kind: .collection(box), base: base).map(\.parentID) == ["a", "b"])
        #expect(GridRules.queries(for: "t", kind: .collection(box), base: base).map(\.parentID) == ["c"])
        #expect(GridRules.queries(for: "s", kind: .person(box), base: base).map(\.personIDs) == [["a"], ["b"]])
        #expect(GridRules.queries(for: "s", kind: .movies, base: base) == [base])
    }
}
