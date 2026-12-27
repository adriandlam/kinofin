#if os(iOS)
import KinofinKit
import KinofinModels
import MessageUI
import SwiftUI

struct SettingsHomeView: View {
    let values: SettingsPresentation
    let destination: @MainActor (SettingsPresentation.Page) -> AnyView
    /// Switch User's page, under the person.
    var switchUser: AnyView? = nil
    var diagnostics: (@MainActor () async -> String)? = nil
    var resetSettings: @MainActor () -> Void = {}

    var body: some View {
        Form {
            Section {
                // The person is the way to Switch User, as the Apple Account row leads to its page in iOS's Settings.
                if let switchUser {
                    NavigationLink { switchUser } label: { person }
                        .accessibilityLabel("\(values.person.name), Switch User")
                } else {
                    person
                }
            }
            ForEach(SettingsPresentation.pageGroups, id: \.self) { pages in
                Section {
                    ForEach(pages, content: pageLink)
                }
            }
            Section {
                NavigationLink { AboutSettingsView(diagnostics: diagnostics, resetSettings: resetSettings) } label: {
                    Label("About Kinofin", systemImage: "info.circle")
                }
            }
        }
        .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
        .preferredColorScheme(.dark)
    }

    private func pageLink(_ page: SettingsPresentation.Page) -> some View {
        NavigationLink { destination(page) } label: { Label(page.rawValue, systemImage: page.symbol) }
    }

    private var person: some View {
        SettingsPersonLabel(person: values.person, servers: values.servers, size: 40)
        .accessibilityElement(children: .combine)
    }
}

struct AboutSettingsView: View {
    var diagnostics: (@MainActor () async -> String)? = nil
    var resetSettings: @MainActor () -> Void = {}
    @State private var report: String?
    @State private var confirmsReset = false
    @State private var resets = 0
    @State private var mail: SupportMailSheet?
    @Environment(\.openURL) private var openURL

    var body: some View {
        Form {
            Section {
                LabeledContent("Version") {
                    Text(aboutVersion).textSelection(.enabled)
                }
            }
            Section {
                if let diagnostics {
                    if let report {
                        ShareLink(item: report, preview: SharePreview(DiagnosticsReport.name)) {
                            Label(DiagnosticsReport.share, systemImage: "stethoscope")
                        }
                    } else {
                        LabeledContent {
                            LoadingIndicator(small: true)
                        } label: {
                            Label(DiagnosticsReport.share, systemImage: "stethoscope")
                        }
                        .foregroundStyle(.secondary)
                        .task { report = await diagnostics() }
                    }
                }
                // Ready with the report above it: a tap that waits for it would look like nothing happened. Given no
                // colour, a label with a picture stays white in a button that is off.
                Button(action: sendFeedback) { Label("Send Feedback…", systemImage: "envelope") }
                    .foregroundStyle(.primary).disabled(diagnostics != nil && report == nil)
                Link(destination: KinofinInfo.helpURL) { Label("Help", systemImage: "questionmark.circle") }
                Link(destination: KinofinInfo.reportBugURL) { Label("Report a Bug on GitHub", systemImage: "ladybug") }
                Link(destination: KinofinInfo.privacyURL) { Label("Privacy Policy", systemImage: "hand.raised") }
                NavigationLink { AcknowledgementsSettingsView() } label: {
                    Label("Acknowledgements", systemImage: "text.book.closed")
                }
            }
            Section {
                // Favorites' heart.
                Link(destination: KinofinInfo.sponsorURL) { Label("Support Kinofin", systemImage: "heart") }
            }
            Section {
                Button("Reset Settings", role: .destructive) { confirmsReset = true }
                    .confirms($confirmsReset, words: .init(title: "Reset All Settings?",
                        message: "Your servers, sign-ins and downloads stay. Settings shared through iCloud also reset on your other devices.",
                        button: "Reset Settings")) {
                        resets += 1
                        resetSettings()
                    }
            }
        }
        .modifier(SettingsNavigation(title: "About Kinofin"))
        .sheet(item: $mail) { $0.ignoresSafeArea() }
        .touchHaptic(.warning, trigger: resets)
    }

