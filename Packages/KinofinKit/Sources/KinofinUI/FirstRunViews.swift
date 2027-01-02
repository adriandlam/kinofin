import AppKit
import CoreImage.CIFilterBuiltins
import KinofinKit
import KinofinModels
import SwiftUI

/// First run's sizes in the window.
enum FirstRunMetrics {
    static let column: CGFloat = 440
    static let title: CGFloat = 34
    static let nameTitle: CGFloat = 28
    static let field: CGFloat = 48
    static let button: CGFloat = 34
    static let buttonMinWidth: CGFloat = 110
    static let buttonFont: CGFloat = 14
    static let face: CGFloat = 104
    /// Vertical gaps, as a share of the window's.
    static let gap: CGFloat = 1
}

/// First run: one step at a time in a 440 pt column centred in the window, Back and Continue centred 28 pt under it.
/// The steps change places; the buttons stay and move with the column's height. With `cancel`, the same steps as the
/// Add Server sheet: the iPhone's pages in the Mac's own sheet form.
struct FirstRunView: View {
    let model: FirstRunModel
    var accounts: AccountStore? = nil
    /// In the Add Server sheet: Cancel closes it, and Esc cancels.
    var cancel: (() -> Void)?
    /// In the window after Add Another Server: Cancel goes on with the servers already signed in, as on the iPhone.
    var leave: (() -> Void)?
    /// Where the app says it was left, and is back. A test has its own: other tests' pages would hear the shared one.
    var notices = NotificationCenter.default
    @State private var appeared = false
    @State private var inFront = NSApplication.shared.isActive
    @State private var request: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let looking = model.step == .chooseServer && inFront
        Group {
            if let cancel {
                AddServerSheet(model: model, cancel: cancel, run: runRequest, stop: cancelRequest)
            } else {
                window
            }
        }
        .announces(model.refusal)
        .asksAboutCertificate(Bindable(model).question) { asked in runRequest { await model.trust(asked) } }
        // Back, or a step that moved on, stops what the step before was still asking.
        .onChange(of: model.step) { cancelRequest() }
        // As on the iPhone: away from the page, or from the app, nobody on the network is asked anything.
        .task(id: looking) { if looking { await model.runDiscovery() } }
        .onReceive(notices.publisher(for: NSApplication.didResignActiveNotification)) { _ in inFront = false }
        // Back from the Local Network alert or System Settings. The alert can come up during a check: that one ends first.
        .onReceive(notices.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            inFront = true
            let running = request
            Task {
                await running?.value
                runRequest { await model.recheck() }
            }
        }
        .onDisappear(perform: cancelRequest)
    }

    private var window: some View {
        VStack(spacing: 0) {
            ZStack {
                StepContent(model: model, accounts: accounts, next: next, signInWithSSO: signInWithSSO)
                    .id(model.step)
                    .transition(Motion.stepTransition(forward: model.forward, reduceMotion: reduceMotion))
            }
            actions.padding(.top, 28)
        }
        .frame(width: FirstRunMetrics.column)
        .padding(.bottom, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.window)
        // Return in any field goes on, as Continue or the arrow does: the running app hands a field Return before the
        // default button sees it. `next` ignores a second press while it signs in.
        .onSubmit(next)
        .animation(Motion.step(reduceMotion: reduceMotion), value: model.step)
        .animation(Motion.easeOut(Motion.fade), value: model.error)
        // The first screen arrives once, everything together.
        .opacity(appeared ? 1 : 0)
        .offset(y: appeared || reduceMotion ? 0 : Motion.rise)
        .onAppear { withAnimation(Motion.easeOut(Motion.entrance)) { appeared = true } }
    }

    private func next() { runRequest { await model.next() } }

    private func signInWithSSO() { runRequest { await model.signInWithSSO() } }

    private func runRequest(_ work: @escaping @MainActor () async -> Void) {
        guard request == nil else { return }
        request = Task {
            guard !Task.isCancelled else { return }
            await work()
            if !Task.isCancelled { request = nil }
        }
    }

    private func cancelRequest() {
        request?.cancel()
        request = nil
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 10) {
            if model.canGoBack {
                Button("Back") {
                    cancelRequest()
                    model.back()
                }
                .buttonStyle(StepButtonStyle())
                .keyboardShortcut("[", modifiers: .command)
                .transition(.opacity)
            } else if let leave, model.step != .signedIn {
                Button("Cancel") {
                    cancelRequest()
                    leave()
                }
                .buttonStyle(StepButtonStyle())
                .keyboardShortcut(.cancelAction)
                .transition(.opacity)
            }
            // Password signs in from its field; Quick Connect moves on by itself.
            if ![.password, .quickConnect].contains(model.step) {
                Button("Continue", action: next)
                    .buttonStyle(StepButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canContinue)
                    .transition(.opacity)
            }
        }
    }
}

