import Foundation
import Observation

@MainActor @Observable package final class PlayerNoticeTimer {
    package private(set) var text: String?
    package private(set) var revision = 0
    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void

    package init(sleep: @escaping @Sendable (Duration) async throws -> Void) {
        self.sleep = sleep
    }

    package func show(_ text: String, for duration: Duration) {
        self.text = text
        revision += 1
        // One clock: an earlier notice's would otherwise clear this one early.
        cancel()
        expiry = Task { [weak self, sleep] in
            do { try await sleep(duration) } catch { return }
            guard !Task.isCancelled else { return }
            self?.text = nil
        }
    }

    package func cancel() {
        expiry?.cancel()
    }

    /// What it says is no longer so.
    package func hide() {
        cancel()
        text = nil
    }
}
