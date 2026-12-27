import KinofinKit
import KinofinModels
import SwiftUI

struct WatchlistView: View {
    @Environment(LibraryModel.self) private var library
    var body: some View {
        // Trakt's lists, or why there are none, follow the watchlist: only without them has its message the whole page.
        let alone = library.trakt.lists?.isEmpty != false && (!library.trakt.listsFailed || library.trakt.watchlistFailed)
        WatchlistPageLayout(title: "Watchlist") {
            if let entries = library.traktShelf, !entries.isEmpty {
                TraktPosterGrid(entries: entries)
            } else if library.trakt.watchlistFailed {
                unavailable(retry: library.trakt.refresh).pageMessage(alone: alone)
            } else if library.traktShelf != nil {
                ContentUnavailableView("No Titles in Your Watchlist", systemImage: "bookmark").pageMessage(alone: alone)
            } else {
                ProgressView().pageMessage(alone: alone)
            }

            if let lists = library.trakt.lists, !lists.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Trakt Lists").font(.headline).accessibilityAddTraits(.isHeader)
                    ForEach(lists) { list in
                        NavigationLink(value: LibraryModel.Route.traktList(list)) {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(list.name)
                                    Text(LibraryWords.items(list.itemCount))
                                        .font(.subheadline).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                            .padding(.vertical, 4)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        if list.id != lists.last?.id { Divider() }
                    }
                }
            } else if library.trakt.listsFailed, !library.trakt.watchlistFailed {
                unavailable(retry: library.trakt.refreshLists)
            }
        }
        .task { await library.trakt.start() }
    }
}

struct TraktListPage: View {
    let list: TraktList
    @Environment(LibraryModel.self) private var library
    @State private var entries: [WatchlistEntry]?
    @State private var failed = false

    var body: some View {
        WatchlistPageLayout(title: list.name) {
            if let entries = entries.map({ library.shown($0) }), !entries.isEmpty {
                TraktPosterGrid(entries: entries, allowsRemoval: false)
            } else if failed {
                unavailable(retry: load).pageMessage()
            } else if entries != nil {
                ContentUnavailableView(
                    "Nothing in \(list.name)", systemImage: "rectangle.stack",
                    description: Text("Add movies or shows to this list on Trakt, and they appear here."))
                    .pageMessage()
            } else {
                ProgressView().pageMessage()
            }
        }
        .task(id: [list.id, library.refreshes]) { await load() }
    }

    private func load() async {
        await library.trakt.loadList(list.id, force: true)
        guard !Task.isCancelled else { return }
        if !library.trakt.failedLists.contains(list.id), let titles = library.trakt.listItems[list.id],
            let found = await library.traktEntries(titles) {
            entries = found
            failed = false
            await library.seerr.learn(found)
        } else if !Task.isCancelled {
            failed = true
        }
    }
}

private struct TraktPosterGrid: View {
    let entries: [WatchlistEntry]
    var allowsRemoval = true

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 148), spacing: 16, alignment: .topLeading)], spacing: 20) {
            ForEach(entries) { WatchlistTile(entry: $0, allowsRemoval: allowsRemoval) }
        }
    }
}

private struct WatchlistPageLayout<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text(title).font(.system(size: 26, weight: .bold)).accessibilityAddTraits(.isHeader)
                content()
            }
            .padding(.horizontal, 40).padding(.top, 4).padding(.bottom, 40)
            .pageScrolling()
        }
        .background(Palette.window)
    }
}

private func unavailable(retry: @escaping @MainActor () async -> Void) -> some View {
    ContentUnavailableView {
        Label("Can’t Reach Trakt", systemImage: "wifi.exclamationmark")
    } actions: {
        TryAgainButton(retry: retry)
    }
}

private extension View {
    /// In the middle of the page, less its title line and margins; with something following it, a band at the top.
    @ViewBuilder func pageMessage(alone: Bool = true) -> some View {
        if alone { centeredInPage(taken: 4 + 31 + 24 + 40) } else { frame(maxWidth: .infinity, minHeight: 160) }
    }
}
