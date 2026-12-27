import KinofinKit
import KinofinModels
import SwiftUI

/// The command bar (board `CommandBar`): one nearly opaque raised panel near the top of the window, the window dimmed
/// under it. Glass took on the page's colours behind it and went muddy; the design system asks for a solid panel
/// (owner chose the proposed one on the command bar board, 2026-12-05). Mac menu sizes: a 16 pt field, 13 pt rows. ↑ and ↓ move, Return runs (⌘Return plays a title), Esc or a click outside closes. It arrives with a short fall
/// and fade; with Reduce Motion, a fade. A row with a chevron (Change Subtitles) pushes its own page in, and so does a
/// question (Sign Out of Trakt…), its answer one red row; ←, Delete in the empty field, or Esc goes back.
struct CommandBar: View {
    @Bindable var model: CommandBarModel
    let close: () -> Void
    /// The panel falls the last 8 pt as the dim fades in; with Reduce Motion it only fades.
    @State private var settled = false
    /// Where the pointer was when the rows last changed under it, and whether the pointer chose the selection.
    @State private var pointerAt = NSEvent.mouseLocation
    @State private var pointed = false
    /// Each page's rows' height. The panel takes the open page's, so it eases from one to the other in the push
    /// instead of jumping to the taller of the two; a page not measured yet holds the last one's until it is.
    @State private var heights: [String?: CGFloat] = [:]
    @State private var heldHeight: CGFloat?
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // 160 pt down a 900 pt window with up to 440 pt of rows; in a shorter window it sits higher and lists less, so
        // its last rows never run off the bottom.
        GeometryReader { window in
            let top = min(160, window.size.height * 0.18)
            ZStack(alignment: .top) {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()
                    .contentShape(.rect)
                    .onTapGesture(perform: close)
                    .accessibilityHidden(true)
                panel(listHeight: Self.listHeight(window: window.size.height, top: top))
                    .frame(width: 580)
                    .padding(.top, top)
                    .offset(y: settled || reduceMotion ? 0 : -8)
                    .onAppear { withAnimation(Motion.easeOut(0.2)) { settled = true } }
            }
            .frame(maxWidth: .infinity)
        }
    }

    /// The most the rows may take: 440 pt, or what the window leaves under the field (52 pt) with 40 pt to spare.
    static func listHeight(window: CGFloat, top: CGFloat) -> CGFloat {
        max(120, min(440, window - top - 52 - 40))
    }

    private func panel(listHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            // The rows' columns: the magnifier over their symbols, the words over their names.
            HStack(spacing: 8) {
                // In a page, the way back: as a navigation stack's, at the leading edge.
                if model.opened == nil {
                    Image(systemName: "magnifyingglass").font(.system(size: 14)).foregroundStyle(.secondary).frame(width: CommandRowView.iconWidth)
                } else {
                    Hover { hovering in
                        Button { _ = back() } label: {
                            Image(systemName: "chevron.left").font(.system(size: 14, weight: .semibold)).frame(width: 28, height: 28)
                                .background(hovering ? Palette.fillStrong : .clear, in: .circle)
                                .contentShape(.circle)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .named("Back")
                        .frame(width: CommandRowView.iconWidth)
                    }
                }
                CommandField(
                    text: $model.query,
                    placeholder: model.placeholder,
                    move: { model.move($0) }, submit: { runSelected(play: $0) }, cancel: { if !back() { close() } },
                    back: { back() }, forward: forward)
                    .frame(height: 22)
                if model.opened == nil, model.search.searching { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, 16)
            .frame(height: 52)
            if !model.rows.isEmpty { Palette.separator.frame(height: 1) }
            // Opening a page pushes it in from the trailing side as the main list leaves by the leading one; back
            // reverses it. Each list only ever leaves and returns by its own side, so neither needs the direction.
            ZStack(alignment: .top) {
                list(maxHeight: listHeight)
                    .id(model.opened?.id)
                    .transition(reduceMotion ? .opacity : .move(edge: model.opened == nil ? .leading : .trailing))
            }
            .frame(height: heights[model.opened?.id] ?? heldHeight, alignment: .top)
            .clipped()
        }
        .background(Palette.raised.opacity(0.97), in: .rect(cornerRadius: 20, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Palette.separator) }
        .clipShape(.rect(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(0.5), radius: 30, y: 24)
    }

    private func list(maxHeight: CGFloat) -> some View {
        // Read here, not in the lazy stack's closures: a list sliding out keeps the rows it had, not the next page's.
        let sections = model.sections
        let rows = sections.flatMap(\.rows)
        let page = model.opened?.id
        let selected = rows.indices.contains(model.selection) ? rows[model.selection].id : nil
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(sections) { section in
                        if let title = section.title {
                            Text(title)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 10)
                                // Room above a group to part it from the last; a little below, so the label sits on its rows.
                                .padding(.top, section.id == sections.first?.id ? 6 : 16)
                                .padding(.bottom, 6)
                                .accessibilityAddTraits(.isHeader)
                        }
                        ForEach(section.rows) { row in
                            CommandRowView(row: row, selected: row.id == selected)
                                .id(row.id)
                                .onHover { inside in
                                    // Only a pointer that moved picks a row. One at rest had the row under it
                                    // selected as the bar opened, and again each time the results changed.
                                    let now = NSEvent.mouseLocation
                                    guard inside, now != pointerAt, page == model.opened?.id, let index = rows.firstIndex(of: row) else { return }
                                    pointerAt = now
                                    pointed = true
                                    model.selection = index
                                }
                                .onTapGesture { run(row, play: false) }
                        }
                    }
                }
                .padding(6)
            }
            .scrollBounceBehavior(.basedOnSize)
            // A palette steered by keys needs no scroller, and one ran into the panel's round corners. `.never`:
            // `.hidden` still draws it while a mouse is plugged in.
            .scrollIndicators(.never)
            .frame(maxHeight: maxHeight)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: model.selection) { _, _ in
                // The keys bring their row into view. The pointer's is already under it: scrolling to it moved the
                // list under a resting pointer, which picked the next row, and so on to the end.
                if pointed { pointed = false } else if let selected { proxy.scrollTo(selected) }
            }
            .onChange(of: rows) { _, _ in pointerAt = NSEvent.mouseLocation }
            // A page opens on the track playing, wherever it is in the list; back, the main list on the row that
            // opened it, which can sit under the titles (a Seerr title's).
            .onAppear { if let selected { proxy.scrollTo(selected) } }
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { height in
                if heights[page] == nil, heldHeight != nil {
                    withAnimation(Motion.barPush(reduceMotion: reduceMotion)) { heights[page] = height }
                } else {
                    heights[page] = height
                }
            }
        }
    }

    /// Opens a page of tracks, or goes back from one, with the push.
    private func push(_ change: () -> Void) {
        pointerAt = NSEvent.mouseLocation
        heldHeight = heights[model.opened?.id]
        withAnimation(Motion.barPush(reduceMotion: reduceMotion), change)
    }

    private func back() -> Bool {
        guard model.opened != nil else { return false }
        push { _ = model.back() }
        return true
    }

    /// → on a row that opens a page opens it.
    private func forward() -> Bool {
        let rows = model.rows
        guard rows.indices.contains(model.selection), rows[model.selection].opens else { return false }
        run(rows[model.selection], play: false)
        return true
    }

    private func runSelected(play: Bool) {
        let rows = model.rows
        guard rows.indices.contains(model.selection) else { return }
        run(rows[model.selection], play: play)
    }

    private func run(_ row: CommandRow, play: Bool) {
        if row.opens {
            push { model.run(row, play: play) {} }
        } else {
            model.run(row, play: play) { openSettings() }
        }
    }
}

