#if os(iOS)
import AuthenticationServices
import KinofinKit
import KinofinModels
import SwiftUI
import UIKit

struct RemoteSettingsView: View {
    @Environment(SettingsModel.self) private var settings
    @Environment(HomeModel.self) private var home
    @Environment(TouchBrowsePreferences.self) private var browse: TouchBrowsePreferences?
    @Environment(TouchDownloads.self) private var downloads: TouchDownloads?
    /// The sheet's own: Settings is its stack's first page.
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SettingsHomeView(values: settings.presentation(version: KinofinInfo.version), destination: Self.page,
            switchUser: AnyView(RemoteSwitchUserPage(closeSettings: { dismiss() })), diagnostics: { await Self.diagnostics(home) },
            resetSettings: { Task { await settings.resetTouchSettings(browse: browse, downloads: downloads) } })
            .onChange(of: settings.lastSignOuts) { dismiss() }
    }

    /// The servers by number and version, how the last title played, and this run's errors with every server address
    /// and token scrubbed out (`DiagnosticsReport`). No names, addresses, accounts or tokens. A gallery has no `home`,
    /// and no servers.
    static func diagnostics(_ home: HomeModel?, play: LastPlayback? = DiagnosticsReport.lastPlay()) async -> String {
        let clients = home?.servers.map(\.client) ?? []
        return await DiagnosticsReport.make(servers: clients, hosts: home.map(diagnosticHosts) ?? [], play: play)
    }

    /// Every address a server was reached at, not only the one in use (a home and an away address), as the Mac does.
    static func diagnosticHosts(_ home: HomeModel) -> [String] {
        home.servers.flatMap { ServerAddress.names(in: $0.client.baseURL) } + AccountStore.savedHosts()
    }

    static func page(_ page: SettingsPresentation.Page) -> AnyView {
        switch page {
        case .general: AnyView(RemoteGeneralSettingsView())
        case .servers: AnyView(RemoteServersSettingsView())
        case .playback: AnyView(RemotePlaybackSettingsView())
        case .downloads: AnyView(RemoteDownloadsSettingsView())
        case .audioSubtitles: AnyView(RemoteAudioSubtitlesSettingsView())
        case .integrations: AnyView(RemoteIntegrationsView())
        case .appearance: AnyView(RemoteAppearanceSettingsView())
        case .home: AnyView(RemoteBrowseSettings(editingHome: true))
        case .library: AnyView(RemoteBrowseSettings(editingHome: false))
        }
    }
}

private struct RemoteAppearanceSettingsView: View {
    @Environment(TouchBrowsePreferences.self) private var preferences
    @Environment(HomeModel.self) private var home

    var body: some View {
        @Bindable var preferences = preferences
        // What Home already has, saved from the last run when offline: the same titles as Library's Recently Added. The
        // preview stands on their pictures at Home's size until its own, larger ones are in.
        AppearanceSettingsView(episodeArtwork: $preferences.values.episodeArtwork,
            posters: LibraryPresentation(snapshot: home.projectedSnapshot, servers: home.servers, down: home.failingIDs,
                visibility: preferences.visibility).recent ?? [])
    }
}

/// Switch User, live: Settings pushes it under the person.
struct RemoteSwitchUserPage: View {
    var closeSettings: (@MainActor () -> Void)? = nil
    @Environment(SettingsModel.self) private var settings
    @Environment(SignedInAccounts.self) private var accounts
    @Environment(TouchDownloads.self) private var downloads: TouchDownloads?
    @Environment(TouchPlayback.self) private var playback: TouchPlayback?
    @Environment(TraktModel.self) private var trakt: TraktModel?
    @Environment(SeerrModel.self) private var seerr: SeerrModel?
    @State private var flow: SettingsFirstRun?