// MARK: The Add Server sheet

/// Settings › Add Server…, Sign In Again and Add User: the iPhone sheet's pages (a server, Sign In with both
/// credentials on one page, Signed In) in a grouped Form, its title above and the sheet's buttons at the bottom
/// trailing, the default one confirming (HIG sheets). The words come from `FirstRunPresentation`, as the iPhone's do.
private struct AddServerSheet: View {
    @Bindable var model: FirstRunModel
    let cancel: () -> Void
    /// The view's one request at a time, and its stop: Back cancels what is still being asked, as in the window.
    let run: (@escaping @MainActor () async -> Void) -> Void
    let stop: () -> Void
    @FocusState private var focused: Field?
    @State private var copied = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @Environment(\.diagnostics) private var diagnostics

    private enum Field { case address, username, password }

    /// Once signed in the account is saved: Done (or Back to Signed In) is the way out, never Cancel.
    private var signedIn: Bool { model.path.first == .signedIn }
    private var busy: Bool { model.addressState == .checking || model.signingIn }
    private var values: FirstRunPresentation { FirstRunPresentation(model: model, servers: [], idiom: .mac) }

    var body: some View {
        // As tall as the page, so a short one leaves no gap above the buttons. A long list has a height of its own, and
        // scrolls: at its full height it pushed the buttons and the password out of the sheet.
        let tall = switch model.step {
        case .username, .password: model.publicUsers.count > 5
        case .welcome, .chooseServer: model.discovered.count > 5
        default: false
        }
        VStack(spacing: 0) {
            Text(FirstRunPresentation.sheetTitle(model.step, provider: model.viaSSO ? model.sso?.label : nil))
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .accessibilityAddTraits(.isHeader)
            ZStack {
                Form {
                    content
                    if model.needsHeaders {
                        CustomHeadersSection(form: $model.headers, addresses: model.headerAddresses).disabled(busy)
                    }
                }
                    .formStyle(.grouped)
                    .fixedSize(horizontal: false, vertical: !tall)
                    .frame(height: tall ? 440 : nil)
                    .id(model.step)
                    .transition(Motion.stepTransition(forward: model.forward, reduceMotion: reduceMotion))
            }
            buttons.padding(20)
        }
        .frame(width: 480)
        .frame(maxHeight: 560)
        .animation(Motion.step(reduceMotion: reduceMotion), value: model.step)
        .animation(Motion.easeOut(Motion.fade), value: model.error)
        .animation(Motion.easeOut(Motion.fade), value: model.addressState)
        .task(id: model.step) {
            switch model.step {
            case .enterAddress, .awayAddress: focused = values.asksElsewhere ? nil : .address
            case .username, .password: focused = model.username.isEmpty ? .username : .password
            default: focused = nil
            }
            if model.step == .quickConnect { await model.startQuickConnect() }
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }

    @ViewBuilder private var content: some View {
        switch model.step {
        case .welcome, .chooseServer: servers
        case .enterAddress: address(placeholder: "192.168.1.20:8096", footer: nil)
        case .username, .password: signIn
        case .quickConnect: quickConnect
        case .signedIn: signedInRows
        case .awayAddress:
            address(placeholder: "jellyfin.example.com", footer: FirstRunPresentation.awayLede(model.serverInfo?.serverName))
        }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            if model.canGoBack {
                Button("Back") {
                    stop()
                    model.back()
                }
                .keyboardShortcut("[", modifiers: .command)
            }
            Spacer()
            if busy { ProgressView().controlSize(.small).transition(.opacity) }
            if !signedIn {
                Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
            }
            if let title = FirstRunPresentation.sheetConfirm(model.step) {
                Button(title, action: confirm)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.step == .username ? !model.canSubmitCredentials : !model.canContinue || busy)
            }
        }
    }

    /// Sign In sends both fields at once; every other step goes on as first run's Continue does.
    private func confirm() {
        run {
            if model.step == .username { await model.submitCredentials() } else { await model.next() }
        }
    }

    // MARK: A server

    private var servers: some View {
        Group {
            Section {
                if model.discovered.isEmpty {
                    HStack {
                        Text(model.searching ? "Searching…" : "None found").foregroundStyle(.secondary)
                        Spacer()
                        if values.searching { ProgressView().controlSize(.small) }
                    }
                }
                ForEach(model.discovered) { server in
                    let selected = model.selectedServer == server
                    Button {
                        model.selectedServer = server
                    } label: {
                        HStack {
                            Image(systemName: "server.rack").foregroundStyle(.secondary).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(server.name)
                                Text(FirstRunPresentation.serverLabel(server.address)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if selected { Checkmark() }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .simultaneousGesture(
                        TapGesture(count: 2).onEnded {
                            model.selectedServer = server
                            confirm()
                        })
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            } header: {
                Text(FirstRunPresentation.onThisNetwork)
            } footer: {
                failure
            }
            Section {
                Button(FirstRunPresentation.enterAddressAction) { model.go(to: .enterAddress) }
            }
        }
    }

    private func address(placeholder: String, footer: String?) -> some View {
        Section {
            TextField("Server Address", text: $model.address, prompt: Text(placeholder))
                .focused($focused, equals: .address)
                .disabled(model.addressState == .checking)
                .onSubmit(confirm)
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                failure
                if let footer { Text(footer).foregroundStyle(.secondary) }
            }
        }
    }

    @ViewBuilder private var failure: some View {
        if let reason = model.refusal {
            VStack(alignment: .leading, spacing: 6) {
                Text(reason).foregroundStyle(.red)
                if model.needsLocalNetwork { LocalNetworkSettingsButton() }
                if model.offersDiagnostics { ShareDiagnosticsButton(make: diagnostics) }
            }
        }
    }

    // MARK: Sign In

    @ViewBuilder private var signIn: some View {
        if !model.publicUsers.isEmpty {
            Section {
                ForEach(model.publicUsers) { user in
                    let chosen = model.chosenUser?.id == user.id
                    Button {
                        model.username = user.name
                        focused = .password
                    } label: {
                        HStack {
                            ProfileFace(name: user.name, size: 24).accessibilityHidden(true)
                            Text(user.name)
                            Spacer()
                            if chosen { Checkmark() }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                }
            } header: {
                ServerLine(values: values)
            }
            .disabled(model.signingIn)
        }
        Section {
            TextField("Username", text: $model.username)
                .textContentType(.username)
                .focused($focused, equals: .username)
                .onSubmit { focused = .password }
            SecureField("Password", text: $model.password)
                .textContentType(.password)
                .focused($focused, equals: .password)
                .onSubmit(confirm)
        } header: {
            if model.publicUsers.isEmpty { ServerLine(values: values) }
        } footer: {
            failure
        }
        .disabled(model.signingIn)
        if model.quickConnectAvailable || model.sso != nil {
            Section {
                if model.quickConnectAvailable {
                    Button(FirstRunPresentation.quickConnectAction) { model.go(to: .quickConnect) }
                }
                if let sso = model.sso {
                    Button("Sign In with \(sso.label)") { run { await model.signInWithSSO() } }
                }
            }
            .disabled(model.signingIn)
        }
    }

    // MARK: Quick Connect

    @ViewBuilder private var quickConnect: some View {
        Section {
            VStack(spacing: 12) {
                // Scanned with a phone that's signed in; Sign In with SSO authorizes in this Mac's browser instead.
                if !model.viaSSO {
                    ZStack {
                        if let url = model.quickConnectURL, let qr = QuickConnectStep.qrCode(url.absoluteString) {
                            Image(decorative: qr, scale: 1).interpolation(.none).resizable()
                                .accessibilityLabel(FirstRunPresentation.qrCodeLabel)
                        } else {
                            // On white, where the dark window's own spinner is white too (`PendingIcon`).
                            ProgressView().controlSize(.small).environment(\.colorScheme, .light)
                        }
                    }
                    .frame(width: 140, height: 140)
                    .padding(10)
                    .background(.white, in: .rect(cornerRadius: 14, style: .continuous))
                }
                Text(model.quickConnectCode.map(FirstRunPresentation.groupedCode) ?? "000 000")
                    .font(.system(size: 28, weight: .semibold))
                    .monospacedDigit()
                    .textSelection(.enabled)
                    .redacted(reason: model.quickConnectCode == nil ? .placeholder : [])
                    .accessibilityLabel(
                        model.quickConnectCode.map(FirstRunPresentation.spokenCode) ?? "Waiting for Code")
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        } footer: {
            Text(model.viaSSO
                ? FirstRunPresentation.ssoLede
                : FirstRunPresentation.scanLede)
                .foregroundStyle(.secondary)
        }
        Section {
            Button(model.viaSSO ? FirstRunPresentation.authorizeAction : "Open in Browser") {
                if model.viaSSO { model.authorizeInBrowser() } else if let url = model.quickConnectURL { openURL(url) }
            }
            Button(copied ? FirstRunPresentation.copied : FirstRunPresentation.copyCodeAction) {
                guard let code = model.quickConnectCode else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(code, forType: .string)
                copied = true
            }
        }
        .disabled(model.quickConnectCode == nil)
        Section {
            if model.refusal != nil {
                failure
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(FirstRunPresentation.waitingForApproval).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: Signed In

    @ViewBuilder private var signedInRows: some View {
        let name = model.signedInName ?? ""
        Section {
            HStack(spacing: 12) {
                ProfileFace(name: name, size: 40, blinks: true).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(FirstRunPresentation.signedInAs(name))
                    if let server = model.serverInfo?.serverName { Text(server).foregroundStyle(.secondary) }
                }
            }
            .accessibilityElement(children: .combine)
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                // A server found on this network was saved with its home address only: say so, and offer the other.
                Text(
                    model.needsAwayAddress
                        ? FirstRunPresentation.homeOnly(model.serverLabel) : FirstRunPresentation.signedInLede([])
                )
                .foregroundStyle(.secondary)
                if let error = model.error { Text(error).foregroundStyle(.red) }
            }
        }
        Section {
            if model.needsAwayAddress {
                Button(FirstRunPresentation.awayAddressAction) { model.addAwayAddress() }
            }
            Button(FirstRunPresentation.addAnotherServerAction) { model.addAnotherServer() }
        }
    }
}

/// One step's content, above the buttons.
private struct StepContent: View {
    let model: FirstRunModel
    let accounts: AccountStore?
    let next: () -> Void
    let signInWithSSO: () -> Void

    var body: some View {
        let values = FirstRunPresentation(model: model, servers: [], idiom: .mac)
        switch model.step {
        case .welcome: WelcomeStep(values: values)
        case .chooseServer: ChooseServerStep(model: model, values: values, next: next)
        case .enterAddress: AddressStep(model: model, values: values)
        case .username: UsernameStep(model: model, values: values, signInWithSSO: signInWithSSO)
        case .password: PasswordStep(model: model, values: values, next: next)
        case .quickConnect: QuickConnectStep(model: model, values: values)
        case .signedIn: SignedInStep(model: model, values: values, accounts: accounts)
        case .awayAddress: AwayAddressStep(model: model, values: values)
        }
    }
}

/// A step's title: 34 pt bold, standing alone.
private struct StepTitle: View {
    let text: String
    var name = false

    var body: some View {
        Text(text)
            .font(.system(size: name ? FirstRunMetrics.nameTitle : FirstRunMetrics.title, weight: .bold))
            .multilineTextAlignment(.center)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The one line a title may have: what the screen doesn't already say.
private struct Lede: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 15))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The row chosen, as a Form list marks it.
private struct Checkmark: View {
    var body: some View { Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityHidden(true) }
}

// MARK: Welcome

private struct WelcomeStep: View {
    let values: FirstRunPresentation
    var body: some View {
        VStack(spacing: 0) {
            // The app's own icon, as macOS draws it: its shape is the corner treatment (HIG app icons: never
            // re-masked). The canvas keeps a 100 pt margin around an 824 pt icon, so 120 pt shows a 96 pt icon.
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .frame(width: 120, height: 120)
                .shadow(color: .black.opacity(0.35), radius: 12, y: 8)
                .accessibilityHidden(true)
            StepTitle(text: values.title).padding(.top, 24 * FirstRunMetrics.gap)
            VStack(alignment: .leading, spacing: 22) {
                ForEach(FirstRunPresentation.welcomeFeatures(values.idiom), id: \.symbol) { feature in
                    Feature(symbol: feature.symbol, title: feature.title, detail: feature.detail)
                }
            }
            .padding(.top, 40 * FirstRunMetrics.gap)
        }
    }
}

private struct Feature: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: 22))
                .foregroundStyle(Color.accentColor)
                .frame(width: 36)
                .padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail)
                    .font(.system(size: 13))
                    .lineSpacing(2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: Choose a Server

private struct ChooseServerStep: View {
    let model: FirstRunModel
    let values: FirstRunPresentation
    let next: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            StepTitle(text: values.title)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Text(FirstRunPresentation.onThisNetwork).font(.system(size: 13, weight: .bold))
                    if values.searching {
                        ProgressView().controlSize(.small).transition(.opacity)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 9)
                .accessibilityAddTraits(.isHeader)
                VStack(spacing: 2) {
                    // Nothing is promised before it's found: the heading's spinner says the search is on, the row's
                    // height is held so the first server fades in without moving anything, and a search that
                    // finds nothing says so.
                    if model.discovered.isEmpty {
                        Text(model.searching ? "" : "None found")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                            .transition(.opacity)
                    }
                    ForEach(model.discovered) { server in
                        Button {
                            model.selectedServer = server
                        } label: {
                            ServerRow(
                                name: server.name, address: FirstRunPresentation.serverLabel(server.address),
                                selected: model.selectedServer == server)
                        }
                        .buttonStyle(.plain)
                        .simultaneousGesture(
                            TapGesture(count: 2).onEnded {
                                model.selectedServer = server
                                next()
                            })
                        .accessibilityAddTraits(model.selectedServer == server ? .isSelected : [])
                        .transition(.opacity)
                    }
                }
                .animation(Motion.easeOut(0.2), value: model.discovered)
            }
            .padding(.top, 32 * FirstRunMetrics.gap)
            if case .failed(let reason) = model.addressState {
                FailureLine(text: reason, offersDiagnostics: model.offersDiagnostics)
                    .padding(.top, 12 * FirstRunMetrics.gap)
            }
            Button(FirstRunPresentation.enterAddressInsteadAction) { model.go(to: .enterAddress) }
                .buttonStyle(TextActionStyle())
                .padding(.top, 16 * FirstRunMetrics.gap)
        }
    }
}

private struct ServerRow: View {
    let name: String
    let address: String
    let selected: Bool

    var body: some View {
        Hover { hovering in
            HStack(spacing: 10) {
                Image(systemName: "server.rack")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background(Palette.fillStrong, in: .rect(cornerRadius: 7))
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.system(size: 13, weight: .medium))
                    Text(address).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 52)
            .background(
                // Selected in the grey every selection uses; the pointer, half of it.
                selected ? Palette.fillStrong : hovering ? Palette.fill : .clear, in: .rect(cornerRadius: 12)
            )
            .contentShape(.rect(cornerRadius: 12))
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: Enter an Address

private struct AddressStep: View {
    @Bindable var model: FirstRunModel
    let values: FirstRunPresentation
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            StepTitle(text: values.title)
            CapsuleField(
                placeholder: values.addressPlaceholder, name: "Server Address", text: $model.address, focus: $focused
            ) {
                if model.addressState == .checking {
                    ProgressView().controlSize(.small).padding(.trailing, 14).transition(.opacity)
                }
            }
            .padding(.top, 32 * FirstRunMetrics.gap)
            if case .failed(let reason) = model.addressState {
                FailureLine(text: reason, offersDiagnostics: model.offersDiagnostics)
                    .padding(.top, 12 * FirstRunMetrics.gap)
            }
            if model.needsHeaders {
                CustomHeadersFields(form: $model.headers, addresses: model.headerAddresses).padding(.top, 20 * FirstRunMetrics.gap)
            }
            Button("Choose a Server on This Network Instead") {
                if model.path.dropLast().last == .chooseServer { model.back() } else { model.go(to: .chooseServer) }
            }
            .buttonStyle(TextActionStyle())
            .padding(.top, 16 * FirstRunMetrics.gap)
        }
        .animation(Motion.easeOut(Motion.fade), value: model.addressState)
        .onAppear { focused = !values.asksElsewhere }
    }
}

// MARK: Sign In

private struct UsernameStep: View {
    @Bindable var model: FirstRunModel
    let values: FirstRunPresentation
    let signInWithSSO: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            StepTitle(text: values.title)
            ServerLine(values: values).padding(.top, 8 * FirstRunMetrics.gap)
            if !model.publicUsers.isEmpty {
                HStack(spacing: 20) {
                    ForEach(model.publicUsers.prefix(5)) { user in
                        Button {
                            model.choose(user)
                        } label: {
                            Hover { hovering in
                                VStack(spacing: 8) {
                                    // The face lightens a touch, as artwork does.
                                    ProfileFace(name: user.name, size: 64).brightness(hovering ? 0.06 : 0)
                                    Text(user.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                                }
                                .frame(width: 76)
                                .contentShape(.rect)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(user.name)
                    }
                }
                .padding(.top, 32 * FirstRunMetrics.gap)
            }
            CapsuleField("Username", text: $model.username, focus: $focused)
                .textContentType(.username)
                .padding(.top, (model.publicUsers.isEmpty ? 40 : 28) * FirstRunMetrics.gap)
            // The provider's sign-in, from the button below, fails on this page.
            if let error = model.error {
                FailureLine(text: error, offersDiagnostics: model.offersDiagnostics)
                    .padding(.top, 12 * FirstRunMetrics.gap)
            }
            if model.quickConnectAvailable {
                Button(FirstRunPresentation.quickConnectInsteadAction) { model.go(to: .quickConnect) }
                    .buttonStyle(TextActionStyle())
                    .padding(.top, 20 * FirstRunMetrics.gap)
            }
            if let title = values.providerAction {
                Button(title, action: signInWithSSO)
                    .buttonStyle(TextActionStyle())
                    .disabled(model.signingIn)
                    .padding(.top, 12 * FirstRunMetrics.gap)
            }
        }
        .onAppear { focused = true }
    }
}

private struct PasswordStep: View {
    @Bindable var model: FirstRunModel
    let values: FirstRunPresentation
    let next: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            ProfileFace(name: model.chosenUser?.name ?? model.username, size: FirstRunMetrics.face)
            StepTitle(text: values.title, name: true).padding(.top, 18 * FirstRunMetrics.gap)
            ServerLine(values: values).padding(.top, 4 * FirstRunMetrics.gap)
            HStack(spacing: 4) {
                Text(FirstRunPresentation.notYou).foregroundStyle(.secondary)
                Button(FirstRunPresentation.switchAccountAction) { model.switchAccount() }
                    .buttonStyle(TextActionStyle(color: .primary))
            }
            .font(.system(size: 13))
            .padding(.top, 12 * FirstRunMetrics.gap)
            CapsuleField(placeholder: "Password", text: $model.password, secure: true, focus: $focused) {
                SignInButton(signingIn: model.signingIn, action: next)
            }
            .textContentType(.password)
            .padding(.top, 28 * FirstRunMetrics.gap)
            if let error = model.error {
                FailureLine(text: error, offersDiagnostics: model.offersDiagnostics)
                    .padding(.top, 12 * FirstRunMetrics.gap)
            }
            if model.quickConnectAvailable {
                Button(FirstRunPresentation.quickConnectInsteadAction) { model.go(to: .quickConnect) }
                    .buttonStyle(TextActionStyle())
                    .padding(.top, 20 * FirstRunMetrics.gap)
            }
        }
        .onAppear { focused = true }
        .onChange(of: model.error) { if model.error != nil { focused = true } }
    }
}