/// One row: its symbol (a title's still), its name and detail, and its shortcut at the end; ↵ on the highlighted one
/// that has none. The highlight is the sidebar's grey.
private struct CommandRowView: View {
    /// One icon column, a still's width: every row's text starts at the same edge, and the words typed above it too.
    static let iconWidth: CGFloat = 36
    let row: CommandRow
    let selected: Bool

    var body: some View {
        HStack(spacing: 8) {
            icon.frame(width: Self.iconWidth)
            Text(title).font(.system(size: 13)).lineLimit(1).foregroundStyle(destructive ? Palette.red : .primary)
            if let detail { Text(detail).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1) }
            Spacer(minLength: 8)
            // A question's row says so with its "…", as a menu item's does.
            if case .action(let action) = row, action.list?.isQuestion == false {
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            } else if let trailing = trailing ?? (selected ? "↵" : nil) {
                Text(trailing).font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .padding(.horizontal, 10)
        // One height: a title's still and a command's symbol keep the same step down the list.
        .frame(height: 32)
        // The design system's row corners.
        .background(selected ? Palette.fillStrong : .clear, in: .rect(cornerRadius: 8, style: .continuous))
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder private var icon: some View {
        switch row {
        // The track playing is checked, as in a menu; in a page the others have no symbol.
        case .action(let action) where action.checked: Image(systemName: "checkmark").font(.system(size: 13, weight: .semibold))
        case .action(let action) where action.symbol.isEmpty: Color.clear
        // A Seerr title's backdrop, framed as a library title's still is.
        case .action(let action) where action.art != nil:
            RemoteArt(url: action.art, symbolSize: 0)
                .frame(width: Self.iconWidth, height: 20)
                .background(Palette.fill)
                .clipShape(.rect(cornerRadius: 3, style: .continuous))
        case .action(let action):
            Image(systemName: action.symbol).font(.system(size: 14)).foregroundStyle(action.destructive ? AnyShapeStyle(Palette.red) : AnyShapeStyle(.secondary))
        case .title(let item):
            Artwork(ref: StillTile.still(item.representative, width: 120))
                .frame(width: Self.iconWidth, height: 20)
                .background(Palette.fill)
                .clipShape(.rect(cornerRadius: 3, style: .continuous))
        case .goTo(let item, _): Image(systemName: item.symbol).font(.system(size: 14)).foregroundStyle(.secondary)
        case .openSettings: Image(systemName: "gear").font(.system(size: 14)).foregroundStyle(.secondary)
        case .showAll: Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        }
    }

    private var title: String {
        switch row {
        case .action(let action): action.title
        case .title(let item): item.representative.type == .episode ? item.representative.seriesName ?? item.title : item.title
        case .goTo(let item, _): item.title
        case .openSettings: "Settings"
        case .showAll(let term): "Show All Results for “\(term)”"
        }
    }

    private var detail: String? {
        switch row {
        case .action(let action): action.detail
        case .title(let item) where item.representative.type == .episode: Spoilers.number(item.representative)
        case .title(let item): LibraryWords.tileDetail(item.representative)
        default: nil
        }
    }

    private var destructive: Bool {
        if case .action(let action) = row { return action.destructive }
        return false
    }

    private var trailing: String? {
        switch row {
        case .action(let action): action.shortcut
        case .title(let item): TimeLeft.left(item)
        case .goTo(_, let shortcut): shortcut
        case .openSettings: "⌘,"
        case .showAll: nil
        }
    }
}

extension CommandRow {
    /// It pushes a page of its own in rather than running.
    var opens: Bool {
        if case .action(let action) = self { return action.list != nil }
        return false
    }
}
