import Foundation
import KinofinKit

public struct NowPlayingPresentation: Equatable, Sendable {
    public let hasEpisodes: Bool
    public let waiting: Bool
    /// Sent to a device that hasn't reported it yet: a spinner stands where Pause will.
    public let starting: Bool
    /// A TV channel. It has no length, its place starts over with every report, and there is nothing to have watched: no
    /// times, version or tracks.
    public let isLive: Bool
    public let itemID: String?
    public let picture: URLRequest?
    public let chapters: [Chapter]
    public let pill: NowPlayingPill?
    public let deviceID: String
    public let deviceName: String
    public let glyph: String
    public let title: String
    public let episodeNumber: String?
    public let episodeName: String?
    public let duration: Int64?
    public let position: Int64?
    public let paused: Bool
    public let playing: Bool
    public let isMoving: Bool
    public let volume: Int?
    public let controls: Set<TargetControl>
    public let step: Int
    public let issue: RemoteModel.Issue?
    public let menu: [NowPlayingMenuItem]
    public var watched: Bool { menu.contains(.watched(true)) }
    public let version: CaptionFacts?
    public let menuHeader: String?
    public let tracks: NowPlayingTracks
    public let allTracks: NowPlayingTracks

    public init(
        target: RemoteTarget, targets: [RememberedTargetEntry], position: Int64?, paused: Bool,
        playing: Bool, volume: Int?, controls: Set<TargetControl>, step: Int, issue: RemoteModel.Issue?,
        chip: RemoteTarget? = nil, isMoving: Bool = false,
        picture: URLRequest? = nil, chapters: [Chapter] = [], pill: NowPlayingPill? = nil,
        version: CaptionFacts? = nil, menuHeader: String? = nil, audioIndex: Int? = nil, subtitleIndex: Int? = nil,
        preferredLanguages: [String] = [], requestedTitle: String? = nil, waiting: Bool = false,
        starting: Bool = false, runtime: Int64? = nil, hasEpisodes: Bool = false, watched: Bool? = nil,
        isLive: Bool = false
    ) {
        self.waiting = waiting
        self.starting = starting
        deviceID = target.deviceID
        deviceName = DeviceSheetPresentation.name(for: chip ?? target, among: targets)
        glyph = DestinationPresentation.glyph(for: (chip ?? target).kind)
        self.isMoving = isMoving
        let item = playing ? target.nowPlayingItem : nil
        let live = isLive || item?.channelType != nil
        self.isLive = live
        itemID = item?.id
        self.picture = picture
        self.chapters = chapters
        self.pill = isMoving || item == nil ? nil : pill
        title = requestedTitle ?? Self.titleLine(name: item?.name, seriesName: item?.seriesName)
        if let item, let series = item.seriesName, !series.isEmpty {
            episodeNumber = Self.episodeNumber(for: item)
            episodeName = item.name
        } else {
            episodeNumber = nil
            episodeName = nil
        }
        duration = live ? nil : item?.runTimeTicks ?? runtime
        self.position = live ? nil : position
        self.paused = paused
        self.playing = item != nil || (requestedTitle != nil && !waiting)
        self.hasEpisodes = self.playing && (hasEpisodes || item?.seriesName?.isEmpty == false)
        self.volume = volume
        self.controls = self.playing ? controls : []
        self.step = step
        self.issue = issue
        self.version = live ? nil : version
        self.menuHeader = live ? nil : menuHeader
        let (streams, choices) = (item?.mediaStreams ?? [], live ? [] : self.controls)
        tracks = NowPlayingTracks(
            streams: streams, controls: choices,
            audioIndex: audioIndex, subtitleIndex: subtitleIndex, preferredLanguages: preferredLanguages)
        allTracks = NowPlayingTracks(
            streams: streams, controls: choices,
            audioIndex: audioIndex, subtitleIndex: subtitleIndex, preferredLanguages: preferredLanguages, expanded: true)
        var menuItem = item
        if let watched, var current = menuItem {
            var data = current.userData ?? UserData()
            data.played = watched
            current.userData = data
            menuItem = current
        }
        menu = Self.menuItems(item: menuItem, controls: self.controls, deviceName: deviceName)
    }

