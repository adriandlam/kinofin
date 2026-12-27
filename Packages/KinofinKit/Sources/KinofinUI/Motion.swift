// Adapted from Loupe, the maintainer's own earlier app.
import AppKit
import SwiftUI
import KinofinModels

/// Every animation in Kinofin. Each explains a change of state: under 0.3 s, no bounce, opacity and position only, and
/// with Reduce Motion a move becomes a fade or nothing. The one exception is `HeartPop`, the answer to a favourite.
enum Motion {
    /// UI ease-out, cubic-bezier(0.2, 0.8, 0.2, 1): quick to leave, gentle to land.
    static let easeOutPoints = MotionTiming.easeOutPoints
    static func easeOut(_ duration: TimeInterval) -> Animation {
        let p = easeOutPoints
        return .timingCurve(p.x1, p.y1, p.x2, p.y2, duration: duration)
    }

    /// Something arriving or leaving in place: opacity only, so Reduce Motion keeps it.
    static let fade: TimeInterval = 0.15
    /// Artwork that arrives after its tile drew the plain fill.
    static let artwork = easeOut(fade)

    // MARK: Sidebar selection

    enum SidebarMove: Equatable { case none, fade, slide }

    static let sidebarSlide: TimeInterval = 0.22
    static let sidebarFade: TimeInterval = 0.15
    static var easeOutTiming: CAMediaTimingFunction {
        let p = easeOutPoints
        return CAMediaTimingFunction(controlPoints: Float(p.x1), Float(p.y1), Float(p.x2), Float(p.y2))
    }

    /// How the selection moves from the row at `from` to the row at `to`: both in view glide, else it fades; no row
    /// before or after draws the system's selection at once.
    static func sidebarMove(from: CGRect?, to: CGRect?, visible: CGRect, reduceMotion: Bool) -> SidebarMove {
        guard let from, let to, from != to else { return .none }
        return visible.contains(from) && visible.contains(to) && !reduceMotion ? .slide : .fade
    }

    /// The row the hover fill is under: the one of `rows` at `point`, unless it is a header, the selected row, or a
    /// button is down.
    static func sidebarHover(
        at point: CGPoint?, rows: [CGRect], isHeader: (Int) -> Bool, selected: Int, buttonDown: Bool
    ) -> Int? {
        guard let point, !buttonDown, let row = rows.firstIndex(where: { $0.contains(point) }), row != selected,
            !isHeader(row)
        else { return nil }
        return row
    }
    /// The hover fill arrives at once, as in a Mac's own lists, and leaves on a quick ease-out, so a pointer crossing a
    /// list leaves a short trail. (A 0.1 s fade in read as sluggish.)
    static func hoverFade(reduceMotion: Bool) -> (in: TimeInterval, out: TimeInterval)? {
        reduceMotion ? nil : (0, 0.15)
    }

    // MARK: Sidebar reorder

    /// A row lifts, its neighbours slide out of its way, and it lands in its new place, each this long.
    static let reorderLift: TimeInterval = 0.15
    static let reorderShift: TimeInterval = 0.2
    /// How far the pointer moves before a press on a row becomes a drag, in points.
    static let reorderThreshold: CGFloat = 3

    /// The dragged row's offset from its place for a pointer `dy` from where it was pressed: held between the first and
    /// last places of its group, and past either end it gives a little, a sixth of the pull, up to a third of a row.
    static func reorderOffset(_ dy: CGFloat, min low: CGFloat, max high: CGFloat, height: CGFloat) -> CGFloat {
        let give = { (excess: CGFloat) in Swift.min(excess / 6, height / 3) }
        if dy < low { return low - give(low - dy) }
        if dy > high { return high + give(dy - high) }
        return dy
    }

    /// The place, 0 to `count - 1`, a row dragged `offset` points from place `origin` would land in: past half of a
    /// neighbour, it takes that neighbour's place.
    static func reorderTarget(origin: Int, offset: CGFloat, height: CGFloat, count: Int) -> Int {
        guard height > 0, count > 0 else { return origin }
        return Swift.min(Swift.max(origin + Int((offset / height).rounded()), 0), count - 1)
    }

    /// How far the row at `place` moves while the row from `origin` is held over `target`: the rows it passed slide
    /// one row toward the place it left, so dragging the last row up pushes the one above it down.
    static func reorderShift(place: Int, origin: Int, target: Int, height: CGFloat) -> CGFloat {
        if origin < target, place > origin, place <= target { return -height }
        if target < origin, place >= target, place < origin { return height }
        return 0
    }

    // MARK: Steps and pages

