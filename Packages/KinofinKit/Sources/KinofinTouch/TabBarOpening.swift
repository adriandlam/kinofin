#if os(iOS)
import UIKit

/// The folded tab bar opens as one scrolls back, wherever on the page. By itself the system opens it only at the top of
/// the page or at a quick flick: after a slow scroll back it stayed folded for seconds (owner, 2026-12-31).
final class TabBarOpening: UIPanGestureRecognizer, UIGestureRecognizerDelegate {
    private weak var tabs: UITabBarController?
    private var hasOpened = false

    static func watch(_ tabs: UITabBarController) {
        // The iPad's bar stands at the top and never folds.
        guard tabs.traitCollection.userInterfaceIdiom == .phone,
            tabs.view.gestureRecognizers?.contains(where: { $0 is TabBarOpening }) != true
        else { return }
        tabs.view.addGestureRecognizer(TabBarOpening(tabs))
    }

    private init(_ tabs: UITabBarController) {
        self.tabs = tabs
        super.init(target: nil, action: nil)
        addTarget(self, action: #selector(moved))
        cancelsTouchesInView = false
        delegate = self
    }

    @objc private func moved() {
        if state == .began { hasOpened = false }
        let back = translation(in: view).y
        // From the farthest the finger was, not from where it touched down.
        if back < 0 { setTranslation(.zero, in: view) }
        // More than a thumb wanders while it rests, less than a line of posters.
        guard back >= 24, !hasOpened, let tabs else { return }
        hasOpened = true
        // UIKit has no way to open it. Told to fold at the other direction, it opens as by itself, and stays open when
        // told back in the same moment (iOS 26.5 and 27.2). `.never` did it without the animation on 27.2. The system
        // then waits for the next drag before it folds the bar again.
        tabs.tabBarMinimizeBehavior = .onScrollUp
        tabs.tabBarMinimizeBehavior = .onScrollDown
    }

    /// Only on what scrolls: a finger that goes down a library's letters moves the page on, not back.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let touched = touch.view else { return false }
        return sequence(first: touched, next: \.superview).contains { $0 is UIScrollView }
    }

    /// A shelf swept sideways leaves the bar alone.
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        let speed = velocity(in: view)
        return abs(speed.y) > abs(speed.x)
    }

    /// Beside whatever scrolls.
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool { true }
}
#endif
