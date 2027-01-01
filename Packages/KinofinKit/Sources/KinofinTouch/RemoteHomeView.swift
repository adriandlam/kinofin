#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

struct RemoteHomeView: View {
    @Environment(TouchDownloads.self) private var downloads
    @Environment(TouchPlayback.self) private var playback
    @Environment(TraktModel.self) private var trakt
    @Environment(LibraryBrowseModel.self) private var library
    @Environment(HomeModel.self) private var home
    @Environment(RemoteModel.self) private var remote
    @Environment(SignedInAccounts.self) private var accounts
    @Environment(SeerrModel.self) private var seerr: SeerrModel?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(TouchBrowsePreferences.self) private var preferences
    @AppStorage(Preferences.Key.showSpotlight.rawValue) private var showSpotlight = Preferences.Default.showSpotlight
    @State private var pinned: [HomePin.Source: [MergedItem]] = [:]
    @State private var pinnedFor: HomePinLoad?
    /// What every server, or Trakt, has answered for: back from a page, Home asks nothing again, as on the Mac.
    @State private var wholeFor: HomePinLoad?
    @State private var listsFor: [AnyHashable]?

    /// Switch User reloads Home in place: the last person's Home cross-fades into the next one's.
    var body: some View {
        let load = HomePinLoad(person: accounts.currentPerson, preferences: preferences, home: home)
        ZStack {
            homePage.id(home.handovers).transition(.opacity)
        }
        .task(id: load) { await loadPins(load) }
        .task(id: listsLoad) { await loadTraktPins(listsLoad) }
        .animation(reduceMotion ? nil : TouchMotion.easeOut(0.25), value: home.handovers)
        // A switch from one person to another, once, as their Home comes in; not signing in or out.
        .touchHaptic(.success, trigger: accounts.switches)
    }

    /// Offline or signed out, Home's own view stays and draws this in place of its shelves, so a page it pushed
    /// isn't thrown away when a refresh fails.
    private var replacement: AnyView? {
        guard home.isOffline else { return nil }
        func play(_ download: Download, from ticks: Int64?) {
            guard let item = downloads.merged(download) else { return }
            Task { await playback.play(item, explicit: nil, start: .resume(ticks), servers: home.servers, down: home.failingIDs, display: .current(), preferDownload: true) }
        }
        return AnyView(OfflineHomeView(model: downloads, play: { play($0, from: nil) }, playFromStart: { play($0, from: 0) }, retry: { await home.askAway(); await downloads.update(servers: home.servers) }, serverNames: home.serverNames, online: home.online,
            lastReached: home.lastReached))
    }

    private var homePage: some View {
        let values = home.presentation(targets: remote.devices.map(\.target), preferences: preferences.values,
                visibility: preferences.visibility, pinned: pinnedFor?.person == accounts.currentPerson && pinnedFor?.accounts == GridRules.accountIDs(home.servers) ? pinned : [:],
                traktLists: traktShelves, trakt: { trakt.scores($0) }, critics: { item in seerr?.critics.score(for: item) }, saved: downloads.savedIDs)
        let unscored = values.unscored(spotlight: showSpotlight)
        return PhoneHomeView(
            values: values,
            refresh: {
                async let refreshed: Void = home.refresh()
                await trakt.refresh()
                await refreshed
            },
            play: { item, target in Task { await play(item, on: target) } },
            playsOn: { remote.playNotice(for: $0) },
            startOver: { item in Task { await remote.playFromLibrary(item, startPositionTicks: 0) } },
            replacement: replacement
                ?? (values.isEmpty ? AnyView(HomeEmptyView(detail: home.emptyDetail) { await home.refresh() }) : nil),
            editHome: AnyView(RemoteBrowseSettings(editingHome: true, title: "Edit Home"))
        )
        .modifier(FirstCardAhead(first: values.shelves.first { $0.row == .builtIn(.upNext) }?.tiles?.first?.item))
        // The hero's titles only, never every tile: one no copy has a Tomatometer for asks Trakt, then Seerr,
        // once a session, and its badge shows once known, the same one its page shows.
        .task(id: unscored.map(\.id)) {
            guard !unscored.isEmpty else { return }
            let client = await seerr?.client()
            for item in unscored where !Task.isCancelled {
                let scores = await trakt.loadScores(item)
                await seerr?.critics.load(for: item, trakt: scores, client: client)
            }
        }
    }

