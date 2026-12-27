#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

struct RemoteWatchlist: View {
    @Environment(TouchDownloads.self) private var downloads
    @Environment(TraktModel.self) private var trakt
    @Environment(SeerrModel.self) private var seerr: SeerrModel?
    @Environment(HomeModel.self) private var home
    @Environment(TouchBrowsePreferences.self) private var preferences
    @Environment(RemoteModel.self) private var remote
    @Environment(\.playNotices) private var playNotices

    var body: some View {
        HomeShelfScreen(values: home.watchlistPage(knownEmpty: trakt.watchlist?.isEmpty == true, visibility: preferences.visibility, saved: downloads.savedIDs),
            targets: remote.devices.map(\.target), play: { playNotices.play($0, on: $1, remote: remote) }, playFromStart: { playNotices.play($0, start: 0, remote: remote) },
            titlePage: { AnyView(LibraryDestinationView(destination: .item($0))) },
            retry: trakt.watchlistFailed ? trakt.refresh : nil,
            watchlistLists: AnyView(WatchlistLists(lists: trakt.lists, failed: trakt.listsFailed && !trakt.watchlistFailed,
                retry: trakt.refreshLists,
                destination: { AnyView(LibraryTraktList(list: $0)) })),
            watchlistStatuses: seerr?.watchlistStatuses ?? [:], requestSheet: seerr?.watchlistRequestSheet)
            .task { await seerr?.loadRequests(unlessFresh: true) }
            .pageRefreshable {
                seerr?.outdateRequests()
                await trakt.refresh()
            }
            .task { await trakt.refreshLists() }
    }
}

struct WatchlistLists: View {
    let lists: [TraktList]?
    var failed = false
    var retry: @MainActor () async -> Void = {}
    let destination: @MainActor (TraktList) -> AnyView

    var body: some View {
        if let lists, !lists.isEmpty {
            LazyVStack(alignment: .leading, spacing: 0) {
                SectionTitle("Trakt Lists").padding(.bottom, 8)
                ForEach(lists) { list in
                    NavigationLink { destination(list) } label: {
                        HStack {
                            TraktListRow(list: list)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    if list.id != lists.last?.id { Divider() }
                }
            }
            .browseMargins().padding(.vertical)
        } else if failed {
            TraktListsUnavailable(retry: retry)
        }
    }
}

private struct TraktListRow: View {
    let list: TraktList

    var body: some View {
        VStack(alignment: .leading) {
            Text(list.name)
            Text(LibraryWords.items(list.itemCount))
                .font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

struct RemoteTraktLists: View {
    @Environment(TraktModel.self) private var trakt

    var body: some View {
        TraktListsScreen(lists: trakt.signedIn ? trakt.lists : [], failed: trakt.listsFailed, retry: trakt.refreshLists,
            destination: { AnyView(LibraryDestinationView(destination: .traktList($0))) })
            .pageRefreshable { await trakt.refreshLists() }
    }
}

struct TraktListsScreen: View {
    let lists: [TraktList]?
    var failed = false
    var retry: @MainActor () async -> Void = {}
    let destination: @MainActor (TraktList) -> AnyView
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let lists, !lists.isEmpty {
                List {
                    ForEach(lists) { list in
                        NavigationLink { destination(list) } label: { TraktListRow(list: list) }
                    }
                    // The system's separators between rows only, as in Downloads.
                    .listSectionSeparator(.hidden)
                }
                .listStyle(.plain)
            } else if failed {
                TraktListsUnavailable(retry: retry)
            } else if lists != nil {
                ContentUnavailableView("No Trakt Lists", systemImage: "list.bullet.rectangle",
                    description: Text("Create a list on Trakt, and it appears here."))
            } else {
                LoadingIndicator().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // The rows fade in over the spinner, as a grid's posters do.
        .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: lists?.isEmpty)
        .navigationTitle("Trakt Lists").browseTitle(.large)
    }
}

struct LibraryTraktList: View {
    let list: TraktList
    @Environment(RemoteModel.self) private var remote
    @Environment(\.playNotices) private var playNotices

    var body: some View {
        RemoteTraktList(id: list.id, title: list.name, targets: remote.devices.map(\.target), play: { playNotices.play($0, on: $1, remote: remote) }, playFromStart: { playNotices.play($0, start: 0, remote: remote) },
            titlePage: { AnyView(LibraryDestinationView(destination: .item($0))) })
    }
}

struct RemoteTraktList: View {
    let id: Int
    let title: String
    let targets: [RemoteTarget]
    let play: @MainActor (MergedItem, RemoteTarget?) -> Void
    let playFromStart: @MainActor (MergedItem) -> Void
    let titlePage: @MainActor (MergedItem) -> AnyView
    @Environment(TouchDownloads.self) private var downloads: TouchDownloads?
    @Environment(TraktModel.self) private var trakt
    @Environment(SeerrModel.self) private var seerr: SeerrModel?
    @Environment(LibraryBrowseModel.self) private var library
    @Environment(HomeModel.self) private var home
    @Environment(TouchBrowsePreferences.self) private var preferences

    var body: some View {
        let list = trakt.signedIn ? trakt.lists?.first { $0.id == id } : nil
        let page = HomeShelfPage(listID: id, title: list?.name ?? title, entries: list == nil ? [] : entries,
            servers: home.servers, down: home.failingIDs, saved: downloads?.savedIDs ?? [])
        HomeShelfScreen(values: page, targets: targets, play: play, playFromStart: playFromStart, titlePage: titlePage,
            retry: trakt.failedLists.contains(id) ? reload : nil,
            watchlistStatuses: seerr?.watchlistStatuses ?? [:], requestSheet: seerr?.watchlistRequestSheet)
            .task { await seerr?.loadRequests(unlessFresh: true) }
            .task(id: list) { if list != nil { await reload() } }
            .pageRefreshable {
                seerr?.outdateRequests()
                await reload()
            }
    }

    private var entries: [WatchlistEntry]? {
        guard let titles = trakt.listItems[id] else { return nil }
        if titles.isEmpty { return [] }
        guard let index = library.traktIndex else { return nil }
        return preferences.visibility.entries(index.entries(titles)).map { entry in
            var shown = entry
            shown.owned = entry.owned.map(home.projectWatched)
            return shown
        }
    }

    private func reload() async { await trakt.loadList(id, force: true) }
}

struct TraktListsUnavailable: View {
    var detail = "Try again to load your Trakt lists."
    let retry: @MainActor () async -> Void

    var body: some View {
        ContentUnavailableView { Label("Can’t Reach Trakt", systemImage: "wifi.exclamationmark") }
            description: { Text(detail) }
            actions: { TryAgainButton(retry: retry).controlSize(.large) }
    }
}

extension SeerrModel {
    var watchlistRequestSheet: (@MainActor ([TraktTitle], @escaping () -> Void) -> AnyView)? {
        guard hasSeerr == true, !changingAccount else { return nil }
        return { titles, didSend in AnyView(RemoteWatchlistRequestSheet(titles: titles, didSend: didSend)) }
    }
}
#endif
