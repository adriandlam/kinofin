#if os(iOS)
import SwiftUI

/// A season in a seasons sheet; `note` stands at its trailing edge ("In Library", "10 Episodes", "Downloaded").
struct SeasonSelectionRow: Identifiable, Equatable {
    let number: Int
    let title: String
    let note: String?
    /// Can be chosen: not in the library or asked for (Request), not downloaded already (Download).
    let open: Bool
    var id: Int { number }
}

/// Request Seasons and Download Seasons, one list: a check circle on "All Seasons" and on each season, Cancel and the
/// action in the toolbar. `top` is what comes first (Request's Quality, the server).
struct SeasonSelectionSheet<Top: View>: View {
    let title: String
    let action: String
    let rows: [SeasonSelectionRow]
    /// Chosen to start; nil: every open season.
    var start: Set<Int>? = nil
    var footer: (Set<Int>) -> String? = { _ in nil }
    /// On the right of All Seasons (Request: every open season's episodes).
    var allDetail: String? = nil
    var load: @MainActor () async -> Void = {}
    /// The chosen seasons, in order; true once done, which closes the sheet.
    let send: @MainActor ([Int]) async -> Bool
    @ViewBuilder let top: () -> Top
    @Environment(\.dismiss) private var dismiss
    /// Nil until the person changes it: `start`, as rows arrive.
    @State private var chosen: Set<Int>?
    @State private var sending = false
    @State private var failed = 0
    /// Until `load` answers: a show found by search doesn't know its seasons before its page arrives.
    @State private var loading = true

    private var open: [Int] { rows.filter(\.open).map(\.number) }
    private var picked: Set<Int> { (chosen ?? start ?? Set(open)).intersection(open) }
    private var allState: (mark: SelectionMark, label: String) {
        picked.isEmpty ? (.off, "None chosen") : picked.count == open.count ? (.on, "All chosen") : (.some, "Some chosen")
    }

    var body: some View {
        NavigationStack {
            List {
                top()
                if rows.isEmpty {
                    Section {
                        if loading {
                            LoadingIndicator().accessibilityLabel("Loading Seasons").frame(maxWidth: .infinity, minHeight: 88)
                        } else {
                            LabeledContent("Couldn’t Load Seasons") {
                                Button("Try Again") { Task { await reload() } }
                            }
                        }
                    }
                } else {
                    Section {
                        // Its circle stands for the seasons below, mixed when only some are chosen.
                        SelectionRow(mark: allState.mark) {
                            chosen = picked.count == open.count ? [] : Set(open)
                        } content: {
                            // With no content of its own it lost its label too for VoiceOver.
                            if let allDetail {
                                LabeledContent("All Seasons") { Text(allDetail).foregroundStyle(.secondary) }
                            } else {
                                Text("All Seasons")
                            }
                        }
                        .disabled(open.isEmpty)
                        .accessibilityValue(allState.label)
                    }
                }
                Section {
                    ForEach(rows) { season in
                        // One already here keeps its slot with a grey check, not the white one of a season chosen; its
                        // note says why ("In Library", "Downloaded").
                        SelectionRow(mark: !season.open ? .taken : picked.contains(season.number) ? .on : .off) {
                            chosen = picked.symmetricDifference([season.number])
                        } content: {
                            LabeledContent(season.title) {
                                if let note = season.note { Text(note).foregroundStyle(.secondary) }
                            }
                        }
                    }
                } footer: {
                    if let footer = footer(picked) { Text(footer) }
                }
            }
            .fitsSheet()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            // "Request 3 Seasons" beside it says the same, and leaves it no room.
            .toolbar(removing: .title)
            .toolbar {
                // Once sent, it stays until the answer: closing it then would leave the action running unseen.
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(sending) }
                ToolbarItem(placement: .confirmationAction) {
                    if sending {
                        LoadingIndicator(small: true)
                    } else {
                        // White with a black label, as the app's main buttons: the white accent alone would draw it white on white.
                        Button(actionTitle, role: .confirm, action: confirm).tint(.white).foregroundStyle(.black).disabled(picked.isEmpty)
                    }
                }
            }
            .touchHaptic(.error, trigger: failed)
        }
        .fittedSheet()
        .interactiveDismissDisabled(sending)
        .preferredColorScheme(.dark)
        .task { await reload() }
    }

    private func reload() async {
        loading = true
        await load()
        loading = false
    }

    /// What the button does, counted: "Request 3 Seasons", "Download 1 Season".
    private var actionTitle: String {
        picked.isEmpty ? action : "\(action) \(picked.count) \(picked.count == 1 ? "Season" : "Seasons")"
    }

    private func confirm() {
        sending = true
        Task {
            let done = await send(open.filter(picked.contains))
            sending = false
            if done { dismiss() } else { failed += 1 }
        }
    }
}
#endif