    /// A mail to support with the diagnostics attached, which the person can delete before sending. Without an account
    /// in Mail, the person's own mail app with them as its text; where no app takes the link, the share sheet.
    private func sendFeedback() {
        let sheet = SupportMailSheet(subject: SupportMail.feedbackSubject,
            attachment: report.map { SupportMail.file($0, named: SupportMail.diagnosticsFilename) })
        if MFMailComposeViewController.canSendMail() { return mail = sheet }
        openURL(SupportMail.mailto(subject: SupportMail.feedbackSubject, text: report ?? "")) { if !$0 { mail = sheet } }
    }

    private var aboutVersion: String {
        let version = KinofinInfo.version
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        // The build only when it adds something, as iOS's own About does.
        return build.flatMap { $0 == version ? nil : "\(version) (\($0))" } ?? version
    }
}

struct SettingsPersonLabel: View {
    let person: FirstRunPerson
    let servers: String
    let size: CGFloat
    var owner: String? = nil
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(person.name).foregroundStyle(Color.primary)
                if !servers.isEmpty {
                    // One line of the largest text holds a few letters of them.
                    Text(servers).font(.subheadline).foregroundStyle(Color.secondary)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 1).truncationMode(.middle)
                }
            }
        } icon: {
            TouchProfileFace(person: person, size: size, owner: owner)
        }
    }
}

struct AppearanceSettingsView: View {
    @Binding var episodeArtwork: EpisodeArtwork
    /// The newest titles in the person's library, for the preview.
    var posters: [LibraryPoster] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(Preferences.Key.posterSize.rawValue) private var posterSize = Preferences.Default.posterSize
    @AppStorage(Preferences.Key.showTitles.rawValue) private var showTitles = Preferences.Default.showTitles
    @AppStorage(Preferences.Key.hideSpoilers.rawValue) private var hideSpoilers = Preferences.Default.hideSpoilers
    @AppStorage(Preferences.Key.showSpotlight.rawValue) private var showSpotlight = Preferences.Default.showSpotlight

    var body: some View {
        Form {
            // A slider under the person's own posters, not three miniatures to pick from (owner, 2026-12-19; the
            // miniatures were the choice of 2026-12-15).
            Section("Poster Size") {
                PosterPreview(posters: posters, size: posterSize, titles: showTitles)
                    .animation(reduceMotion ? nil : TouchMotion.move, value: posterSize)
                    .animation(reduceMotion ? nil : TouchMotion.move, value: showTitles)
                    .padding(.top, 4)
                Slider(value: $posterSize, in: SettingsChoices.posterSizes, step: SettingsChoices.posterStep) {
                    Text("Poster Size")
                } minimumValueLabel: {
                    Image(systemName: "photo").imageScale(.small).foregroundStyle(.secondary).accessibilityHidden(true)
                } maximumValueLabel: {
                    Image(systemName: "photo").imageScale(.large).foregroundStyle(.secondary).accessibilityHidden(true)
                }
                .accessibilityValue(SettingsChoices.posterSizeTitle(posterSize))
            }
            Section {
                Toggle("Show Titles", isOn: $showTitles)
            }
            Section {
                Picker("Episode Artwork", selection: $episodeArtwork) {
                    ForEach(EpisodeArtwork.allCases) { artwork in Text(artwork.rawValue).tag(artwork) }
                }
            }
            Section {
                Toggle("Hide Spoilers", isOn: $hideSpoilers)
                Toggle("Show Spotlight", isOn: $showSpotlight)
            }
        }
        .modifier(SettingsNavigation(title: SettingsPresentation.Page.appearance.rawValue))
    }
}

/// The top of Library's grid at the chosen size, in the person's own posters, fading out at its foot. Its height never
/// changes, so the slider stays under the finger. Each row keeps its posters whatever the size and the last ones slide
/// out of the side: in a grid that wraps, every step sent posters flying to another row.
private struct PosterPreview: View {
    let posters: [LibraryPoster]
    let size: Double
    let titles: Bool
    private static let gap: CGFloat = 8
    /// Large's first row and its titles, above the fade, on all but the widest iPhones; the iPad's posters are taller.
    private static let height: CGFloat = UIDevice.current.userInterfaceIdiom == .pad ? 380 : 320

