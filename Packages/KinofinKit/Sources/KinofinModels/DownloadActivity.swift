import KinofinKit

/// The transfers represented by one system download activity.
public struct DownloadActivity {
    public struct Update {
        /// What's coming in, by name: the system draws only these two lines and the bar (owner, 2026-12-15:
        /// "Downloading, 2 titles" said nothing).
        public let title: String
        /// How far all of it got, as the bar shows, and the time left.
        public let subtitle: String
        public let fraction: Double
        public let pausableIDs: [String]
        /// Nil while transfers can still make progress.
        public let completion: Bool?
    }

    private var participants: Set<String> = []
    /// Somebody tapped for one of them just now. Only then is its end taken for their Cancel, and a pause: iOS ends one
    /// too, and what went on by itself would be paused for good with nobody knowing of it.
    private var isAskedFor: Bool

    public init(isAskedFor: Bool = true) { self.isAskedFor = isAskedFor }

    public static func shouldSubmit(
        userStarted ids: Set<String>, downloads: [Download], restarting: Set<String>, hasTask: Bool
    ) -> Bool {
        !hasTask && active(downloads, restarting: restarting).contains { ids.contains($0.id) }
    }

    public mutating func includeUserStarts(_ ids: Set<String>) {
        participants.formUnion(ids)
        isAskedFor = true
    }

    public mutating func update(
        _ downloads: [Download], restarting: Set<String>, rates: [String: Double] = [:], title: (Download) -> String?
    ) -> Update {
        let active = Self.active(downloads, restarting: restarting)
        participants.formUnion(active.map(\.id))
        let tracked = downloads.filter { participants.contains($0.id) }
        let failedCount = tracked.count { $0.state.isStopped }
        let allFailed = !participants.isEmpty && failedCount == participants.count

        // Retain completed bytes through the activity so the next file picks up where the last one left off.
        let finished = tracked.filter { $0.state == .done }
        let included = active + finished
        // The one transferring first; what has finished is named only once everything has.
        let moving = active.filter { $0.state != .queued } + active.filter { $0.state == .queued }
        var seen: Set<String> = []
        let names = (active.isEmpty ? finished : moving).filter { seen.insert(Self.titleID($0)).inserted }
            .map { $0.manifest.notificationBatch?.title ?? title($0) ?? "Download" }
        let heading = names.count > 2 ? "\(names[0]) and \(names.count - 1) More" : names.joined(separator: " and ")

        let known = included.filter { $0.manifest.total > 0 }
        // A server can report any size: summed without overflow, as the rows do.
        func received(_ download: Download) -> Int64 { min(max(download.bytes, 0), download.manifest.total) }
        let expected = known.map(\.manifest.total).sizeSum()
        let arrived = known.map(received).sizeSum()
        let left = active.map(\.remainingBytes).sizeSum()
        let speed = active.compactMap { rates[$0.id] }.reduce(0, +)
        let subtitle: String
        if !tracked.isEmpty, tracked.allSatisfy({ $0.state == .done }) {
            subtitle = "Ready to watch offline"
        } else if arrived > 0 {
            subtitle = [DownloadRules.progressSize(arrived, of: expected),
                speed > 0 ? DownloadRules.timeLeft(seconds: Double(left) / speed) : nil].compactMap { $0 }.joined(separator: ", ")
        } else {
            subtitle = expected > 0 ? DownloadManifest.size(expected) : "Starting…"
        }
        let pausable = isAskedFor ? tracked.filter(\.state.isPausable) : []
        return Update(
            title: heading.isEmpty ? "Downloads" : heading, subtitle: subtitle, fraction: DownloadRules.fraction(bytes: arrived, total: expected),
            pausableIDs: pausable.map(\.id), completion: active.isEmpty ? !allFailed : nil)
    }

    private static func titleID(_ download: Download) -> String {
        download.manifest.notificationBatch?.id.uuidString ?? download.id
    }

    private static func active(_ downloads: [Download], restarting: Set<String>) -> [Download] {
        let movingServers = Set(
            downloads.filter { $0.state.isActive || ($0.state == .queued && restarting.contains($0.id)) }
                .map(\.manifest.serverID))
        // Queued files follow the server's current transfer. A queue behind a Wi-Fi wait can't make progress.
        return downloads.filter {
            $0.state.isActive || ($0.state == .queued && movingServers.contains($0.manifest.serverID))
        }
    }
}