/// Sign In inside the password field's right end: an accent circle 6 pt in from the field's edge all round (36 pt in
/// the window, 28 in the sheet), with an arrow, a spinner while it works.
private struct SignInButton: View {
    let signingIn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Hover { hovering in
            ZStack {
                if signingIn {
                    ProgressView().controlSize(.small).tint(.white).transition(.opacity)
                } else {
                    Image(systemName: "arrow.right").font(.system(size: 14, weight: .semibold)).transition(.opacity)
                }
            }
            .foregroundStyle(.white)
            .frame(width: FirstRunMetrics.field - 12, height: FirstRunMetrics.field - 12)
            .background(Color.accentColor.filled(hovering: hovering, pressed: false), in: .circle)
            .contentShape(.circle)
            }
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.defaultAction)
        .disabled(signingIn)
        .help("Sign In")
        .accessibilityLabel("Sign In")
        .animation(Motion.easeOut(Motion.fade), value: signingIn)
    }
}

// MARK: Quick Connect

private struct QuickConnectStep: View {
    let model: FirstRunModel
    let values: FirstRunPresentation
    @State private var copied = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 0) {
            StepTitle(text: values.title)
            Lede(text: values.lede ?? "").padding(.top, 8 * FirstRunMetrics.gap)
            if !model.viaSSO { qr }
            code
        }
        .animation(Motion.easeOut(Motion.fade), value: model.quickConnectCode)
        .animation(Motion.easeOut(Motion.fade), value: copied)
        .task { await model.startQuickConnect() }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }

    private var qr: some View {
        ZStack {
            if let url = model.quickConnectURL, let qr = Self.qrCode(url.absoluteString) {
                Image(decorative: qr, scale: 1)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 168, height: 168)
                    .transition(.opacity)
                    .accessibilityLabel(FirstRunPresentation.qrCodeLabel)
            } else {
                // On white, where the dark window's own spinner is white too (`PendingIcon`).
                ProgressView().controlSize(.small).environment(\.colorScheme, .light).transition(.opacity)
            }
        }
        .frame(width: 168, height: 168)
        .padding(14)
        .background(.white, in: .rect(cornerRadius: 18, style: .continuous))
        .padding(.top, 32 * FirstRunMetrics.gap)
    }

    @ViewBuilder private var code: some View {
        Text(values.code.map(FirstRunPresentation.groupedCode) ?? "000 000")
            .font(.system(size: 34, weight: .semibold))
            .monospacedDigit()
            .tracking(34 * 0.08)
            .textSelection(.enabled)
            .redacted(reason: model.quickConnectCode == nil ? .placeholder : [])
            .padding(.top, (model.viaSSO ? 32 : 20) * FirstRunMetrics.gap)
        HStack(spacing: 24) {
            Button(model.viaSSO ? FirstRunPresentation.authorizeAction : "Open in Browser") {
                if model.viaSSO { model.authorizeInBrowser() } else if let url = model.quickConnectURL { openURL(url) }
            }
            Button(copied ? FirstRunPresentation.copied : FirstRunPresentation.copyCodeAction) {
                guard let code = model.quickConnectCode else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(code, forType: .string)
                copied = true
            }
            .contentTransition(.opacity)
        }
        .buttonStyle(TextActionStyle())
        .disabled(model.quickConnectCode == nil)
        .padding(.top, 12 * FirstRunMetrics.gap)
        if let error = model.error {
            FailureLine(text: error, offersDiagnostics: model.offersDiagnostics).padding(.top, 24 * FirstRunMetrics.gap)
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Waiting for approval")
            }
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .padding(.top, 24 * FirstRunMetrics.gap)
        }
    }

    static func qrCode(_ text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }
}

