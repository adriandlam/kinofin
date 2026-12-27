#if os(iOS)
import KinofinKit
import KinofinModels
import MediaAccessibility
import SwiftUI

struct AudioSubtitlesSettingsView: View {
    /// Home's first backdrop, under the subtitle preview.
    var still: URLRequest? = nil
    @AppStorage(Preferences.Key.audioLanguage.rawValue) private var audioLanguage = Preferences.Default.audioLanguage
    @AppStorage(Preferences.Key.subtitleLanguage.rawValue) private var subtitleLanguage = Preferences.Default.subtitleLanguage
    @AppStorage(Preferences.Key.subtitlesOn.rawValue) private var subtitlesOn = Preferences.Default.subtitlesOn
    @AppStorage(Preferences.Key.preferAudioDescription.rawValue) private var audioDescription: Bool?
    @State private var systemAudioDescription = Preferences.systemAudioDescription
    @AppStorage(Preferences.Key.onlyForeignAudio.rawValue) private var onlyForeignAudio = Preferences.Default.onlyForeignAudio
    @AppStorage(Preferences.Key.nightAudio.rawValue) private var nightAudio = Preferences.Default.nightAudio
    @AppStorage(Preferences.Key.volumeBoost.rawValue) private var volumeBoost = Preferences.Default.volumeBoost
    @AppStorage(Preferences.Key.subtitleStyle.rawValue) private var saved: Data?
    @State private var system = SubtitleStyle.system()
    @State private var window: CGSize = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let style = SubtitleStyle(data: saved)
        Form {
            Section {
                language("Language", none: "Original", $audioLanguage)
                Toggle("Prefer Audio Description", isOn: Binding(
                    get: { audioDescription ?? systemAudioDescription }, set: { audioDescription = $0 }))
                    .onReceive(NotificationCenter.default.publisher(for: Notification.Name(kMAAudibleMediaSettingsChangedNotification as String))) { _ in
                        systemAudioDescription = Preferences.systemAudioDescription
                    }
                Toggle("Night Audio", isOn: $nightAudio)
                Picker("Volume Boost", selection: $volumeBoost) {
                    ForEach(VolumeBoost.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            } header: {
                Text("Audio")
            } footer: {
                Text(SettingsChoices.audioLimits)
            }
            Section("Subtitles") {
                Toggle("Show Subtitles", isOn: $subtitlesOn)
                // The Mac's: your language is the audio's, so with Original there is none to compare with.
                Toggle(SettingsChoices.onlyForeignTitle(audio: audioLanguage, titleCase: true), isOn: $onlyForeignAudio)
                    .disabled(!subtitlesOn || audioLanguage.isEmpty)
                language("Language", none: "Same as Audio", $subtitleLanguage).disabled(!subtitlesOn)
            }
            Section("Subtitle Style") {
                preview(style ?? system, custom: style != nil).listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                Picker("Style", selection: Binding(get: { style == nil }, set: { if $0 { saved = nil } else if style == nil { saved = system.data } })) {
                    Text("Follow System").tag(true)
                    Text("Custom").tag(false)
                }
                picker("Size", \.size, \.title)
                picker("Color", \.color, \.title)
                picker("Background", \.background, \.title)
                picker("Edge", \.edge, \.title)
                picker("Font", \.font, \.title)
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { window = $0 }
        .modifier(SettingsNavigation(title: SettingsPresentation.Page.audioSubtitles.rawValue))
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name(kMACaptionAppearanceSettingsChangedNotification as String))) { _ in
            system = .system()
        }
    }

    private func language(_ title: String, none: String, _ selection: Binding<String>) -> some View {
        Picker(title, selection: selection) {
            Text(none).tag("")
            ForEach(SettingsChoices.sortedLanguageCodes(with: selection.wrappedValue), id: \.self) {
                Text(SettingsChoices.languageTitle($0, none: none)).tag($0)
            }
        }
    }

    private func picker<V: CaseIterable & Hashable>(_ title: String, _ part: WritableKeyPath<SubtitleStyle, V>, _ name: KeyPath<V, String>)
        -> some View where V.AllCases: RandomAccessCollection {
        Picker(title, selection: Binding(
            get: { (SubtitleStyle(data: saved) ?? system)[keyPath: part] },
            set: { value in saved = SettingsChoices.change(SubtitleStyle(data: saved), system: system) { $0[keyPath: part] = value }.data })) {
            ForEach(Array(V.allCases), id: \.self) { Text($0[keyPath: name]).tag($0) }
        }
    }

    private func preview(_ style: SubtitleStyle, custom: Bool) -> some View {
        let look = SubtitleLook(style)
        return GeometryReader { geometry in
            let landscapeHeight = min(min(window.width, window.height), max(window.width, window.height) * 9 / 16)
            let height = landscapeHeight > 0 ? landscapeHeight : geometry.size.height
            let points = SubtitleLook.touchPoints(size: look.size, pictureHeight: height, custom: custom)
            ZStack(alignment: .bottom) {
                LinearGradient(colors: [Color(white: 0.22), Color(white: 0.16)], startPoint: .top, endPoint: .bottom)
                stillPicture
                caption(look, points: points, custom: custom).padding(.bottom, geometry.size.height * 0.08)
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        // The section's own corners round its top; its foot meets the first row.
        .animation(reduceMotion ? nil : TouchMotion.toggle, value: style)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Subtitle preview")
    }

    @ViewBuilder private var stillPicture: some View {
        if still != nil { HomePicture(request: still) }
    }

    private func caption(_ look: SubtitleLook, points: Double, custom: Bool) -> some View {
        ZStack {
            if look.outlined {
                let w = max(points * 0.045, 1)
                ForEach(0..<8, id: \.self) { n in
                    let angle = Double(n) * .pi / 4
                    Text(SettingsChoices.previewLine).foregroundStyle(.black).offset(x: w * cos(angle), y: w * sin(angle))
                }
            }
            Text(SettingsChoices.previewLine).foregroundStyle(Self.color(look.color))
        }
        .font(custom ? Font(look.font.ctFont(size: points)) : .system(size: points, weight: .semibold))
        .multilineTextAlignment(.center)
        .shadow(color: .black.opacity(look.shadowed ? 0.9 : 0), radius: points * 0.06, y: points * 0.04)
        .padding(.horizontal, points * 0.4).padding(.vertical, points * 0.12)
        .background(Self.color(look.background), in: .rect(cornerRadius: 6))
        .padding(.horizontal, 12)
    }

    private static func color(_ argb: [Double]) -> Color {
        Color(.sRGB, red: argb[1], green: argb[2], blue: argb[3], opacity: argb[0])
    }
}

/// The connection state for each row in Integrations.
struct IntegrationsValues: Equatable {
    /// nil: not set up.
    var seerrAddress: URL?
    /// "Connected", "Not Reachable"; nil while checking.
    var seerrStatus: ConnectionState?
    var trakt: TraktState
}

/// Integrations (`Settings-Integrations.png`): Seerr opening its sheet, then Trakt.
struct IntegrationsSettingsPage: View {
    let values: IntegrationsValues
    let openSeerr: @MainActor () -> Void
    let traktPage: AnyView
    let traktSignIn: @MainActor () async -> String?
    @State private var working = false
    @State private var problem: String?
    @State private var signedIn = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Form {
            Section {
                Button(action: openSeerr) {
                    serviceRow("Seerr", detail: values.seerrAddress.map(SettingsServerPresentation.address),
                        address: values.seerrAddress, chevron: true) {
                        if values.seerrAddress == nil {
                            Text("Connect").foregroundStyle(Color.secondary)
                        } else if let status = values.seerrStatus {
                            ConnectionStatus(status: status)
                        } else {
                            LoadingIndicator(small: true).accessibilityLabel("Checking")
                        }
                    }
                    .animation(reduceMotion ? nil : TouchMotion.toggle, value: values.seerrStatus)
                }
                .foregroundStyle(.primary)
                .holdHaptic(values.seerrAddress != nil).contextMenu { CopyAddressMenu(addresses: values.seerrAddress.map { [$0] } ?? []) }
                switch values.trakt {
                case .unavailable:
                    EmptyView()
                case .signedIn(let username):
                    NavigationLink { traktPage } label: {
                        serviceRow("Trakt", detail: username) { ConnectionStatus(status: .connected) }
                    }
                case .signedOut:
                    Button(action: signIn) {
                        serviceRow("Trakt", chevron: true) {
                            if working {
                                LoadingIndicator(small: true).accessibilityLabel("Signing In")
                            } else {
                                Text("Sign In…").foregroundStyle(Color.secondary)
                            }
                        }
                    }
                    .foregroundStyle(.primary)
                    .disabled(working)
                }
            } footer: {
                if let problem {
                    Text(problem).foregroundStyle(.red)
                } else if values.trakt != .unavailable {
                    Text(TraktRules.footer(signedIn: values.trakt != .signedOut))
                }
            }
        }
        .modifier(SettingsNavigation(title: "Integrations"))
        .touchHaptic(.success, trigger: signedIn)
        .touchHaptic(.error, trigger: problem) { _, new in new != nil }
        .onChange(of: problem) { _, value in
            if let value { AccessibilityNotification.Announcement(value).post() }
        }
    }

    private func serviceRow<Status: View>(_ name: String, detail: String? = nil, address: URL? = nil, chevron: Bool = false,
        @ViewBuilder status: () -> Status) -> some View {
        HStack {
            ConnectionLabel(name: name, address: detail, fullAddress: address)
            Spacer(minLength: 8)
            status().layoutPriority(1)
            if chevron {
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color(.tertiaryLabel))
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func signIn() {
        working = true
        problem = nil
        Task {
            defer { working = false }
            let said = await traktSignIn()
            if said == nil { signedIn += 1 }
            problem = said?.isEmpty == false ? said : nil
        }
    }
}

struct TraktSettingsPage<Lists: View>: View {
    let username: String?
    let lists: Lists
    var watchlistRequests: WatchlistRequestSettings? = nil
    let signOut: @MainActor () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingSignOut = false
    @State private var signedOut = 0

    var body: some View {
        let words = DestructiveWords.signOutOfTrakt
        Form {
            Section {
                if let username { LabeledContent("Account", value: username) }
                NavigationLink("Lists") { lists }
            }
            watchlistRequests
            Section {
                Button(words.button, role: .destructive) { confirmingSignOut = true }
                    .disabled(signedOut > 0)
                    .confirms($confirmingSignOut, words: words) {
                        signedOut += 1
                        Task {
                            await signOut()
                            dismiss()
                        }
                    }
            }
        }
        .modifier(SettingsNavigation(title: "Trakt"))
        .touchHaptic(.warning, trigger: signedOut)
    }
}

struct WatchlistRequestSettings: View {
    let enabled: Bool
    let backlogCount: Int?
    let options: [SeerrMediaType: SeerrRequestOptions]?
    let settled: Bool
    let destination: @MainActor (SeerrMediaType) -> WatchlistRequests.Destination?
    let setDestination: @MainActor (WatchlistRequests.Destination, SeerrMediaType) -> Void
    let setEnabled: @MainActor (Bool, Bool) -> Void
    let retry: @MainActor () async -> Void
    var prepare: (@MainActor () async -> Int?)? = nil
    @State var asking: Int? = nil
    @State private var preparing = false

    var body: some View {
        Section {
            Toggle("Request New Titles Automatically", isOn: Binding(get: { enabled }, set: toggle))
                .disabled(!enabled && (preparing || (prepare == nil && backlogCount == nil)))
                .alert("Request Titles Already on Your Watchlist?", isPresented: Binding(presence: $asking), presenting: asking) { count in
                    Button(count == 1 ? "Request 1 Title" : "Request \(count) Titles") { confirm(onlyNew: false) }
                    Button("Only New Titles") { confirm(onlyNew: true) }
                    Button("Cancel", role: .cancel) {}
                }
                .onChange(of: backlogCount) { _, count in if count != asking { asking = nil } }
            if enabled {
                if let options {
                    picker(type: .movie, options: options[.movie])
                    picker(type: .tv, options: options[.tv])
                    if options.values.contains(where: { option in
                        option.choosesProfile && (
                            option.hd?.profilesLoaded == false || option.uhd?.profilesLoaded == false
                            || (option.additionalHD + option.additionalUHD).contains { !$0.profilesLoaded }
                        )
                    }) {
                        profilesFailed
                    }
                } else if settled {
                    profilesFailed
                } else {
                    LoadingIndicator(small: true).accessibilityLabel("Loading Profiles")
                }
            }
        } header: {
            if enabled { Text("Requests") }
        } footer: {
            Text("Titles you add are requested in Seerr, and removing one leaves its request in place.")
            if enabled, let options {
                if options[.movie] != nil, destination(.movie) == nil {
                    Text("Automatic movie requests are paused. Choose a destination to resume.")
                }
                if options[.tv] != nil, destination(.tv) == nil {
                    Text("Automatic TV requests are paused. Choose a destination to resume.")
                }
            }
        }
    }

    private var profilesFailed: some View {
        Group {
            Text("Couldn’t Load Profiles").foregroundStyle(.secondary)
            Button("Try Again", systemImage: "arrow.clockwise") { Task { await retry() } }
        }
    }

    @ViewBuilder private func picker(type: SeerrMediaType, options: SeerrRequestOptions?) -> some View {
        if let options {
            WatchlistDestinationPicker(type: type, options: options,
                selection: Binding(get: { destination(type) }, set: { value in
                    if let value, value != destination(type) { setDestination(value, type) }
                }))
        }
    }

    private func toggle(_ on: Bool) {
        guard on else { setEnabled(false, false); return }
        if let prepare {
            preparing = true
            Task {
                defer { preparing = false }
                showPrompt(await prepare())
            }
        } else {
            showPrompt(backlogCount)
        }
    }

    private func showPrompt(_ count: Int?) {
        guard let count else { return }
        if count > 0 { asking = count }
        else { setEnabled(true, false) }
    }

    private func confirm(onlyNew: Bool) { setEnabled(true, onlyNew) }
}

/// Connect to Seerr (`Seerr-Connect.png`): the address and how Kinofin signs in, as the Mac's sheet asks. ✓ saves once
/// Seerr answers; ✕ leaves things as they were.
struct SeerrConnectSheet: View {
    var savedAddress: String = ""
    var saved = false
    var likelyName = ""
    let connect: @MainActor (_ address: String, _ method: SeerrModel.Method, _ name: String, _ password: String, _ key: String) async -> String?
    var disconnect: (@MainActor () async -> Void)? = nil
    var method = SeerrModel.Method.jellyfin
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var address = ""
    @State private var chosen = SeerrModel.Method.jellyfin
    @State private var name = ""
    @State private var password = ""
    @State private var key = ""
    @State private var error: String?
    @State private var saving: Task<Void, Never>?
    private var checking: Bool { saving != nil }
    private var edited: Bool {
        address != savedAddress || chosen != method || name != likelyName || !password.isEmpty || !key.isEmpty
    }
    @State private var confirmingDisconnect = false
    private var needsLocalNetwork: Bool { error == FirstRunModel.localNetworkRefused }

    private var ready: Bool {
        guard !address.isEmpty, !checking else { return false }
        // A Jellyfin account may have no password; Seerr's own always have one.
        return chosen == .key ? !key.isEmpty || (saved && method == .key && address == savedAddress)
            : !name.isEmpty && (chosen == .jellyfin || !password.isEmpty)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Address") {
                        TextField("Address", text: $address, prompt: Text("seerr.example.com"))
                            .multilineTextAlignment(.trailing).textContentType(.URL).keyboardType(.URL)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                }
                Section {
                    Picker("Sign In With", selection: $chosen) {
                        ForEach(SeerrModel.Method.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    switch chosen {
                    case .jellyfin, .seerr:
                        field(chosen == .jellyfin ? "Username" : "Email") {
                            TextField(chosen == .jellyfin ? "Username" : "Email", text: $name)
                                .textContentType(chosen == .jellyfin ? .username : .emailAddress)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                        }
                        field("Password") { SecureField("Password", text: $password).textContentType(.password) }
                    case .key:
                        field("API Key") {
                            SecureField("API Key", text: $key, prompt: Text(saved ? "Saved" : "")).textContentType(.secret)
                        }
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                }
                if needsLocalNetwork {
                    Section {
                        Button("Open Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
                    }
                }
                if saved, let disconnect {
                    Section {
                        Button("Disconnect", role: .destructive) { confirmingDisconnect = true }
                            .disabled(checking)
                            .confirms($confirmingDisconnect, words: .disconnectSeerr) {
                                Task {
                                    await disconnect()
                                    dismiss()
                                }
                            }
                    }
                }
            }
            .fitsSheet()
            .navigationTitle("Connect to Seerr").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { saving?.cancel(); dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if checking {
                        LoadingIndicator(small: true)
                    } else {
                        Button("Connect", role: .confirm) { save() }.tint(.white).foregroundStyle(.black).disabled(!ready)
                    }
                }
            }
            // Only Connect itself sends an empty password: Return after the address came back as a wrong one.
            .onSubmit { if ready, chosen != .jellyfin || !password.isEmpty { save() } }
            .onChange(of: chosen) { error = nil }
            .onChange(of: error) { _, value in
                if let value { AccessibilityNotification.Announcement(value).post() }
            }
            .touchHaptic(.error, trigger: error) { _, new in new != nil }
        }
        .fittedSheet()
        .interactiveDismissDisabled(checking || edited)
        // As a server's address is: asked again once the Local Network alert or Settings is behind them.
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            let running = saving
            Task {
                await running?.value
                if needsLocalNetwork { save() }
            }
        }
        .onDisappear { saving?.cancel() }
        .preferredColorScheme(.dark)
        .onAppear {
            (address, chosen) = (savedAddress, method)
            if name.isEmpty { name = likelyName }
        }
    }

    private func field(_ label: String, @ViewBuilder _ content: () -> some View) -> some View {
        LabeledContent(label) { content().multilineTextAlignment(.trailing) }
    }

    private func save() {
        error = nil
        saving = Task {
            defer { saving = nil }
            let problem = await connect(address, chosen, name, password, key)
            guard !Task.isCancelled else { return }
            if let problem {
                error = problem
            } else {
                dismiss()
            }
        }
    }
}

/// Switch User (`SwitchUser.png`): each person signed in, with their servers, the one in use checked; then Add User….
/// A swipe signs one of them out after asking, as the Mac's Settings can.
struct SwitchUserPage: View {
    let people: [SwitchUserPerson]
    /// The servers a new person can sign in to; with more than one, Add User asks which.
    let servers: [(id: String, name: String)]
    let choose: @MainActor (String) -> Void
    let addUser: @MainActor (String) -> Void
    let signOutWords: @MainActor (SwitchUserPerson) -> DestructiveWords
    let signOut: @MainActor (SwitchUserPerson) -> Void
    /// Nil uses the person this phone was set up with.
    var owner: String? = nil
    /// Closes the Settings sheet once another person is chosen, so Home reloads as them in view; nil just goes back.
    var closeSettings: (@MainActor () -> Void)? = nil
    @State private var question: DestructiveQuestion?
    @State private var signedOut = 0
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Form {
            Section("People") {
                ForEach(people) { person in
                    // Another person switches at once, with nothing to confirm; the current one just goes back.
                    Button {
                        guard !person.current else { return dismiss() }
                        choose(person.name)
                        if let closeSettings { closeSettings() } else { dismiss() }
                    } label: {
                        HStack {
                            SettingsPersonLabel(person: person.face, servers: person.servers, size: 36, owner: owner)
                            Spacer()
                            if person.current { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint).layoutPriority(1) }
                        }
                        .contentShape(.rect)
                    }
                    .foregroundStyle(Color.primary)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(person.current ? .isSelected : [])
                    // Not the destructive role: the system would take the row away before the question is answered.
                    .swipeActions {
                        Button("Sign Out", systemImage: "rectangle.portrait.and.arrow.right") {
                            question = DestructiveQuestion(signOutWords(person)) { signedOut += 1; signOut(person) }
                        }
                        .tint(.red)
                    }
                }
            }
            Section {
                if servers.count == 1, let server = servers.first {
                    Button("Add User…", systemImage: "plus") { addUser(server.id) }
                } else if !servers.isEmpty {
                    Menu {
                        ForEach(servers, id: \.id) { server in Button("\(server.name)…") { addUser(server.id) } }
                    } label: {
                        Label("Add User…", systemImage: "plus").frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16).contentShape(.rect)
                    }
                    // The whole row answers, as a button's does. A menu takes only its label's own size.
                    .padding(-16)
                }
            }
        }
        .animation(reduceMotion ? nil : TouchMotion.move, value: people.map(\.id))
        .modifier(SettingsNavigation(title: "Switch User"))
        .asksFirst($question)
        .touchHaptic(.warning, trigger: signedOut)
    }
}