    var body: some View {
        GeometryReader { card in
            let columns = PosterLook.previewColumns(size, width: card.size.width)
            let most = PosterLook.previewColumns(SettingsChoices.posterSizes.lowerBound, width: card.size.width)
            let width = max(0, (card.size.width - CGFloat(columns - 1) * Self.gap) / CGFloat(columns))
            VStack(alignment: .leading, spacing: PosterLook.rowSpacing(titles: titles)) {
                // Three rows fill the height at the smallest size without titles.
                ForEach(0..<3, id: \.self) { row in
                    HStack(alignment: .top, spacing: Self.gap) {
                        ForEach(0..<most, id: \.self) { column in
                            tile(row * most + column).frame(width: width)
                        }
                    }
                }
            }
            .fixedSize()
        }
        .environment(\.pictureLongSide, Self.height)
        .frame(height: Self.height)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .clipped()
        .mask(LinearGradient(stops: [.init(color: .black, location: 0.9), .init(color: .clear, location: 1)],
            startPoint: .top, endPoint: .bottom))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Past the last title, or with none loaded, a grey tile.
    @ViewBuilder private func tile(_ index: Int) -> some View {
        if posters.indices.contains(index) {
            let poster = posters[index]
            // Never faded for a server that's away: the preview is about size, and the picture is usually saved.
            LibraryPosterView(tile: .init(title: poster.title, detail: poster.detail, picture: poster.picture,
                progress: poster.progress, watched: poster.watched, accessibilityLabel: ""), showsTitle: titles)
        } else {
            LibraryPosterView(tile: .init(title: titles ? "Title" : "", detail: "2024", accessibilityLabel: ""), showsTitle: titles)
                .redacted(reason: .placeholder)
        }
    }
}

struct GeneralSettingsView: View {
    let values: GeneralSettingsPresentation
    let namePage: AnyView
    /// The artwork kept on disk, in bytes, and Clear.
    var cacheSize: @MainActor () async -> Int = { 0 }
    var clearCache: @MainActor () async -> Void = {}
    @AppStorage(Preferences.Key.padAllowsRemoteControl.rawValue) private var allowsControl = Preferences.Default.padAllowsRemoteControl
    @AppStorage(Preferences.Key.padAskedRemoteControl.rawValue) private var askedControl = Preferences.Default.padAskedRemoteControl
    @State private var cache: Int?
    @AppStorage(Preferences.Key.askCrashReports.rawValue) private var askCrashReports = Preferences.Default.askCrashReports

    var body: some View {
        Form {
            // The phone has only the name; an iPad can be a target, so it has the switch too.
            Section {
                NavigationLink { namePage } label: {
                    LabeledContent(values.nameLabel) { Text(values.deviceName).lineLimit(1).truncationMode(.tail) }
                }
                if values.idiom == .pad {
                    Toggle(PadTargetRules.allowTitle, isOn: Binding(get: { allowsControl }, set: { allowsControl = $0; askedControl = true }))
                }
            }
            // A value row, then its action as a row of its own, as iOS's Settings has them.
            Section {
                LabeledContent("Artwork Cache") { Text(cache.map { DownloadManifest.size(Int64($0)) } ?? "").monospacedDigit() }
                // Not red, and it doesn't ask: the artwork comes back by itself.
                Button("Clear Artwork Cache") {
                    Task {
                        await clearCache()
                        cache = await cacheSize()
                    }
                }
                .disabled((cache ?? 0) == 0)
            }
            Section { Toggle("Ask to Send Crash Reports", isOn: $askCrashReports) }
        }
        .modifier(SettingsNavigation(title: "General"))
        .task { cache = await cacheSize() }
        // Off: never asked, and nothing kept to ask about.
        .onChange(of: askCrashReports) { if !askCrashReports { CrashReporter.shared.discard() } }
    }

}

struct DeviceNameSettingsView: View {
    let values: GeneralSettingsPresentation
    let save: @MainActor (String) -> Void
    @State private var name: String
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    init(values: GeneralSettingsPresentation, save: @escaping @MainActor (String) -> Void) {
        self.values = values; self.save = save
        _name = State(initialValue: values.customName)
    }

