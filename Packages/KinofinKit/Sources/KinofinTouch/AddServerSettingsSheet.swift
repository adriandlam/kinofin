#if os(iOS)
    import KinofinKit
    import KinofinModels
    import SwiftUI
    import UIKit

    /// Settings' Add Server: the Mac sheet's three pages (a server, Sign In with both credentials on one Form, and Signed
    /// In) with the same words, drawn as a pushed stack.
    struct AddServerSettingsSheet: View {
        let model: FirstRunModel
        let values: FirstRunPresentation
        let action: (FirstRunAction) -> Void
        /// Signed In's Done: the account is already saved, so this only closes the sheet.
        let done: () -> Void
        @Environment(\.dismiss) private var dismiss
        @Environment(\.openURL) private var openURL
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @FocusState private var focused: FirstRunField?

        private var steps: [FirstRunModel.Step] { model.shownPath }
        private var path: [FirstRunModel.Step] { Array(steps.dropFirst()) }
        /// The servers found, or Sign In on a server already here.
        private var root: FirstRunModel.Step { steps.first ?? .enterAddress }
        private var fields: FirstRunFields { FirstRunFields(values: values, action: action, focused: $focused) }
        private var signedIn: Bool { model.path.first == .signedIn }

        var body: some View {
            stack
                .fittedSheet()
                // Signed In has already saved the account: Done is the way out, not a swipe that reads as Cancel.
                .interactiveDismissDisabled(signedIn)
                // A refusal empties the password or asks for another address: the cursor goes back to the field.
                .onChange(of: values.error) { _, error in
                    guard error != nil, !values.asksElsewhere else { return }
                    // A turn later: until then the fields are still off, as they were for the request.
                    Task { focused = firstField(on: values.step) }
                }
                .modifier(AddServerFeedback(step: values.step, error: values.error, quiet: values.searchRefused))
        }

        private var stack: some View {
            NavigationStack(path: Binding(get: { path }, set: pop)) {
                page(root)
                    .navigationDestination(for: FirstRunModel.Step.self) { page($0) }
            }
        }

        private func page(_ step: FirstRunModel.Step) -> some View {
            Form {
                switch step {
                case .chooseServer: servers
                case .username, .password: signIn
                case .quickConnect:
                    AddServerQuickConnectRows(values: shown(on: .quickConnect), url: model.quickConnectURL, action: action)
                case .signedIn: signedInRows
                case .awayAddress: awayAddress
                default: address
                }
                if values.step == step, let headers = values.headers {
                    CustomHeadersSection(form: Binding(get: { headers }, set: { action(.headers($0)) }), addresses: values.headerAddresses)
                        .disabled(values.checking)
                }
                if values.step == step, values.needsLocalNetwork {
                    Section {
                        Button("Open Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
                    }
                }
                if step == .chooseServer {
                    Section { Button(FirstRunPresentation.enterAddressAction) { action(.enterAddress) } }
                }
            }
            .fitsSheet()
            .navigationTitle(FirstRunPresentation.sheetTitle(step, provider: values.viaSSO ? values.provider : nil))
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(step == .signedIn)
            .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: error(on: step))
            .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: values.found)
            .toolbar { toolbar(for: step) }
            .background {
                PageSettled {
                    guard $0, step == values.step, !values.asksElsewhere else { return }
                    focused = firstField(on: step)
                }
            }
        }

        /// With the name filled in, as Sign In… on a server that ended the session has it, the password is next.
        private func firstField(on step: FirstRunModel.Step) -> FirstRunField? {
            step == .username && !values.username.isEmpty ? .password : .first(on: step, values)
        }

        @ToolbarContentBuilder private func toolbar(for step: FirstRunModel.Step) -> some ToolbarContent {
            // Cancel on the first step only: later steps go back with the back button, as Settings › Wi-Fi's pushed
            // pages do (four controls crowded the bar, owner 2026-12-14).
            if step == root {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
            }
            // A server found is a button itself.
            if step != .chooseServer, let title = FirstRunPresentation.sheetConfirm(step) {
                ToolbarItem(placement: .confirmationAction) {
                    if busy(step) {
                        LoadingIndicator(small: true).accessibilityLabel(values.signingIn ? "Signing In" : "Checking Server")
                    } else {
                        // White with a black label, as the other sheets' (`SeasonSelectionSheet`).
                        Button(title, role: .confirm) { confirm(step) }.tint(.white).foregroundStyle(.black).disabled(!canConfirm(step))
                    }
                }
            }
        }

        private func busy(_ step: FirstRunModel.Step) -> Bool {
            values.step == step && (values.checking || (values.signingIn && !values.signingInWithSSO))
        }

        private func canConfirm(_ step: FirstRunModel.Step) -> Bool {
            switch step {
            case .enterAddress: values.canContinue && !values.checking
            case .username: model.canSubmitCredentials
            case .awayAddress: values.step == .awayAddress && values.canContinue
            default: true
            }
        }

        private func confirm(_ step: FirstRunModel.Step) {
            switch step {
            case .enterAddress: checkAddress()
            case .username: submitCredentials()
            case .signedIn: done()
            default:
                guard values.step == step, values.canContinue else { return }
                focused = nil
                action(.next)
            }
        }

        @ViewBuilder private var servers: some View {
            Section {
                FoundServers(values: values) { action(.server($0)) }
            } header: {
                FoundServersHeader(searching: values.searching)
            } footer: {
                if let message = error(on: .chooseServer) {
                    Text(message).foregroundStyle(.red)
                }
            }
            diagnostics(on: .chooseServer)
        }

        @ViewBuilder private var address: some View {
            Section {
                fields.address.submitLabel(.next).onSubmit(checkAddress).disabled(values.checking)
            } header: {
                Text("Server Address")
            } footer: {
                if let message = error(on: .enterAddress) {
                    Text(message).foregroundStyle(.red)
                }
            }
            diagnostics(on: .enterAddress)
        }

        /// Right under the page's red words, whatever else it has.
        @ViewBuilder private func diagnostics(on step: FirstRunModel.Step) -> some View {
            if shown(on: step).offersDiagnostics { Section { ShareDiagnosticsLink() } }
        }

        @ViewBuilder private var signIn: some View {
            if !values.users.isEmpty {
                Section {
                    ForEach(values.users) { user in
                        Button {
                            action(.username(user.name))
                            Task { focused = .password }
                        } label: {
                            HStack {
                                TouchProfileFace(person: user, size: 32, owner: values.owner).accessibilityHidden(true)
                                Text(user.name)
                                Spacer()
                                if values.person.id == user.id {
                                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint).accessibilityHidden(true)
                                }
                            }
                            .foregroundStyle(.primary)
                        }
                        .accessibilityAddTraits(values.person.id == user.id ? .isSelected : [])
                    }
                } header: {
                    serverAddress
                }
                .disabled(values.signingIn)
            }
            Section {
                fields.username.submitLabel(.next).onSubmit { focused = .password }
                fields.password.submitLabel(.go).onSubmit(submitCredentials)
            } header: {
                if values.users.isEmpty { serverAddress }
            } footer: {
                if error(on: .username) != nil || values.plainConnection != nil {
                    VStack(alignment: .leading, spacing: 8) {
                        if let message = error(on: .username) { Text(message).foregroundStyle(.red) }
                        if let plain = values.plainConnection { Text(plain) }
                    }
                }
            }
            .disabled(values.signingIn)
            diagnostics(on: .username)
            if values.quickConnectAvailable || values.providerAction != nil {
                Section {
                    if values.quickConnectAvailable {
                        Button(FirstRunPresentation.quickConnectAction) {
                            focused = nil
                            action(.quickConnect)
                        }
                    }
                    if let title = values.providerAction {
                        Button {
                            focused = nil
                            action(.sso)
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(title)
                                    Text("Experimental").font(.footnote).foregroundStyle(.secondary)
                                }
                                if values.signingInWithSSO {
                                    Spacer()
                                    LoadingIndicator(small: true).accessibilityLabel("Signing In")
                                }
                            }
                        }
                    }
                }
                .disabled(values.signingIn)
            }
        }

        @ViewBuilder private var signedInRows: some View {
            Section {
                HStack(spacing: 12) {
                    TouchProfileFace(person: values.person, size: 44, owner: values.owner, pulses: true)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(FirstRunPresentation.signedInAs(values.person.name))
                        if let name = values.serverName {
                            Text(name).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    if let lede = shown(on: .signedIn).lede { Text(lede) }
                    if let message = error(on: .signedIn) { Text(message).foregroundStyle(.red) }
                }
            }
            Section {
                if shown(on: .signedIn).offersAwayAddress {
                    Button(FirstRunPresentation.awayAddressAction) { action(.addAwayAddress) }
                }
                Button(FirstRunPresentation.addAnotherServerAction) { action(.addServer) }
            }
        }

        @ViewBuilder private var awayAddress: some View {
            Section {
                fields.address.submitLabel(.done).onSubmit { confirm(.awayAddress) }
                    .disabled(values.step == .awayAddress && values.checking)
            } header: {
                Text("Server Address")
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    if let message = error(on: .awayAddress) { Text(message).foregroundStyle(.red) }
                    if let lede = shown(on: .awayAddress).lede { Text(lede) }
                }
            }
            diagnostics(on: .awayAddress)
        }

        @ViewBuilder private var serverAddress: some View {
            if let url = values.serverURL {
                Text(values.serverLabel)
                    .accessibilityLabel(url.absoluteString)
                    .holdHaptic().contextMenu { CopyAddressMenu(addresses: [url]) }
            }
        }

        private func error(on step: FirstRunModel.Step) -> String? { shown(on: step).error }

        /// A page on its way in or out keeps its own words: Signed In lost a row as Away from Home came over it.
        private func shown(on step: FirstRunModel.Step) -> FirstRunPresentation {
            var shown = values
            if step != values.step { (shown.step, shown.error, shown.offersDiagnostics) = (step, nil, false) }
            return shown
        }

        private func checkAddress() {
            guard values.step == .enterAddress, values.canContinue else { return }
            focused = nil
            action(.next)
        }

        private func submitCredentials() {
            guard model.canSubmitCredentials else { return }
            focused = nil
            action(.submitCredentials)
        }

        private func pop(to shown: [FirstRunModel.Step]) {
            for _ in path.dropFirst(shown.count) { action(.back) }
        }
    }

    /// Success once Sign In lands; an error, said aloud too, for any refusal before it. Signed In's own notice (a
    /// sign-in kept only until the app quits) is shown, not buzzed.
    private struct AddServerFeedback: ViewModifier {
        let step: FirstRunModel.Step
        let error: String?
        let quiet: Bool

        func body(content: Content) -> some View {
            content
                .touchHaptic(.success, trigger: step) { (old: FirstRunModel.Step, new: FirstRunModel.Step) -> Bool in
                    old != .signedIn && old != .awayAddress && new == .signedIn
                }
                .touchHaptic(.error, trigger: error) { (_: String?, new: String?) -> Bool in
                    new != nil && step != .signedIn && !quiet
                }
                .onChange(of: error) { (_: String?, error: String?) -> Void in
                    if let error, step != .signedIn { AccessibilityNotification.Announcement(error).post() }
                }
        }
    }

    private struct AddServerQuickConnectRows: View {
        let values: FirstRunPresentation
        let url: URL?
        let action: (FirstRunAction) -> Void
        @State private var copies = 0
        @State private var showsCopied = false

        var body: some View {
            Section {
                VStack(spacing: 12) {
                    FirstRunQRCode(url: values.viaSSO ? nil : url)
                    Text(values.code.map(FirstRunPresentation.groupedCode) ?? "••• •••")
                        .font(.largeTitle.bold()).monospacedDigit()
                        .accessibilityLabel(values.code.map(FirstRunPresentation.spokenCode) ?? "Waiting for Code")
                }
                .frame(maxWidth: .infinity)
            } footer: {
                if let lede = values.lede { Text(lede) }
            }
            Section {
                Button {
                    action(.authorize)
                } label: {
                    Text(FirstRunPresentation.authorizeAction).fixedSize(horizontal: false, vertical: true)
                }
                .disabled(url == nil)
                Button {
                    action(.copyCode)
                    copies += 1
                } label: {
                    Text(showsCopied ? FirstRunPresentation.copied : FirstRunPresentation.copyCodeAction).fixedSize(horizontal: false, vertical: true)
                }
                .disabled(values.code == nil)
                .touchHaptic(.success, trigger: copies)
                .task(id: copies) {
                    guard copies > 0 else { return }
                    showsCopied = true
                    try? await Task.sleep(for: .seconds(2))
                    if !Task.isCancelled { showsCopied = false }
                }
            }
            Section {
                if let error = values.error {
                    Text(error).foregroundStyle(.red)
                    if values.offersDiagnostics { ShareDiagnosticsLink() }
                } else {
                    HStack {
                        LoadingIndicator(small: true).accessibilityHidden(true)
                        Text(FirstRunPresentation.waitingForApproval)
                    }
                }
            }
        }
    }
#endif