/// Settings › Downloads: how downloads behave, moved off the Downloads tab, and the space they take.
struct DownloadsSettingsView: View {
    @Bindable var model: TouchDownloads
    @State var confirming = false
    @State private var removed = 0

    // The menu and the switches play their own feedback.
    var body: some View {
        Form {
            Section {
                Picker("Keep Unwatched Episodes", selection: $model.keepCount) {
                    ForEach(DownloadRules.keepCounts, id: \.self) { Text(DownloadRules.keepTitle($0)).tag($0) }
                }
                // Every show that keeps its next episodes, downloaded yet or not: a rule with no download is seen here only.
                if !model.keptShows.isEmpty {
                    NavigationLink { KeptShowsView(model: model) } label: {
                        LabeledContent("Kept Shows", value: model.keptShows.count.formatted())
                    }
                }
                Toggle("Remove When Watched", isOn: $model.removeWatched)
                Toggle("Wi-Fi Only", isOn: $model.wifiOnly)
            }
            Section {
                Picker("Quality", selection: $model.quality) {
                    ForEach(DownloadRules.Copy.allCases, id: \.self) { copy in
                        Text(copy.rawValue).tag(copy)
                    }
                }
            } footer: {
                // The Mac's words.
                Text("Smaller downloads use \(DownloadRules.smallerSummary).")
            }
            Section {
                Picker("Storage Limit", selection: $model.limit) {
                    ForEach(DownloadRules.limits, id: \.self) { Text(DownloadRules.limitTitle($0)).tag($0) }
                }
                LabeledContent("Storage Used", value: DownloadManifest.size(model.used)).monospacedDigit()
                Button("Delete All Downloads", role: .destructive) { confirming = true }
                    .disabled(model.visible.isEmpty)
                    .confirms($confirming, words: .init(title: "Delete All Downloads?",
                        message: DownloadRules.removeAllMessage(count: model.visible.count, bytes: model.used, device: DeviceIdiom.current.name),
                        button: "Delete All Downloads")) {
                        removed += 1
                        model.removeAll()
                    }
            }
        }
        .modifier(SettingsNavigation(title: "Downloads"))
        .touchHaptic(.warning, trigger: removed)
    }
}

