import Foundation

extension Task where Failure == Never, Success: Sendable {
    /// The task's value, or nil (the task cancelled, or left to finish) when it takes longer than `limit`.
    public func value(within limit: Duration, cancelling: Bool = true) async -> Success? {
        let once = Once()
        return await withCheckedContinuation { (done: CheckedContinuation<Success?, Never>) in
            Task<Void, Never> {
                let value = await self.value
                if once.claim() { done.resume(returning: value) }
            }
            Task<Void, Never> {
                try? await Task<Never, Never>.sleep(for: limit)
                if once.claim() {
                    if cancelling { self.cancel() }
                    done.resume(returning: nil)
                }
            }
        }
    }
}

/// How much of a `patience` is waited: all of it, except in a test where nobody answers late. Not where an answer needs
/// the main actor: behind the whole suite's turns there it comes later than a tenth of a silent server's ten seconds.
package enum Waits { @TaskLocal package static var pace = 1.0 }

/// Asks side by side and gives back the answers, in the order of `work`, once all are in. `patience`: one server that
/// doesn't answer can't hold up the others. Once an answer is `enough` (at once, `having` one already) the rest get
/// this long and are called off; or, with `late`, still waited for, and it is told what is in so far, then and as each
/// of them answers. What it was told stays in front, so what is on screen keeps its place. `first`: one answer is wanted,
/// the first in the order of `work` that is `enough`, and nobody after it is waited for.
public func answers<Answer: Sendable>(
    to work: [@Sendable () async -> Answer], patience: Duration? = nil, having: Bool = false, first: Bool = false,
    enough: @Sendable (Answer) -> Bool = { _ in true },
    late: (@MainActor ([(place: Int, answer: Answer)]) async -> Void)? = nil
) async -> [(place: Int, answer: Answer)] {
    await withTaskGroup(of: (place: Int, answer: Answer)?.self) { group in
        for (place, ask) in work.enumerated() { group.addTask { (place, await ask()) } }
        var found: [(place: Int, answer: Answer)] = []
        var told = 0
        var waiting = patience
        var overdue = false
        func startClock() {
            guard let limit = waiting else { return }
            waiting = nil
            group.addTask { try? await Task.sleep(for: limit * Waits.pace); return nil }
        }
        if having { startClock() }
        while found.count < work.count, let next = await group.next() {
            if let next {
                found.insert(next, at: found[told...].firstIndex { $0.place > next.place } ?? found.endIndex)
                if enough(next.answer) { startClock() }
                if first, let best = found.firstIndex(where: { enough($0.answer) }), found[best].place == best { break }
            } else if late == nil {
                break
            } else {
                overdue = true
            }
            if overdue, found.count < work.count, !Task.isCancelled {
                await late?(found)
                told = found.count
            }
        }
        group.cancelAll()
        return found
    }
}

/// True for the first caller only.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.withLock {
            defer { claimed = true }
            return !claimed
        }
    }
}