    var body: some View {
        Form {
            Section {
                SettingsNameField(name: $name) {
                    TextField(values.nameLabel, text: $name, prompt: Text(values.defaultName))
                        .focused($focused).onSubmit { dismiss() }
                }
            }
        }
        .modifier(SettingsNavigation(title: values.nameLabel))
        .task { focused = true }
        .onDisappear { save(name) }
    }
}

/// Quality, Skipping, Up Next and Seeking, in the Mac's stored preferences. The step is 10 s until it is changed.
struct PlaybackSettingsView: View {
    let step: Int
    let change: @MainActor (Int) -> Void
    let servers: [SettingsServerPresentation]
    @AppStorage(Preferences.Key.copyRule.rawValue) private var previousCopyRule: String?
    @AppStorage(Preferences.Key.playFrom.rawValue) private var savedPlayFrom: String?
    @AppStorage(Preferences.Key.maxBitrate.rawValue) private var maxBitrate = Preferences.Default.maxBitrate
    @AppStorage(Preferences.Key.cellularMaxBitrate.rawValue) private var cellularMaxBitrate = Preferences.Default.cellularMaxBitrate
    @AppStorage(Preferences.Key.skipIntros.rawValue) private var skipIntros = Preferences.Default.skipIntros
    @AppStorage(Preferences.Key.skipCredits.rawValue) private var skipCredits = Preferences.Default.skipCredits
    @AppStorage(Preferences.Key.skipRecaps.rawValue) private var skipRecaps = Preferences.Default.skipRecaps
    @AppStorage(Preferences.Key.autoplayNext.rawValue) private var autoplayNext = Preferences.Default.autoplayNext
    @AppStorage(Preferences.Key.countdown.rawValue) private var countdown = Preferences.Default.countdown
    @AppStorage(Preferences.Key.resumeRewind.rawValue) private var resumeRewind = Preferences.Default.resumeRewind

    var body: some View {
        Form {
            Section {
                if CopyRule.shown(servers: servers.count) {
                    let options = CopyRule.playFromOptions(servers: servers.map { ($0.id, $0.name) })
                    let stored = Preferences.savedPlayFrom(savedPlayFrom, previousCopyRule: previousCopyRule)
                    Picker("Play From", selection: Binding(
                        get: { options.contains { $0.tag == stored } ? stored : CopyRule.best },
                        set: { savedPlayFrom = $0 }
                    )) {
                        ForEach(options, id: \.tag) { option in Text(option.title).tag(option.tag) }
                    }
                }
                // The Auto saved before it went (-1) shows as Original, as it plays.
                Picker("Quality on Wi-Fi", selection: Binding(get: { Quality(stored: maxBitrate).stored }, set: { maxBitrate = $0 })) {
                    qualityOptions
                }
                Picker("Quality on Cellular", selection: $cellularMaxBitrate) {
                    Text("Same as Wi-Fi").tag(Preferences.Default.cellularMaxBitrate)
                    qualityOptions
                }
            }
            Section {
                Toggle("Skip Intros", isOn: $skipIntros)
                Toggle("Skip Credits", isOn: $skipCredits)
                Toggle("Skip Recaps", isOn: $skipRecaps)
            }
            Section {
                Toggle("Autoplay Next Episode", isOn: $autoplayNext)
                seconds("Countdown", $countdown, SettingsChoices.countdowns).disabled(!autoplayNext)
            }
            Section {
                seconds("Rewind on Resume", $resumeRewind, SettingsChoices.resumeRewinds)
                seconds("Skip Interval", Binding(get: { () -> Int in step }, set: { (value: Int) -> Void in change(value) }),
                    SettingsChoices.seekSteps)
            } header: { Text("Seeking") }
        }
        .modifier(SettingsNavigation(title: "Playback"))
    }

    @ViewBuilder private var qualityOptions: some View {
        Text(SettingsChoices.qualityTitle(0)).tag(Quality.original.stored)
        ForEach(SettingsChoices.bitrates, id: \.self) { Text(SettingsChoices.qualityTitle($0 * 1_000_000)).tag($0 * 1_000_000) }
    }

