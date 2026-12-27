#if os(iOS)
import CoreImage.CIFilterBuiltins
import KinofinModels
import SwiftUI
import UIKit

enum FirstRunAction {
    case next, submitCredentials, back, quickConnect, sso, switchAccount, addServer, addAwayAddress, authorize, copyCode
    case enterAddress, server(String)
    case address(String), username(String), password(String), chooseUser(String), headers(HeaderForm)
}

/// The form owns focus and drawing; its caller owns the flow and all requests. Each step the flow takes is pushed on
/// the stack, so the system's Back (and its swipe) goes back a step.
struct FirstRunScreen: View {
    let values: FirstRunPresentation
    /// The steps that led here, the last showing; the first is the stack's root.
    var steps: [FirstRunModel.Step]? = nil
    let action: (FirstRunAction) -> Void
    var cancel: (() -> Void)? = nil
    /// Quick Connect's link, drawn as a QR code at regular width.
    var quickConnectURL: URL? = nil
    @FocusState private var focused: FirstRunField?

    private var path: [FirstRunModel.Step] { steps ?? [values.step] }

    var body: some View {
        NavigationStack(path: Binding(get: { Array(path.dropFirst()) }, set: { shown in
            // Back, or a long press on it: one step back for each step left.
            for _ in 0..<max(0, path.count - 1 - shown.count) { action(.back) }
        })) {
            page(path[0])
                .navigationDestination(for: FirstRunModel.Step.self) { page($0) }
        }
        // Starting over is a new stack rather than a pop back to the old one.
        .id(path[0])
        // Signed In has already saved the account: Done is the way out, not a swipe that reads as Cancel.
        .interactiveDismissDisabled(values.step == .signedIn)
        .preferredColorScheme(.dark)
        .modifier(FirstRunFeedback(step: values.step, error: values.error, quiet: values.searchRefused))
        // A refusal empties the password or asks for another address: the cursor goes back to the field.
        .onChange(of: values.error) { _, error in
            guard error != nil, !values.asksElsewhere else { return }
            // A turn later, once the field is empty: focused before that, it put the refused password back.
            Task { focused = .first(on: values.step, values) }
        }
    }

    /// A step under the one showing keeps its own words, without the showing step's error. Its button stays as it was
    /// pressed: with the next step's empty field, it turned grey on its way out.
    private func page(_ step: FirstRunModel.Step) -> some View {
        var shown = values
        if step != values.step {
            (shown.step, shown.error, shown.checking, shown.signingIn, shown.canContinue) = (step, nil, false, false, true)
            shown.headers = nil
        }
        return FirstRunStepPage(values: shown, action: action, focused: $focused, quickConnectURL: quickConnectURL)
            // From the page itself: a cursor asked for from outside never came to a page still being pushed.
            .background { PageSettled { if $0, step == values.step, !values.asksElsewhere { focused = .first(on: step, values) } } }
            .navigationBarBackButtonHidden(step == values.step && !values.canGoBack)
            .toolbar {
                if let cancel, step != .signedIn { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) } }
            }
    }
}

enum FirstRunField: Hashable {
    case address, username, password

    /// The field a page opens in: the one it asks for.
    static func first(on step: FirstRunModel.Step, _ values: FirstRunPresentation) -> FirstRunField? {
        switch step {
        case .enterAddress, .awayAddress: .address
        case .password: .password
        // With faces to pick from, the keyboard would cover them.
        case .username where values.users.isEmpty: .username
        default: nil
        }
    }
}

extension View {
    /// A Form row that is a text field: all of it takes the tap, not only the line of text. The room above and below
    /// belongs to the content here, as a row's own insets take no touch.
    func fieldRow(focus: @escaping () -> Void) -> some View {
        padding(.vertical, 11).frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(.rect).onTapGesture(perform: focus)
            .listRowInsets(.vertical, 0)
    }
}

@MainActor struct FirstRunFields {
    let values: FirstRunPresentation
    let action: (FirstRunAction) -> Void
    let focused: FocusState<FirstRunField?>.Binding
    /// First run writes a field's name beside it; the Add Server sheet has it as the prompt.
    var showsNames = false

    var address: some View {
        TextField("Server Address", text: Binding(get: { values.address }, set: { action(.address($0)) }),
            prompt: Text(values.addressPlaceholder))
            .keyboardType(.URL).textContentType(.URL)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .modifier(FirstRunFieldRow(name: "Server Address", field: .address, focused: focused, showsName: showsNames))
    }

