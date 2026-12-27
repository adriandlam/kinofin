import KinofinKit

extension DeviceIdiom {
    /// The device's SF Symbol.
    public var glyph: String {
        switch self {
        case .phone: "iphone"
        case .pad: "ipad"
        case .mac: "desktopcomputer"
        }
    }
}

public struct DestinationPresentation: Equatable, Sendable {
    public let glyph: String
    public let label: String

    public init(destination: RemoteModel.Destination, targets: [RememberedTargetEntry], idiom: DeviceIdiom) {
        // A chosen device that is gone: Play plays here (`RemoteModel.playFromLibrary`), so here is what it says.
        guard case .target(let id) = destination, let target = targets.first(where: { $0.id == id })?.target else {
            glyph = idiom.glyph
            label = "Playing on \(idiom.thisDevice)"
            return
        }
        glyph = Self.glyph(for: target.kind)
        label = "Playing on \(DeviceSheetPresentation.name(for: target, among: targets))"
    }

    public static func glyph(for kind: RemoteTarget.Kind) -> String {
        switch kind {
        case .mac: "desktopcomputer"
        case .tv: "appletv"
        case .iPad: "ipad"
        case .other: "tv"
        }
    }
}

public struct DeviceSheetRow: Equatable, Identifiable, Sendable {
    public let destination: RemoteModel.Destination
    public let nameCaption: CaptionFacts
    public let statusCaption: CaptionFacts?
    public var name: String { nameCaption.text }
    public var status: String? { statusCaption?.text }
    public let glyph: String
    public let isEnabled: Bool
    public let isSource: Bool
    public let isSelected: Bool
    public let isOtherPlayer: Bool

    public var id: String {
        switch destination {
        case .phone: "phone"
        case .target(let id): "target/\(id)"
        }
    }
}

public enum DeviceSheetPresentation {
    public static let emptyMessage = "Kinofin on a Mac or iPad, and other Jellyfin players, signed in to the same server will appear here."

    public static func status(for entry: RememberedTargetEntry) -> String {
        statusCaption(for: entry).text
    }

    private static func statusCaption(for entry: RememberedTargetEntry) -> CaptionFacts {
        guard entry.isOpen else {
            return CaptionFacts(["Kinofin isn’t open"])
        }
        let item = entry.target.nowPlayingItem
        let episode = item.flatMap {
            $0.seriesName?.isEmpty == false ? NowPlayingPresentation.episodeNumber(for: $0) : nil
        }
        if entry.target.kind == .other {
            let session = entry.target.servingSession ?? entry.target.sessions.first
            let client = session?.session.client ?? "Other player"
            let state = item.map { "playing \(title($0))" } ?? "idle"
            return CaptionFacts(["\(client), \(state)", episode])
        }
        return CaptionFacts([item.map { "Playing \(title($0))" } ?? "Idle", episode])
    }

    private static func title(_ item: RemoteNowPlayingItem) -> String {
        item.seriesName.flatMap { $0.isEmpty ? nil : $0 } ?? item.name
    }

    public static func name(for target: RemoteTarget, among targets: [RememberedTargetEntry]) -> String {
        nameCaption(for: target, among: targets).text
    }

    public static func nameCaption(for target: RemoteTarget, among targets: [RememberedTargetEntry]) -> CaptionFacts {
        let name = target.name
        let duplicate = targets.filter { $0.target.name == name }.count > 1
        return CaptionFacts([name, duplicate ? kindName(for: target.kind) : nil])
    }

    public static func kindName(for kind: RemoteTarget.Kind) -> String {
        switch kind {
        case .mac: DeviceIdiom.mac.name
        case .tv: "Apple TV"
        case .iPad: DeviceIdiom.pad.name
        case .other: "Other player"
        }
    }