// MARK: Signed In

private struct SignedInStep: View {
    let model: FirstRunModel
    let values: FirstRunPresentation
    let accounts: AccountStore?
    @State private var servers: [FirstRunServer] = []

    private var presentation: FirstRunPresentation {
        var shown = values
        shown.servers = servers
        return shown
    }

    var body: some View {
        let shown = presentation
        VStack(spacing: 0) {
            ProfileFace(name: model.signedInName ?? "", size: FirstRunMetrics.face, blinks: true)
            StepTitle(text: shown.title).padding(.top, 20 * FirstRunMetrics.gap)
            // A server found on this network was saved with its home address only: say so, and offer the other.
            Lede(text: shown.lede ?? "")
                .frame(maxWidth: FirstRunMetrics.column)
                .padding(.top, 8 * FirstRunMetrics.gap)
            // The Keychain refused the sign-in: it lasts until the app quits, and the step says so.
            if let error = model.error {
                FailureLine(text: error).padding(.top, 12 * FirstRunMetrics.gap)
            }
            VStack(spacing: 10) {
                if model.needsAwayAddress {
                    Button(FirstRunPresentation.awayAddressAction) { model.addAwayAddress() }
                        .buttonStyle(TextActionStyle())
                }
                Button(FirstRunPresentation.addAnotherServerAction) { model.addAnotherServer() }
                    .buttonStyle(TextActionStyle())
            }
            .padding(.top, 20 * FirstRunMetrics.gap)
        }
        .task {
            guard let accounts else { return }
            var seen: Set<String> = []
            var signedIn: [FirstRunServer] = []
            for account in await accounts.accounts() where !seen.contains(account.serverID) {
                guard await accounts.token(for: account) != nil else { continue }
                seen.insert(account.serverID)
                signedIn.append(FirstRunServer(id: account.serverID, name: account.serverName, url: account.baseURL))
            }
            servers = signedIn
        }
    }
}