    var username: some View {
        TextField("Username", text: Binding(get: { values.username }, set: { action(.username($0)) }),
            prompt: showsNames ? Text(verbatim: "") : nil)
            .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
            .modifier(FirstRunFieldRow(name: "Username", field: .username, focused: focused, showsName: showsNames))
    }

    var password: some View {
        SecureField("Password", text: Binding(get: { values.password }, set: { action(.password($0)) }),
            prompt: showsNames ? Text(verbatim: "") : nil)
            .textContentType(.password)
            .modifier(FirstRunFieldRow(name: "Password", field: .password, focused: focused, showsName: showsNames))
    }
}

private struct FirstRunFieldRow: ViewModifier {
    let name: String
    let field: FirstRunField
    let focused: FocusState<FirstRunField?>.Binding
    let showsName: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        // Not LabeledContent: it puts the field under its name as soon as a long address no longer fits, so the row
        // grew while typing. Only the accessibility sizes stack.
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
        layout {
            if showsName { Text(name).fixedSize().accessibilityHidden(true) }
            content.foregroundStyle(Color.primary).accessibilityLabel(name).focused(focused, equals: field)
        }
        .fieldRow { focused.wrappedValue = field }
    }
}

struct FirstRunQRCode: View {
    let url: URL?

    var body: some View {
        if UIDevice.current.userInterfaceIdiom == .pad, let url, let qr = Self.qrCode(url.absoluteString) {
            Image(decorative: qr, scale: 1).interpolation(.none).resizable()
                .frame(width: 168, height: 168)
                .padding(14)
                .background(.white, in: .rect(cornerRadius: 18, style: .continuous))
                .accessibilityElement().accessibilityLabel(FirstRunPresentation.qrCodeLabel)
                .transition(.opacity)
        }
    }

    /// The Mac's QR (`QuickConnectStep.qrCode`): CoreImage's generator, medium correction, one pixel a module.
    private static func qrCode(_ text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }
}

private struct FirstRunStepPage: View {
    let values: FirstRunPresentation
    let action: (FirstRunAction) -> Void
    var focused: FocusState<FirstRunField?>.Binding
    var quickConnectURL: URL? = nil
    @ScaledMetric(relativeTo: .largeTitle) private var codeSize: CGFloat = 48
    @ScaledMetric(relativeTo: .subheadline) private var personWidth: CGFloat = 72
    /// Copy Code's taps: each says "Copied" for a moment, with a tap of the Taptic Engine.
    @State private var copies = 0
    @State private var showsCopied = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL

    private static let appIcon: UIImage? = {
        let key = UIDevice.current.userInterfaceIdiom == .pad ? "CFBundleIcons~ipad" : "CFBundleIcons"
        let bundle = Bundle.main
        let icons = (bundle.object(forInfoDictionaryKey: key) ?? bundle.object(forInfoDictionaryKey: "CFBundleIcons"))
            as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        let files = primary?["CFBundleIconFiles"] as? [String] ?? []
        return files.reversed().lazy.compactMap { UIImage(named: $0, in: bundle, compatibleWith: nil) }.first
    }()

    /// On the iPad the words and their button stand together; on the iPhone the button is under the thumb.
    private var pad: Bool { values.idiom == .pad }