    private func seconds(_ title: String, _ value: Binding<Int>, _ options: [Int]) -> some View {
        Picker(title, selection: value) {
            ForEach(options, id: \.self) { Text(SettingsChoices.seconds($0)).tag($0) }
        }
    }
}

struct ServersSettingsView: View {
    let values: [SettingsServerPresentation]
    let destination: @MainActor (String) -> AnyView
    let add: @MainActor () -> Void
    var checking: Set<String> = []
    @Environment(\.signInAgain) private var signInAgain
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        List {
            Section {
                ForEach(values) { server in
                    serverLink(server)
                    if let action = server.status.action {
                        // Opening the sign-in sheet is navigation: no haptic; first run buzzes once signed in.
                        Button(server.status == .signedOut ? "Sign In to \(server.name)…" : action, systemImage: "arrow.right.circle") {
                            signInAgain(server.id)
                        }
                    }
                }
                Button("Add Server…", systemImage: "plus", action: add)
            }
        }
        .listStyle(.insetGrouped)
        .modifier(SettingsNavigation(title: "Servers"))
    }
    private func serverLink(_ server: SettingsServerPresentation) -> some View {
        // Not LabeledContent, which puts its value under a label too long for the row: the status keeps the trailing
        // side and the address gives way in its middle. With the largest text there is no room beside them, and it goes
        // under them.
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout())
        return NavigationLink { destination(server.id) } label: {
            layout {
                ConnectionLabel(name: server.name, address: server.address, fullAddress: server.baseURL)
                if !stacked { Spacer(minLength: 8) }
                // One takes the other's place at once: cross-fading, the ring stood on the word.
                let checking = checking.contains(server.id)
                ConnectionStatus(status: server.status).opacity(checking ? 0 : 1)
                    .overlay(alignment: stacked ? .leading : .trailing) {
                        if checking { LoadingIndicator(small: true).accessibilityLabel("Checking") }
                    }
                    .layoutPriority(1).animation(nil, value: checking)
            }
            .accessibilityElement(children: .combine)
        }
        .holdHaptic().contextMenu { CopyAddressMenu(addresses: [server.baseURL]) }
    }

}

/// A server's or a service's row in Settings: its name over its address, no icon, as iOS's own account lists (owner,
/// 2026-12-12). Servers, Seerr and Trakt share it.
struct ConnectionLabel: View {
    let name: String
    var address: String?
    var fullAddress: URL?
    var lineLimit: Int? = 1

    var body: some View {
        // Fixed colours: a Button's tint restyles a hierarchical .secondary its own way, so a server's row and Seerr's
        // came out different greys.
        VStack(alignment: .leading, spacing: 2) {
            // Two lines before the name is cut: with larger text its status leaves it little room beside it.
            Text(name).foregroundStyle(Color.primary).lineLimit(lineLimit.map { _ in 2 }).truncationMode(.tail)
            if let address {
                Text(address).font(.subheadline).foregroundStyle(Color.secondary).lineLimit(lineLimit).truncationMode(.middle)
                    .accessibilityLabel(fullAddress?.absoluteString ?? address)
            }
        }
    }
}

/// The trailing state of such a row: a dot and a word.
struct ConnectionStatus: View {
    let status: ConnectionState
    @ScaledMetric private var dotSize = 5.0
    @Environment(\.dynamicTypeSize) private var typeSize
    private var dot: Color {
        switch status.tone {
        case .good: .green
        case .warning: .orange
        case .error: .red
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            // In the middle of a line of its own: beside two lines it stands at the first.
            Text(verbatim: " ").hidden().frame(width: dotSize)
                .overlay { Circle().fill(dot).frame(width: dotSize, height: dotSize) }
                .accessibilityHidden(true)
            Text(status.title).foregroundStyle(Color.secondary)
        }
        // Two lines only where one is wider than the screen.
        .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: false).layoutPriority(1)
    }
}

struct CopyAddressMenu: View {
    let addresses: [URL]

    var body: some View {
        ForEach(addresses, id: \.self) { address in
            Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = address.absoluteString }
        }
    }
}