    public static func disabledReason(
        for entry: RememberedTargetEntry, source: RemoteTarget?, item: MergedItem?, servingServerName: String?,
        unreachable: Set<String> = []
    ) -> String? {
        // A closed device can't be chosen from any sheet, as the title page's Play On has it.
        guard source?.id != entry.id else { return nil }
        guard entry.isOpen else { return status(for: entry) }
        guard entry.target.takesTitles else { return takesNoTitles }
        // A choice can wait for resolution; the model validates it before Play.
        guard let source, let item else { return nil }
        return routeProblem(entry.target, item: item, unreachable: unreachable,
            serverName: servingServerName ?? source.servingServerID ?? "the server")
    }

    private static let takesNoTitles = "Can’t start playback on this device"

    /// Why `SessionClient.playRoute` finds no way to play `item` on an open device, in its own words; nil when it does.
    static func routeProblem(_ target: RemoteTarget, item: MergedItem, unreachable: Set<String>, serverName: String) -> String? {
        guard SessionClient.playRoute(to: target, item: item, unreachable: unreachable) == nil else { return nil }
        let playable = target.sessions.filter { SessionClient.controls(for: $0.session).contains(.play) }
        guard !playable.isEmpty else { return takesNoTitles }
        let holding = playable.filter { session in item.copies.contains { $0.serverID == session.serverID } }
        guard !holding.isEmpty else { return "Not signed in to \(serverName)" }
        if holding.allSatisfy({ unreachable.contains($0.serverID) }) { return "Can’t reach \(serverName)" }
        // Another player can't take a merged title: it needs a copy with a source it can be sent.
        return "Can’t play this title from \(serverName)"
    }

    public static func rows(
        targets: [RememberedTargetEntry], destination: RemoteModel.Destination, idiom: DeviceIdiom,
        source: RemoteTarget? = nil, item: MergedItem? = nil, servingServerName: String? = nil,
        unreachable: Set<String> = []
    ) -> [DeviceSheetRow] {
        // A chosen device that is gone leaves the tick here, where Play plays.
        let selected = source.map { RemoteModel.Destination.target(deviceID: $0.id) }
            ?? (targets.contains { destination == .target(deviceID: $0.id) } ? destination : .phone)
        return [DeviceSheetRow(
            destination: .phone, nameCaption: CaptionFacts([idiom.thisDevice]), statusCaption: nil,
            glyph: idiom.glyph, isEnabled: true, isSource: false,
            isSelected: selected == .phone, isOtherPlayer: false)]
            + targets.map { entry in
                let target = entry.target
                let choice = RemoteModel.Destination.target(deviceID: target.deviceID)
                let reason = disabledReason(for: entry, source: source, item: item, servingServerName: servingServerName, unreachable: unreachable)
                return DeviceSheetRow(
                    destination: choice, nameCaption: nameCaption(for: target, among: targets),
                    statusCaption: reason.map { CaptionFacts([$0]) } ?? statusCaption(for: entry),
                    glyph: DestinationPresentation.glyph(for: target.kind), isEnabled: reason == nil,
                    isSource: source?.id == target.id,
                    isSelected: choice == selected, isOtherPlayer: target.kind == .other)
            }
    }

    public static func moveRows(targets: [RememberedTargetEntry], item: MergedItem?, serverName: String,
        unreachable: Set<String> = []) -> [DeviceSheetRow] {
        targets.map { entry in
            let target = entry.target
            let reason: String?
            if !entry.isOpen { reason = status(for: entry) }
            else if !target.takesTitles { reason = takesNoTitles }
            else if let item { reason = routeProblem(target, item: item, unreachable: unreachable, serverName: serverName) }
            else { reason = nil }
            return DeviceSheetRow(destination: .target(deviceID: target.id),
                nameCaption: nameCaption(for: target, among: targets),
                statusCaption: reason.map { CaptionFacts([$0]) } ?? statusCaption(for: entry),
                glyph: DestinationPresentation.glyph(for: target.kind), isEnabled: reason == nil,
                isSource: false, isSelected: false, isOtherPlayer: target.kind == .other)
        }
    }
}
