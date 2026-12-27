import Foundation

public struct RememberedTarget: Equatable, Identifiable, Sendable {
    public var name: String
    public var deviceID: String
    public var kind: RemoteTarget.Kind
    public var lastSeen: Date
    public var id: String { deviceID }

    public init(name: String, deviceID: String, kind: RemoteTarget.Kind, lastSeen: Date) {
        self.name = name
        self.deviceID = deviceID
        self.kind = kind
        self.lastSeen = lastSeen
    }

    fileprivate init?(_ stored: [String: Any]) {
        guard let name = stored["name"] as? String, let deviceID = stored["deviceID"] as? String,
            !name.isEmpty, !deviceID.isEmpty, let lastSeen = stored["lastSeen"] as? Date,
            let kind = (stored["kind"] as? String).flatMap(RemoteTarget.Kind.init(rawValue:)), kind != .other
        else { return nil }
        self.kind = kind
        self.name = name
        self.deviceID = deviceID
        self.lastSeen = lastSeen
    }

    fileprivate var stored: [String: Any] {
        ["name": name, "deviceID": deviceID, "kind": kind.rawValue, "lastSeen": lastSeen]
    }
}

public struct RememberedTargetEntry: Equatable, Identifiable, Sendable {
    public let target: RemoteTarget
    public let lastSeen: Date?
    public var id: String { target.deviceID }
    public var isOpen: Bool { !target.sessions.isEmpty }
}

/// Device metadata only: sessions, tokens and playback state never go into UserDefaults.
public struct RememberedTargets {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults) { self.defaults = defaults }

    public var targets: [RememberedTarget] {
        (defaults.array(forKey: Preferences.Key.rememberedTargets.rawValue) as? [[String: Any]] ?? []).compactMap(RememberedTarget.init)
    }

    public var lastDestinationDeviceID: String? { defaults.string(forKey: Preferences.Key.lastRemoteDestination.rawValue) }

    public func select(_ target: RemoteTarget?) {
        defaults.set(target.flatMap { $0.kind == .other ? nil : $0.deviceID }, forKey: Preferences.Key.lastRemoteDestination.rawValue)
    }

    @discardableResult public func remember(_ live: [RemoteTarget], now: Date) -> [RememberedTargetEntry] {
        var saved = targets
        var changed = false
        for target in live where target.kind != .other && !target.sessions.isEmpty {
            let remembered = RememberedTarget(name: target.name, deviceID: target.deviceID, kind: target.kind, lastSeen: now)
            if let index = saved.firstIndex(where: { $0.deviceID == target.deviceID }) {
                if saved[index].name != target.name || saved[index].kind != target.kind
                    || now.timeIntervalSince(saved[index].lastSeen) > 60
                {
                    saved[index] = remembered
                    changed = true
                }
            } else {
                saved.append(remembered)
                changed = true
            }
        }
        if changed { defaults.set(saved.map(\.stored), forKey: Preferences.Key.rememberedTargets.rawValue) }
        return Self.join(saved, live: live)
    }

    /// Live account order first, then closed Kinofin targets in the order they were first seen.
    public static func join(_ remembered: [RememberedTarget], live: [RemoteTarget]) -> [RememberedTargetEntry] {
        var entries = live.map { target in
            RememberedTargetEntry(target: target, lastSeen: remembered.first { $0.deviceID == target.deviceID }?.lastSeen)
        }
        let liveIDs = Set(live.map(\.deviceID))
        for saved in remembered where saved.kind != .other && !liveIDs.contains(saved.deviceID) {
            entries.append(RememberedTargetEntry(
                target: RemoteTarget(name: saved.name, deviceID: saved.deviceID, kind: saved.kind, sessions: []),
                lastSeen: saved.lastSeen))
        }
        return entries
    }
}
