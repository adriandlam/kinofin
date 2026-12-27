#if os(iOS)
import SwiftUI

/// What a row's circle says: chosen, open, some of the rows it stands for (All Seasons), or taken already.
enum SelectionMark {
    case on, off, some, taken
}

/// A row that is ticked: Library's and Downloads' Edit, the seasons sheets and Request Titles. One view, so a tick
/// looks, changes, taps and reads the same in all of them (owner, 2026-12-21: "everything in the app should be
/// consistent", with Library's Edit as the one to follow).
/// A button, not the system's edit-mode selection: that filled each chosen row grey, drew its circle in the row's grey
/// and faded it in, and dropped the circle of a row that can't be chosen, putting it out of line.
struct SelectionRow<Content: View>: View {
    /// nil: its list isn't being edited, and a tap does what the row is for. One view for both, so that Edit's circle comes in
    /// from the side and moves the row over: a second one, with its picture loaded again, faded in over the first (owner,
    /// 2026-12-24).
    let mark: SelectionMark?
    let tap: () -> Void
    @ViewBuilder let content: Content
    @State private var taps = 0
    @ScaledMetric(relativeTo: .body) private var circleWidth = 20.0

    var body: some View {
        // One taken already is no button: disabled, it would dim the words that say why.
        if mark == .taken {
            row.accessibilityElement(children: .combine)
        } else {
            // The list's own button, which lights the row under the finger, as every row that opens something does.
            Button {
                tap()
                if mark != nil { taps += 1 }
            } label: { row }
            .foregroundStyle(.primary)
            .touchHaptic(.selection, trigger: taps)
            .accessibilityAddTraits(mark == .on ? .isSelected : [])
        }
    }

    private var row: some View {
        HStack(spacing: 0) {
            // Its room comes in with it, so it travels as far as what it moves.
            if let mark { circle(mark).padding(.trailing, 12).transition(.move(edge: .leading).combined(with: .opacity)) }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // The line under it starts where the title does once the circle is in: the list doesn't look again as it slides.
        .alignmentGuide(.listRowSeparatorLeading) { $0[.listRowSeparatorLeading] + (mark == nil ? circleWidth + 12 : 0) }
        .contentShape(.rect)
    }

    /// White with a dark check when chosen, an outline when open, grey when taken.
    private func circle(_ mark: SelectionMark) -> some View {
        Image(systemName: mark == .off ? "circle" : mark == .some ? "minus.circle.fill" : "checkmark.circle.fill")
            .symbolRenderingMode(.palette)
            .foregroundStyle(mark == .off ? AnyShapeStyle(.secondary) : AnyShapeStyle(.black),
                mark == .taken ? AnyShapeStyle(.secondary) : AnyShapeStyle(.white))
            // A selection circle changes at once: inside any other animation it read as slow (owner, 2026-12-20). Only its
            // change: it comes in and leaves with the row's own.
            .animation(nil, value: mark)
            .frame(width: circleWidth)
            .accessibilityHidden(true)
    }
}

/// Edit, then Done in its place, for a list edited where it stands (Library, Downloads).
/// Not the system's `EditButton`: the white accent would draw its prominent Done white on white.
struct ListEditButton: View {
    let editing: Bool
    let toggle: () -> Void
    @State private var taps = 0

    var body: some View {
        Button(editing ? "Done" : "Edit") {
            toggle()
            taps += 1
        }
        .touchHaptic(.selection, trigger: taps)
    }
}
#endif
