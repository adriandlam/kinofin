import AppKit
import SwiftUI

/// A page's scroll view, as a Mac's own with a trackpad: the bar shows while the page scrolls and takes no room, and
/// the page doesn't pull away from its top or bottom.
///
/// With a mouse plugged in macOS keeps a 17 pt strip for the bar, which cut every backdrop and shelf short of the
/// window's edge; hiding the bar altogether left no sign of where the page was (owner, 2026-12-02). Pulled past its
/// top, a page showed bare window above its backdrop.
private struct PageScrolling: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ view: NSView, context: Context) { (view as? Probe)?.apply() }

    final class Probe: NSView {
        private var observing = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
            guard !observing else { return }
            observing = true
            // The scroll view takes the system's style back when a mouse is plugged in or out; ours goes on after.
            NotificationCenter.default.addObserver(
                self, selector: #selector(styleChanged), name: NSScroller.preferredScrollerStyleDidChangeNotification,
                object: nil)
        }

        @objc private func styleChanged() {
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }

        override func layout() {
            super.layout()
            apply()
        }

        func apply() {
            guard let scroll = enclosingScrollView else { return }
            if scroll.scrollerStyle != .overlay { scroll.scrollerStyle = .overlay }
            if scroll.verticalScrollElasticity != .none { scroll.verticalScrollElasticity = .none }
        }

    }
}

extension View {
    /// On the content inside a page's `ScrollView`.
    func pageScrolling() -> some View { background(PageScrolling().frame(width: 0, height: 0)) }
}

extension View {
    /// A page's one message (nothing here, it can't be reached, it's on its way): in the middle of the page, across
    /// and down. `taken` is the height the page gives to everything else, its title line and its margins. Without the
    /// width it was as wide as its words and sat at the page's leading edge.
    func centeredInPage(taken: CGFloat) -> some View {
        frame(maxWidth: .infinity)
            .containerRelativeFrame(.vertical, alignment: .center) { height, _ in max(height - taken, 0) }
    }
}