    public var miniPlayerDetail: String { waiting ? "Waiting for \(deviceName)" : deviceName }
    public var miniPlayerAccessibilityLabel: String {
        if waiting { return "Waiting for \(deviceName), \(title)" }
        return "\(deviceName), \(title). \(starting ? "Loading" : "Now Playing")"
    }
    public var cancelPlayLabel: String { "Cancel Play on \(deviceName)" }

    public static func miniPlayer(
        playing: Self?, queued: QueuedPlay, starting: QueuedPlay.Request? = nil, picture: URLRequest? = nil,
        issue: RemoteModel.Issue? = nil, targets: [RememberedTargetEntry], at date: Date
    ) -> Self? {
        let waiting = queued.expiresAt.map { date < $0 } == true
        guard let request = waiting ? queued.pending : starting,
            let target = targets.first(where: { $0.id == request.deviceID })?.target
        else { return playing }
        return Self(
            target: target, targets: targets,
            position: request.startPositionTicks ?? request.item.resumeTicks ?? (waiting ? nil : 0),
            // Pause is a toggle to many devices: pressed before the title plays, it would hold it.
            paused: false, playing: false, volume: nil, controls: waiting ? [] : target.controls.intersection([.stop]),
            step: 10, issue: issue, picture: picture,
            requestedTitle: Self.titleLine(
                name: request.item.title, seriesName: request.item.representative.seriesName),
            waiting: waiting, starting: !waiting, runtime: request.item.representative.runTimeTicks,
            isLive: request.item.representative.type == .channel)
    }

    public static func titleLine(name: String?, seriesName: String?) -> String {
        seriesName.flatMap { $0.isEmpty ? nil : $0 } ?? name ?? Self.idleMessage
    }

    public static let idleMessage = "Nothing Playing"
    /// The next step from an idle Now Playing: the device chooser sits right above it.
    public static let idleDetail = "Play something from Home or Library, or choose another device above."

    public static func episodeNumber(for item: RemoteNowPlayingItem) -> String? {
        guard let season = item.parentIndexNumber, let episode = item.indexNumber else { return nil }
        return Spoilers.number(season: season, episode: episode)
    }

    public static func issueLine(_ issue: RemoteModel.Issue) -> String {
        switch issue {
        case .reconnecting(_, let name): reconnecting(to: name)
        case .noServerReachable: "Can’t reach your servers"
        case .targetDidNotRespond(_, let name): "\(name) didn’t respond"
        case .queuedPlayExpired(_, let name): "\(name) didn’t open"
        case .cannotPlay(_, let name): "\(name) can’t play this title"
        case .nothingToPlay(_, _, let list): EmptyStateWords.nothingToPlay(in: list)
        }
    }

    public static func reconnecting(to name: String) -> String { "Reconnecting to \(name)…" }
    /// In the player, whose stream broke off. A wait before or between says nothing and names no server: the spinner is
    /// enough (owner, 2026-12-23).
    public static let reconnecting = "Reconnecting…"

    /// The line under the device chip: the issue, or else the move under way.
    public var statusLine: String? { issue.map(Self.issueLine) ?? (isMoving ? "Moving to \(deviceName)…" : nil) }

    public static func menuItems(
        item: RemoteNowPlayingItem?, controls: Set<TargetControl>, deviceName: String = "target"
    ) -> [NowPlayingMenuItem] {
        guard let item else { return controls.contains(.stop) ? [.stop] : [] }
        var items: [NowPlayingMenuItem] = []
        let known = !item.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if known, controls.contains(.displayContent) { items.append(.showOn(deviceName)) }
        if let series = item.seriesName, !series.isEmpty, controls.contains(.previousTrack) { items.append(.previousEpisode) }
        if known, item.channelType == nil { items.append(.watched(item.userData?.played == true)) }
        if controls.contains(.stop) { items.append(.stop) }
        return items
    }