    /// First run's steps: the new step drifts `drift` points in from the way the person is going (forward from the
    /// trailing side, back from the leading) while the old one fades where it is. A removed view keeps the transition
    /// of its last render, so only the arriving side can know the direction.
    static let stepDuration: TimeInterval = 0.26
    static let drift: CGFloat = 16
    static func step(reduceMotion: Bool) -> Animation { easeOut(reduceMotion ? fade : stepDuration) }

    static func stepTransition(forward: Bool, reduceMotion: Bool) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(x: forward ? drift : -drift)),
            removal: .opacity.animation(easeOut(0.12)))
    }

    /// A season's episodes giving way to another's. The old row fades where it is, then the new one comes in `drift`
    /// points from the side its tab is on: two rows of titles cross-fading were read through each other, and going
    /// back looked no different from going on.
    static func seasonRow(fromTrailing: Bool, reduceMotion: Bool) -> AnyTransition {
        let arrive: AnyTransition = reduceMotion ? .opacity : .opacity.combined(with: .offset(x: fromTrailing ? drift : -drift))
        return .asymmetric(insertion: arrive.animation(easeOut(0.2).delay(0.1)), removal: .opacity.animation(easeOut(0.1)))
    }

    /// A screen arriving the first time: everything together, rising `rise` points.
    static let entrance: TimeInterval = 0.3
    static let rise: CGFloat = 8

    /// The first-run window handing over to the library: the step fades and settles back a little as the library
    /// fades in.
    static let handover: TimeInterval = 0.3

    // MARK: Hero

    /// One featured backdrop dissolving into the next: 0.6 s, past the 0.3 s the rest keeps, as the TV app's covers
    /// do; an advance nobody asked for should not snap. Ease-in-out, the one place: two pictures cross-fading.
    static func heroAdvance(reduceMotion: Bool) -> Animation { .easeInOut(duration: reduceMotion ? fade : 0.6) }

    /// The featured title's words: the old leave quickly, the new arrive just after, rising `rise` points, so two
    /// titles never show over each other mid-fade. Asked for with a drag, a sweep or a dot, they come from the side
    /// the page did (`travel` 1 from the right, -1 from the left).
    static func heroInfo(reduceMotion: Bool, travel: CGFloat = 0) -> AnyTransition {
        let arrive: AnyTransition = travel == 0 ? .offset(y: rise) : .offset(x: travel * 24)
        return .asymmetric(
            insertion: (reduceMotion ? AnyTransition.opacity : .opacity.combined(with: arrive))
                .animation(easeOut(entrance).delay(0.12)),
            removal: .opacity.animation(easeOut(0.15)))
    }


    // MARK: Cards

    /// A corner card rises `cardRise` points as it fades in.
    static let cardRise: CGFloat = 12
    static func card(reduceMotion: Bool) -> Animation { easeOut(reduceMotion ? fade : 0.2) }

    // MARK: Favourite

    static let heartOvershoot: Animation = {
        let p = HeartPop.overshootPoints
        return .timingCurve(p.x1, p.y1, p.x2, p.y2, duration: HeartPop.duration)
    }()

    // MARK: Player

    /// A player panel rises 8 pt from its button as it fades in; with Reduce Motion it only fades.
    static func panel(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8))
    }
    static let controlsIn: TimeInterval = 0.15
    static let controlsOut: TimeInterval = 0.25

    // MARK: Command bar

    /// A page of the command bar pushed in or popped, and the panel's height following: one critically damped
    /// spring, as a navigation stack's push, but quicker: 0.3 s felt "too slow" (owner, 2026-12-06). With Reduce
    /// Motion the pages cross-fade.
    static func barPush(reduceMotion: Bool) -> Animation { reduceMotion ? easeOut(fade) : .spring(duration: 0.2, bounce: 0) }
}

/// A control whose choice rebuilds the page under it (a filter, a season, Explore's switch): the control takes the
/// choice now, from `shown`, and `model` a turn later, so its selection never waits on the rebuild. As the sidebar's
/// rows (owner, 2026-12-05: "we shouldn't have blocking stuff like this").
@MainActor func echoed<Value: Equatable>(_ model: Binding<Value>, shown: Binding<Value?>) -> Binding<Value> {
    Binding(
        get: { shown.wrappedValue ?? model.wrappedValue },
        set: { value in
            shown.wrappedValue = value
            DispatchQueue.main.async {
                // The control's change goes to the render server before the main thread rebuilds the page.
                CATransaction.flush()
                model.wrappedValue = value
                if shown.wrappedValue == value { shown.wrappedValue = nil }
            }
        })
}
