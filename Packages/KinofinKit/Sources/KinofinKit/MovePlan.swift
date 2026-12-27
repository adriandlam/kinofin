import Foundation

/// The caller routes each step, including local playback, and reports when it was performed.
public struct MovePlan: Equatable, Sendable {
    public enum Endpoint: Equatable, Sendable {
        case phone
        case target(deviceID: String)
    }

    public enum Failure: Equatable, Sendable {
        case sourcePauseFailed, destinationPlayFailed, destinationUnconfirmed, sourceStopFailed
    }

    public enum Step: Equatable, Sendable {
        case pauseSource
        case waitForSource(until: Date)
        /// Route `item` with this start, without an explicit source or track indexes.
        case playDestination(startPositionTicks: Int64)
        case waitForDestination(until: Date)
        case messageSource
        case stopSource
        case finished
        case failed(Failure)
    }

    /// These confirm this move's endpoint and title; unrelated pushes must not become events.
    public enum Event: Equatable, Sendable {
        case sourcePaused(positionTicks: Int64)
        case destinationPlaying
    }

    /// How long another device has to say that it plays: it opens the title first. At 3 s a TV that took 5 was said not
    /// to respond, and the film played there and here (2026-12-27).
    public static let answerWait: TimeInterval = 10

    public let source: Endpoint
    public let destination: Endpoint
    public var item: MergedItem
    public private(set) var step: Step = .pauseSource

    public init?(source: Endpoint, destination: Endpoint, item: MergedItem) {
        guard source != destination else { return nil }
        self.source = source
        self.destination = destination
        self.item = item
    }

    public mutating func performed(now: Date, succeeded: Bool = true) {
        switch step {
        case .pauseSource:
            step = succeeded ? .waitForSource(until: now.addingTimeInterval(1.5)) : .failed(.sourcePauseFailed)
        case .playDestination:
            // Here the title can wait on a slow server or on the question about HDR, and its player says when it can't
            // open. An hour stands for no limit.
            let wait = destination == .phone ? 3_600 : Self.answerWait
            step = succeeded ? .waitForDestination(until: now + wait) : .failed(.destinationPlayFailed)
        case .messageSource:
            // The destination is playing; a failed note must not prevent stopping the source.
            step = .stopSource
        case .stopSource:
            step = succeeded ? .finished : .failed(.sourceStopFailed)
        default: break
        }
    }

    public mutating func update(_ event: Event? = nil, now: Date, extrapolatedPositionTicks: Int64) {
        switch step {
        case .waitForSource(let deadline):
            let position: Int64
            if case .sourcePaused(let ticks)? = event {
                position = ticks
            } else if now >= deadline {
                position = extrapolatedPositionTicks
            } else {
                return
            }
            step = .playDestination(startPositionTicks: position > 20_000_000 ? position - 20_000_000 : 0)
        case .waitForDestination(let deadline):
            if event == .destinationPlaying {
                step = .messageSource
            } else if now >= deadline {
                step = .failed(.destinationUnconfirmed)
            }
        default: break
        }
    }
}