    var body: some View {
        SwitchUserPage(people: settings.people, servers: settings.serverRows.map { ($0.id, $0.name) },
            choose: { name in
                Task { await accounts.switchUser(to: name) }
            }, addUser: addUser,
            signOutWords: {
                settings.signOutWords(
                    $0, downloads: downloads, device: DeviceIdiom.current.name, trakt: trakt, seerr: seerr)
            },
            signOut: { person in
                // A title of theirs in Picture in Picture closes first, as on the Mac: its server and Trakt hear where
                // it stopped while the sign-ins still work. Anybody's TV channel that is on its way back is waited for.
                let ends = playback?.closing(plays: person.name == accounts.currentPerson)
                let closing = ends.map { ends in
                    Task {
                        await ends.value
                        await trakt?.lastScrobble?.value
                    }
                }
                Task { await settings.signOut(person, downloads: downloads, after: closing) }
            }, closeSettings: closeSettings)
            .sheet(item: $flow) { value in SettingsFirstRunSheet(flow: value) }
    }

    private func addUser(_ serverID: String) {
        flow = SettingsFirstRun.signIn(to: serverID, newPerson: true, accounts: accounts, finish: { flow = nil })
    }
}

private struct RemoteAudioSubtitlesSettingsView: View {
    @Environment(HomeModel.self) private var home

    var body: some View {
        AudioSubtitlesSettingsView(still: home.snapshot?.hero.first.flatMap { HomeWords.picture(item: $0, kind: .backdrop, servers: home.servers, width: 800) })
    }
}

/// Integrations, live: Seerr's row checks it each time its sheet closes, as the Mac's does; Trakt signs in through the
/// system's web sheet.
private struct RemoteIntegrationsView: View {
    @Environment(SignedInAccounts.self) private var accounts
    @Environment(SeerrModel.self) private var seerr
    @Environment(TraktModel.self) private var trakt
    @Environment(\.webAuthenticationSession) private var session
    @State private var editing = false
    @State private var status: ConnectionState?
    @State private var seerrUsesAPIKey = false
    @State private var disconnected = 0
    @State private var connected = 0

    var body: some View {
        IntegrationsSettingsPage(values: IntegrationsValues(seerrAddress: seerr.seerrAddress,
                seerrStatus: status, trakt: trakt.state),
            openSeerr: {
                Task {
                    seerrUsesAPIKey = await seerr.usesAPIKey()
                    editing = true
                }
            }, traktPage: AnyView(RemoteTraktSettingsPage()),
            traktSignIn: {
                await trakt.signIn { url, scheme in
                    // The browser can still be signed in there as somebody else who uses Kinofin here, or who did.
                    try await session.authenticate(
                        using: url, callbackURLScheme: scheme, preferredBrowserSession: .ephemeral)
                }
            })
            .sheet(isPresented: $editing) {
                SeerrConnectSheet(savedAddress: seerr.seerrAddress?.absoluteString ?? "", saved: seerr.seerrAddress != nil,
                    likelyName: accounts.savedAccounts.first?.userName ?? "",
                    connect: { address, method, name, password, key in
                        let problem = await seerr.connectSeerr(address: address, method: method, name: name, password: password, key: key)
                        if problem == nil, !Task.isCancelled { connected += 1 }
                        return problem
                    }, disconnect: {
                        disconnected += 1
                        await seerr.disconnectSeerr()
                    }, method: seerrUsesAPIKey ? .key : .jellyfin)
            }
            .touchHaptic(.success, trigger: connected)
            .touchHaptic(.warning, trigger: disconnected)
            .task(id: editing) {
                guard !editing else { return }
                status = nil
                let checked = await seerr.checkSeerr()
                if !Task.isCancelled { status = checked.status }
            }
            .task { await trakt.load() }
    }
}

extension EnvironmentValues {
    @Entry public var prepareWatchlistEnable: (@MainActor () async -> Int?)? = nil
}

private struct RemoteTraktSettingsPage: View {
    @Environment(TraktModel.self) private var trakt
    @Environment(SeerrModel.self) private var seerr
    @Environment(WatchlistRequests.self) private var requests
    @Environment(\.prepareWatchlistEnable) private var prepareWatchlistEnable
    @State private var checkingWatchlist = true

    var body: some View {
        TraktSettingsPage(username: trakt.token?.username,
            lists: RemoteTraktLists().task { await trakt.refreshLists() }, watchlistRequests: watchlistRequests, signOut: trakt.signOut)
            .task { await trakt.refreshPluginChecks() }
            .task {
                checkingWatchlist = true
                defer { if !Task.isCancelled { checkingWatchlist = false } }
                guard await seerr.client() != nil, !Task.isCancelled else { return }
                async let profiles = seerr.loadRequestOptions(refresh: true)
                await trakt.start()
                _ = await profiles
            }
    }

