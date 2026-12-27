#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI
import UIKit

struct RemoteSearchView: View {
    @Environment(LibrarySearchModel.self) private var search
    @Environment(HomeModel.self) private var home
    @Environment(TouchDownloads.self) private var downloads
    @Environment(TouchBrowsePreferences.self) private var preferences
    @Environment(SeerrModel.self) private var seerr
    @Environment(RemoteModel.self) private var remote
    @Environment(SignedInAccounts.self) private var accounts
    @Environment(LibraryBrowseModel.self) private var library
    @Environment(\.playNotices) private var playNotices
    @Environment(\.touchSearchFocusRequest) private var focusRequest
    @Environment(\.touchSearchResultOpen) private var resultOpen
    /// A result's poster or still tapped.
    @State private var opened: SearchLink?
    @State private var seasonsSent = 0
    /// Seerr's reason a Request from a result's menu failed, as Discover shows it.
    @State private var refusal: RequestRefusal?
    @AppStorage(Preferences.Key.hideSpoilers.rawValue) private var hideSpoilers = Preferences.Default.hideSpoilers

    var body: some View {
        @Bindable var model = search.search
        // Results only: playing and marking live on the title page and each result's long press.
        SearchScreen(values: search.presentation(servers: home.servers, down: home.failingIDs, shown: seerr.shown,
            episodeArtwork: preferences.values.episodeArtwork, hideSpoilers: hideSpoilers, known: home.snapshot?.continueWatching ?? [], saved: downloads.savedIDs),
            // Only real edits: the search bar re-writes the same text as it resizes while scrolling, and an
            // @Observable write announces itself even unchanged, redrawing every result (40 a second, measured).
            text: Binding(get: { model.text }, set: { if model.text != $0 { model.text = $0 } }), submit: { search.remember() },
            removeRecent: search.removeRecent, clearRecent: search.clearRecent,
            request: { title, quality, target in
                let page = seerr.page(title)
                let done = await search.request(title) { await page.request(quality, to: target) }
                // Read here, not left on the page, where it would come up the next time the title is opened.
                if !done, let reason = page.refusal { refusal = reason; page.refusal = nil }
                return done
            },
            selection: { title in RequestMenuSelection(title: title, options: seerr.requestOptions?[title.mediaType],
                settled: seerr.profilesSettled, lastQuality: seerr.lastQuality, retry: { await seerr.retryRequestOptions() }) },
            seasonsPicker: { title in
                AnyView(RemoteSeasonsSheet(page: seerr.page(title)) {
                    seasonsSent += 1
                    search.markSent(title)
                })
            }, open: { opened = $0 },
            targets: remote.devices.map(\.target), play: { playNotices.play($0, on: $1, remote: remote) }, serverNames: home.serverNames, retry: {
                await home.askAway()
                await search.search.retry()
            })
            .task { await seerr.loadRequestOptions() }
            // A library shown again: what is typed is looked for in it too. Not a task, which runs at each return from
            // a result: everything was searched again.
            .onChange(of: preferences.visibility) { Task { await search.search.retry() } }
            // On a server that is back too, or has a new client. And after a film: only its server knows where it was
            // left.
            .onChange(of: home.failingIDs) { old, _ in
                if home.isBack(after: old, among: home.servers) { Task { await search.search.retry() } }
            }
            .onChange(of: [library.revision, library.plays]) { Task { await search.search.retry() } }
            .navigationDestination(item: $opened) { destination($0) }
            .onChange(of: focusRequest) { _, _ in opened = nil }
            // The result open was the last person's. The other tabs start their stacks again, but that took Search's
            // field out of the system's search tab.
            .onChange(of: GridRules.accountIDs(home.servers)) { opened = nil }
            .onChange(of: opened != nil) { _, open in resultOpen(open) }
            .touchHaptic(.success, trigger: seasonsSent)
            // SearchScreen buzzes the failure already.
            .refusalAlert($refusal)
            // Each person's own Recent, on a phone that's shared.
            .onChange(of: accounts.currentPerson, initial: true) { _, person in search.switchPerson(person) }
    }

    /// Posters and stills are buttons that set `opened`.
    @ViewBuilder private func destination(_ link: SearchLink) -> some View {
        switch link {
        // A result opened keeps the search in Recent.
        case .item(let item, let zoom): LibraryDestinationView(destination: .item(item), zoom: zoom).onAppear { search.remember() }
        case .seerr(let title, let zoom): LibraryDestinationView(destination: .request(title), zoom: zoom).onAppear { search.remember() }
        }
    }
}
#endif
