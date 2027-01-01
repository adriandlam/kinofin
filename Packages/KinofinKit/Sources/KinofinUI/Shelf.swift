import KinofinKit
import KinofinModels
import SwiftUI

/// A titled row that scrolls sideways, tiles snapping to the gutter. With no items yet it shows its layout, redacted.
struct Shelf<Tile: View>: View {
    let title: AttributedString
    let items: [MergedItem]?
    /// The whole list, as a grid pushed over the page; nil when the shelf is all of it.
    var seeAll: (() -> Void)?
    var placeholderCount = 8
    /// Continue Watching plays where it was left; other shelves open the title's page.
    var plays = false
    var continuesWatching = false
    /// The tiles' artwork height, for the arrows; nil reads it from the tile's kind.
    var artHeight: CGFloat?
    @ViewBuilder var tile: (MergedItem) -> Tile
    @Environment(LibraryModel.self) private var library

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ShelfHeader(title: title, seeAll: seeAll)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 16) {
                    if let items {
                        ForEach(items) { item in
                            Button {
                                if plays { Task { await library.play(item) } } else { library.open(item) }
                            } label: {
                                tile(item)
                            }
                            .buttonStyle(.plain)
                            .fetchedWhenPointedAt(item, plays: plays)
                            // A person isn't a title: Play and Mark as Watched mean nothing there.
                            .modifier(ItemMenuUnlessPerson(item: item, continuesWatching: continuesWatching))
                        }
                    } else {
                        ForEach(0..<placeholderCount, id: \.self) { _ in tile(Shelf.placeholder) }
                            .redacted(reason: .placeholder)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, 40, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .pagingArrows(
                artHeight: artHeight ?? (Tile.self == StillTile.self ? 280 * 9 / 16 : 148 * 3 / 2),
                first: items?.first?.id
            )
            .scrollClipDisabled()
        }
        // The first card of Continue Watching is what Home is mostly opened for. Home's own pictures go first.
        .task(id: continuesWatching ? items?.first?.id : nil) {
            guard continuesWatching, let first = items?.first, (try? await Task.sleep(for: .seconds(2))) != nil
            else { return }
            await library.readAhead(first)
        }
    }

    static var placeholder: MergedItem {
        var item = BaseItem(id: "placeholder", name: "Title Placeholder", serverID: "", type: .movie)
        item.productionYear = 2026
        return MergedItem(id: "placeholder", copies: [ItemCopy(serverID: "", item: item)])
    }
}

/// A shelf's title, and See All at the line's other end.
struct ShelfHeader: View {
    let title: AttributedString
    let seeAll: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if let seeAll {
                Button("See All", action: seeAll)
                    .buttonStyle(TextActionStyle(size: 13))
            }
        }
        .padding(.horizontal, 40)
    }
}

/// A sideways row's arrows (canvas Show board): with no scroll bar, a mouse pages with a glass circle at each end,
/// centred on the artwork, shown whenever there is more that way. (Shown only under the pointer, nobody found them.)
struct PagingArrows: ViewModifier {
    /// The artwork's height, so the arrows sit on its middle.
    let artHeight: CGFloat
    let stand: EpisodeStand?
    /// Its first title. A new one there brings the row back to its start, as the iPhone's `ShelfRow`.
    let first: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position: ScrollPosition
    /// Only what is drawn is state: written when an arrow appears or leaves, not on every frame of a scroll.
    @State private var more = Ends()
    /// What an arrow's click reads. Not observed, so the offset moving draws nothing again.
    @State private var row = Row()

    /// `stand`: a row of episodes is born showing its own first. Scrolled to once the row had appeared, a row coming in
    /// under an animation slid sideways as it did.
    init(artHeight: CGFloat, stand: EpisodeStand? = nil, first: String? = nil) {
        self.artHeight = artHeight
        self.stand = stand
        self.first = first
        let start = stand?.start.map { ScrollPosition(id: $0, anchor: .leading) }
        _position = State(initialValue: start ?? ScrollPosition())
    }

