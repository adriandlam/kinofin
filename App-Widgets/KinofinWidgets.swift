import AppIntents
import KinofinWidgetsKit
import SwiftUI
import WidgetKit

@main
struct KinofinWidgets: WidgetBundle {
    var body: some Widget {
        KinofinRemoteActivity()
        KinofinRemoteControl()
    }
}

struct KinofinExtensionIntents: AppIntentsPackage {
    static var includedPackages: [any AppIntentsPackage.Type] { [KinofinWidgetIntents.self] }
}
