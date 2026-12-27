import Foundation
import KinofinKit

@MainActor public final class TraktPluginChecks {
    private let prefs: Preferences
    private var pending: [String: [String: Task<Void, Never>]] = [:]

    public init(prefs: Preferences) { self.prefs = prefs }

    public func scrobbles(serverID: String, userID: String?, offline: Bool = false) -> Bool {
        let check = userID.flatMap { prefs.traktPluginCheck(serverID: serverID, userID: $0) }
        return TraktRules.scrobbles(pluginLinkedForUser: offline ? check?.lastKnown : check?.linked)
    }

    public func refresh(servers: [String: JellyfinClient], now: Date, force: Bool) async {
        var checks: [Task<Void, Never>] = []
        for (id, client) in servers {
            guard let userID = client.userID else { continue }
            let user = JellyfinClient.normalizedTraktUserID(userID)
            if let check = pending[id]?[user] {
                checks.append(check)
                continue
            }
            if !force, let previous = prefs.traktPluginCheck(serverID: id, userID: user),
                now.timeIntervalSince(previous.checkedAt) < 86_400 { continue }
            let check = Task {
                let linked = await client.traktPluginScrobbles()
                prefs.recordTraktPluginCheck(serverID: id, userID: user, linked: linked, checkedAt: now)
                pending[id]?[user] = nil
            }
            pending[id, default: [:]][user] = check
            checks.append(check)
        }
        for check in checks { await check.value }
    }
}
