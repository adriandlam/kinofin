import Foundation
import KinofinKit

extension PageRules {
    public static func applying(_ pending: [StateChange], to item: MergedItem) -> MergedItem {
        MergedItem(id: item.id, copies: item.copies.map { copy in
            let changes = pending.filter { change in
                guard change.serverID == copy.serverID else { return false }
                // A show's mark reaches its episodes, as on its server.
                if case .played = change.kind, change.itemID == copy.item.seriesID { return true }
                return change.itemID == copy.item.id
            }
            guard !changes.isEmpty else { return copy }
            var base = copy.item
            base.userData = changes.reduce(base.userData ?? UserData()) { $1.kind.applied(to: $0) }
            return ItemCopy(serverID: copy.serverID, item: base)
        })
    }
}
