import AppKit
import KinofinModels
import SwiftUI

/// The app's one window: first run until someone is signed in, then the library.
public struct RootView: View {
    let app: AppModel
    @State private var crashes = CrashReporter.shared

    public init(app: AppModel) {
        self.app = app
    }

    /// The smallest the window goes: the sidebar, a hero's 560 pt column inside its margins, and the player's three
    /// groups of controls side by side. Narrower, they ran into each other.
    public static let minimumSize = CGSize(width: 960, height: 600)

    // Keep the autosave name so AppKit reads the same saved window frame from UserDefaults.
    static let frameAutosaveName = "KinofinMain"

    public var body: some View {
        ZStack {
            Palette.window.ignoresSafeArea()
            switch app.phase {
            case .launching:
                Color.clear
            case .firstRun:
                if let model = app.firstRun {
                    FirstRunView(model: model, accounts: app.accounts,
                        leave: app.session.servers.isEmpty ? nil : { app.leaveFirstRun() })
                        .ignoresSafeArea()
                        .toolbar(removing: .title)
                        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                        .transition(.opacity)
                }
            case .library:
                if let library = app.library {
                    LibraryView(app: app, library: library).transition(.opacity)
                }
            }
        }
        .animation(Motion.easeOut(Motion.handover), value: app.phase)
        .frame(minWidth: Self.minimumSize.width, minHeight: Self.minimumSize.height)
        .preferredColorScheme(.dark)
        .environment(\.diagnostics) { await app.diagnosticsText() }
        .background(WindowAutosave(name: Self.frameAutosaveName))
        .background(BackGesture { app.goBack() })
        .task {
            crashes.start()
            await app.start()
        }
        .onOpenURL { url in Task { await app.open(url) } }
        // Asked once: either answer discards the report. The buttons do it, not the closing: SwiftUI closes an alert
        // before running the button pressed, so Send would find nothing left to send (as in PlayerModel's `asking`).
        .alert(CrashReports.title, isPresented: Binding(get: { !crashes.pending.isEmpty }, set: { _ in })) {
            Button(CrashReports.decline, role: .cancel) { crashes.discard() }
            Button(CrashReports.send) {
                let (payloads, play) = (crashes.pending, crashes.play)
                crashes.discard()
                Task { await app.sendCrashReport(payloads, play: play) }
            }
        } message: {
            Text(CrashReports.message)
        }
    }
}

/// Remembers the window's size and place per display, as AppKit does by name.
private struct WindowAutosave: NSViewRepresentable {
    let name: String

    func makeNSView(context: Context) -> NSView { Probe(name: name) }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Probe: NSView {
        let name: String
        init(name: String) {
            self.name = name
            super.init(frame: .zero)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.setFrameAutosaveName(name)
        }
    }
}

/// A mouse's back button, and a trackpad's swipe back where the Mac sends one (three fingers), go back like Go › Back (⌘[), which
/// already does nothing under the player. Only this window's: Settings and Picture in Picture keep theirs.
struct BackGesture: NSViewRepresentable {
    let back: () -> Void

    func makeNSView(context: Context) -> NSView { Probe(back: back) }
    func updateNSView(_ view: NSView, context: Context) {}

    /// Button 3 is back. Button 4 is forward, and there is nothing to go forward to. Typing keeps both.
    static func goesBack(_ event: NSEvent, typing: Bool) -> Bool {
        guard !typing else { return false }
        switch event.type {
        case .otherMouseDown: return event.buttonNumber == 3
        case .swipe: return event.deltaX > 0
        default: return false
        }
    }

    private final class Probe: NSView {
        let back: () -> Void
        private var monitor: Any?

        init(back: @escaping () -> Void) {
            self.back = back
            super.init(frame: .zero)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown, .swipe]) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                let responder = window.firstResponder
                guard BackGesture.goesBack(event, typing: responder is NSText || responder is NSTextField) else { return event }
                self.back()
                return nil
            }
        }
    }
}