    private var watchlistRequests: WatchlistRequestSettings? {
        guard seerr.hasSeerr == true else { return nil }
        return WatchlistRequestSettings(enabled: requests.enabled, backlogCount: checkingWatchlist ? nil : requests.backlogCount,
            options: seerr.requestOptions, settled: seerr.profilesSettled, destination: { requests.destination(for: $0) },
            setDestination: { requests.setDestination($0, for: $1) }, setEnabled: requests.setEnabled, retry: {
                await seerr.loadRequestOptions(refresh: true)
                requests.schedule()
            }, prepare: !checkingWatchlist && trakt.watchlistEligible && trakt.token?.username != nil && seerr.userID != nil
                ? prepareWatchlistEnable : nil)
    }
}

private struct RemotePlaybackSettingsView: View {
    @Environment(SettingsModel.self) private var settings
    @Environment(HomeModel.self) private var home

    var body: some View {
        PlaybackSettingsView(step: settings.seekStep, change: settings.setSeekStep,
            servers: settings.serverRows(home: home))
    }
}

private struct RemoteGeneralSettingsView: View {
    @Environment(SettingsModel.self) private var settings

    var body: some View {
        GeneralSettingsView(values: settings.general(idiom: DeviceIdiom.current),
            namePage: AnyView(RemoteDeviceNameSettingsView()),
            cacheSize: { await TouchPictures.byteCount() }, clearCache: { await TouchPictures.removeAll() })
    }
}

private struct RemoteDeviceNameSettingsView: View {
    @Environment(SettingsModel.self) private var settings

    var body: some View {
        DeviceNameSettingsView(values: settings.general(idiom: DeviceIdiom.current),
            save: { name in Task { await settings.setDeviceName(name) } })
    }
}

struct SettingsFirstRun: Identifiable {
    let id = UUID()
    let model: FirstRunModel

    /// First run's sign-in on a server already here: password, Quick Connect or SSO. Signed out of it, the person's
    /// name is filled in, the new session replaces the ended one and the servers reload in place (Settings › Servers,
    /// Home). `newPerson`: Add User, who is switched to once they are in, as on the Mac.
    @MainActor static func signIn(to serverID: String, newPerson: Bool = false, accounts: SignedInAccounts,
        finish: @escaping @MainActor () -> Void) -> SettingsFirstRun? {
        guard let account = accounts.savedAccounts.first(where: { $0.serverID == serverID }) else { return nil }
        let model = accounts.makeFirstRun(from: .username, newPerson: newPerson, openSignInPage: { SystemSignInPage($0) }, finish: finish)
        model.signIn(to: account, as: newPerson ? "" : account.userName)
        Task { await model.checkServer() }
        return SettingsFirstRun(model: model)
    }

    @MainActor static func awayAddress(for account: Account, accounts: SignedInAccounts) -> SettingsFirstRun {
        let model = accounts.makeFirstRun(from: .signedIn, openSignInPage: { SystemSignInPage($0) }, finish: {})
        model.addAwayAddress(for: account)
        return SettingsFirstRun(model: model)
    }
}

struct SettingsFirstRunSheet: View {
    @Environment(SignedInAccounts.self) private var accounts
    let flow: SettingsFirstRun

    var body: some View {
        // Add Server's sheet for Sign In and Add User too, as the Mac has one for all three.
        TouchFirstRunView(model: flow.model, servers: accounts.servers, serverAdded: { Task { await flow.model.next() } })
    }
}

private struct RemoteServersSettingsView: View {
    @Environment(SettingsModel.self) private var settings
    @Environment(SignedInAccounts.self) private var accounts
    @Environment(HomeModel.self) private var home
    @State private var signedOut = 0
    @State private var addingServer: SettingsFirstRun?