    private var pinnedTraktLists: [TraktList] { trakt.lists(in: preferences.values.home) }
    /// Asked for again whenever the Watchlist has been: pulled down, or back in the app after five minutes.
    private var listsLoad: [AnyHashable] {
        [AnyHashable(pinnedTraktLists), AnyHashable(trakt.signInSession), AnyHashable(trakt.refreshedAt)]
    }

    private var traktShelves: [Int: [WatchlistEntry]] {
        guard let index = library.traktIndex else { return [:] }
        var shelves: [Int: [WatchlistEntry]] = [:]
        for list in pinnedTraktLists {
            if let titles = trakt.listItems[list.id] {
                shelves[list.id] = index.entries(titles)
            }
        }
        return shelves
    }

    private func loadTraktPins(_ load: [AnyHashable]) async {
        guard listsFor != load else { return }
        let (trakt, lists) = (trakt, pinnedTraktLists)
        await withTaskGroup(of: Void.self) { group in
            for list in lists { group.addTask { await trakt.loadList(list.id, force: true) } }
        }
        if !Task.isCancelled, trakt.failedLists.isDisjoint(with: lists.map(\.id)) { listsFor = load }
    }

    private func loadPins(_ load: HomePinLoad) async {
        guard wholeFor != load else { return }
        let found = await load.titles(servers: home.servers) { rows in
            let old = pinnedFor?.person == load.person && pinnedFor?.accounts == load.accounts ? pinned : [:]
            (pinned, pinnedFor) = (load.early(rows, over: old), load)
        }
        guard !Task.isCancelled else { return }
        pinned = found.rows
        pinnedFor = load
        wholeFor = found.isWhole ? load : nil
    }

    /// A show plays as its page's Play does, wherever it goes: its next episode, or its first. On this iPhone the
    /// player opens at once and finds the episode itself.
    private func play(_ item: MergedItem, on target: RemoteTarget?) async {
        await remote.playFromLibrary(item, on: target, home: home.snapshot)
    }
}

/// The first card of Continue Watching is what Home is mostly opened for, and it plays at the tap. What its page would
/// have asked and read before Play (`FilmIndex`) is asked and read while Home is on screen.
private struct FirstCardAhead: ViewModifier {
    let first: MergedItem?
    @Environment(HomeModel.self) private var home
    @Environment(TouchPlayback.self) private var playback
    @Environment(TouchDownloads.self) private var downloads
    @Environment(RemoteModel.self) private var remote
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        // Back in the app hours later, the same card stands there and is read again.
        let first = scenePhase == .background || remote.destinationTarget != nil ? nil : first
        content.task(id: first?.id) {
            // Home's own pictures go first.
            guard let first, (try? await Task.sleep(for: .seconds(2))) != nil, TouchPrefetch.shared.allowed else { return }
            let down = home.failingIDs
            let page = home.titlePages.page(first, home: home.snapshot, opening: false)
            await page.prefetch(servers: home.servers, down: down)
            let clients = TouchPlayback.speedClients(home.servers, answering: page.answeringServers.subtracting(down))
            guard page.loaded,
                let copy = playback.copy(
                    for: page, servers: home.servers, down: down, speeds: playback.serverSpeed?.rates(for: clients) ?? [:],
                    display: .current()),
                downloads.local(copy) == nil, let client = clients[copy.serverID], await playback.waitsForLine()
            else { return }
            await FilmIndex.hold(copy, of: page.merged, from: client)
        }
    }
}

/// Every server answered and none has anything for Home: a black page with no words looked broken.
struct HomeEmptyView: View {
    let detail: String
    let retry: @MainActor () async -> Void

    var body: some View {
        ContentUnavailableView {
            Label(EmptyStateWords.homeTitle, systemImage: "rectangle.stack")
        } description: {
            Text(detail)
        } actions: {
            TryAgainButton(retry: retry).controlSize(.large)
        }
    }
}
#endif
