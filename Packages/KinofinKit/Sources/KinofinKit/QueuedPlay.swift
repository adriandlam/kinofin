import Foundation

public struct QueuedPlay: Equatable, Sendable {
    public struct Request: Equatable, Sendable {
        public let deviceID: String
        public let item: MergedItem
        public let explicit: PlayableCopy?
        /// `explicit` is only the copy the tracks were picked on: a device without its server gets them on another's.
        public let anyCopy: Bool
        public let audioStreamIndex: Int?
        public let subtitleStreamIndex: Int?
        public let startPositionTicks: Int64?
        /// What follows it in its playlist or collection. For a closed device all the others there: one that hasn't got
        /// this title starts at the first it has.
        public let queue: [MergedItem]

        /// Whether a title a device reports is one of those sent, or an episode of a show sent as itself.
        public func holds(_ playing: RemoteNowPlayingItem, on serverID: String) -> Bool {
            ([item] + queue).contains { title in
                title.copies.contains { copy in
                    let isItsEpisode = copy.item.type == .series && copy.item.name == playing.seriesName
                    return copy.serverID == serverID && (copy.item.id == playing.id || isItsEpisode)
                }
            }
        }

        public init(
            deviceID: String, item: MergedItem, explicit: PlayableCopy? = nil, anyCopy: Bool = false, audioStreamIndex: Int? = nil,
            subtitleStreamIndex: Int? = nil, startPositionTicks: Int64? = nil, queue: [MergedItem] = []
        ) {
            self.deviceID = deviceID
            self.item = item
            self.explicit = explicit
            self.anyCopy = anyCopy
            self.audioStreamIndex = audioStreamIndex
            self.subtitleStreamIndex = subtitleStreamIndex
            self.startPositionTicks = startPositionTicks
            self.queue = queue
        }
    }

    public enum Outcome: Equatable, Sendable {
        case fire(RemotePlayRoute)
        /// The device is open, but not on the server the tracks were picked on, or the list's first title is on.
        case elsewhere(RemoteTarget)
        case expired(deviceID: String)
    }

    public private(set) var pending: Request?
    public private(set) var expiresAt: Date?
    /// Until when that server is waited for: a device opens on one after the other.
    public private(set) var settlesAt: Date?

    public init() {}

    public mutating func enqueue(_ request: Request, now: Date) {
        pending = request
        expiresAt = now.addingTimeInterval(120)
    }

    public mutating func cancel() {
        pending = nil
        expiresAt = nil
        settlesAt = nil
    }

    public mutating func advance(targets: [RemoteTarget], unreachable: Set<String>, now: Date) -> Outcome? {
        guard let pending, let expiresAt else { return nil }
        guard now < expiresAt else {
            cancel()
            return .expired(deviceID: pending.deviceID)
        }
        let target = targets.first { $0.deviceID == pending.deviceID }
        if let target,
            let route = SessionClient.playRoute(
                to: target, item: pending.item, unreachable: unreachable, explicit: pending.explicit,
                audioStreamIndex: pending.audioStreamIndex, subtitleStreamIndex: pending.subtitleStreamIndex,
                startPositionTicks: pending.startPositionTicks)
        {
            cancel()
            return .fire(route)
        }
        guard pending.anyCopy, let target, ([pending.item] + pending.queue).contains(where: {
            SessionClient.playRoute(to: target, item: $0, unreachable: unreachable) != nil
        }) else {
            settlesAt = nil
            return nil
        }
        let until = settlesAt ?? now.addingTimeInterval(5)
        settlesAt = until
        guard now >= until else { return nil }
        cancel()
        return .elsewhere(target)
    }
}
