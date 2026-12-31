#if os(iOS)
import SwiftUI

/// How much lower a page's title block sits on a phone: a share of the screen's height, so a taller phone gives the
/// artwork more room and a small one keeps the first heading above the tab bar (90 pt on an iPhone 17 Pro). Not of what
/// the bars at the foot leave: the page moved by 6 pt as the one for another device came or went.
enum PhoneHero {
    /// An iPhone 17 Pro's height: the first frame's guess, before the page has measured itself.
    static let assumedHeight: CGFloat = 874
    /// Less in the iPad's smallest windows, where Play lay under the tab bar: it ends about 410 pt under the lift, and
    /// the bar takes the last 90.
    static func lift(_ screenHeight: CGFloat) -> CGFloat {
        min(screenHeight * 0.114 - 10, screenHeight - 500).rounded()
    }
}

extension GeometryProxy {
    /// For `PhoneHero.lift`, on a page that ignores the safe area at its top.
    var screenHeight: CGFloat { size.height + safeAreaInsets.bottom }
}

extension View {
    /// The screen's height, for `PhoneHero.lift`.
    func measuresPageHeight(_ height: Binding<CGFloat>) -> some View {
        onGeometryChange(for: CGFloat.self, of: \.screenHeight) { if $0 > 0 { height.wrappedValue = $0 } }
    }

    /// On the content of a page whose artwork runs under the bar: its refresh spinner turns below the bar and over the
    /// artwork. The system puts it at the very top, behind the Dynamic Island or the iPad's tab bar.
    func refreshSpinnerBelowBar() -> some View {
        background(alignment: .top) { RefreshSpinnerDrop().frame(height: 0).accessibilityHidden(true) }
    }
}

private struct RefreshSpinnerDrop: UIViewRepresentable {
    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) {}

    final class Probe: UIView {
        private var pull: NSKeyValueObservation?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            var parent = superview
            while let view = parent, !(view is UIScrollView) { parent = view.superview }
            guard window != nil, let scroll = parent as? UIScrollView else { pull = nil; return }
            // As it is pulled: SwiftUI makes the control after the content, and may make another.
            pull = scroll.observe(\.contentOffset) { scroll, _ in
                MainActor.assumeIsolated {
                    guard let spinner = scroll.refreshControl else { return }
                    spinner.layer.shadowOpacity = Float(min(30, max(0, -scroll.contentOffset.y - 30)) / 50)
                    guard scroll.contentOffset.y < 0 else { return }
                    // The page leaves the bar's room out of its own insets; what it stands in still knows it. One that
                    // starts under the bar (Home without its spotlight, a plain grid) has the spinner right already.
                    let drop = scroll.safeAreaInsets.top > 0 ? 0
                        : sequence(first: scroll as UIView, next: \.superview).lazy.map(\.safeAreaInsets.top).first { $0 > 0 } ?? 0
                    if spinner.bounds.origin.y != -drop { spinner.bounds.origin.y = -drop }
                    spinner.layer.zPosition = 1
                    spinner.tintColor = .white
                    // A soft dark ground, or white on a light picture couldn't be seen. It comes as the spinner does.
                    let size = spinner.bounds.size
                    let middle = CGRect(x: size.width / 2, y: size.height / 2, width: 0, height: 0)
                    spinner.layer.shadowPath = CGPath(ellipseIn: middle.insetBy(dx: -20, dy: -20), transform: nil)
                    spinner.layer.shadowOffset = .zero
                    spinner.layer.shadowRadius = 16
                }
            }
        }
    }
}
#endif
