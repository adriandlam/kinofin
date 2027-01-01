import CoreSpotlight
@preconcurrency import DeclaredAgeRange
import Foundation
import KinofinKit
import KinofinModels
import KinofinMPV
import KinofinTouch
import SwiftUI

@main
struct KinofinApp: App {
    @UIApplicationDelegateAdaptor(TouchAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var away: TouchAway
    @State private var remote: RemoteModel
    @State private var signedInAccounts: SignedInAccounts
    @State private var settings: SettingsModel
    @State private var settingsSync: SettingsSync
    @State private var home: HomeModel
    @State private var library: LibraryBrowseModel
    @State private var browsePreferences: TouchBrowsePreferences
    @State private var search: LibrarySearchModel
    @State private var seerr: SeerrModel
    @State private var trakt: TraktModel
    @State private var watchlistRequests: WatchlistRequests
    @State private var downloads: TouchDownloads
    @State private var playback = TouchPlayback()
    @State private var spotlight = TouchSpotlight()

    init() {
        // A Live Activity can start the app before the phone's first unlock after a restart, when no file opens. Going on
        // would show everyone signed out until the app is next quit, so it ends here and the next start finds them.
        if AccountStore.isLocked() { exit(0) }
        AccountStore.forgetLastInstall(keychain: LoginKeychain())
        Engines.mpv = MPVEngine.make
        // The phone defaults to 10 s; the shared preference keeps the Mac's 5 s default.
        UserDefaults.standard.register(defaults: [Preferences.Key.seekStep.rawValue: Preferences.Default.touchSeekStep])
        TouchBrowsePreferences.splitSaved(in: .standard)
        let settingsSync = SettingsSync.live()
        settingsSync.refresh()
        _settingsSync = State(initialValue: settingsSync)
        let accounts = AccountStore(credentials: CredentialStore(keychain: LoginKeychain()))
        // After the accounts, which know each server's certificate: a download from one goes on as soon as this is there.
        _downloads = State(initialValue: TouchDownloads.shared)
        let signedIn = SignedInAccounts(accounts: accounts, identity: ClientIdentity.load(), transport: URLSessionTransport(),
            discover: { await ServerDiscovery.discover(timeout: $0, heard: $1) },
            sleep: { try? await Task.sleep(for: $0) })
        let library = LibraryBrowseModel()
        let browsePreferences = TouchBrowsePreferences(sync: settingsSync)
        _browsePreferences = State(initialValue: browsePreferences)
        let home = HomeModel(health: ServerHealth(accounts: signedIn, defaults: .standard))
        home.hidden = { browsePreferences.values.hiddenLibraries }
        // Until a title's servers answer, and while they are away: what was saved beside its downloads draws its page, then
        // the page as it was kept, as on the Mac.
        home.titlePages.saved = SavedTitles(store: TouchDownloads.shared.store, downloads: { TouchDownloads.shared.visible },
            pages: TouchPictures.pages, person: { [weak signedIn] in signedIn?.userID(on: $0) })
        signedIn.pages = TouchPictures.pages
        _home = State(initialValue: home)
        let seerr = SeerrModel(accounts: accounts, transport: URLSessionTransport())
        _search = State(initialValue: LibrarySearchModel(held: { [weak library, weak home] in library?.heldWhileTyping(home: home?.snapshot) },
            renew: { [weak library, weak home] in await library?.renew($0, failing: home?.failingIDs ?? []) },
            servers: { [weak home] in (home?.servers ?? [], home?.failingIDs ?? []) },
            project: { [weak home] in home?.projectWatched($0) ?? $0 },
            seerr: { [weak seerr] in await seerr?.client() }, visibility: { browsePreferences.visibility },
            clips: { [weak home] in home?.mayHaveClips($0) ?? true }))
        let trakt = TraktModel(app: TraktApp.fromBundle(),
            secret: { [weak signedIn] in await signedIn?.secret(for: TraktRules.secretKey) },
            setSecret: { [weak signedIn] in await signedIn?.setSecret($0, for: TraktRules.secretKey) },
            transport: URLSessionTransport(), servers: { [weak signedIn] in signedIn?.servers ?? [] })
        seerr.traktScores = { [weak trakt] in await trakt?.loadScores($0) }
        signedIn.onSignOut = { [weak trakt, weak seerr] gone, nobodyLeft in
            for person in gone { await trakt?.signOut(person) }
            guard nobodyLeft else { return }
            await seerr?.disconnectSeerr()
            // Nothing of the library stays after the last one, as on the Mac.
            await TouchPictures.removeAll()
        }
        _seerr = State(initialValue: seerr)
        _trakt = State(initialValue: trakt)
        let watchlistRequests = WatchlistRequests(seerr: seerr) { [weak trakt] in
            (trakt?.token?.username, trakt?.signInSession ?? 0)
        }
        trakt.onConfirmedWatchlist = { [weak watchlistRequests] in watchlistRequests?.observeWatchlist($0) }
        // Not by `signedIn`: with two people on Trakt a switch leaves it true, and the last one's list stayed.
        trakt.onSignOut = { [weak home] in home?.showWatchlist(nil, held: []) }
        _watchlistRequests = State(initialValue: watchlistRequests)
        _library = State(initialValue: library)
        let playback = TouchPlayback(serverSpeed: ServerSpeed(prefs: .shared))
        playback.whyItCantPlay = { [weak home] item in
            let ids = item.copies.map(\.serverID)
            guard let home, let why = await home.whyItCantPlay(on: ids) else { return nil }
            return (why, home.mayPlayLater(on: ids))
        }
        _playback = State(initialValue: playback)
        _signedInAccounts = State(initialValue: signedIn)
        let away = TouchAway(accounts: signedIn, home: home, library: library, playback: playback)
        let remote = away.remote
        let shown: @MainActor ([MergedItem]) -> [MergedItem] = { [weak home, weak signedIn] items in
            // Started for Shortcuts or Siri, Kinofin has no window, whose view alone says whose hidden libraries count.
            if let signedIn { browsePreferences.select(signedIn.currentPerson) }
            return browsePreferences.visibility.items(items).map { home?.projectWatched($0) ?? $0 }
        }
        (playback.shown, remote.shown) = (shown, shown)
        remote.channelServers = { [weak playback] in playback?.channelServers ?? [] }
        _remote = State(initialValue: remote)
        _away = State(initialValue: away)
        let settings = SettingsModel(accounts: signedIn, remote: remote, defaults: .standard)
        _settings = State(initialValue: settings)
        settingsSync.onChange = { [weak browsePreferences, weak settings] in
            browsePreferences?.reload()
            settings?.reload()
        }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                if let gallery = TouchGallery(arguments: ProcessInfo.processInfo.arguments) {
                    gallery
                } else {
                    root
                }
                #else
                root
                #endif
            }
        }
        .commands { TouchCommands() }
    }

    private func targetsChanged(_ old: [RememberedTargetEntry], _ new: [RememberedTargetEntry]) {
        Task { await away.sync() }
        // Siri learns the devices a "Pause <device>" phrase can name only when told to look again.
        if old.map(\.target.name) != new.map(\.target.name) { KinofinShortcuts.updateAppShortcutParameters() }
    }

    private func matchTraktLibrary(preparingEnable: Bool = false) async {
        await WatchlistShelf.update(trakt: trakt, library: library, home: home, accounts: signedInAccounts,
            requests: watchlistRequests, preparingEnable: preparingEnable) {
            if seerr.userID == nil { await seerr.loadRequestOptions() }
        }
    }

    private func openTitleLink(_ url: URL) {
        Task {
            do { try await away.open(url) }
            // A Spotlight result, notification or widget isn't a "link" to the person: said as what went wrong.
            // Jellyfin answers 404 for a title that is gone, and 400 for an ID it could never have had.
            catch AwayError.unavailable, JellyfinError.server(status: 404), JellyfinError.server(status: 400) { away.issue = "This title isn’t available." }
            catch { away.issue = await home.whyItCantPlay(on: KinofinLink(url: url).map { [$0.serverID] } ?? []) ?? "Couldn’t reach the server." }
        }
    }

    private func updateSpotlight() {
        let servers = signedInAccounts.servers
        let matchingHome = GridRules.accountIDs(servers) == GridRules.accountIDs(home.servers)
        // Titles are in the iPhone's search. No switch here: iOS Settings has "Show Content in Search" for every app.
        spotlight.update(enabled: true, accounts: servers, home: matchingHome ? home.spotlightSnapshot : nil,
            library: library, downloads: downloads, visibility: browsePreferences.visibility)
    }

    /// With a connection lost too, covered counts as left: its next try can be half a minute off.
    private var inFront: Bool {
        home.isInFront(
            active: scenePhase == .active, covered: scenePhase == .inactive && remote.disconnectedServerIDs.isEmpty)
    }

    private var root: some View {
        TouchAppRootView()
            .padTarget()
            // Only titles and Now Playing. A link that approves another device's sign-in (`ApproveLink`) isn't opened until a
            // TV shows them: any page could send one, and one tap gave its sender the person's whole account.
            .onOpenURL { url in if KinofinLink(url: url) != nil || NowPlayingLink.matches(url) { openTitleLink(url) } }
            .onContinueUserActivity(CSSearchableItemActionType) { activity in
                guard let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return }
                Task {
                    await signedInAccounts.load()
                    guard let link = SpotlightTitle.link(for: identifier,
                        users: TouchSpotlight.users(signedInAccounts.servers)) else { return }
                    openTitleLink(link.url)
                }
            }
            .onChange(of: appDelegate.downloadLink, initial: true) { _, url in
                if let url { openTitleLink(url); appDelegate.downloadLink = nil }
            }
            .phonePlayer(playback) {
                home.titlePages.expire()
                async let lists: Void = library.played()
                // One asked as the title went into Picture in Picture doesn't have where it was left.
                await home.settled()
                await home.refresh()
                await lists
            }
            .environment(away)
            .onChange(of: signedInAccounts.phase) { _, _ in Task { await away.sync() } }
            .modifier(DeviceReports(remote: remote, changed: targetsChanged))
            .modifier(AgeRangeQuestion())
            .modifier(
                RemoteListening(
                    remote: remote, playback: playback, inFront: inFront, inBackground: scenePhase == .background)
            )
            .onChange(of: remote.playingItems) { _, _ in Task { await away.sync() } }
            // The issue is the title: it says what happened (alerts.md › Content), where the app's name said nothing.
            .alert(away.issue ?? "", isPresented: Binding(get: { away.issue != nil }, set: { if !$0 { away.issue = nil } })) { Button("OK", role: .cancel) { away.issue = nil } }

            .environment(downloads)
            .environment(playback)
            .environment(remote)
            .environment(signedInAccounts)
            .environment(settings)
            .environment(home)
            .environment(library)
            .environment(browsePreferences)
            .environment(\.inFront, inFront)
            .onChange(of: signedInAccounts.currentPerson, initial: true) { last, person in
                browsePreferences.select(person)
                let switched = last != nil && last != person
                Task {
                    await trakt.follow(person)
                    if switched { await trakt.start() }
                }
                guard switched else { return }
                // A film in Picture in Picture was the last person's: it ends with its place saved as theirs, where
                // what follows it would have played on as the new one.
                Task { await playback.forget(); await away.forget() }
            }
            .task(id: [AnyHashable(signedInAccounts.serversRevision), AnyHashable(browsePreferences.values.hiddenLibraries),
                AnyHashable(home.failingIDs), AnyHashable(home.revision)]) {
                await home.askForShown()
                await browsePreferences.loadVisibility(servers: signedInAccounts.servers, skipping: home.failingIDs)
            }
            .environment(search)
            .environment(seerr)
            .environment(trakt)
            .environment(watchlistRequests)
            .environment(\.prepareWatchlistEnable, {
                await matchTraktLibrary(preparingEnable: true)
                return watchlistRequests.backlogCount
            })
            .task {
                for await path in bitrateNetworkPaths() {
                    if playback.serverSpeed?.path != path {
                        signedInAccounts.askAgain()
                        seerr.askAgain()
                        // Nothing else connects anew when another Wi-Fi is picked in Control Center.
                        if path != nil { remote.reconnect() }
                    }
                    playback.serverSpeed?.path = path
                    home.online = path != nil
                    await home.health.check()
                }
            }
            .onChange(of: home.awayAddresses, initial: true) { _, away in TouchPictures.setAway(away) }
            // Home has just sent what waited and heard what was watched elsewhere: the downloads learn it too.
            .onChange(of: home.isRefreshing) { _, refreshing in if !refreshing { Task { await downloads.learnStates() } } }
            .task {
                downloads.projectWatched = { [weak home = home] in home?.projectWatched($0, server: $1) ?? $0 }
                downloads.pendingChanges = { [weak home = home] in home?.pendingTitleChanges() ?? [] }
                downloads.knownTitles = { [weak home = home, weak library = library] in library?.heldForSearch(home: home?.snapshot) ?? [] }
                home.onChangeSaved = { [weak downloads = downloads] in
                    downloads?.saveChange(server: $0, itemID: $1, $2, includesEpisodes: $3, at: $4)
                }
                playback.downloads = downloads
                playback.pendingChanges = { [weak home = home] in home?.pendingTitleChanges() ?? [] }
                playback.scrobbler = { item, server, user, offline in
                    trakt.scrobbler(for: item, serverID: server, userID: user, offline: offline)
                }
                trakt.offlineSeries = { [weak downloads = downloads] in downloads?.savedSeries(serverID: $0, seriesID: $1) }
                playback.reported = { server, copy, waiting in
                    await home.playbackReport(waiting, server: server, copy: copy)
                }
                await signedInAccounts.start()
                await trakt.start()
            }
            .onChange(of: signedInAccounts.serversRevision, initial: true) { _, _ in
                if signedInAccounts.serversRevision > 0 { updateSpotlight() }
            }
            // A library hidden (or its titles learned) leaves system search too.
            .onChange(of: browsePreferences.visibility) { _, _ in
                if signedInAccounts.serversRevision > 0 { updateSpotlight() }
            }
            // By its titles too: one that arrives while Kinofin is open leaves Home as old as it was.
            .task(id: [
                AnyHashable(home.spotlightSnapshot?.savedAt),
                AnyHashable(home.spotlightSnapshot?.shelves.map { $0.map(\.id) }),
                AnyHashable(library.spotlightRevision), AnyHashable(downloads.quiet),
            ]) {
                guard signedInAccounts.serversRevision > 0 else { return }
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                updateSpotlight()
            }
            .task(id: signedInAccounts.serversRevision) {
                // The launch placeholder must not clear the saved Home before accounts load.
                guard signedInAccounts.serversRevision > 0 else { return }
                library.replaceServers(signedInAccounts.servers)
                downloads.servers = signedInAccounts.servers
                playback.follow(signedInAccounts.servers)
                async let remoteUpdate: Void = remote.replaceServers(signedInAccounts.servers)
                await home.replaceServers(signedInAccounts.servers)
                await downloads.update(servers: signedInAccounts.servers)
                await remoteUpdate
                // The titles and devices Siri phrases name ("Play <title> in Kinofin"), now there are some to name.
                KinofinShortcuts.updateAppShortcutParameters()
                await trakt.refreshPluginChecks(force: false)
            }
            // Home's Trakt Watchlist: each title on the person's list as the library holds it, matched by its outside IDs
            // across Movies and TV Shows; asked again whenever the list changes (a menu's Add or Remove).
            .task(id: [AnyHashable(trakt.watchlist), AnyHashable(trakt.watchlistRevision), AnyHashable(trakt.watchlistFailed),
                AnyHashable(trakt.token?.username), AnyHashable(!trakt.listPins.isEmpty), AnyHashable(library.revision),
                AnyHashable(seerr.accountID), AnyHashable(seerr.userID), AnyHashable(seerr.changingAccount)]) {
                guard library.revision > 0 else { return }
                await matchTraktLibrary()
            }
            .task(id: home.failingIDs) {
                downloads.away = home.failingIDs
                guard signedInAccounts.serversRevision > 0 else { return }
                await downloads.update(servers: signedInAccounts.servers)
            }
            // Match again when a server returns, so its titles can rejoin the shelf.
            .onChange(of: home.failingIDs) { old, _ in
                if home.isBack(after: old, among: library.servers) { Task { await matchTraktLibrary() } }
            }
            // Left, it may come back on another network. Before the tasks below: they ask the servers at once.
            .onChange(of: scenePhase) { old, new in
                guard old == .background || new == .background else { return }
                if new == .background { FilmIndex.shrink() }
                signedInAccounts.askAgain()
                seerr.askAgain()
            }
            .task(id: [scenePhase != .background, inFront]) {
                home.health.setForeground(scenePhase != .background)
                if inFront {
                    settingsSync.refresh()
                    await home.health.check()
                }
            }
            .task(id: [scenePhase != .background, inFront]) {
                await home.setActive(inFront)
                if inFront {
                    await downloads.update(servers: signedInAccounts.servers)
                    // The watchlist as Trakt has it, asked for again once the last answer is five minutes old (`start`):
                    // a title added on another device joins Home's shelf then, not at every return to the app.
                    await trakt.start()
                }
            }
    }
}

