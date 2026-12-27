import AppIntents
import KinofinWidgetsKit

struct KinofinShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PhoneResumeIntent(), phrases: ["Resume watching in \(.applicationName)"], shortTitle: "Resume Watching", systemImageName: "play.circle")
        AppShortcut(intent: PhonePlayIntent(), phrases: ["Play \(\.$title) in \(.applicationName)"], shortTitle: "Play…", systemImageName: "play.fill")
        AppShortcut(intent: PhoneOpenIntent(), phrases: ["Open \(\.$title) in \(.applicationName)"], shortTitle: "Open…", systemImageName: "film")
        AppShortcut(intent: PauseDeviceIntent(), phrases: ["Pause \(\.$device) in \(.applicationName)"], shortTitle: "Pause Device", systemImageName: "pause.fill")
    }
}

struct KinofinPhoneIntents: AppIntentsPackage {
    static var includedPackages: [any AppIntentsPackage.Type] { [KinofinWidgetIntents.self] }
}
