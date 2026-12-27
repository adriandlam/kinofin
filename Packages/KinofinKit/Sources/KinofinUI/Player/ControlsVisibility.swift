import Foundation
import KinofinModels
import Observation

/// When the player's controls show: on any pointer move, until 3 s pass without one, and for a moment when a key or
/// the player changes something they show. Pinned (a panel open, the pointer on a control) they stay. The pointer
/// hides with them. Paused is not pinned: a paused frame can be seen whole. The pointer leaving the player takes them
/// at once.
@MainActor @Observable final class ControlsVisibility {
    static let idle = PlayerControlsTiming.idle
    /// How long a key shows them for (`flash`).
    static let glance = PlayerControlsTiming.glance

    private(set) var shown = true
    private(set) var cursorHidden = false
    private(set) var pinned = false

    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var timer: Task<Void, Never>?
    /// Where the pointer was when a move last counted. SwiftUI reports it again, unmoved, when the controls fade under
    /// it; that woke them straight back up, so they never hid. Hidden, a move counts from 6 pt away, summed from here,
    /// so a hand shaking on the mouse leaves them be and a slow, steady move still wakes them.
    @ObservationIgnored private var lastLocation: CGPoint?
    /// The pointer is over the player, so hiding it hides nothing else.
    @ObservationIgnored private var inside = false
    /// Up only for a moment (`flash`), not for the pointer.
    @ObservationIgnored private var glancing = false

    init(sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.sleep = sleep
    }

    /// Someone is there: the pointer really moved.
    var onInput: (() -> Void)?

    func pointerMoved(to location: CGPoint) {
        let entered = !inside
        inside = true
        // The first place heard of is where the pointer already lay: nobody moved it. Coming back in, it moved.
        if let last = lastLocation {
            // Hidden, the pointer counts from 6 pt, up for a key too: the system shows it on any move, and the
            // player hides it again (`PlayerView.keepPointerHidden`).
            let step: CGFloat = shown && !cursorHidden ? 1 : 6
            guard entered || hypot(last.x - location.x, last.y - location.y) >= step else { return }
            onInput?()
        }
        lastLocation = location
        if !shown { shown = true }
        if cursorHidden { cursorHidden = false }
        schedule()
    }

    /// Shows them for a moment, for a key that changed what they show (a seek, the volume) or for playback pausing
    /// or resuming. The pointer didn't move: it stays hidden, and `onInput` quiet. Up already for the pointer, they
    /// keep its wait.
    func flash() {
        if !shown || glancing {
            if !shown { shown = true }
            schedule(Self.glance)
        } else {
            schedule()
        }
    }

    /// The pointer went off the player: the controls go now, unless a panel is open, and the pointer, over something
    /// else, stays.
    func pointerLeft(panelOpen: Bool = false) {
        inside = false
        if cursorHidden { cursorHidden = false }
        guard !panelOpen else { return }
        timer?.cancel()
        if shown { shown = false }
    }

    func pin(_ on: Bool) {
        guard on != pinned else { return }
        pinned = on
        if on {
            timer?.cancel()
            if !shown { shown = true }
            if cursorHidden { cursorHidden = false }
        } else {
            schedule()
        }
    }

    private func schedule(_ wait: Duration = idle) {
        glancing = wait == Self.glance
        timer?.cancel()
        guard !pinned else { return }
        timer = Task { [weak self, sleep] in
            do { try await sleep(wait) } catch { return }
            guard let self, !Task.isCancelled, !self.pinned else { return }
            self.shown = false
            self.cursorHidden = self.inside
        }
    }
}