/// The remote's connections, while the app is in front. And for as long as a TV channel is held or closing: the server
/// closes one by itself when this device's last connection ends, and counts one viewer too many out. And until a Sign
/// Out is through: one that ends beside it can end Jellyfin itself.
private struct RemoteListening: ViewModifier {
    let remote: RemoteModel
    let playback: TouchPlayback
    let inFront, inBackground: Bool

    func body(content: Content) -> some View {
        let listens = inFront || !playback.channelServers.isEmpty || remote.signingOut > 0
        // By the background too: a Play from Siri that gets through only after the app was left connects the remote
        // there. That connection is closed on the way back in, for it may be dead, and once active there is a new one.
        content.task(id: [!inBackground, listens]) { await remote.setActive(listens) }
    }
}

/// In a body of its own: from the app's, each report of a device that plays made every page anew.
private struct DeviceReports: ViewModifier {
    let remote: RemoteModel
    let changed: @MainActor ([RememberedTargetEntry], [RememberedTargetEntry]) -> Void

    func body(content: Content) -> some View { content.onChange(of: remote.targets) { changed($0, $1) } }
}

/// California (from 1 January 2027, Civil Code 1798.501) and Texas have every app ask for the age range of whoever
/// opens it there, and California forbids asking where no law does: iOS knows where. Nothing in Kinofin goes by an
/// age, so the answer is dropped, and only that there was one is kept.
private struct AgeRangeQuestion: ViewModifier {
    @Environment(\.requestAgeRange) private var request
    @AppStorage(Preferences.Key.askedAgeRange.rawValue) private var asked = false

    func body(content: Content) -> some View {
        content.task {
            guard !asked, #available(iOS 26.4, *),
                let features = try? await AgeRangeService.shared.requiredRegulatoryFeatures,
                features.contains(.declaredAgeRangeRequired)
            else { return }
            do {
                // California's four brackets.
                _ = try await request(ageGates: 13, 16, 18)
                asked = true
            } catch {
                // A No is an answer. Anything else, such as no connection, is asked again at the next launch.
                if #available(iOS 27, *), error as? AgeRangeService.Error == .declinedOnboarding { asked = true }
            }
        }
    }
}