struct ServerSettingsView: View {
    let values: SettingsServerPresentation
    let rename: @MainActor (String) -> Void
    let addAddress: @MainActor () -> Void
    let removeAddress: @MainActor (URL) -> Void
    let requestSignOut: @MainActor () -> Void
    let confirmSignOut: @MainActor () -> Void
    let cancelSignOut: @MainActor () -> Void
    var signingOut = false
    /// What signing out takes with it beyond the sign-in (the server's downloads), said under the question.
    var signOutMessage: String? = nil
    /// Its Custom Headers page.
    let headersPage: @MainActor () -> AnyView
    @Environment(\.signInAgain) private var signInAgain
    @State private var name: String
    let loadingVersion: Bool
    let lastReached: Date?
    @State private var showingSignOut: Bool
    @State private var removed = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(values: SettingsServerPresentation, showSignOut: Bool = false, loadingVersion: Bool = false, lastReached: Date? = nil,
        rename: @escaping @MainActor (String) -> Void,
        addAddress: @escaping @MainActor () -> Void, removeAddress: @escaping @MainActor (URL) -> Void,
        requestSignOut: @escaping @MainActor () -> Void,
        confirmSignOut: @escaping @MainActor () -> Void, cancelSignOut: @escaping @MainActor () -> Void,
        signingOut: Bool = false, signOutMessage: String? = nil, headersPage: @escaping @MainActor () -> AnyView
    ) {
        self.headersPage = headersPage
        self.signingOut = signingOut
        self.values = values; self.rename = rename; self.addAddress = addAddress; self.signOutMessage = signOutMessage
        self.removeAddress = removeAddress
        self.requestSignOut = requestSignOut; self.confirmSignOut = confirmSignOut; self.cancelSignOut = cancelSignOut
        self.loadingVersion = loadingVersion
        self.lastReached = lastReached
        _name = State(initialValue: values.name)
        _showingSignOut = State(initialValue: showSignOut)
    }

    var body: some View {
        form
        .modifier(SettingsNavigation(title: values.name))
        .animation(reduceMotion ? nil : TouchMotion.move, value: values.addresses.map(\.id))
        .touchHaptic(.warning, trigger: removed)
        .onChange(of: showingSignOut) { (_: Bool, showing: Bool) -> Void in if !showing { cancelSignOut() } }
        .onDisappear(perform: leavePage)
    }
    private var form: some View {
        Form {
            Section {
                SettingsNameField(name: $name) {
                    TextField("Name", text: $name).onSubmit { rename(name) }
                }
            }
            Section("Addresses") {
                ForEach(values.addresses) { address in
                    HStack {
                        Text(address.label).lineLimit(1).truncationMode(.middle).accessibilityLabel(address.url.absoluteString)
                        Spacer(minLength: 8)
                        if address.inUse {
                            Text("In Use").foregroundStyle(.secondary).fixedSize().layoutPriority(1)
                        }
                    }
                    .contentShape(.rect)
                    .accessibilityElement(children: .combine)
                    .holdHaptic().contextMenu {
                        CopyAddressMenu(addresses: [address.url])
                        deleteButton(address, role: .destructive)
                    }
                    // Not the destructive role: the system would take the row away before the address has gone.
                    .swipeActions { deleteButton(address).tint(.red) }
                }
                Button("Add Address…", systemImage: "plus", action: addAddress)
            }
            if let headers = values.headers {
                Section {
                    NavigationLink { headersPage() } label: {
                        LabeledContent(ServerAccessWords.headers, value: headers == 0 ? "None" : headers.formatted())
                    }
                }
            }
            Section {
                LabeledContent("Status") { ConnectionStatus(status: values.status) }
                if let action = values.status.action { Button(action) { signInAgain(values.id) } }
                LabeledContent("User", value: values.user)
                LabeledContent("Version") {
                    if let version = values.version { Text(version) }
                    else if loadingVersion { LoadingIndicator(small: true).accessibilityLabel("Checking Version") }
                    else { Text("Not Available") }
                }
                LabeledContent("Last Reached") {
                    if let lastReached {
                        TimelineView(.periodic(from: lastReached, by: 30)) { time in
                            let words = PageRules.reached(lastReached, now: time.date)
                            Text(words.prefix(1).uppercased() + words.dropFirst())
                        }
                    } else {
                        Text("—")
                    }
                }
            }
            Section {
                // It only asks first, which is navigation: no haptic.
                Button(role: .destructive) { requestSignOut(); showingSignOut = true } label: {
                    HStack {
                        Text("Sign Out")
                        if signingOut {
                            Spacer()
                            LoadingIndicator(small: true).accessibilityLabel("Signing Out")
                        }
                    }
                }
                .disabled(signingOut)
                .confirmationDialog(values.signOutQuestion, isPresented: $showingSignOut, titleVisibility: .visible) { signOutActions }
                    message: { if let signOutMessage { Text(signOutMessage) } }
            }
        }
    }

