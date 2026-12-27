import Foundation
import Observation

/// When the controls show: a tap brings them and a tap takes them away; they leave by themselves after the Mac's
/// wait. Pinned (the timeline held, a panel or menu open, VoiceOver on) they stay. Paused is not pinned, as
/// on the Mac.
@MainActor @Observable public final class TouchControlsVisibility {
    /// What holds the controls up; each lets go on its own.
    public enum Pin: Hashable { case kept, timeline, panel, menu, voiceOver, devices }
    public private(set) var shown: Bool
    @ObservationIgnored private var pins: Set<Pin> = []
    @ObservationIgnored private var timer: Task<Void, Never>?
    private var pinned: Bool { !pins.isEmpty }

    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void

    public init(shown: Bool = true,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.sleep = sleep
        self.shown = shown
        if shown { schedule() }
    }

    public func toggle() {
        // A tap on the picture means a menu has closed, if its closing wasn't heard.
        if pins.remove(.menu) != nil, !pinned { return schedule() }
        shown ? hide() : show()
    }

    public func show(for wait: Duration = PlayerControlsTiming.idle) {
        if !shown { shown = true }
        schedule(wait)
    }

    public func hide() {
        timer?.cancel()
        guard !pinned else { return }
        if shown { shown = false }
    }

    public func pin(_ on: Bool, _ reason: Pin = .kept) {
        guard on != pins.contains(reason) else { return }
        if on {
            pins.insert(reason)
            timer?.cancel()
            if !shown { shown = true }
        } else {
            pins.remove(reason)
            schedule()
        }
    }

    public func refreshIfShown() {
        if shown { schedule() }
    }

    private func schedule(_ wait: Duration = PlayerControlsTiming.idle) {
        timer?.cancel()
        guard !pinned else { return }
        timer = Task { [weak self, sleep] in
            do { try await sleep(wait) } catch { return }
            guard !Task.isCancelled, let self, !self.pinned else { return }
            self.shown = false
        }
    }
}