/// Settings › Downloads › Kept Shows: each show that keeps its next episodes, with how many; its menu changes the count,
/// and a swipe stops keeping it after asking. Its downloads stay either way.
struct KeptShowsView: View {
    @Bindable var model: TouchDownloads
    @State private var question: DestructiveQuestion?
    @State private var removed = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let rules = model.keptShows
        // The server under each show only when they come from more than one.
        let servers = Set(rules.map(\.serverID)).count > 1
        Form {
            ForEach(rules) { rule in
                Picker(selection: Binding(get: { rule.count }, set: { count in
                    Task { await model.setKeep(count, show: rule.show, serverID: rule.serverID) }
                })) {
                    // No Off: stopping is the swipe's, which asks first.
                    ForEach(DownloadRules.keepCounts.filter { $0 > 0 }, id: \.self) { Text(DownloadRules.keepTitle($0)).tag($0) }
                } label: {
                    Text(rule.show.name)
                    if servers { Text(model.servers.first { $0.id == rule.serverID }?.name ?? rule.serverID) }
                }
                // Not the destructive role: the system would take the row away before the question is answered.
                .swipeActions {
                    Button("Stop Keeping", systemImage: "minus.circle") {
                        question = DestructiveQuestion(.stopKeeping(rule.show.name, device: DeviceIdiom.current.name)) {
                            removed += 1
                            Task { await model.setKeep(0, show: rule.show, serverID: rule.serverID) }
                        }
                    }
                    .tint(.red)
                }
            }
        }
        .overlay { if rules.isEmpty { ContentUnavailableView("No Kept Shows", systemImage: "arrow.down.circle") } }
        .animation(reduceMotion ? nil : TouchMotion.move, value: rules.map(\.id))
        .modifier(SettingsNavigation(title: "Kept Shows"))
        .asksFirst($question)
        .touchHaptic(.warning, trigger: removed)
    }
}

/// Settings › Downloads, live.
struct RemoteDownloadsSettingsView: View {
    @Environment(TouchDownloads.self) private var downloads
    var body: some View { DownloadsSettingsView(model: downloads) }
}
#endif
