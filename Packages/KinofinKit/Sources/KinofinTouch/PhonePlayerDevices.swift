#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

struct PhonePlayerDevices: View {
    let model: TouchPlayerModel
    @Environment(RemoteModel.self) private var remote
    @Environment(TouchPlayback.self) private var playback
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let item = model.moveItem ?? MergedItem(id: model.item.id, copies: [ItemCopy(serverID: model.copy.serverID, item: model.item)])
        let movingTo = playback.movingTo
        return DeviceSheetView(
            rows: DeviceSheetPresentation.moveRows(targets: remote.devices, item: item,
                serverName: model.copy.serverName, unreachable: remote.disconnectedServerIDs),
            select: { choice in
                guard case .target(let id) = choice, let target = remote.targets.first(where: { $0.id == id })?.target else { return }
                Task {
                    guard !playback.moving else { return }
                    await playback.move(to: target, remote: remote)
                    if playback.moveIssue == nil { dismiss() }
                }
            }, close: { dismiss() }, issue: playback.moveIssue, moving: playback.moving || movingTo != nil,
            movingTo: movingTo.map { .target(deviceID: $0) })
    }
}
#endif
