import Foundation

/// One remote field, so a volume confirmation cannot clear a pending seek or pause.
public struct OptimisticValue<Value: Equatable & Sendable>: Equatable, Sendable {
    public enum Resolution: Equatable, Sendable {
        case confirmed, reverted
    }

    public struct Pending: Equatable, Sendable {
        public let value: Value
        public let requestedAt: Date
        public let expiresAt: Date
    }

    public private(set) var confirmed: Value
    public private(set) var pending: Pending?
    /// Kept after a revert so a late agreeing push can acknowledge the request.
    public private(set) var unconfirmed: Pending?
    public var value: Value { pending.map(\.value) ?? confirmed }
    public var isPending: Bool { pending != nil }
    public static var contradictionDelay: TimeInterval { 1 }

    /// How long the device has to answer.
    private let patience: TimeInterval

    public init(_ value: Value, patience: TimeInterval = 3) {
        confirmed = value
        self.patience = patience
    }

    public mutating func set(_ value: Value, now: Date) {
        pending = Pending(value: value, requestedAt: now, expiresAt: now.addingTimeInterval(patience))
        unconfirmed = pending
    }

    /// `reportedAt` is LastPlaybackCheckIn moved to this device's clock using the server's clock offset.
    /// A stale disagreement updates the confirmed value underneath the pending tap.
    @discardableResult public mutating func receive(
        _ value: Value, reportedAt: Date?, now: Date, agrees: (Value, Value) -> Bool = { $0 == $1 }
    ) -> Resolution? {
        confirmed = value
        guard let request = unconfirmed else { return nil }
        if agrees(request.value, value) {
            self.pending = nil
            unconfirmed = nil
            return .confirmed
        }
        guard pending != nil, let reportedAt,
            reportedAt >= request.requestedAt.addingTimeInterval(Self.contradictionDelay)
        else { return nil }
        self.pending = nil
        return .reverted
    }

    public mutating func settle() {
        guard let pending else { return }
        confirmed = pending.value
        self.pending = nil
        unconfirmed = nil
    }

    @discardableResult public mutating func advance(now: Date) -> Resolution? {
        guard let pending, now >= pending.expiresAt else { return nil }
        self.pending = nil
        return .reverted
    }
}
