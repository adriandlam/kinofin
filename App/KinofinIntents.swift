import AppIntents
import Foundation
import KinofinKit
import KinofinModels
import KinofinUI

/// A movie or show in the library, as Shortcuts and Siri pick it: found by name, kept by its kinofin:// link.
struct TitleEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Title"
    static let defaultQuery = TitleQuery()

    /// The title's kinofin://item link.
    let id: String
    let name: String
    let detail: String

    init(_ match: TitleMatch) {
        id = match.link.url.absoluteString
        name = match.name
        detail = match.detail
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(detail)")
    }

    func link(_ action: KinofinLink.Action) -> URL? {
        guard let url = URL(string: id), var link = KinofinLink(url: url) else { return nil }
        link.action = action
        return link.url
    }
}

struct TitleQuery: EntityStringQuery {
    @Dependency private var app: AppModel

    func entities(for identifiers: [String]) async throws -> [TitleEntity] {
        var found: [TitleEntity] = []
        for id in identifiers {
            guard let url = URL(string: id), let link = KinofinLink(url: url), let match = await app.title(link) else {
                continue
            }
            found.append(TitleEntity(match))
        }
        return found
    }

    func entities(matching string: String) async throws -> [TitleEntity] {
        await app.findTitles(named: string).map(TitleEntity.init)
    }

    func suggestedEntities() async throws -> [TitleEntity] {
        await app.suggestedTitles().map(TitleEntity.init)
    }
}

struct PlayTitleIntent: AppIntent {
    static let title: LocalizedStringResource = "Play"
    static let description = IntentDescription(
        "Plays a movie or show in Kinofin, from where it was left; a show plays its next episode.")
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Title") var title: TitleEntity
    @Dependency private var app: AppModel

    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$title) in Kinofin") }

    func perform() async throws -> some IntentResult {
        if let url = title.link(.play) { await app.open(url, trusted: true) }
        return .result()
    }
}

struct OpenTitleIntent: AppIntent {
    static let title: LocalizedStringResource = "Open"
    static let description = IntentDescription("Opens a movie’s or show’s page in Kinofin.")
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Title") var title: TitleEntity
    @Dependency private var app: AppModel

    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$title) in Kinofin") }

    func perform() async throws -> some IntentResult {
        if let url = title.link(.open) { await app.open(url) }
        return .result()
    }
}

struct ResumeWatchingIntent: AppIntent {
    static let title: LocalizedStringResource = "Resume Watching"
    static let description = IntentDescription("Plays the first title in Continue Watching, from where it was left.")
    static let supportedModes: IntentModes = .foreground

    @Dependency private var app: AppModel

    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: "\(await app.resumeWatching())")
    }
}

struct KinofinShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PlayTitleIntent(),
            phrases: ["Play \(\.$title) in \(.applicationName)", "Watch \(\.$title) in \(.applicationName)"],
            shortTitle: "Play", systemImageName: "play.fill")
        AppShortcut(
            intent: OpenTitleIntent(),
            phrases: ["Open \(\.$title) in \(.applicationName)", "Show \(\.$title) in \(.applicationName)"],
            shortTitle: "Open", systemImageName: "film")
        AppShortcut(
            intent: ResumeWatchingIntent(),
            phrases: ["Resume watching in \(.applicationName)", "Continue watching in \(.applicationName)"],
            shortTitle: "Resume Watching", systemImageName: "play.circle")
    }
}
