#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI
import UIKit

public struct TouchAppRootView: View {
    @Environment(SignedInAccounts.self) private var accounts
    @Environment(HomeModel.self) private var home
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(Preferences.Key.padAskedRemoteControl.rawValue) private var askedPad = Preferences.Default.padAskedRemoteControl
    @State private var firstRun: FirstRunModel?
    /// The first time Kinofin opens signed in on an iPad.
    private var asksPad: Bool { UIDevice.current.userInterfaceIdiom == .pad && !askedPad }

    public init() {}

    public var body: some View {
        Group {
            switch accounts.phase {
            case .launching:
                Color.black.ignoresSafeArea()
            case .firstRun:
                if let firstRun {
                    // After Add Another Server, Cancel goes back to the servers already signed in.
                    TouchFirstRunView(model: firstRun, servers: accounts.servers, cancel: accounts.servers.isEmpty ? nil : {
                        accounts.endFirstRun()
                        self.firstRun = nil
                    }).transition(.opacity)
                } else {
                    Color.black.ignoresSafeArea()
                }
            case .signedIn:
                TouchRootView().transition(.opacity)
                    .sheet(isPresented: Binding(get: { asksPad }, set: { if !$0 { askedPad = true } })) {
                        PadTargetPrompt { askedPad = true }
                            .presentationSizing(.fitted)
                    }
            }
        }
        .modifier(SignInAgain())
        .preferredColorScheme(.dark)
        .crashReportPrompt { await RemoteSettingsView.diagnostics(home, play: $0) }
        // To and from the first run only. At launch Home stands there at once (HIG Launching): it faded in from black.
        .animation(reduceMotion ? nil : TouchMotion.easeOut(0.3), value: accounts.phase == .firstRun)
        .onChange(of: accounts.phase, initial: true) { _, phase in
            if phase == .firstRun, firstRun == nil {
                firstRun = accounts.makeFirstRun(
                    from: .welcome, openSignInPage: { SystemSignInPage($0) }, finish: { firstRun = nil })
            }
        }
    }
}

/// What a page's Sign In… opens, and Edit Headers… or Review Certificate… where one of those stands in the way. On the
/// app and again on each sheet with such a button: a view that has a sheet up already can't present another over it, and
/// the button there did nothing.
struct SignInAgain: ViewModifier {
    @Environment(SignedInAccounts.self) private var accounts
    @State private var flow: SettingsFirstRun?
    @State private var blocked: Account?
    @State private var question: CertificateQuestion?
    /// Whose certificate it asks about.
    @State private var asked = ""

    func body(content: Content) -> some View {
        content
            .environment(\.signInAgain) { server in
                switch accounts.trouble[server]?.what {
                case .certificate: (asked, question) = (server, accounts.question(server: server))
                case .loginPage: blocked = accounts.savedAccounts.first { $0.serverID == server }
                case nil: flow = SettingsFirstRun.signIn(to: server, accounts: accounts, finish: { flow = nil })
                }
            }
            .sheet(item: $flow) { SettingsFirstRunSheet(flow: $0) }
            .sheet(item: $blocked) { account in
                NavigationStack {
                    CustomHeadersPage(account: account) { await accounts.setHeaders($0, server: account.serverID) }
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { blocked = nil } }
                        }
                }
                .fittedSheet()
            }
            .asksAboutCertificate($question) { question in Task { await accounts.trust(question, server: asked) } }
    }
}
#endif