    var body: some View {
        ServersSettingsView(values: settings.serverRows(home: home), destination: { id in
            AnyView(RemoteServerSettingsView(serverID: id, didConfirmSignOut: { signedOut += 1 }))
        }, add: {
            let model = accounts.makeFirstRun(from: .chooseServer, openSignInPage: { SystemSignInPage($0) }, finish: {})
            addingServer = SettingsFirstRun(model: model)
        }, checking: home.health.checking)
        .modifier(SignInAgain())
        // Signed In's page says what the old "Server Added" alert did (home-only address, a sign-in not saved) and
        // offers the away address itself, so Done only closes.
        .sheet(item: $addingServer) { value in
            TouchFirstRunView(model: value.model, servers: accounts.servers, serverAdded: { addingServer = nil })
        }
        .touchHaptic(.warning, trigger: signedOut)
        .task { await home.health.check() }
        .refreshable { await home.health.check() }
    }
}

private struct RemoteServerSettingsView: View {
    @Environment(SettingsModel.self) private var settings
    @Environment(SignedInAccounts.self) private var accounts
    @Environment(HomeModel.self) private var home
    @Environment(TouchDownloads.self) private var downloads: TouchDownloads?
    @Environment(TouchPlayback.self) private var playback
    @Environment(TraktModel.self) private var trakt: TraktModel?
    @Environment(SeerrModel.self) private var seerr: SeerrModel?
    @Environment(\.dismiss) private var dismiss
    let serverID: String
    let didConfirmSignOut: @MainActor () -> Void
    @State private var addressFlow: SettingsFirstRun?
    /// From the confirmation until the page is gone: it always goes, with its spinner still turning.
    @State private var signingOut = false
    /// The server as it last was: signed out, it's gone before the page is, which slid away empty.
    @State private var last: SettingsServerPresentation?
    @State private var reached: Date?

    var body: some View {
        let current = settings.serverRows(home: home).first { $0.id == serverID }
        Group {
            if let values = current ?? last {
                // A download can't play without its server's sign-in: they go with it, and the question says so.
                let saved = downloads?.downloads.filter { $0.manifest.serverID == serverID } ?? []
                let people = accounts.allAccounts.filter { $0.serverID == serverID }
                ServerSettingsView(values: values, loadingVersion: settings.loadingVersions.contains(serverID),
                    lastReached: signingOut ? reached : home.health.lastReached[serverID], rename: { name in Task { await settings.rename(server: serverID, to: name) } }, addAddress: {
                    guard let account = accounts.savedAccounts.first(where: { $0.serverID == serverID }) else { return }
                    addressFlow = SettingsFirstRun.awayAddress(for: account, accounts: accounts)
                }, removeAddress: { url in Task { await accounts.removeAddress(url, fromServer: serverID) } },
                    requestSignOut: { settings.requestSignOut(accountID: values.accountID) },
                    confirmSignOut: {
                        // A title it plays in Picture in Picture closes first, as on the Mac.
                        let closing = playback.closing(on: serverID).map { ends in
                            Task {
                                await ends.value
                                await trakt?.lastScrobble?.value
                            }
                        }
                        if settings.confirmSignOut(after: closing) != nil {
                            signingOut = true
                            reached = home.health.lastReached[serverID]
                            // Its keep rules go too, and nothing is marked declined: signing in again starts clean.
                            downloads?.signedOut(serverID: serverID)
                            didConfirmSignOut()
                        }
                    }, cancelSignOut: settings.cancelSignOut, signingOut: signingOut,
                    signOutMessage: values.signOutMessage(
                        people: people.count, hasDownloads: !saved.isEmpty, device: DeviceIdiom.current.name,
                        also: accounts.alsoSignedOut(with: people, trakt: trakt, seerr: seerr)),
                    headersPage: headersPage)
                    .modifier(SignInAgain())
            }
        }
        .task(id: serverID) { await settings.loadVersion(serverID: serverID) }
        .onChange(of: current, initial: true) { _, current in if let current { last = current } else { dismiss() } }
        .sheet(item: $addressFlow) { AddAddressSettingsSheet(model: $0.model) }
    }

    private func headersPage() -> AnyView {
        AnyView(Group {
            if let account = accounts.savedAccounts.first(where: { $0.serverID == serverID }) {
                CustomHeadersPage(account: account) { await accounts.setHeaders($0, server: serverID) }
            }
        })
    }
}
#endif
