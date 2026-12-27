#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

/// Library's Genres and recommendation shelves, built from every server and Library's Movies list.
struct RemoteExploreView: View {
    let part: ExploreScreen.Part
    var openPage: ((ExplorePage) -> Void)? = nil
    @Environment(TouchDownloads.self) private var downloads
    @Environment(LibraryBrowseModel.self) private var library
    @Environment(HomeModel.self) private var home
    @Environment(TouchBrowsePreferences.self) private var preferences
    @Environment(RemoteModel.self) private var remote
    @Environment(\.playNotices) private var playNotices

    var body: some View {
        let model = library.explore
        let shown = model.shown(preferences.visibility, genres: preferences.visibleGenres)
        ExploreScreen(values: ExplorePresentation(genres: shown.genres, decades: shown.decades, because: shown.because,
                failed: model.failed, allServersDown: home.isOffline, servers: library.servers, down: home.failingIDs, saved: downloads.savedIDs, project: home.projectWatched), part: part, openPage: openPage,
            serverNames: home.serverNames,
            targets: remote.devices.map(\.target), play: { send($0, target: $1) }, playFromStart: { send($0, start: 0) }, destination: Self.destination,
            refresh: { await Self.load(library: library, home: home, force: true) })
            .task(id: library.revision) { if part == .genres { await Self.load(library: library, home: home) } }
            .onChange(of: home.failingIDs) { old, _ in
                guard part == .genres, home.isBack(after: old, among: library.servers) else { return }
                Task { await Self.load(library: library, home: home) }
            }
    }

    static func load(library: LibraryBrowseModel, home: HomeModel, force: Bool = false) async {
        if force { if home.failingIDs.isEmpty { await home.refresh() } else { await home.askAway() } }
        let movies = library.grid(.movies)
        // From the list saved here at once, as the Mac's launch does it: the shelves waited for every film of every server.
        await library.explore.load(servers: library.servers, failing: home.failingIDs, movies: movies, force: force,
            holding: force ? nil : [])
        await library.explore.renew(from: movies, servers: library.servers, failing: home.failingIDs)
    }

    static func destination(_ page: ExplorePage) -> AnyView {
        switch page {
        case .library(let destination, let zoom):
            return AnyView(LibraryDestinationView(destination: destination, zoom: zoom))
        case .because(let title):
            return AnyView(RemoteBecauseShelf(title: title))
        }
    }

    private func send(_ item: MergedItem, target: RemoteTarget? = nil, start: Int64? = nil) {
        playNotices.play(item, on: target, start: start, remote: remote)
    }
}
private struct RemoteBecauseShelf: View {
    let title: String
    @Environment(TouchDownloads.self) private var downloads
    @Environment(HomeModel.self) private var home
    @Environment(TouchBrowsePreferences.self) private var preferences
    @Environment(LibraryBrowseModel.self) private var library
    @Environment(RemoteModel.self) private var remote
    @Environment(\.playNotices) private var playNotices

    var body: some View {
        let items = library.explore.becauseYouWatched.first { $0.title == title }?.items ?? []
        let row = ExploreRules.Because(title: title, items: preferences.visibility.items(items).map(home.projectWatched))
        return HomeShelfScreen(values: ExplorePresentation.becausePage(row, servers: library.servers, down: home.failingIDs, saved: downloads.savedIDs),
            targets: remote.devices.map(\.target),
            play: { playNotices.play($0, on: $1, remote: remote) },
            playFromStart: { playNotices.play($0, start: 0, remote: remote) },
            titlePage: { AnyView(LibraryDestinationView(destination: .item($0))) })
            .browseSubtitle(ExplorePresentation.becauseSubtitle)
    }
}
#endif
