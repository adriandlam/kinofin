#if os(iOS)
import KinofinModels
import SwiftUI

/// Favorite, as the Mac's heart answers it: turning it on, the heart grows from small past its size and settles while
/// a ring spreads from it and thins away (the app's one bounce), with a tap of the Taptic Engine. With Reduce Motion it
/// just appears.
struct TouchHeartButton: View {
    let on: Bool
    let toggle: () -> Void
    /// The symbol's box, so the circle matches its neighbours in a row whatever the glyph's own shape.
    var symbolSize: CGFloat? = nil
    var floating = false
    @State private var grown = true
    // At rest the ring is spread and gone: a title that opens already a favourite shows none.
    @State private var ring = true
    /// Counts the taps that turn it on: only those buzz, and a favourite arriving from elsewhere doesn't.
    @State private var turnedOn = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let overshoot: Animation = {
        let p = HeartPop.overshootPoints
        return .timingCurve(p.x1, p.y1, p.x2, p.y2, duration: HeartPop.duration)
    }()
    /// The system pink (the Mac's favourite pink is its dark value), so it follows Increase Contrast.
    static let pink = Color.pink

    var body: some View {
        Button {
            if !on { turnedOn += 1 }
            toggle()
        } label: {
            // The heart grows, not its circle.
            Image(systemName: on ? "heart.fill" : "heart")
                .foregroundStyle(on ? AnyShapeStyle(Self.pink) : AnyShapeStyle(.primary))
                .scaleEffect(grown ? 1 : HeartPop.initialScale)
                .contentTransition(.identity)
                .frame(width: symbolSize, height: symbolSize)
        }
        .circleButton(floating: floating)
        .accessibilityLabel(on ? "Remove from Favorites" : "Add to Favorites")
        .overlay {
            if on, !reduceMotion {
                Circle().stroke(Self.pink, lineWidth: HeartPop.ringLineWidth).frame(width: 22, height: 22)
                    .scaleEffect(ring ? HeartPop.ringScale : 1).opacity(ring ? 0 : HeartPop.ringOpacity)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        // Only a tap that turns it on pops: a favourite arriving with the page's load (a show opened bare from an
        // episode) just appears. The tap sets the favourite at once, so the ring is there to spread.
        .onChange(of: turnedOn) { _, _ in
            guard !reduceMotion else { return }
            // From small and ringless, without animation; then the grow and the spreading ring together.
            var reset = Transaction()
            reset.disablesAnimations = true
            withTransaction(reset) { (grown, ring) = (false, false) }
            withAnimation(Self.overshoot) { grown = true }
            withAnimation(TouchMotion.easeOut(HeartPop.duration)) { ring = true }
        }
        .touchHaptic(.impact(weight: .light), trigger: turnedOn)
    }
}
#endif
