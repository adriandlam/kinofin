import AppKit
import KinofinModels
import SwiftUI

/// Help › Acknowledgements: the libraries in this build, each with its licence and a link to that licence's text. The
/// same list as the iPhone's Settings › About Kinofin › Acknowledgements.
struct AcknowledgementsView: View {
    var body: some View {
        Form {
            Section {
                row(Acknowledgements.kinofin, link: "View Source")
            } footer: {
                Text(Acknowledgements.tmdb).frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                ForEach(Acknowledgements.all, id: \.name) { row($0, link: "View License") }
            }
        }
        .formStyle(.grouped)
    }

    private func row(_ component: Acknowledgement, link: String) -> some View {
        LabeledContent {
            Link(link, destination: component.url)
        } label: {
            Text(component.name)
            Text(component.license)
        }
    }
}

/// The one Acknowledgements window. AppKit's, not a `Window` scene: the menu and the command bar both open it, and the
/// bar has no `openWindow` to call.
@MainActor enum AcknowledgementsWindow {
    private static var window: NSWindow?

    static func show() {
        let window = window ?? make()
        self.window = window
        window.makeKeyAndOrderFront(nil)
    }

    private static func make() -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: AcknowledgementsView()))
        window.title = MenuCommand.acknowledgements.title
        window.styleMask = [.titled, .closable, .resizable]
        // Kinofin is dark everywhere, as Settings is.
        window.appearance = NSAppearance(named: .darkAqua)
        // Settings' width, and tall enough to show that the list goes on.
        window.setContentSize(NSSize(width: 680, height: 560))
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }
}
