import AppIntents
import KinofinModels
import KinofinMPV
import KinofinUI
import SwiftUI

@main
struct KinofinApp: App {
    @State private var app: AppModel
    @State private var updates = Updates()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() {
        Engines.mpv = MPVEngine.make
        let app = AppModel.live()
        _app = State(initialValue: app)
        // Shortcuts' intents act on this same app (`@Dependency`).
        AppDependencyManager.shared.add(dependency: app)
        delegate.app = app
    }

    var body: some Scene {
        Window("Kinofin", id: "main") {
            RootView(app: app)
        }
        .defaultSize(width: 1440, height: 900)
        .commands {
            CommandGroup(after: .appInfo) {
                if let updates { CheckForUpdatesButton(updates: updates) }
            }
            AppCommands(app: app)
            TitleCommands()
            PlaybackCommands()
        }

        Settings {
            SettingsView(app: app, checksForUpdates: updates.map { Bindable($0).automatic })
        }
    }
}
