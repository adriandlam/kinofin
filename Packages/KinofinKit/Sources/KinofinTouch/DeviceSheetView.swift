#if os(iOS)
import KinofinModels
import SwiftUI

struct DeviceSheetView: View {
    let rows: [DeviceSheetRow]
    let select: (RemoteModel.Destination) -> Void
    let close: () -> Void
    var issue: String? = nil
    var moving: Bool = false
    var movingTo: RemoteModel.Destination? = nil
    @State private var selectionFeedback = 0
    @Environment(RemoteModel.self) private var remote: RemoteModel?
    @Environment(\.inFront) private var inFront

    var body: some View {
        NavigationStack {
            List {
                let kinofin = rows.filter { $0.destination != .phone && !$0.isOtherPlayer }
                // A failed move reads as an error, under the devices it was moving to, as Settings' failures do.
                if let issue, kinofin.isEmpty { Text(issue).foregroundStyle(.red) }
                if let phone = rows.first(where: { $0.destination == .phone }) {
                    Section {
                        device(phone)
                    } footer: {
                        // A list ends right under its last footer; rows keep their own room.
                        if rows.count == 1 { Text(DeviceSheetPresentation.emptyMessage).padding(.bottom, 12) }
                    }
                } else if rows.isEmpty {
                    Text(DeviceSheetPresentation.emptyMessage).foregroundStyle(.secondary)
                }
                if !kinofin.isEmpty {
                    Section {
                        ForEach(kinofin) { row in device(row) }
                    } header: {
                        Text("Kinofin")
                    } footer: {
                        if let issue { Text(issue).foregroundStyle(.red) }
                    }
                }
                let others = rows.filter(\.isOtherPlayer)
                if !others.isEmpty {
                    Section("Other Players") {
                        ForEach(others) { row in device(row) }
                    }
                }
            }
            .fitsSheet()
            .navigationTitle("Play On").navigationBarTitleDisplayMode(.inline)
            // Choosing a device acts at once: nothing to confirm, so the standard Close (none in a popover).
            .touchOptionsClose(close)
        }
        .fittedSheet()
        .preferredColorScheme(.dark)
        .touchHaptic(.selection, trigger: selectionFeedback)
        // Not from behind another app, where a TV channel in Picture in Picture keeps the remote connected.
        .task(id: inFront) { if inFront { await remote?.followDevices() } }
    }

    private func device(_ row: DeviceSheetRow) -> some View {
        Button {
            guard !row.isSource else { return }
            if !row.isSelected { selectionFeedback += 1 }
            select(row.destination)
        } label: {
            // Not LabeledContent: it set the checkmark under a name and status as wide as the row.
            HStack {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        // The kind that tells two same-named devices apart follows the name, in grey: the
                        // trailing column is the checkmark's alone.
                        HStack(spacing: 6) {
                            Text(row.nameCaption.leading)
                            if !row.nameCaption.trailing.isEmpty {
                                Text(row.nameCaption.trailing).foregroundStyle(.secondary)
                            }
                        }
                        if let status = row.statusCaption {
                            // The system's grey as it is: the hierarchical secondary under a disabled row's grey
                            // stepped down twice, and this is the line that says why the row can't be chosen.
                            CaptionFactsView(facts: status, inList: true)
                                .font(.subheadline).foregroundStyle(Color(.secondaryLabel))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } icon: { Image(systemName: row.glyph) }
                if movingTo == row.destination { LoadingIndicator(small: true) }
                else if row.isSelected { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint) }
            }
            .foregroundStyle(row.isEnabled ? Color.primary : Color.secondary)
        }
        .disabled(!row.isEnabled || moving)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.name)
        .accessibilityValue(Text(movingTo == row.destination ? "Moving playback" : row.status ?? ""))
        .accessibilityAddTraits(row.isSelected ? [.isButton, .isSelected] : .isButton)
    }
}
#endif
