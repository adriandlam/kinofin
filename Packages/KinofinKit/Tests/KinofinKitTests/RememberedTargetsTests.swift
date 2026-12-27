import Foundation
@testable import KinofinKit
import KinofinTestSupport
import Testing

private let now = Date(timeIntervalSince1970: 1000)

private func target(_ id: String, kind: RemoteTarget.Kind = .mac) -> RemoteTarget {
    RemoteTarget(name: id, deviceID: id, kind: kind, sessions: [TargetSession(
        serverID: "server", session: RemoteSessionInfo(
            id: "session", userID: "user", deviceID: id, deviceName: id, client: "Kinofin", supportedCommands: ["Play"]))])
}

@Suite struct RememberedTargetsTests {
    @Test func rememberedTargetsAndTheDestinationSurviveRelaunchAndAnEmptyMerge() throws {
        let suite = "kinofin-tests-\(UUID().uuidString)"
        let defaults = try #require(testDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RememberedTargets(defaults: defaults)
        let tv = target("Living Room", kind: .tv)
        let live = [target("Den"), tv, target("Kitchen", kind: .iPad)]
        #expect(store.remember(live, now: now).allSatisfy { $0.isOpen })
        store.select(tv)
        let restored = RememberedTargets(defaults: try #require(testDefaults(suiteName: suite)))
        let entries = restored.remember([], now: now.addingTimeInterval(3600))
        #expect(entries.map(\.id) == ["Den", "Living Room", "Kitchen"])
        #expect(entries.allSatisfy { !$0.isOpen && $0.target.sessions.isEmpty })
        #expect(entries.map(\.target.kind) == [.mac, .tv, .iPad])
        #expect(entries.allSatisfy { $0.lastSeen == now })
        #expect(restored.lastDestinationDeviceID == tv.deviceID)
        #expect(restored.targets.count == 3)
    }

    @Test func aLiveTargetUpdatesItsNameKindAndLastSeenWithoutMakingADuplicate() throws {
        let suite = "kinofin-tests-\(UUID().uuidString)"
        let defaults = try #require(testDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RememberedTargets(defaults: defaults)
        let first = target("device")
        store.remember([first], now: now)
        var renamed = first
        renamed.name = "Den Mac"
        renamed.kind = .iPad
        let entries = store.remember([renamed], now: now.addingTimeInterval(5))
        #expect(entries.count == 1 && entries[0].isOpen)
        #expect(entries[0].target.name == "Den Mac" && entries[0].target.kind == .iPad)
        #expect(store.targets == [RememberedTarget(
            name: "Den Mac", deviceID: "device", kind: .iPad, lastSeen: now.addingTimeInterval(5))])
        let saved = try #require(defaults.array(forKey: Preferences.Key.rememberedTargets.rawValue) as? [[String: Any]])
        #expect(saved.count == 1 && Set(saved[0].keys) == ["name", "deviceID", "kind", "lastSeen"])
    }

    @Test func otherPlayersStayLiveOnlyAndSelectingOneDoesNotRememberIt() throws {
        let suite = "kinofin-tests-\(UUID().uuidString)"
        let defaults = try #require(testDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RememberedTargets(defaults: defaults)
        let mac = target("Den")
        let web = target("Web", kind: .other)
        let entries = store.remember([web, mac], now: now)
        #expect(entries.map(\.id) == ["Web", "Den"])
        #expect(store.targets.map(\.deviceID) == ["Den"])
        store.select(mac)
        store.select(web)
        #expect(store.lastDestinationDeviceID == nil)
        #expect(store.remember([], now: now.addingTimeInterval(5)).map(\.id) == ["Den"])
        store.select(mac)
        store.select(nil)
        #expect(store.lastDestinationDeviceID == nil)
    }

    @Test func joiningIsPureAndClosedTargetsKeepTheirLastSeenDate() {
        let saved = [
            RememberedTarget(name: "Den", deviceID: "mac", kind: .mac, lastSeen: now),
            RememberedTarget(name: "Living Room", deviceID: "tv", kind: .tv, lastSeen: now),
        ]
        let entries = RememberedTargets.join(saved, live: [target("tv", kind: .tv), target("web", kind: .other)])
        #expect(entries.map(\.id) == ["tv", "web", "mac"])
        #expect(entries.map(\.isOpen) == [true, true, false])
        #expect(entries.last?.target.name == "Den" && entries.last?.lastSeen == now)
        #expect(saved[0].lastSeen == now)
    }

    @Test func closedEntriesAreNotMarkedSeenAndMalformedStoredEntriesAreSkipped() throws {
        let suite = "kinofin-tests-\(UUID().uuidString)"
        let defaults = try #require(testDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RememberedTargets(defaults: defaults)
        store.remember([target("Den")], now: now)
        var saved = defaults.array(forKey: Preferences.Key.rememberedTargets.rawValue) ?? []
        saved.append(["name": "broken"])
        saved.append(["name": "Web", "deviceID": "web", "kind": "other", "lastSeen": now])
        defaults.set(saved, forKey: Preferences.Key.rememberedTargets.rawValue)
        #expect(store.targets.count == 1)
        var closed = target("Den")
        closed.sessions = []
        store.remember([closed], now: now.addingTimeInterval(10))
        #expect(store.targets.first?.lastSeen == now)
    }
}
