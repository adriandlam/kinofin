import Foundation
@testable import KinofinKit
import Testing

private let now = Date(timeIntervalSince1970: 1000)

private func item(_ id: String = "movie") -> MergedItem {
    MergedItem(id: id, copies: [ItemCopy(
        serverID: "server", item: BaseItem(id: id, name: id, serverID: "server", type: "Movie"))])
}

private func target(_ id: String = "tv") -> RemoteTarget {
    RemoteTarget(name: id, deviceID: id, kind: .tv, sessions: [TargetSession(
        serverID: "server", session: RemoteSessionInfo(
            id: "session", userID: "user", deviceID: id, deviceName: id, client: "Kinofin TV", supportedCommands: ["Play"]))])
}

@Suite struct QueuedPlayTests {
    @Test func playWaitsForItsOwnTargetAndFiresOnceAsSoonAsItHasASession() throws {
        var queue = QueuedPlay()
        queue.enqueue(.init(deviceID: "tv", item: item()), now: now)
        #expect(queue.advance(targets: [], unreachable: [], now: now) == nil)
        #expect(queue.advance(targets: [target("other")], unreachable: [], now: now.addingTimeInterval(1)) == nil)
        var closed = target()
        closed.sessions = []
        #expect(queue.advance(targets: [closed], unreachable: [], now: now.addingTimeInterval(2)) == nil)
        let result = queue.advance(targets: [target()], unreachable: [], now: now.addingTimeInterval(2.1))
        guard case .fire(let route)? = result else { Issue.record("Expected queued Play"); return }
        #expect(route.destination.session.deviceID == "tv" && route.play.itemID == "movie")
        #expect(queue.pending == nil && queue.expiresAt == nil)
        #expect(queue.advance(targets: [target()], unreachable: [], now: now.addingTimeInterval(3)) == nil)
    }

    @Test func playWaitsWhileTheTargetsSessionIsUnreachable() {
        var queue = QueuedPlay()
        queue.enqueue(.init(deviceID: "tv", item: item()), now: now)
        #expect(queue.advance(targets: [target()], unreachable: ["server"], now: now.addingTimeInterval(1)) == nil)
        #expect(queue.pending != nil)
        #expect(queue.advance(targets: [target()], unreachable: [], now: now.addingTimeInterval(2)) != nil)
    }

    @Test func theQueueExpiresAtTwoMinutesEvenIfTheTargetAppearsAtThatMoment() {
        var queue = QueuedPlay()
        queue.enqueue(.init(deviceID: "tv", item: item()), now: now)
        #expect(queue.advance(targets: [], unreachable: [], now: now.addingTimeInterval(119.999)) == nil)
        #expect(queue.pending != nil)
        #expect(queue.advance(targets: [target()], unreachable: [], now: now.addingTimeInterval(120)) == .expired(deviceID: "tv"))
        #expect(queue.pending == nil && queue.expiresAt == nil)
        #expect(queue.advance(targets: [], unreachable: [], now: now.addingTimeInterval(121)) == nil)
    }

    @Test func cancellingDropsTheRequestWithoutReportingExpiry() {
        var queue = QueuedPlay()
        queue.enqueue(.init(deviceID: "tv", item: item()), now: now)
        queue.cancel()
        #expect(queue.advance(targets: [target()], unreachable: [], now: now.addingTimeInterval(121)) == nil)
        #expect(queue.pending == nil && queue.expiresAt == nil)
    }

    @Test func aSecondPlayReplacesTheFirstAndGetsItsOwnTwoMinutes() {
        var queue = QueuedPlay()
        queue.enqueue(.init(deviceID: "tv", item: item("first")), now: now)
        queue.enqueue(.init(deviceID: "ipad", item: item("second")), now: now.addingTimeInterval(60))
        #expect(queue.advance(targets: [target()], unreachable: [], now: now.addingTimeInterval(120)) == nil)
        guard case .fire(let route)? = queue.advance(
            targets: [target(), target("ipad")], unreachable: [], now: now.addingTimeInterval(179.999))
        else { Issue.record("Expected replacement Play"); return }
        #expect(route.destination.session.deviceID == "ipad" && route.play.itemID == "second")
    }

    @Test func aQueuedExplicitPickKeepsItsSourceTracksAndStartOver() {
        var queue = QueuedPlay()
        let pick = PlayableCopy(
            serverID: "server", serverName: "Server", itemID: "movie", source: MediaSource(id: "source", container: "mkv"))
        queue.enqueue(.init(
            deviceID: "tv", item: item(), explicit: pick, audioStreamIndex: 2, subtitleStreamIndex: -1,
            startPositionTicks: 0), now: now)
        guard case .fire(let route)? = queue.advance(targets: [target()], unreachable: [], now: now)
        else { Issue.record("Expected explicit queued Play"); return }
        #expect(route.play == RemotePlay(
            itemIDs: ["movie"], startPositionTicks: 0, mediaSourceID: "source", audioStreamIndex: 2, subtitleStreamIndex: -1))
    }
}
