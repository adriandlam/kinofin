#if os(iOS)
#if DEBUG
import KinofinKit
import KinofinModels
import SwiftUI
import UIKit

/// Settings as Home's avatar opens it: a sheet over Home, each page pushed on Settings' own stack.
struct SettingsGalleryView: View {
    static let names: Set<String> = ["settings", "settings-appearance", "settings-appearance-small-posters", "settings-appearance-large-posters", "settings-appearance-no-titles", "settings-appearance-no-library", "settings-home", "settings-libraries", "settings-library", "settings-general", "settings-name", "settings-playback", "settings-playback-cellular", "settings-downloads", "settings-downloads-remove", "settings-servers", "settings-servers-one-down", "settings-servers-signed-out", "settings-servers-one", "settings-servers-blocked", "settings-servers-certificate", "settings-certificate-changed", "settings-server", "settings-server-headers", "settings-server-headers-refused", "settings-server-version-loading", "settings-server-version-unavailable", "settings-sign-out",
        "settings-add-server", "settings-add-server-sign-in", "settings-add-server-quick-connect",
        "settings-add-server-done", "settings-add-server-away", "settings-add-server-error", "settings-add-server-headers",
        "settings-add-address", "settings-add-address-error", "settings-audio", "settings-audio-subtitles", "settings-languages", "settings-subtitles", "settings-integrations", "settings-trakt", "settings-trakt-requests", "settings-trakt-requests-ask", "settings-about", "settings-about-loading", "settings-acknowledgements", "settings-audio-description", "settings-integrations-signed-out", "settings-integrations-offline", "seerr-connect", "switch-user"]
    let name: String
    let embedded: Bool
    @State private var step = 10
    @State private var path: [String]
    @State private var connecting: Bool
    @State private var addingAddress: Bool
    @State private var addingServer: SettingsFirstRun?
    @State private var addedAddresses = [URL(string: "https://bristol.example.com")!]
    @State private var traktSignedIn: Bool
    @State private var requestWatchlist: Bool
    @State private var watchlistDestinations: [SeerrMediaType: WatchlistRequests.Destination] = [:]
    @State private var browse = Self.sampleBrowse
    @State private var homeEditMode: EditMode = .active
    @State private var question: CertificateQuestion?

    private static let libraries = [
        BrowseLibrary(id: LibraryID(server: "bristol", item: "movies"), name: "Movies"),
        BrowseLibrary(id: LibraryID(server: "bristol", item: "shows"), name: "TV Shows"),
        BrowseLibrary(id: LibraryID(server: "edinburgh", item: "documentaries"), name: "Documentaries"),
        BrowseLibrary(id: LibraryID(server: "edinburgh", item: "music"), name: "Music", kind: .music),
    ]
    static let documentaryPin = HomePin(.library(libraries[2].id), title: libraries[2].name)

    private static var sampleBrowse: BrowsePreferences {
        var values = BrowsePreferences()
        values.home.entries[1].enabled = false
        values.home.entries.insert(.init(row: .pin(documentaryPin)), at: 2)
        values.hiddenLibraries.insert(libraries[1].id)
        values.hideWatchedRecentlyAdded = true
        values.episodeArtwork = .season
        return values
    }
    /// The Downloads tab's samples, for Settings › Downloads: made once, not with every shell that embeds Settings.
    private static let downloads = DownloadGalleryLibrary.settingsModel()
    private var downloads: TouchDownloads { Self.downloads }

    init(name: String, embedded: Bool = false) {
        self.name = name
        self.embedded = embedded
        switch name {
        case "settings": _path = State(initialValue: [])
        case let name where name.hasPrefix("settings-trakt"): _path = State(initialValue: ["settings-integrations", name])
        case let name where name.hasPrefix("settings-server-headers"): _path = State(initialValue: ["settings-server", name])
        case let name where name.hasPrefix("settings-add-server"): _path = State(initialValue: ["settings-servers"])
        default: _path = State(initialValue: [name])
        }
        _connecting = State(initialValue: name == "seerr-connect")
        _addingAddress = State(initialValue: name.hasPrefix("settings-add-address"))
        _addingServer = State(initialValue: name.hasPrefix("settings-add-server") ? Self.makeAddServer() : nil)
        _traktSignedIn = State(initialValue: name != "settings-integrations-signed-out")
        _requestWatchlist = State(initialValue: name == "settings-trakt-requests")
        _question = State(initialValue: name == "settings-certificate-changed" ? Self.changedCertificate : nil)
        if name.hasPrefix("settings-server-headers") || name == "settings-servers-blocked" {
            ServerAccess.setHeaders(FirstRunGalleryView.sampleHeaders, at: Self.edinburgh.baseURL)
        }
    }

