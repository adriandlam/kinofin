#if os(iOS)
import KinofinModels
import SwiftUI

/// Search beside the folded tab bar (owner, 2026-12-23): it stretches in place into a field, across and not down from
/// above as an accessory comes, and back again as the bar opens. The system has no such bar, so the shape is Kinofin's
/// own, over the system's button. A bar whose parts `TabBarParts` doesn't know keeps the system's.
@MainActor @Observable final class FoldedSearch {
    /// Where the shape is, in the window; nil while the system's own Search shows.
    private(set) var frame: CGRect?
    /// It is a field, or becoming one: changed inside the animation, so what it holds moves with its shape.
    private(set) var isField = false
    /// The whole field's width, for its words: fitted to the moving shape, they were cut and set again on every frame.
    private(set) var fieldWidth: CGFloat = 0
    /// Off while a title plays, as the mini player has that room.
    @ObservationIgnored var allowed = true
    /// The Search page has a field of its own.
    @ObservationIgnored var isOnSearch = false
    @ObservationIgnored private weak var bar: UITabBar?
    @ObservationIgnored private var wasFolded = false
    @ObservationIgnored private var target: CGRect?
    /// Back in the button's place.
    @ObservationIgnored private var hasReturned = false
    @ObservationIgnored private var hidden: [UIView] = []
    @ObservationIgnored private var observer: CFRunLoopObserver?

    func watch(_ bar: UITabBar) {
        if bar !== self.bar {
            finish()
            wasFolded = false
            self.bar = bar
        }
        guard observer == nil else { return }
        // After the system has changed the bar and before the change is drawn. It runs when something else has woken the
        // app and never wakes it, where a timer would, for as long as the bar stays folded.
        observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) {
            [weak self] _, _ in
            MainActor.assumeIsolated { self?.look() }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    isolated deinit {
        if let observer { CFRunLoopObserverInvalidate(observer) }
    }

    private func look() {
        // On iPad, and while a title plays, there is nothing to follow.
        guard allowed || target != nil else { return }
        // ponytail: left to right only. A right-to-left language needs the parts mirrored first.
        guard let bar, let window = bar.window, !bar.isHidden,
            bar.effectiveUserInterfaceLayoutDirection == .leftToRight
        else { return finish() }
        let views = bar.subviews.filter { !$0.isHidden }.map { ($0, $0.convert($0.bounds, to: window)) }
        guard let parts = TabBarParts(views.map(\.1), in: window.bounds.size) else { return finish() }
        // While the bar changes, it is on its way from the shape it last rested in.
        let folded = parts.shape == .changing ? !wasFolded : parts.shape == .folded
        if parts.shape != .changing { wasFolded = folded }
        // On iOS 26 that field opens in this very place: going back to the button, this one crossed it.
        if isOnSearch {
            if target != nil { withAnimation(TouchMotion.easeOut(0.15)) { finish() } }
            return
        }
        guard allowed, folded, let field = parts.field, let button = views.last(where: { $0.1 == parts.button })?.0,
            hide(button)
        else {
            // Not before the bar rests: until then the system fades its own button in, and the symbol blinked.
            if hasReturned, parts.shape != .changing { return finish() }
            return leave(for: folded ? parts.smallButton ?? parts.button : parts.button)
        }
        guard target != field else { return }
        if frame == nil { frame = parts.button }
        target = field
        hasReturned = false
        fieldWidth = field.width
        // It has to be drawn in the button's place once, or there is nothing to stretch from.
        DispatchQueue.main.async { [self] in
            guard target == field else { return }
            withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : TouchMotion.easeOut(0.35)) {
                frame = field
                isField = true
            }
        }
    }

    private func leave(for place: CGRect) {
        guard target != nil, target != place else { return }
        target = place
        // Quicker than it came: the tabs need the room.
        withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : TouchMotion.easeOut(0.22)) {
            frame = place
            isField = false
        } completion: { [self] in
            guard target == place else { return }
            hasReturned = true
            look()
        }
    }

    private func finish() {
        guard target != nil else { return }
        target = nil
        hasReturned = false
        frame = nil
        isField = false
        for view in hidden { view.alpha = 1 }
        hidden = []
    }

    /// The system's button gives way to the shape. What it is made of, not the view that holds it: while the bar changes,
    /// iOS 26 draws the button a second time from those parts.
    private func hide(_ button: UIView) -> Bool {
        let views = button.subviews.filter { button.bounds.contains($0.frame) }
        guard !views.isEmpty else { return false }
        for view in hidden where !views.contains(view) { view.alpha = 1 }
        hidden = views
        for view in hidden where view.alpha != 0 { view.alpha = 0 }
        return true
    }
}

/// The shape itself, over the tab bar.
struct FoldedSearchField: View {
    let search: FoldedSearch
    let tapped: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { page in
            if let frame = search.frame {
                let origin = page.frame(in: .global).origin
                Button(action: tapped) {
                    // Held to the leading edge in every shape, so the symbol rides on it rather than crossing the field.
                    HStack(spacing: 8) {
                        symbol
                        Text(SearchPresentation.prompt).lineLimit(1).minimumScaleFactor(0.85).foregroundStyle(.secondary)
                            .frame(width: max(search.fieldWidth - 60, 0), alignment: .leading)
                            // Its fade alone has its own time: with the whole of it, the words moved apart from the shape.
                            .animation(reduceMotion ? nil : TouchMotion.easeOut(search.isField ? 0.25 : 0.1).delay(search.isField ? 0.1 : 0)) {
                                $0.opacity(search.isField ? 1 : 0)
                            }
                    }
                    .padding(.leading, search.isField ? 12 : (frame.width - 26) / 2)
                    .frame(width: frame.width, height: frame.height, alignment: .leading)
                    .clipShape(.capsule).contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)
                // The bar's height is the system's own, whatever the text size: held, it shows large, as the tabs do.
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                .accessibilityShowsLargeContentViewer { Label("Search", systemImage: "magnifyingglass") }
                .accessibilityLabel("Search")
                .offset(x: frame.minX - origin.x, y: frame.minY - origin.y)
            }
        }
        .ignoresSafeArea()
    }

    private var symbol: some View {
        // The system's own size and place, measured: at 22 pt it jumped as the two changed places. White in both shapes:
        // in the system's search fields only the words are gray (owner, 2026-12-24).
        Image(systemName: "magnifyingglass").font(.system(size: 23, weight: .medium)).frame(width: 26)
            .scaleEffect(search.isField ? 0.78 : 1)
    }
}

/// In a tab's page: tells `FoldedSearch` which bar the page is under.
struct FoldedSearchProbe: UIViewRepresentable {
    let search: FoldedSearch

    func makeUIView(context: Context) -> UIView { Finder(search) }
    func updateUIView(_ view: UIView, context: Context) {}

    private final class Finder: UIView {
        let search: FoldedSearch
        init(_ search: FoldedSearch) {
            self.search = search
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            let page = sequence(first: self as UIResponder, next: \.next).lazy.compactMap {
                $0 as? UIViewController
            }.first
            guard let tabs = page?.tabBarController else { return }
            search.watch(tabs.tabBar)
            TabBarOpening.watch(tabs)
        }
    }
}
#endif
