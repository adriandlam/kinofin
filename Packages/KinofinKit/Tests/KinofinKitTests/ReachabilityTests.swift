import Foundation
import KinofinKit
import Testing

/// A title dims only when every copy is on a server that's down.
@Test func onlyCopyDimmed() {
    #expect(Reachability.dimmed(["s2"], down: ["s2"]))
    #expect(!Reachability.dimmed(["s1", "s2"], down: ["s2"]))
    #expect(!Reachability.dimmed([], down: ["s2"]))
}

/// A downloaded title never dims: it plays without its server.
@Test func downloadedTitleNeverDims() {
    #expect(!Reachability.dimmed(["s2"], down: ["s2"], downloaded: true))
}

/// Which titles are downloaded is looked up only while a server is down: with hundreds of them, each poster of a page
/// asked for all of them at every drawing.
@Test func downloadsAreLookedUpOnlyWhileAServerIsDown() {
    let copy = ItemCopy(serverID: "s1", item: BaseItem(id: "a", name: "Cargo", serverID: "s1", type: .movie))
    let film = MergedItem(id: "a", copies: [copy])
    var asked = 0
    func saved() -> Set<String> {
        asked += 1
        return [Download.id(serverID: "s1", itemID: "a")]
    }
    #expect(!Reachability.dimmed(film, down: [], saved: saved()) && asked == 0)
    #expect(!Reachability.dimmed(film, down: ["s1"], saved: saved()) && asked == 1)
    #expect(Reachability.dimmed(film, down: ["s1"], saved: []))
}

/// The system reports the network far more often than it changes: a roam between two access points sends several
/// updates, each with the network as it was. Each one reloaded Home (the owner's log, 2026-12-02: "changing filters
/// takes a second to work"). Only a network that differs, and is up, is a change.
@Test func onlyAChangedNetworkRefreshes() {
    let campus = NetworkState(up: true, network: "en0 wifi,10.0.0.1")
    let home = NetworkState(up: true, network: "en0 wifi,192.168.1.1")
    var watch = NetworkWatch()
    // The first report is the network as it is, not a change.
    #expect(watch.step(campus) == .nothing)
    #expect(watch.step(campus) == .nothing && watch.step(campus) == .nothing)
    // A blip: the servers are asked again when it is back.
    #expect(watch.step(NetworkState(up: false, network: "")) == .nothing)
    #expect(watch.step(campus) == .refresh)
    #expect(watch.step(home) == .refresh)
    #expect(watch.step(home) == .nothing)
    // Started with no network: the first one that comes is a change.
    var late = NetworkWatch()
    #expect(late.step(NetworkState(up: false, network: "")) == .nothing && late.step(home) == .refresh)
}