    public static func stepLabel(forward: Bool, seconds: Int) -> String {
        "\(forward ? "Forward" : "Back") \(seconds) seconds"
    }

    public static func stepSymbol(forward: Bool, seconds: Int) -> String {
        let symbol = forward ? "goforward" : "gobackward"
        return [5, 10, 15, 30, 45, 60, 75, 90].contains(seconds) ? "\(symbol).\(seconds)" : symbol
    }
}

public enum NowPlayingMenuItem: Hashable, Sendable {
    case showOn(String), previousEpisode, watched(Bool), stop

    public var label: String {
        switch self {
        // The title's page on the TV: "Show on" alone didn't say what would show.
        case .showOn(let name): "Show Details on \(name)"
        case .previousEpisode: "Previous Episode"
        case .watched(let played): played ? "Mark as Unwatched" : "Mark as Watched"
        case .stop: "Stop"
        }
    }

    public var symbol: String {
        switch self {
        case .showOn: "info.circle"
        // Outline, as the menu's other symbols are.
        case .previousEpisode: "backward.end"
        case .watched(let played): TouchItemMenu.symbol(played ? .markUnwatched : .markWatched)
        case .stop: "stop"
        }
    }

    public func command(itemID: String?) -> RemoteCommand? {
        switch self {
        case .showOn:
            guard let itemID, !itemID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return .displayContent(itemID: itemID)
        case .previousEpisode: return .previousTrack
        case .watched: return nil
        case .stop: return .stop
        }
    }
}

public enum PlaybackTime {
    public static func elapsed(_ ticks: Int64?) -> String {
        guard let ticks else { return "—:—" }
        let seconds = max(0, ticks) / 10_000_000
        let tail = String(format: "%02lld", seconds % 60)
        if seconds >= 3600 { return "\(seconds / 3600):\(String(format: "%02lld", seconds / 60 % 60)):\(tail)" }
        return "\(seconds / 60):\(tail)"
    }

    public static func remaining(position: Int64?, duration: Int64?) -> String {
        guard let duration, duration >= 0, let position else { return "—:—" }
        return "−\(elapsed(duration - min(max(0, position), duration)))"
    }
}

public enum ScrubPosition {
    public static func fraction(ticks: Int64?, duration: Int64?) -> Double {
        guard let ticks, let duration, duration > 0 else { return 0 }
        return min(max(Double(ticks) / Double(duration), 0), 1)
    }

    public static func x(ticks: Int64?, duration: Int64?, width: Double) -> Double {
        fraction(ticks: ticks, duration: duration) * max(0, width.isFinite ? width : 0)
    }

    public static func ticks(x: Double, width: Double, duration: Int64?) -> Int64? {
        guard let duration, duration > 0, width.isFinite, width > 0, x.isFinite else { return nil }
        let fraction = min(max(x / width, 0), 1)
        if fraction == 1 { return duration }
        return Int64((fraction * Double(duration)).rounded(.down))
    }

    public static func ticks(start: Int64?, travel: Double, width: Double, duration: Int64?) -> Int64? {
        guard let start, let duration, duration > 0, width.isFinite, width > 0, travel.isFinite else { return nil }
        let clamped = min(max(start, 0), duration)
        if travel == 0 { return clamped }
        let value = min(max(Double(clamped) + travel / width * Double(duration), 0), Double(duration))
        return value >= Double(duration) ? duration : Int64(value.rounded(.down))
    }

    public static func step(from ticks: Int64?, seconds: Int, forward: Bool, duration: Int64?) -> Int64? {
        guard let ticks, let duration, duration > 0 else { return nil }
        let value = min(max(Double(ticks) + Double(seconds) * 10_000_000 * (forward ? 1 : -1), 0), Double(duration))
        return value >= Double(duration) ? duration : Int64(value)
    }
}