    var body: some View {
        Group {
            if usesGroupedForm {
                groupedForm
            } else {
                ScrollView {
                    VStack(spacing: 24) {
                        heading
                        stepContent
                        if pad, values.step != .quickConnect { mainAction }
                    }
                    .frame(maxWidth: pad ? 528 : 520)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 24)
                    // Where a form's own heading starts.
                    .padding(.top, 10)
                    .padding(.bottom, 24)
                }
            }
        }
        .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: values.error)
        .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: values.found)
        .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: quickConnectURL)
        .scrollBounceBehavior(.basedOnSize)
        // Keep shorter pages top-aligned when their scroll content fits.
        .defaultScrollAnchor(.top, for: .alignment)
        .contentMargins(.top, pad ? 64 : nil, for: .scrollContent)
        // A bar, so what scrolls under the button fades out.
        .safeAreaBar(edge: .bottom, spacing: 0) {
            if !pad, values.step != .quickConnect {
                // The row margin on every page, so the button stays in its place from one to the next.
                mainAction.padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 16)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        // Also on the pages with nothing in the bar, so every page starts at the same height.
        .toolbarVisibility(.visible, for: .navigationBar)
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
    }

    private var heading: some View {
        VStack(spacing: 24) {
            if values.step == .welcome, let icon = Self.appIcon {
                Image(uiImage: icon).resizable().scaledToFit()
                    .frame(width: 72, height: 72)
                    .clipShape(.rect(cornerRadius: 16, style: .continuous))
                    .accessibilityHidden(true)
            }
            if values.step == .password || values.step == .signedIn {
                TouchProfileFace(person: values.person, size: values.step == .signedIn ? 92 : 76,
                    owner: values.owner, pulses: values.step == .signedIn)
            }
            VStack(spacing: 10) {
                Text(values.title).font(.largeTitle.bold()).multilineTextAlignment(.center)
                    .foregroundStyle(Color.primary).accessibilityAddTraits(.isHeader)
                if let lede = values.lede {
                    // The label colour, not `.secondary`: a form section's header dims that a second time.
                    introduction(lede).font(.body).foregroundStyle(Color(.secondaryLabel)).multilineTextAlignment(.center)
                }
                // With the address, as the Mac's open lock is: under the field, the button's bar covered half of it.
                if values.step == .password, let plain = values.plainConnection {
                    Text(plain).font(.footnote).foregroundStyle(Color(.secondaryLabel)).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var usesGroupedForm: Bool {
        switch values.step {
        case .enterAddress, .awayAddress, .chooseServer, .username, .password: true
        case .signedIn: !values.servers.isEmpty
        default: false
        }
    }

    private var groupedForm: some View {
        let fields = FirstRunFields(values: values, action: action, focused: focused, showsNames: true)
        return ScrollViewReader { scroll in Form {
            Section {
                switch values.step {
                case .signedIn: serverRows
                case .chooseServer: FoundServers(values: values) { action(.server($0)) }
                case .username: fields.username.submitLabel(.continue).id(Self.field)
                case .password: fields.password.submitLabel(.go).id(Self.field)
                default: fields.address.submitLabel(.continue).id(Self.field)
                }
            } header: {
                VStack(spacing: 24) {
                    heading
                    if values.step == .username, !values.users.isEmpty { people }
                    if values.step == .password { switchAccount }
                    if values.step == .chooseServer {
                        FoundServersHeader(searching: values.searching).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .textCase(nil)
            }
            // A row, not the field's footer, which can't be scrolled to.
            if let error = values.error {
                Section {
                    Label(error, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true).transition(.opacity)
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 10, trailing: 16)).listRowBackground(Color.clear)
                        .id(Self.failure)
                }
                if values.offersDiagnostics { rows { ShareDiagnosticsLink(wide: true).id(Self.diagnostics) } }
            }
            if let headers = values.headers {
                CustomHeadersSection(form: Binding(get: { headers }, set: { action(.headers($0)) }), addresses: values.headerAddresses)
            }
            if values.needsLocalNetwork {
                rows { settingsLink }
            }
            if pad { rows { mainAction.id(Self.button) } }
            // Their own rows, not the footer: a footer dims its content and insets it further than the fields.
            if values.step == .username, values.quickConnectAvailable || values.providerAction != nil {
                rows { signInOptions }
            }
            if values.step == .signedIn { rows { signedInOptions } }
        }
        // The keyboard comes up under the field and the button's bar on top of it: what the page has to say next, the
        // error or the field, is scrolled clear of both.
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentInsets.bottom } action: { old, new in
            guard new > old, focused.wrappedValue != nil else { return }
            let next = values.error == nil ? Self.field : values.offersDiagnostics ? Self.diagnostics : Self.failure
            withAnimation(reduceMotion ? nil : TouchMotion.easeOut(0.2)) {
                scroll.scrollTo(pad ? Self.button : next, anchor: .bottom)
            }
        }
        .listSectionSpacing(.compact)
        .frame(maxWidth: 568)
        .frame(maxWidth: .infinity)
        .onSubmit { action(.next) } }
    }

    private static let field = "field", failure = "failure", diagnostics = "diagnostics", button = "button"

    /// Buttons in a form, without a row's own look. Each is a section to itself: the row's rounded corners cut into the
    /// ends of a button that shared it with another.
    private func rows(@ViewBuilder _ content: () -> some View) -> some View {
        ForEach(subviews: content()) { button in
            Section {
                button.font(.body).controlSize(.large).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            }
        }
    }

    @ViewBuilder private func introduction(_ lede: String) -> some View {
        if let url = values.serverURL, values.step == .username || values.step == .password || (values.step == .signedIn && values.needsAwayAddress) {
            let suffix = String(lede.dropFirst(values.serverLabel.count))
            Text(lede).fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(url.absoluteString + suffix)
                .holdHaptic().contextMenu { CopyAddressMenu(addresses: [url]) }
        } else {
            Text(lede)
        }
    }

    @ViewBuilder private var stepContent: some View {
        switch values.step {
        case .welcome: welcomeStep
        case .quickConnect: quickConnectStep
        case .signedIn:
            errorLine
            VStack(spacing: 12) { signedInOptions }.controlSize(.large).multilineTextAlignment(.center)
        default: EmptyView()
        }
    }

    private var welcomeStep: some View {
        VStack(alignment: .leading, spacing: 24) {
            // A saved sign-in that couldn't be read: why the app starts here again.
            errorLine
            ForEach(FirstRunPresentation.welcomeFeatures(values.idiom), id: \.symbol) { feature in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: feature.symbol).font(.title2).foregroundStyle(Color.accentColor).frame(minWidth: 34)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(feature.title).font(.headline)
                        Text(feature.detail).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var people: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(values.users) { user in
                    // The whole face and name is the button.
                    Button { action(.chooseUser(user.id)) } label: {
                        VStack(spacing: 8) {
                            TouchProfileFace(person: user, size: 56, owner: values.owner)
                            Text(user.name).font(.subheadline).foregroundStyle(.primary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(width: personWidth, alignment: .top)
                    }
                    .buttonStyle(.plain).hoverEffect(.lift).accessibilityLabel(user.name)
                }
            }
            .padding(.vertical, 2)
        }
        .scrollIndicators(.hidden)
        // On to the screen's edge, where the next face shows cut: the row ended inside the margin with whole faces, and
        // nothing said there were more.
        .scrollClipDisabled()
        .defaultScrollAnchor(.center, for: .alignment)
    }

    private var switchAccount: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
        return layout {
            Text(FirstRunPresentation.notYou).foregroundStyle(Color(.secondaryLabel))
            Button { action(.switchAccount) } label: { Text(FirstRunPresentation.switchAccountAction).frame(minHeight: 44).contentShape(.rect) }
                .buttonStyle(.borderless)
        }
        .font(.subheadline)
        .multilineTextAlignment(.center)
    }

    private var quickConnectStep: some View {
        VStack(spacing: 24) {
            // An iPad's screen can be scanned by the phone that's signed in, as the Mac's is; a phone can't scan its own.
            // A narrow iPad window stacks the QR over the code rather than losing it.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 32) {
                    FirstRunQRCode(url: quickConnectURL)
                    code
                }
                VStack(spacing: 24) {
                    FirstRunQRCode(url: quickConnectURL)
                    code
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    quickConnectButton(FirstRunPresentation.authorizeAction, action: .authorize, compact: true)
                    quickConnectButton(FirstRunPresentation.copyCodeAction, action: .copyCode, compact: true)
                }
                .fixedSize(horizontal: true, vertical: false)
                VStack(spacing: 12) {
                    quickConnectButton(FirstRunPresentation.authorizeAction, action: .authorize)
                    quickConnectButton(FirstRunPresentation.copyCodeAction, action: .copyCode)
                }
            }
            .controlSize(.large).disabled(values.code == nil)
            .touchHaptic(.success, trigger: copies)
            .task(id: copies) {
                guard copies > 0 else { return }
                showsCopied = true
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { showsCopied = false }
            }
            if values.error == nil {
                HStack(spacing: 8) {
                    LoadingIndicator(small: true)
                    Text(FirstRunPresentation.waitingForApproval)
                }
                .font(.footnote).foregroundStyle(.secondary)
            }
            errorLine
        }
    }

    private var serverRows: some View {
        // Named even when it's the only one: the lede can't, as it speaks of adding another.
        ForEach(values.servers) { server in
            ConnectionLabel(name: server.name, address: server.address, fullAddress: server.url, lineLimit: nil)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .holdHaptic().contextMenu { CopyAddressMenu(addresses: [server.url]) }
        }
    }

    private var code: some View {
        Text(values.code.map(FirstRunPresentation.groupedCode) ?? "••• •••")
            .font(.system(size: codeSize, weight: .bold)).monospacedDigit()
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(values.code.map(FirstRunPresentation.spokenCode) ?? "Waiting for code")
    }

    /// Authorizing is the screen's one main action; copying the code sits beside it.
    @ViewBuilder private func quickConnectButton(_ title: String, action choice: FirstRunAction, compact: Bool = false) -> some View {
        let copy = if case .copyCode = choice { true } else { false }
        let button = Button {
            action(choice)
            if copy { copies += 1 }
        } label: {
            // Measure the full label before deciding whether the buttons sit side by side.
            Text(copy && showsCopied ? FirstRunPresentation.copied : title)
                .fixedSize(horizontal: compact, vertical: true)
                .frame(maxWidth: compact ? nil : .infinity)
        }
        if case .authorize = choice { button.primaryButton() } else { button.secondaryButton() }
    }

    @ViewBuilder private var errorLine: some View {
        if let error = values.error {
            Label(error, systemImage: "exclamationmark.circle").font(.subheadline).foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .transition(.opacity)
            if values.offersDiagnostics { ShareDiagnosticsLink(wide: true).controlSize(.large) }
        }
    }

    /// The page's own request is running. Sign In with SSO has its spinner in its own button.
    private var busy: Bool { values.checking || (values.signingIn && !values.signingInWithSSO) }

    /// A server found is a button itself, so that page's own is the way round the list.
    @ViewBuilder private var mainAction: some View {
        if values.step == .chooseServer {
            Button { action(.enterAddress) } label: {
                Text(FirstRunPresentation.enterAddressInsteadAction).frame(maxWidth: .infinity)
            }
            .secondaryButton().controlSize(.large)
        } else {
            primaryAction
        }
    }

    private var primaryAction: some View {
        Button {
            // The keyboard goes first: a page taken away under it left its room behind on the iPad.
            focused.wrappedValue = nil
            action(.next)
        } label: {
            Text(continueTitle)
                .foregroundStyle(values.canContinue || busy ? Color(.systemBackground) : Color(.tertiaryLabel))
                .fixedSize(horizontal: false, vertical: true)
                .waits(busy, tint: Color(.systemBackground))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent).tint(Color.accentColor).controlSize(.large).fontWeight(.semibold)
        // Busy buttons retain their spinner and the flow guards against a repeat request.
        .disabled(!values.canContinue && !busy)
        .accessibilityLabel(values.checking ? "Checking server" : busy ? "Signing in" : continueTitle)
    }

    @ViewBuilder private var signedInOptions: some View {
        if values.needsAwayAddress {
            Button { action(.addAwayAddress) } label: {
                Text(FirstRunPresentation.awayAddressAction).frame(maxWidth: .infinity)
            }
            .secondaryButton()
            Button { action(.addServer) } label: {
                Text(FirstRunPresentation.addAnotherServerAction).frame(maxWidth: .infinity, minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
        } else {
            Button { action(.addServer) } label: {
                Text(FirstRunPresentation.addAnotherServerAction).frame(maxWidth: .infinity)
            }
            .secondaryButton()
        }
    }

    /// Kinofin's page in Settings, where the local network is allowed.
    private var settingsLink: some View {
        Button { openURL(URL(string: UIApplication.openSettingsURLString)!) } label: {
            Text("Open Settings").frame(maxWidth: .infinity)
        }
        .secondaryButton()
    }

    @ViewBuilder private var signInOptions: some View {
        if values.quickConnectAvailable {
            Button { action(.quickConnect) } label: {
                Text(FirstRunPresentation.quickConnectInsteadAction).frame(maxWidth: .infinity)
            }
            .secondaryButton()
        }
        if let providerAction = values.providerAction {
            Button { action(.sso) } label: {
                VStack(spacing: 2) {
                    Text(providerAction)
                    Text("Experimental").font(.footnote).foregroundStyle(.secondary)
                }
                .waits(values.signingInWithSSO)
                .frame(maxWidth: .infinity)
            }
            .secondaryButton().allowsHitTesting(!values.signingIn)
        }
    }

    /// The flow's last button says it's finished.
    private var continueTitle: String {
        switch values.step {
        case .signedIn: "Done"
        case .password: "Sign In"
        default: "Continue"
        }
    }
}

private struct FirstRunFeedback: ViewModifier {
    let step: FirstRunModel.Step
    let error: String?
    let quiet: Bool

    func body(content: Content) -> some View {
        content
            .touchHaptic(.success, trigger: step) { (old: FirstRunModel.Step, new: FirstRunModel.Step) -> Bool in
                old != .signedIn && old != .awayAddress && new == .signedIn
            }
            .touchHaptic(.error, trigger: error) { (_: String?, new: String?) -> Bool in new != nil && !quiet }
            .onChange(of: error, initial: true) { (_: String?, error: String?) -> Void in
                if let error { UIAccessibility.post(notification: .announcement, argument: error) }
            }
    }
}
#endif