    private var galleryDefaults: UserDefaults {
        if name.hasPrefix("settings-appearance") { return TouchGallery.posterSettings }
        if name == "settings-playback-cellular" {
            let defaults = UserDefaults(suiteName: "gallery-settings-cellular")!
            defaults.register(defaults: [Preferences.Key.cellularMaxBitrate.rawValue: 8_000_000])
            return defaults
        }
        return UserDefaults(suiteName: "gallery-settings")!
    }

    var body: some View {
        Group {
            if embedded { home }
            else {
                HomeGalleryView(name: "home")
                    .sheet(isPresented: .constant(true)) {
                        NavigationStack(path: $path) {
                            home
                                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) {} } }
                                .navigationDestination(for: String.self) { content($0) }
                        }
                        .presentationSizing(.form)
                    }
            }
        }
        .defaultAppStorage(galleryDefaults)
        .preferredColorScheme(.dark)
    }

    private var home: some View {
        SettingsHomeView(values: SettingsPresentation(person: Self.person, serverNames: ["Bristol", "Edinburgh"], version: KinofinInfo.version), destination: page,
            switchUser: AnyView(switchUser),
            diagnostics: sampleDiagnostics)
    }

    private func sampleDiagnostics() async -> String {
        if name == "settings-about-loading" { try? await Task.sleep(for: .seconds(60)) }
        return DiagnosticsReport.text(app: "Kinofin 1.0 (1)", system: "iOS 26.2", servers: ["10.11.5", nil], play: nil, errors: [])
    }

    private var switchUser: some View { SwitchUserGalleryPage() }

    @ViewBuilder private func content(_ name: String) -> some View {
        if name == "switch-user" {
            switchUser
        } else if ["settings-audio", "settings-audio-subtitles", "settings-languages", "settings-subtitles", "settings-audio-description"].contains(name) {
            AudioSubtitlesSettingsView()
                .defaultAppStorage(audioSubtitlesDefaults)
        } else if name.hasPrefix("settings-about") {
            AboutSettingsView(diagnostics: sampleDiagnostics)
        } else if name == "settings-acknowledgements" {
            AcknowledgementsSettingsView()
        } else if name.hasPrefix("settings-trakt") {
            traktPage
        } else if name.hasPrefix("settings-integrations") || name == "seerr-connect" {
            integrations
        } else if name.hasPrefix("settings-appearance") {
            appearance
        } else if name == "settings-home" {
            homeSettings.environment(\.editMode, $homeEditMode)
        } else if name == "settings-libraries" || name == "settings-library" {
            librarySettings
        } else if name == "settings-general" {
            general
        } else if name == "settings-name" {
            DeviceNameSettingsView(values: generalValues, save: { _ in })
        } else if name == "settings-playback" || name == "settings-playback-cellular" {
            playback
        } else if name.hasPrefix("settings-downloads") {
            // `settings-downloads-remove`: Delete All Downloads' question.
            DownloadsSettingsView(model: downloads, confirming: name == "settings-downloads-remove")
        } else if name.hasPrefix("settings-servers") || name == "settings-certificate-changed" {
            servers
        } else if name.hasPrefix("settings-server-headers") {
            headersPage
        } else {
            server
        }
    }

    private static let person = FirstRunPerson(id: "alex", name: "Alex")
    private var audioSubtitlesDefaults: UserDefaults {
        let ad = name == "settings-audio-description"
        let defaults = UserDefaults(suiteName: ad ? "gallery-settings-audio-description" : "gallery-settings-audio-subtitles")!
        defaults.register(defaults: [Preferences.Key.audioLanguage.rawValue: "eng", Preferences.Key.subtitlesOn.rawValue: true,
            Preferences.Key.preferAudioDescription.rawValue: ad])
        return defaults
    }
    private var idiom: DeviceIdiom { DeviceIdiom.current }

    private var generalValues: GeneralSettingsPresentation {
        let device = idiom.name
        let name = "Alex's \(device)"
        return GeneralSettingsPresentation(customName: name,
            identity: ClientIdentity(deviceID: "gallery", deviceName: name), defaultName: device, idiom: idiom)
    }
    private var general: some View {
        GeneralSettingsView(values: generalValues,
            namePage: AnyView(DeviceNameSettingsView(values: generalValues, save: { _ in })), cacheSize: { 214_000_000 })
    }
    private var integrations: some View {
        let states: [String: ConnectionState] = ["settings-integrations-signed-out": .signedOut, "settings-integrations-offline": .notReachable]
        let status = states[name] ?? .connected
        return IntegrationsSettingsPage(values: IntegrationsValues(seerrAddress: URL(string: "https://seerr.example.com"), seerrStatus: status,
                trakt: traktSignedIn ? .signedIn(username: "alex") : .signedOut),
            openSeerr: { connecting = true }, traktPage: AnyView(traktPage),
            traktSignIn: { traktSignedIn = true; return nil })
            .sheet(isPresented: $connecting) {
                SeerrConnectSheet(savedAddress: "https://seerr.example.com", saved: true, connect: { _, _, _, _, _ in nil }, disconnect: {}, method: .key)
            }
    }
    private var traktPage: some View {
        TraktSettingsPage(username: "alex",
            lists: TraktListsScreen(lists: LibrarySamples.traktLists,
                destination: { AnyView(LibraryGalleryDestination(destination: .traktList($0), screen: "")) }),
            watchlistRequests: watchlistRequests, signOut: { traktSignedIn = false })
    }

    private var watchlistRequests: WatchlistRequestSettings {
        let options = LibrarySamples.watchlistRequestOptions
        let backlog = 4
        return WatchlistRequestSettings(enabled: requestWatchlist, backlogCount: backlog, options: options,
            settled: true, destination: { type in
                watchlistDestinations[type] ?? (type == .movie
                    ? options[type].flatMap { WatchlistRequests.rows(for: type, options: $0).dropFirst().first?.id }
                    : .automatic)
            }, setDestination: { watchlistDestinations[$1] = $0 }, setEnabled: { value, _ in requestWatchlist = value }, retry: {},
            asking: name == "settings-trakt-requests-ask" ? backlog : nil)
    }
    private var playback: some View { PlaybackSettingsView(step: step, change: { step = $0 }, servers: serverRows) }
    private var servers: some View {
        // `settings-servers-signed-out`: Edinburgh's session ended, Sign In… under it.
        ServersSettingsView(values: name == "settings-servers-one" ? [serverRows[0]] : serverRows,
            destination: { _ in AnyView(server) }, add: { addingServer = Self.makeAddServer() })
            .environment(\.signInAgain) { _ in
                if trouble["edinburgh"] == .loginPage { path.append("settings-server-headers") } else { question = Self.changedCertificate }
            }
            .asksAboutCertificate($question) { _ in }
            .sheet(item: $addingServer) { flow in
                TouchFirstRunView(model: flow.model, servers: [], serverAdded: { addingServer = nil })
                    .environment(\.openURL, OpenURLAction { _ in .handled })
                    .task {
                        guard name.hasPrefix("settings-add-server-"), flow.model.step == .chooseServer else { return }
                        if name == "settings-add-server-headers" {
                            // Chosen from the list, and behind a login page: the form comes up, and no keyboard over it.
                            flow.model.selectedServer = DiscoveredServer(id: "gallery", name: "Cardiff",
                                address: URL(string: "https://\(AddServerGalleryTransport.blocked)")!)
                            return await flow.model.next()
                        }
                        flow.model.go(to: .enterAddress)
                        if name == "settings-add-server-error" {
                            // Nothing is at that path, and twice brings Share Diagnostics.
                            flow.model.address = "http://wrong.local:8096/none"
                            await flow.model.next()
                            return await flow.model.next()
                        }
                        // Done and Away sign in at a home-only address, so Signed In offers the away one.
                        let signsIn = name == "settings-add-server-done" || name == "settings-add-server-away"
                        flow.model.address = signsIn ? "http://192.168.1.20:8096" : "https://jellyfin.example.com"
                        await flow.model.next()
                        guard flow.model.step == .username else { return }
                        if name == "settings-add-server-quick-connect" { flow.model.go(to: .quickConnect) }
                        guard signsIn else { return }
                        flow.model.username = "Alex"
                        flow.model.password = "gallery"
                        await flow.model.submitCredentials()
                        if name == "settings-add-server-away", flow.model.step == .signedIn { flow.model.addAwayAddress() }
                    }
            }
    }
    private var server: some View {
        ServerSettingsView(values: serverRows[0], showSignOut: name == "settings-sign-out",
            loadingVersion: name == "settings-server-version-loading", lastReached: .now.addingTimeInterval(-120), rename: { _ in },
            addAddress: { addingAddress = true }, removeAddress: { url in addedAddresses.removeAll { $0 == url } },
            requestSignOut: {}, confirmSignOut: {}, cancelSignOut: {}, headersPage: { AnyView(headersPage) })
            .sheet(isPresented: $addingAddress) {
                AddressGallerySheet(model: makeAddressModel())
            }
    }
    private var headersPage: some View {
        CustomHeadersPage(account: Self.edinburgh, problem: name == "settings-server-headers-refused" ? ServerAccessWords.headersRefused : nil,
            save: { _ in nil })
    }
    private static let changedCertificate = CertificateQuestion(url: edinburgh.baseURL, certificate: FirstRunGalleryView.sampleCertificate,
        again: true)
    /// `settings-servers-blocked`, `settings-servers-certificate`: only the person can put Edinburgh right.
    private var trouble: [String: ServerTrouble] {
        switch name {
        case "settings-servers-blocked": ["edinburgh": .loginPage]
        case "settings-servers-certificate", "settings-certificate-changed": ["edinburgh": .certificate(FirstRunGalleryView.sampleCertificate)]
        default: [:]
        }
    }
    private func page(_ page: SettingsPresentation.Page) -> AnyView {
        switch page {
        case .appearance: AnyView(appearance)
        case .home: AnyView(homeSettings)
        case .library: AnyView(librarySettings)
        case .general: AnyView(general)
        case .servers: AnyView(servers)
        case .playback: AnyView(playback)
        case .downloads: AnyView(DownloadsSettingsView(model: downloads))
        case .audioSubtitles: AnyView(AudioSubtitlesSettingsView().defaultAppStorage(audioSubtitlesDefaults))
        case .integrations: AnyView(integrations)
        }
    }
    /// `settings-appearance-no-library`: nothing loaded yet, or an empty library.
    private var appearance: some View {
        let empty = name == "settings-appearance-no-library"
        // No sample art with no library: its tiles are the grey ones Library shows while it loads.
        return AppearanceSettingsView(episodeArtwork: $browse.episodeArtwork,
            posters: empty ? [] : (LibrarySamples.movies + LibrarySamples.shows).map {
                LibraryPoster($0, servers: LibrarySamples.servers, down: [])
            })
            .transformEnvironment(\.images) { if !empty { $0 = GalleryImages(posters: true).source } }
    }
    private var homeSettings: some View {
        HomeRowsSettingsView(rows: $browse.home, hideWatched: $browse.hideWatchedRecentlyAdded, options: {
            Self.libraries.map { HomePin(.library($0.id), title: $0.name) }
                + [HomePin(.genre("Drama"), title: "Drama"),
                   HomePin(.collection(LibraryID(server: "bristol", item: "collection")), title: "The Long Voyage Collection")]
        })
    }

    private var librarySettings: some View {
        LibraryPreferencesView(values: $browse, libraries: Self.libraries, servers: [("bristol", "Bristol"), ("edinburgh", "Edinburgh")]) { id, shown in
            if shown { browse.hiddenLibraries.remove(id) } else { browse.hiddenLibraries.insert(id) }
        }
    }

    private var bristolAccount: Account {
        var bristol = Account(serverID: "bristol", serverName: "Bristol", baseURL: URL(string: "http://bristol.local:8096")!,
            userID: "alex", userName: "Alex", primaryImageTag: nil)
        bristol.addresses += addedAddresses
        return bristol
    }

    private func makeAddressModel() -> FirstRunModel {
        let model = FirstRunModel(start: .signedIn, identity: .init(deviceID: "gallery", deviceName: "Gallery"),
            transport: AddressGalleryTransport(), prefs: .shared, discover: nil, sleep: { _ in }, signedIn: { _, _ in },
            addAddress: { url, _ in if !bristolAccount.addresses.contains(url) { addedAddresses.append(url) } },
            finish: {}, openSignInPage: { SystemSignInPage($0) })
        model.addAwayAddress(for: bristolAccount)
        if name == "settings-add-address-error" { model.address = "other.example.com" }
        return model
    }

    private static func makeAddServer() -> SettingsFirstRun {
        // The server `AddServerGalleryTransport` answers as.
        let found = DiscoveredServer(id: "gallery", name: "Cardiff", address: URL(string: "http://192.168.1.20:8096")!)
        let model = FirstRunModel(start: .chooseServer, identity: .init(deviceID: "gallery", deviceName: "Gallery"),
            transport: AddServerGalleryTransport(),
            prefs: Preferences(defaults: UserDefaults(suiteName: "gallery-add-server")!), discover: { _, _ in [found] },
            sleep: { try? await Task.sleep(for: $0) }, signedIn: { _, _ in }, finish: {},
            openSignInPage: { SystemSignInPage($0) })
        return SettingsFirstRun(model: model)
    }

    private static let edinburgh = Account(serverID: "edinburgh", serverName: "Edinburgh", baseURL: URL(string: "https://edinburgh.example.com")!,
        userID: "alex", userName: "Alex", primaryImageTag: nil)
    private var serverRows: [SettingsServerPresentation] {
        SettingsServerPresentation.rows(accounts: [bristolAccount, Self.edinburgh],
            disconnected: name == "settings-servers-one-down" ? ["edinburgh"] : [], versions: name.hasPrefix("settings-server-version-") ? [:] : ["bristol": "12.4.0"],
            signedOut: name == "settings-servers-signed-out" ? ["edinburgh"] : [], trouble: trouble)
    }
}

