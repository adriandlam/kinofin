import AuthenticationServices
import KinofinKit
import KinofinModels
import SwiftUI

/// Integrations: services beside Jellyfin. Requests: Seerr's address and a sign-in or API key (kept in the Keychain).
/// Not set up, the row offers to connect, and Requests stays out of the sidebar. Tracking: Trakt.
struct IntegrationsPane: View {
    let app: AppModel
    @State private var editing = false
    @State private var status: ConnectionState?
    @State private var withKey = false

    var body: some View {
        let address = app.seerr.seerrAddress
        Form {
            Section("Requests") {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Seerr")
                        if let address {
                            Text(SettingsServerPresentation.address(address)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if address != nil {
                        if let status {
                            Text(status.title).foregroundStyle(status.tone == .good ? Color.secondary : status.color)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                    Button(address == nil ? "Connect to Seerr…" : "Details…") {
                        Task {
                            withKey = await app.seerr.usesAPIKey()
                            editing = true
                        }
                    }
                }
            }
            if let trakt = app.library?.trakt { TraktSection(trakt: trakt) }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .sheet(isPresented: $editing) { SeerrSheet(app: app, withKey: withKey) }
        .task(id: editing) {
            guard !editing else { return }
            status = nil
            let checked = await app.seerr.checkSeerr()
            if !Task.isCancelled { status = checked.status }
        }
    }
}

/// Seerr's address and how Kinofin signs in: the Jellyfin account Seerr knows (the usual way), an account made in
/// Seerr, or an API key. Only the session a sign-in starts is kept, never the password. Connect saves once Seerr takes
/// it; Disconnect forgets both.
struct SeerrSheet: View {
    let app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var address: String
    @State private var method: SeerrModel.Method
    @State private var username: String
    @State private var email = ""
    @State private var password = ""
    @State private var key = ""
    @State private var error: String?
    @State private var checking = false
    /// The sign-in under way: closing the sheet stops it, or it would replace the account after Cancel.
    @State private var saving: Task<Void, Never>?
    @State private var confirmingDisconnect = false
    private let saved: Bool

    /// `withKey`: set up with a key before, so the sheet opens on the key. Known before it opens: the sheet used to
    /// open on an account's fields and change to the key's a moment into sliding down.
    init(app: AppModel, withKey: Bool = false) {
        self.app = app
        saved = app.seerr.seerrAddress != nil
        _address = State(initialValue: app.seerr.seerrAddress?.absoluteString ?? "")
        _method = State(initialValue: withKey ? .key : .jellyfin)
        // Seerr signs in through Jellyfin, so the name Kinofin signed in with is the likely one.
        _username = State(initialValue: app.library?.accounts.first?.userName ?? "")
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Address", text: $address, prompt: Text("seerr.example.com"))
                    Picker("Sign in with", selection: $method) {
                        ForEach(SeerrModel.Method.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    switch method {
                    case .jellyfin:
                        TextField("Username", text: $username)
                        SecureField("Password", text: $password)
                    case .seerr:
                        TextField("Email", text: $email)
                        SecureField("Password", text: $password)
                    case .key:
                        SecureField("API key", text: $key, prompt: Text(saved ? "Saved" : ""))
                    }
                } footer: {
                    if let error {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(error).foregroundStyle(Palette.red)
                            if error == FirstRunModel.localNetworkRefused { LocalNetworkSettingsButton() }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            // As first run's: a field can take Return before the default button sees it.
            .onSubmit { if canConnect, returnConnects { connect() } }
            HStack {
                if saved {
                    Button("Disconnect", role: .destructive) { confirmingDisconnect = true }
                        .disabled(checking)
                        .confirms($confirmingDisconnect, words: .disconnectSeerr) {
                            Task {
                                await app.seerr.disconnectSeerr()
                                dismiss()
                            }
                        }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                if checking { ProgressView().controlSize(.small) }
                Button(method == .key ? "Connect" : "Sign In") { connect() }
                    .keyboardShortcut(returnConnects ? .defaultAction : nil)
                    .disabled(!canConnect)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: method) { error = nil }
        .onDisappear { saving?.cancel() }
        .announces(error)
    }

    private var canConnect: Bool { !checking && !address.isEmpty && ready }
    /// Only a click sends an empty password: Return after the address came back as a wrong one.
    private var returnConnects: Bool { method != .jellyfin || !password.isEmpty }

    /// Filled in, or nothing typed over what's saved (to change only the address).
    private var ready: Bool {
        switch method {
        // A Jellyfin account may have no password.
        case .jellyfin: !username.isEmpty
        case .seerr: !email.isEmpty && !password.isEmpty
        case .key: !key.isEmpty || saved
        }
    }

    private func connect() {
        checking = true
        error = nil
        saving = Task {
            defer { checking = false }
            if let problem = await app.seerr.connectSeerr(address: address, method: method,
                name: method == .jellyfin ? username : email, password: password, key: key) {
                error = problem
                return
            }
            password = ""
            dismiss()
        }
    }
}

/// Trakt signs in through the system's browser sheet.
struct TraktSection: View {
    let trakt: TraktModel
    @Environment(\.webAuthenticationSession) private var session
    @State private var working = false
    @State private var problem: String?
    @State private var confirmingSignOut = false

    var body: some View {
        let words = DestructiveWords.signOutOfTrakt
        Section {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Trakt")
                    if let name = trakt.token?.username { Text(name).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if working { ProgressView().controlSize(.small) }
                if trakt.signedIn {
                    Button(words.button) { confirmingSignOut = true }
                        .confirms($confirmingSignOut, words: words) { Task { await trakt.signOut() } }
                } else {
                    Button("Sign In…") { signIn() }.disabled(trakt.app == nil || working)
                }
            }
        } header: {
            Text("Tracking")
        } footer: {
            if let problem {
                Text(problem).foregroundStyle(Palette.red)
            } else if trakt.app == nil {
                Text("This build has no Trakt app: see Trakt in CONTRIBUTING.md.").foregroundStyle(.secondary)
            } else {
                Text(TraktRules.footer(signedIn: trakt.signedIn)).foregroundStyle(.secondary)
            }
        }
        .task {
            await trakt.load()
            await trakt.refreshPluginChecks()
        }
        .announces(problem)
    }

    private func signIn() {
        working = true
        problem = nil
        Task {
            defer { working = false }
            let said = await trakt.signIn { url, scheme in
                // The browser can still be signed in there as somebody else who uses Kinofin here, or who did.
                try await session.authenticate(
                    using: url, callbackURLScheme: scheme, preferredBrowserSession: .ephemeral)
            }
            problem = said?.isEmpty == false ? said : nil
        }
    }
}
