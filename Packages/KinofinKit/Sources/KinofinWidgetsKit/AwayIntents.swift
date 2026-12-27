#if os(iOS)
import AppIntents
import Foundation
import KinofinKit
import KinofinModels

public struct KinofinWidgetIntents: AppIntentsPackage {}

/// Installed during app initialization, including a cold launch for a background intent.
@MainActor public enum AwayIntentRuntime {
    public static var command: (@MainActor @Sendable (AwayCommand, String) async throws -> Void)?
    public static var open: (@MainActor @Sendable (URL) async throws -> Void)?
    public static var titles: (@MainActor @Sendable (String?) async -> [TitleMatch])?
    public static var resolve: (@MainActor @Sendable ([String]) async -> [TitleMatch])?
    public static var devices: (@MainActor @Sendable () async -> [RemoteDeviceEntity])?
    public static var resume: (@MainActor @Sendable () async throws -> Void)?
}

public struct RemoteDeviceEntity: AppEntity {
    public static let typeDisplayRepresentation: TypeDisplayRepresentation = "Device"
    public static let defaultQuery = RemoteDeviceQuery()
    public var id: String
    public var name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
    public var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}
public struct RemoteDeviceQuery: EntityStringQuery {
    public init() {}
    public func entities(for identifiers: [String]) async throws -> [RemoteDeviceEntity] {
        await AwayIntentRuntime.devices?().filter { identifiers.contains($0.id) } ?? []
    }
    public func entities(matching string: String) async throws -> [RemoteDeviceEntity] {
        await AwayIntentRuntime.devices?().filter { $0.name.localizedCaseInsensitiveContains(string) } ?? []
    }
    public func suggestedEntities() async throws -> [RemoteDeviceEntity] { await AwayIntentRuntime.devices?() ?? [] }
}

public struct RemoteActionIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Control Playback"
    public static let supportedModes: IntentModes = .background
    /// The Live Activity's buttons' plumbing (a raw device ID and command): not an action for Shortcuts to list.
    public static let isDiscoverable = false
    @Parameter(title: "Device ID") public var deviceID: String
    @Parameter(title: "Command") public var action: String
    public init() {}
    public init(_ action: AwayCommand, deviceID: String) { self.action = action.rawValue; self.deviceID = deviceID }
    public func perform() async throws -> some IntentResult {
        guard let action = AwayCommand(rawValue: action), let run = await AwayIntentRuntime.command else { throw AwayError.unavailable }
        try await run(action, deviceID)
        return .result()
    }
}
/// Used by both the Live Activity's paused-state button and the parameterized Siri shortcut.
public struct PauseDeviceIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Pause"
    public static let supportedModes: IntentModes = .background
    @Parameter(title: "Device") public var device: RemoteDeviceEntity
    public init() {}
    public init(id: String, name: String) { device = RemoteDeviceEntity(id: id, name: name) }
    public static var parameterSummary: some ParameterSummary { Summary("Pause \(\.$device)") }
    public func perform() async throws -> some IntentResult {
        guard let run = await AwayIntentRuntime.command else { throw AwayError.unavailable }
        try await run(.pause, device.id)
        return .result()
    }
}
public enum RemoteScreen: String, AppEnum {
    case nowPlaying
    public static let typeDisplayRepresentation: TypeDisplayRepresentation = "Screen"
    public static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [.nowPlaying: "Now Playing"]
}
public struct OpenRemoteIntent: OpenIntent {
    public static let title: LocalizedStringResource = "Kinofin Remote"
    @Parameter(title: "Screen") public var target: RemoteScreen
    public init() { target = .nowPlaying }
    public func perform() async throws -> some IntentResult {
        guard let open = await AwayIntentRuntime.open else { throw AwayError.unavailable }
        try await open(NowPlayingLink.url())
        return .result()
    }
}
public struct PhoneTitleEntity: AppEntity {
    public static let typeDisplayRepresentation: TypeDisplayRepresentation = "Title"
    public static let defaultQuery = PhoneTitleQuery()
    public var id: String
    public var name: String
    public var detail: String
    public init(_ match: TitleMatch) { id = match.link.url.absoluteString; name = match.name; detail = match.detail }
    public var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)", subtitle: "\(detail)") }
}
public struct PhoneTitleQuery: EntityStringQuery {
    public init() {}
    public func entities(for identifiers: [String]) async throws -> [PhoneTitleEntity] {
        await AwayIntentRuntime.resolve?(identifiers).map(PhoneTitleEntity.init) ?? []
    }
    public func entities(matching string: String) async throws -> [PhoneTitleEntity] {
        await AwayIntentRuntime.titles?(string).map(PhoneTitleEntity.init) ?? []
    }
    public func suggestedEntities() async throws -> [PhoneTitleEntity] {
        await AwayIntentRuntime.titles?(nil).map(PhoneTitleEntity.init) ?? []
    }
}
public struct PhonePlayIntent: AppIntent {
    public static let title: LocalizedStringResource = "Play"
    public static let supportedModes: IntentModes = .foreground
    @Parameter(title: "Title") public var title: PhoneTitleEntity
    public init() {}
    public static var parameterSummary: some ParameterSummary { Summary("Play \(\.$title) in Kinofin") }
    public func perform() async throws -> some IntentResult {
        guard let url = URL(string: title.id), var link = KinofinLink(url: url), let open = await AwayIntentRuntime.open else { throw AwayError.unavailable }
        link.action = .play; try await open(link.url)
        return .result()
    }
}
public struct PhoneOpenIntent: AppIntent {
    public static let title: LocalizedStringResource = "Open"
    public static let supportedModes: IntentModes = .foreground
    @Parameter(title: "Title") public var title: PhoneTitleEntity
    public init() {}
    public static var parameterSummary: some ParameterSummary { Summary("Open \(\.$title) in Kinofin") }
    public func perform() async throws -> some IntentResult {
        guard let url = URL(string: title.id), KinofinLink(url: url) != nil, let open = await AwayIntentRuntime.open else { throw AwayError.unavailable }
        try await open(url); return .result()
    }
}
public struct PhoneResumeIntent: AppIntent {
    public static let title: LocalizedStringResource = "Resume Watching"
    public static let supportedModes: IntentModes = .foreground
    public init() {}
    public func perform() async throws -> some IntentResult {
        guard let resume = await AwayIntentRuntime.resume else { throw AwayError.unavailable }
        try await resume(); return .result()
    }
}
#endif
