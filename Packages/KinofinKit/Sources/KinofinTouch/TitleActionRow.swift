#if os(iOS)
import KinofinModels
import SwiftUI
import UIKit

/// The phone reserves three circles' worth of space beside Play or Request (`ActionRow`).
struct TitleActionRow<Primary: View, Circles: View>: View {
    var adaptsLastSecondary = false
    /// Its words may shrink, as a status's do: a little of that comes before a second row.
    var primaryShrinks = false
    /// Opened from the spotlight: Play grows from that one's width, the circles riding on its edge.
    var playWidths: PlayWidths? = nil
    @State private var grown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewBuilder let primary: () -> Primary
    @ViewBuilder let circles: () -> Circles
    /// The page's own test for the iPad's layout, so a narrow window (Split View, Slide Over) is laid out as the phone.
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        // The iPad's Play is the spotlight's width already.
        let open = grown || playWidths?.spotlight == nil || reduceMotion || PadLayout.wide(width)
        // In no GlassEffectContainer: in one, the glass of a button took the touches of a menu that was open over it, and
        // the middle of Download Seasons… did nothing (iOS 27.2, 26 December 2026). It looks the same without.
        ActionLayout(
            naturalWidth: PadLayout.wide(width), adaptsLastSecondary: adaptsLastSecondary,
            primaryShrinks: primaryShrinks, startWidth: playWidths?.spotlight ?? 0, growth: open ? 1 : 0
        ) {
            primary().onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { playWidths?.page = $0 }
            circles()
        }
        .controlSize(.large)
        // With the system's zoom, not after it: no delay, and the curve that came closest to the zoom's own, measured
        // frame by frame. Starting once the page had landed felt slow and separate (owner, 2026-12-19).
        .animation(reduceMotion ? nil : TouchMotion.move, value: open)
        .onAppear { grown = true }
    }
}

/// Play as the title page's, on a page with nothing to choose behind it: a collection's and a playlist's.
struct PlayButton: View {
    let play: @MainActor () -> Void
    @State private var plays = 0
    /// The title page's circle symbol box, so Play and More stand at the same size.
    @ScaledMetric(relativeTo: .body) private var symbolSize: CGFloat = 24
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        Button { plays += 1; play() } label: {
            // Said outright: a list sets a label its own way, with a wide gap before the word, and on the iPad without it.
            Label("Play", systemImage: "play.fill").labelStyle(.titleAndIcon).labelIconToTitleSpacing(8)
                .frame(maxWidth: PadLayout.wide(width) ? nil : .infinity, minHeight: symbolSize)
        }
        .primaryButton(floating: true)
        .touchHaptic(.impact(weight: .light), trigger: plays)
    }
}

private struct ActionLayout: Layout {
    let naturalWidth: Bool
    let adaptsLastSecondary: Bool
    let primaryShrinks: Bool
    let startWidth: CGFloat
    /// 0: Play at `startWidth`; 1: the width the row gives it.
    var growth: CGFloat
    var animatableData: CGFloat {
        get { growth }
        set { growth = newValue }
    }
    private let spacing: CGFloat = 12

    private func frames(width: CGFloat?, subviews: Subviews) -> [CGRect] {
        guard let first = subviews.first else { return [] }
        let width = width.flatMap { $0.isFinite ? $0 : nil }
        let primary = first.sizeThatFits(.unspecified)
        let secondaries = subviews.dropFirst()
        var circles = secondaries.map { $0.sizeThatFits(.unspecified) }
        let fixedCircles = circles.dropLast(adaptsLastSecondary ? 1 : 0)
        // As tall as Play. None on a collection's page with nowhere else to play: Play is still the width it has anywhere.
        let circleWidth = fixedCircles.map(\.width).max() ?? primary.height
        let circle = circleWidth + spacing
        // Down to nine tenths of their size for the words themselves.
        let least = primary.width * (primaryShrinks ? 0.95 : 1)
        let side = width.flatMap { ActionRow.side(row: $0, primary: least, circle: circle, count: circles.count) }
        var sideWidth = naturalWidth ? CGFloat(circles.count) * circle : side.map { CGFloat($0) } ?? 3 * circle
        if adaptsLastSecondary, let adaptive = secondaries.last, let trailer = circles.indices.last {
            let otherWidth = fixedCircles.reduce(0) { $0 + $1.width + spacing }
            let available = naturalWidth ? (width.map { $0 - primary.width } ?? (otherWidth + spacing + circles[trailer].width)) : sideWidth
            // Let ViewThatFits measure the trailer with the room left after Request and More.
            let actionWidth = max(circleWidth, available - otherWidth - spacing)
            circles[trailer] = adaptive.sizeThatFits(.init(width: actionWidth, height: nil))
            if naturalWidth { sideWidth = otherWidth + circles[trailer].width + spacing }
        }
        let wraps = width.map { naturalWidth ? $0 < primary.width + sideWidth : side == nil } ?? false
        // Never wider than the row, whose text then shrinks to it: at the largest text sizes it left the screen.
        let room = width.map { $0 - (wraps ? 0 : sideWidth) }
        let fullWidth = naturalWidth ? primary.width : room ?? primary.width
        let mainWidth = startWidth + (fullWidth - startWidth) * growth
        let mainHeight = first.sizeThatFits(.init(width: mainWidth, height: nil)).height
        let circleHeight = circles.map(\.height).max() ?? 0
        let rowHeight = max(mainHeight, circleHeight)
        var x = wraps ? 0 : mainWidth + spacing
        let y = wraps ? mainHeight + spacing : 0
        return [CGRect(x: 0, y: wraps ? 0 : (rowHeight - mainHeight) / 2, width: mainWidth, height: mainHeight)] + circles.map { circle in
            let frame = CGRect(x: x, y: y + ((wraps ? circleHeight : rowHeight) - circle.height) / 2, width: circle.width, height: circle.height)
            x += circle.width + spacing
            return frame
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = frames(width: proposal.width, subviews: subviews)
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 0
        return CGSize(width: max(naturalWidth ? 0 : width, frames.map(\.maxX).max() ?? 0), height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = frames(width: proposal.width, subviews: subviews)
        for (view, frame) in zip(subviews, frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.midX, y: bounds.minY + frame.minY), anchor: .top,
                proposal: ProposedViewSize(frame.size))
        }
    }
}
#endif