private struct AddServerGalleryTransport: HTTPTransport {
    /// Where a login page answers.
    static let blocked = "cardiff.example.com"

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let (status, body) = switch url.path {
        case _ where url.host() == Self.blocked: (302, "")
        case "/System/Info/Public": (200, #"{"Id":"gallery","ServerName":"Cardiff","Version":"12.4.0"}"#)
        case "/Users/Public": (200, #"[{"Id":"alex","Name":"Alex","HasPassword":true},{"Id":"sam","Name":"Sam","HasPassword":true}]"#)
        case "/Branding/Configuration": (200, #"{"LoginDisclaimer":"<a href='/sso/OID/start/pocket-id'>Sign In with Pocket ID</a>"}"#)
        case "/QuickConnect/Enabled": (200, "true")
        case "/Users/AuthenticateByName":
            (200, #"{"User":{"Name":"Alex","ServerId":"gallery","Id":"alex"},"AccessToken":"gallery","ServerId":"gallery"}"#)
        case "/QuickConnect/Initiate", "/QuickConnect/Connect": (200, #"{"Authenticated":false,"Secret":"gallery","Code":"123456"}"#)
        default: (401, "")
        }
        return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

/// Keeps the model it opened with: made anew each time the page under it redrew, it lost the error it is there to show.
private struct AddressGallerySheet: View {
    @State var model: FirstRunModel
    var body: some View {
        AddAddressSettingsSheet(model: model)
            .task { if model.address == "other.example.com", model.addressState == .idle { await model.next() } }
    }
}

private struct AddressGalleryTransport: HTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let id = url.host() == "other.example.com" ? "edinburgh" : "bristol"
        let info = PublicSystemInfo(id: id, serverName: id.capitalized, version: "12.4.0")
        return (try JSONEncoder().encode(info), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

/// Switch User with Alex and Sam: Settings pushes it, and so does the foot of Library.
struct SwitchUserGalleryPage: View {
    @State private var current = "Alex"
    @State private var signedOut: Set<String> = []
    var body: some View {
        SwitchUserPage(people: [SwitchUserPerson(name: "Alex", servers: "Bristol and Edinburgh", current: current == "Alex"),
            SwitchUserPerson(name: "Sam", servers: "Bristol", current: current == "Sam")].filter { !signedOut.contains($0.id) },
            servers: [("bristol", "Bristol"), ("edinburgh", "Edinburgh")], choose: { current = $0 }, addUser: { _ in },
            signOutWords: { .signOut($0.name, of: $0.servers, deletingDownloadsOn: DeviceIdiom.current.name) },
            signOut: { signedOut.insert($0.id) }, owner: "Alex")
    }
}
#endif
#endif