    /// A server's last address has none: it stays.
    @ViewBuilder private func deleteButton(_ address: SettingsServerPresentation.Address, role: ButtonRole? = nil) -> some View {
        if values.addresses.count > 1 {
            Button("Delete", systemImage: "trash", role: role) { removed += 1; removeAddress(address.url) }
        }
    }

    @ViewBuilder private var signOutActions: some View {
        Button("Sign Out", role: .destructive, action: confirmSignOut)
        Button("Cancel", role: .cancel, action: cancelSignOut)
    }

    private func leavePage() {
        if name != values.name { rename(name) }
        cancelSignOut()
    }

}

struct AddAddressSettingsSheet: View {
    @Bindable var model: FirstRunModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var focused: Bool
    @State private var request: Task<Void, Never>?

    private var checking: Bool { model.addressState == .checking }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Server Address", text: $model.address, prompt: Text("jellyfin.example.com"))
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .focused($focused)
                        .disabled(checking)
                        .fieldRow { focused = true }
                } header: {
                    Text("Server Address")
                } footer: {
                    if case .failed(let message) = model.addressState {
                        Text(message).foregroundStyle(.red)
                    }
                }
                if model.offersDiagnostics { Section { ShareDiagnosticsLink() } }
                if model.needsHeaders {
                    CustomHeadersSection(form: $model.headers, addresses: model.headerAddresses).disabled(checking)
                }
                if model.needsLocalNetwork {
                    Section {
                        Button("Open Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
                    }
                }
            }
            .fitsSheet()
            .asksAboutCertificate($model.question) { question in submit { await model.trust(question) } }
            .navigationTitle("Add Address")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) {
                        request?.cancel()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if checking {
                        LoadingIndicator(small: true).accessibilityLabel("Checking Address")
                    } else {
                        // White with a black label, as the other sheets' (`SeasonSelectionSheet`).
                        Button("Add", role: .confirm) { submit() }.tint(.white).foregroundStyle(.black).disabled(!model.canContinue)
                    }
                }
            }
            .onSubmit { submit() }
            .task { focused = true }
            .onChange(of: model.addressState) { _, state in
                guard case .failed(let message) = state else { return }
                AccessibilityNotification.Announcement(message).post()
                if !model.needsLocalNetwork, !model.needsHeaders, model.question == nil { Task { focused = true } }
            }
        }
        .fittedSheet()
        // As in first run: signed in over https until now, a person meets the Local Network alert here.
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            let running = request
            Task {
                await running?.value
                if model.needsLocalNetwork { submit() }
            }
        }
        .onDisappear { request?.cancel() }
    }

    private func submit(_ check: (@MainActor () async -> Void)? = nil) {
        guard model.canContinue else { return }
        focused = false
        request = Task {
            if let check { await check() } else { await model.next() }
            if model.awayAdded { dismiss() }
        }
    }
}

struct SettingsNameField<Field: View>: View {
    @Binding var name: String
    @ViewBuilder let field: () -> Field
    @FocusState private var focused: Bool

    var body: some View {
        HStack {
            field().autocorrectionDisabled().submitLabel(.done).focused($focused)
            if !name.isEmpty {
                Button {
                    name = ""
                    focused = true
                } label: {
                    // 44 pt to tap, without the row growing by it or the symbol standing further in than other rows' values.
                    Image(systemName: "xmark.circle.fill")
                        .frame(width: 44, height: 44).contentShape(.rect).padding(-12)
                }
                .buttonStyle(.borderless)
                // The target reaches into the row's own margins, so the row is as tall as the others.
                .padding(.vertical, -11)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Clear Name")
            }
        }
        .fieldRow { focused = true }
    }
}

struct SettingsNavigation: ViewModifier {
    let title: String

    func body(content: Content) -> some View {
        content.navigationTitle(title).navigationBarTitleDisplayMode(.inline).preferredColorScheme(.dark)
    }
}
#endif