    struct RowGeometry: Equatable {
        var offset: CGFloat = 0
        var start: CGFloat = 0
        var end: CGFloat = 0
        var viewport: CGFloat = 0
    }
    struct Ends: Equatable {
        var back = false
        var forward = false
    }
    @MainActor final class Row {
        var geometry = RowGeometry()
        let wayBack = RowReturn()
    }

    func body(content: Content) -> some View {
        content
            .scrollIndicators(.never)
            .scrollPosition($position)
            .onChange(of: stand) { old, now in
                guard let old, let now, let id = old.moves(to: now) else { return }
                withAnimation(old.opened != now.opened || reduceMotion ? nil : Motion.easeOut(0.3)) {
                    position.scrollTo(id: id, anchor: .leading)
                }
            }
            .onScrollPhaseChange { last, phase in
                if [last, phase].contains(where: { $0 != .idle && $0 != .animating }) { row.wayBack.use() }
            }
            .task(id: first) {
                let isDue = await row.wayBack.isDue(for: first) {
                    NSWorkspace.shared.isVoiceOverEnabled || NSWorkspace.shared.isSwitchControlEnabled
                }
                if isDue {
                    withAnimation(reduceMotion ? nil : Motion.easeOut(0.3)) { position.scrollTo(edge: .leading) }
                }
            }
            .onScrollGeometryChange(for: RowGeometry.self) { g in
                // The container's width comes without the insets on either side, so the furthest a row scrolls is its
                // content less the container less the leading inset (the end counted from the container alone sat
                // 200 pt past it, and Next never went away).
                RowGeometry(
                    offset: g.contentOffset.x, start: -g.contentInsets.leading,
                    end: g.contentSize.width - g.containerSize.width - g.contentInsets.leading,
                    viewport: g.containerSize.width)
            } action: { _, new in
                row.geometry = new
                row.wayBack.isAway = new.offset > new.start + 1
                let ends = Ends(back: new.offset > new.start + 1, forward: new.offset < new.end - 1)
                if ends != more { more = ends }
            }
            // A scroll view reaches into the safe area, which the floating sidebar is: scrolled tiles showed under
            // it. The mask keeps to the safe area, so it clips at the sidebar's edge; above and below stay free for
            // what tiles draw past their frame.
            .mask { Rectangle().padding(.vertical, -40) }
            .overlay(alignment: .topLeading) { arrow(back: true).padding(.leading, 8) }
            .overlay(alignment: .topTrailing) { arrow(back: false).padding(.trailing, 8) }
            .animation(Motion.easeOut(Motion.fade), value: more.back)
            .animation(Motion.easeOut(Motion.fade), value: more.forward)
    }

    @ViewBuilder private func arrow(back: Bool) -> some View {
        // Inserted, not faded: glass doesn't fade with its view's opacity.
        if back ? more.back : more.forward {
            Button {
                self.row.wayBack.use()
                // A page, less a tile's worth, so the last one seen stays in sight.
                let row = row.geometry
                let step = max(row.viewport - 160, 160)
                let target = min(max(row.offset + (back ? -step : step), row.start), row.end)
                withAnimation(reduceMotion ? nil : Motion.easeOut(0.3)) { position.scrollTo(x: target) }
            } label: {
                Hover { hovering in
                    Image(systemName: back ? "chevron.left" : "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.onMedia)
                        .frame(width: 28, height: 28)
                        .glassEffect(.regular, in: .circle)
                        .glassWash(Circle(), hovering: hovering)
                        .contentShape(.circle)
                }
            }
            .buttonStyle(.plain)
            .padding(.top, max(artHeight / 2 - 14, 0))
            .transition(.opacity)
            .accessibilityLabel(back ? "Previous" : "Next")
        }
    }
}

extension View {
    func pagingArrows(artHeight: CGFloat, stand: EpisodeStand? = nil, first: String? = nil) -> some View {
        modifier(PagingArrows(artHeight: artHeight, stand: stand, first: first))
    }
}

private struct ItemMenuUnlessPerson: ViewModifier {
    let item: MergedItem
    var continuesWatching = false

    func body(content: Content) -> some View {
        // One view for certain, as in `ItemMenuUnlessFolder`.
        ZStack {
            if item.representative.type == .person {
                content
            } else {
                content.itemMenu(item, continuesWatching: continuesWatching)
            }
        }
    }
}
