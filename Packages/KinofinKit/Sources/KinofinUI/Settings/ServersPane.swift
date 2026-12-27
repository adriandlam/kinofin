import KinofinKit
import KinofinModels
import SwiftUI

/// Servers: each with how it is (a dot and a word, as System Settings' Network rows), who is signed in, its address
/// and Details… (Sign Out is there, as in Internet Accounts); Add User… and Add Server… under them. Then, with a second
/// server, which copy plays.
struct ServersPane: View {
    let app: AppModel
    @AppStorage(Preferences.Key.copyRule.rawValue) private var previousCopyRule: String?
    @AppStorage(Preferences.Key.playFrom.rawValue) private var playFrom: String?
    @State private var details: Account?
    /// About the certificate of the server named beside it.
    @State private var question: CertificateQuestion?
    @State private var asked = ""

    var body: some View {
        let library = app.library
        // Everyone on the servers in use, each with their Sign Out; another person's servers show once they are chosen.
        let inUse = Set(library?.accounts.map(\.serverID) ?? [])
        let accounts = library?.allAccounts.filter { inUse.contains($0.serverID) } ?? []
        Form {
            Section {
                ForEach(accounts) { account in
                    let status = Self.status(
                        account, signedOut: library?.needsSignIn ?? [], refusing: library?.refusing ?? [],
                        notAnswering: library?.unreachableIDs ?? [], trouble: library?.health.trouble ?? [:])
                    HStack(spacing: 12) {
                        Image(systemName: "server.rack").font(.title3).foregroundStyle(.secondary).frame(width: 26)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(account.serverName)
                            HStack(spacing: 5) {
                                Circle().fill(status.color).frame(width: 7, height: 7)
                                Text(status.title).foregroundStyle(.secondary)
                                Text("\(account.userName), " + SettingsServerPresentation.address(account.baseURL))
                                    .foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle).padding(.leading, 3)
                            }
                            .font(.caption)
                        }
                        .accessibilityElement(children: .combine)
                        Spacer()
                        if let action = status.action {
                            Button(action) { help(account, status) }.disabled(app.sheet != nil)
                        }
                        Button("Details…") { details = account }
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("Servers")
            } footer: {
                HStack {
                    Spacer()
                    if !accounts.isEmpty { AddUserButton(app: app, servers: Self.servers(accounts), inSettings: true) }
                    Button("Add Server…") { Task { await app.addServer(inSettings: true) } }
                        .disabled(app.sheet != nil)
                }
            }
            // Which copy plays is a question only once there's a second server.
            let servers = Self.servers(accounts)
            if CopyRule.shown(servers: servers.count) {
                let options = CopyRule.playFromOptions(servers: servers)
                let stored = Preferences.savedPlayFrom(playFrom, previousCopyRule: previousCopyRule)
                Section {
                    Picker("Play from", selection: Binding(
                        get: { options.contains { $0.tag == stored } ? stored : CopyRule.best },
                        set: { playFrom = $0 }
                    )) {
                        ForEach(options, id: \.tag) { option in Text(option.title).tag(option.tag) }
                    }
                } header: {
                    Text(servers.count == 2 ? "When a title is on both servers" : "When a title is on more than one server")
                } footer: {
                    Text("Automatic plays the copy that runs smoothly from here. Best Picture plays the highest quality.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .sheet(item: $details) { account in
            ServerDetailsSheet(app: app, account: account)
        }
        .asksAboutCertificate($question) { question in Task { await app.session.trust(question, server: asked) } }
        // Asked now: the rows otherwise say what Home learned whenever it last loaded. They keep that until this
        // answers.
        .task {
            await library?.health.check()
            await library?.refreshHome()
        }
    }

    /// The headers are in Details, with everything else about a server.
    private func help(_ account: Account, _ status: ConnectionState) {
        switch status {
        case .untrustedCertificate: (asked, question) = (account.serverID, app.session.question(server: account.serverID))
        case .blocked: details = account
        default: Task { await app.signInAgain(to: account, inSettings: true) }
        }
    }

    /// `notAnswering`: the servers that are down.
    static func status(
        _ account: Account, signedOut: [Account], refusing: [Account] = [], notAnswering: Set<String>,
        trouble: [String: ServerTrouble] = [:]
    ) -> ConnectionState {
        if let trouble = trouble[account.serverID] { return ConnectionState(trouble) }
        if signedOut.contains(where: { $0.id == account.id }) { return .signedOut }
        if refusing.contains(where: { $0.id == account.id }) { return .refused }
        return notAnswering.contains(account.serverID) ? .notReachable : .connected
    }

    /// One entry per server, however many people are signed in to it.
    static func servers(_ accounts: [Account]) -> [(id: String, name: String)] {
        var seen: Set<String> = []
        return accounts.compactMap { seen.insert($0.serverID).inserted ? ($0.serverID, $0.serverName) : nil }
    }
}

/// Details…: the name Kinofin uses, the addresses, who's signed in, the server's version, and Sign Out.
struct ServerDetailsSheet: View {
    let app: AppModel
    let account: Account
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    /// nil until the server has been asked; then its version, or "" when it didn't answer.
    @State private var version: String?
    /// Add Address…: the iPhone's own check, headers and certificate with it.
    @State private var adding: FirstRunModel?
    @State private var checking: Task<Void, Never>?
    @State private var headers = HeaderForm(blank: false)
    @State private var headersProblem: String?
    @State private var saving = false
    @State private var confirmSignOut = false

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $name)
                }
                Section("Addresses") {
                    ForEach(addresses, id: \.self) { url in
                        let label = SettingsServerPresentation.address(url)
                        LabeledContent(label) {
                            HStack(spacing: 10) {
                                if url == current, status != .notReachable { Text("In Use").foregroundStyle(.secondary) }
                                if addresses.count > 1 {
                                    Button("Remove") {
                                        Task { await app.library?.removeAddress(url, server: account.serverID) }
                                    }
                                    .accessibilityLabel("Remove \(label)")
                                }
                            }
                        }
                    }
                    if let adding {
                        TextField("Address", text: Bindable(adding).address, prompt: Text("jellyfin.example.com"))
                            .onSubmit { check { await adding.next() } }
                        if let refusal = adding.refusal { Text(refusal).foregroundStyle(Palette.red) }
                        if adding.offersDiagnostics { ShareDiagnosticsButton { await app.diagnosticsText() } }
                    } else {
                        Button("Add Address…") { adding = app.awayAddress(for: known) }
                    }
                }
                if let adding, adding.needsHeaders {
                    CustomHeadersSection(form: Bindable(adding).headers, addresses: adding.headerAddresses)
                } else if !known.httpsAddresses.isEmpty {
                    CustomHeadersSection(form: $headers, addresses: known.httpsAddresses, problem: headersProblem)
                }
                Section {
                    LabeledContent("Status", value: status.title)
                    LabeledContent("User", value: account.userName)
                    // Its place is held while the server is asked, and a server that doesn't answer says so: the row
                    // sat empty for both.
                    LabeledContent("Version", value: version.map { $0.isEmpty ? "Not Available" : $0 } ?? "10.10.10")
                        .redacted(reason: version == nil ? .placeholder : [])
                }
                Section {
                    Button("Sign Out…", role: .destructive) { confirmSignOut = true }
                        .foregroundStyle(Palette.red)
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                if saving || adding?.addressState == .checking { ProgressView().controlSize(.small) }
                if let adding {
                    // The address has the buttons until it is added, as on the iPhone's page for it. Done closed the
                    // sheet without a word, and the headers just typed for it were gone.
                    Button("Cancel", role: .cancel) {
                        checking?.cancel()
                        (checking, self.adding) = (nil, nil)
                    }
                    .keyboardShortcut(.cancelAction)
                    Button("Add") { check { await adding.next() } }
                        .keyboardShortcut(.defaultAction).disabled(!adding.canContinue)
                } else {
                    Button("Done", action: done).keyboardShortcut(.defaultAction).disabled(saving || !headers.isReady)
                }
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { (name, headers) = (account.serverName, HeaderForm(saved: known.headers, blank: false)) }
        .onChange(of: headers) { headersProblem = nil }
        .announces(adding?.refusal ?? headersProblem)
        .asksAboutCertificate(Binding(get: { adding?.question }, set: { adding?.question = $0 })) { question in
            check { await adding?.trust(question) }
        }
        .task {
            version = (try? await app.library?.client(for: account.serverID)?.publicInfo().version) ?? ""
        }
        .confirmationDialog(question.title, isPresented: $confirmSignOut) {
            Button("Sign Out", role: .destructive) {
                Task {
                    await app.signOut(account)
                    dismiss()
                }
            }
        } message: {
            Text(question.message)
        }
    }

    /// Somebody else's sign-in is named: the titles of whoever is using Kinofin stay.
    var question: DestructiveWords {
        let also = app.session.alsoSignedOut(with: [account], trakt: app.library?.trakt, seerr: app.seerr)
        guard app.library?.accounts.contains(where: { $0.id == account.id }) == false else {
            return DestructiveWords(
                title: "Sign Out of \(account.serverName)?",
                message: Self.signOutMessage(serverName: account.serverName, also: also), button: "Sign Out")
        }
        return .signOut(account.person ?? account.userName, of: account.serverName, also: also)
    }

    /// What stays and what goes: every title from the server leaves, not only Home's.
    static func signOutMessage(serverName: String, also: String? = nil) -> String {
        "Your library stays on \(serverName). Its titles leave Kinofin until you sign in again."
            + (also.map { " \($0)" } ?? "")
    }

    private var status: ConnectionState {
        ServersPane.status(account, signedOut: app.library?.needsSignIn ?? [], refusing: app.library?.refusing ?? [],
            notAnswering: app.library?.unreachableIDs ?? [], trouble: app.library?.health.trouble ?? [:])
    }
    /// The account as it is now, with what has been added here.
    private var known: Account { app.library?.allAccounts.first { $0.id == account.id } ?? account }
    private var current: URL { known.baseURL }
    private var addresses: [URL] { known.addresses }

    /// Another address for this server: kept only when it answers as this server, so the sign-in never goes elsewhere.
    private func check(_ work: @escaping @MainActor () async -> Void) {
        guard checking == nil else { return }
        checking = Task {
            await work()
            // Cancel: there may be another address by now, with a check of its own.
            guard !Task.isCancelled else { return }
            checking = nil
            guard adding?.awayAdded == true else { return }
            // Its headers, if it wanted some, are the server's now.
            (adding, headers) = (nil, HeaderForm(saved: known.headers, blank: false))
        }
    }

    private func done() {
        saving = true
        Task {
            defer { saving = false }
            if name != account.serverName { await app.library?.rename(server: account.serverID, to: name) }
            if headers.headers != known.headers {
                headersProblem = await app.session.setHeaders(headers.headers, server: account.serverID)
                if headersProblem != nil { return }
            }
            dismiss()
        }
    }
}

extension ConnectionState {
    var color: Color {
        switch tone {
        case .good: .green
        case .warning: .orange
        case .error: Palette.red
        }
    }
}