/// The same server's address outside this network, so it answers anywhere.
private struct AwayAddressStep: View {
    @Bindable var model: FirstRunModel
    let values: FirstRunPresentation
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            StepTitle(text: values.title)
            Lede(text: values.lede ?? "")
                .frame(maxWidth: FirstRunMetrics.column)
                .padding(.top, 8 * FirstRunMetrics.gap)
            CapsuleField(
                placeholder: values.addressPlaceholder, name: "Server Address", text: $model.address, focus: $focused
            ) {
                if model.addressState == .checking {
                    ProgressView().controlSize(.small).padding(.trailing, 14).transition(.opacity)
                }
            }
            .padding(.top, 32 * FirstRunMetrics.gap)
            if case .failed(let reason) = model.addressState {
                FailureLine(text: reason, offersDiagnostics: model.offersDiagnostics)
                    .padding(.top, 12 * FirstRunMetrics.gap)
            }
            if model.needsHeaders {
                CustomHeadersFields(form: $model.headers, addresses: model.headerAddresses).padding(.top, 20 * FirstRunMetrics.gap)
            }
        }
        .animation(Motion.easeOut(Motion.fade), value: model.addressState)
        .onAppear { focused = true }
    }
}

/// The server's address under a sign-in title; an open lock beside it when the connection is plain http, so nobody
/// types a password into it unaware.
private struct ServerLine: View {
    let values: FirstRunPresentation

    var body: some View {
        let plain = values.plainConnection
        HStack(spacing: 5) {
            if plain != nil {
                Image(systemName: "lock.open.fill").font(.system(size: 11)).accessibilityLabel("Not encrypted")
            }
            Text(values.lede ?? "")
        }
        .font(.system(size: 15))
        .foregroundStyle(.secondary)
        .help(plain ?? "")
    }
}
