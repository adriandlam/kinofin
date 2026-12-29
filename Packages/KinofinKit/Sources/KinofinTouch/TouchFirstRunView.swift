#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI
import UIKit

struct TouchFirstRunView: View {
    let model: FirstRunModel
    let servers: [SignedInServer]
    var cancel: (() -> Void)? = nil
    /// Settings' Add Server sheet: runs from Signed In's Done, once the person has seen the server added.
    var serverAdded: (() -> Void)? = nil
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var request: Task<Void, Never>?

    var body: some View {
        let values = FirstRunPresentation(
            model: model, servers: servers, idiom: DeviceIdiom.current)
        let looking = model.step == .chooseServer && scenePhase == .active
        Group {
            if let serverAdded {
                AddServerSettingsSheet(model: model, values: values, action: act, done: serverAdded)
            } else {
                FirstRunScreen(values: values, steps: model.shownPath, action: act, cancel: cancel,
                    // The QR's address. After SSO the code is authorized in the sign-in window, as on the Mac.
                    quickConnectURL: model.viaSSO ? nil : model.quickConnectURL)
            }
        }
        .asksAboutCertificate(Bindable(model).question) { asked in runRequest { await model.trust(asked) } }
        .task(id: model.step) {
            if model.step == .quickConnect { await model.startQuickConnect() }
        }
        // Away from the page, or from the app, nobody on the network is asked anything.
        .task(id: looking) { if looking { await model.runDiscovery() } }
        // Back from the Local Network alert, Settings or Control Center. The alert can come up during a check: that one
        // ends first.
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            let running = request
            Task {
                await running?.value
                runRequest { await model.recheck() }
            }
        }
        .onDisappear(perform: cancelRequest)
    }

    private func act(_ action: FirstRunAction) {
        switch action {
        case .next:
            runRequest {
                let from = model.step
                await model.next()
                // The next page has its button in the same place: a double tap on Continue sent an empty password.
                if model.step != from { try? await Task.sleep(for: .milliseconds(400)) }
            }
        case .submitCredentials: runRequest { await model.submitCredentials() }
        case .back: cancelRequest(); model.back()
        case .server(let id):
            runRequest {
                // A second tap lands on the page as it goes.
                guard model.step == .chooseServer else { return }
                model.selectedServer = model.discovered.first { $0.id == id }
                await model.next()
            }
        case .enterAddress:
            // The search may have just opened that page by itself.
            guard model.step == .chooseServer else { return }
            cancelRequest()
            model.go(to: .enterAddress)
        case .quickConnect: model.go(to: .quickConnect)
        case .switchAccount: model.switchAccount()
        case .addServer: model.addAnotherServer()
        case .addAwayAddress: model.addAwayAddress()
        case .chooseUser(let id):
            if let user = model.publicUsers.first(where: { $0.id == id }) { model.choose(user) }
        case .address(let value): model.address = value
        case .username(let value): model.username = value
        case .password(let value): model.password = value
        case .headers(let value): model.headers = value
        case .copyCode:
            if let code = model.quickConnectCode { UIPasteboard.general.string = code }
        case .authorize:
            if model.viaSSO { model.authorizeInBrowser() } else if let url = model.quickConnectURL { openURL(url) }
        case .sso: runRequest { await model.signInWithSSO() }
        }
    }

    private func runRequest(_ work: @escaping @MainActor () async -> Void) {
        guard request == nil else { return }
        request = Task {
            await work()
            if !Task.isCancelled { request = nil }
        }
    }

    private func cancelRequest() {
        request?.cancel()
        request = nil
    }
}
#endif
