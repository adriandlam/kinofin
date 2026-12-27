import Foundation
import Observation

@MainActor enum PlaybackConfirmation {
    static func wait<Value>(
        until deadline: Date, while isCurrent: @MainActor () -> Bool = { true }, for value: @MainActor () -> Value?
    ) async -> Value? {
        let (changes, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
            catch { return }
            signal.finish()
        }
        defer {
            timeout.cancel()
            signal.finish()
        }

        var iterator = changes.makeAsyncIterator()
        while !Task.isCancelled {
            // Observation fires before a write and only once. Re-read here on the main actor and track the new value.
            let (current, result) = withObservationTracking {
                let current = isCurrent()
                return (current, current ? value() : nil)
            } onChange: {
                signal.yield(())
            }
            guard current else { return nil }
            if let result { return result }
            guard Date.now < deadline, await iterator.next() != nil else { return nil }
        }
        return nil
    }
}
