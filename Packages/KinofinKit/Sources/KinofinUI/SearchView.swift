import KinofinKit
import KinofinModels
import SwiftUI

/// Results as you type (board `Search`): Top Results as a grid, so every match is in view, then Episodes, Videos,
/// Collections, Playlists, People and Seerr's Not in Your Library, each only when it has something. No title: the field
/// already says what was typed, and a heading that echoed it changed with every key. The best match is ringed while the
/// field has the keys: Return opens it.
struct SearchView: View {
    let model: LibrarySearchModel
    @Environment(LibraryModel.self) private var library
    @AppStorage(Preferences.Key.posterSize.rawValue) private var posterWidth = Preferences.Default.posterSize
    @AppStorage(Preferences.Key.hideSpoilers.rawValue) private var hideSpoilers = Preferences.Default.hideSpoilers
    /// What was last shown, kept while the page leaves: Back empties the field, and the results went blank as they
    /// slid away.
    @State private var last: SearchResults?

    /// The library's results, with Seerr's group once it has answered.
    private var results: SearchResults? {
        guard var results = model.results else { return nil }
        results.notInLibrary = model.notInLibrary ?? []
        return results
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                if let results = model.search.term.isEmpty ? last : results, !results.isEmpty {
                    ServersAwayLine(note: results.answered && !results.complete ? EmptyStateWords.incomplete : nil)
                        .padding(.horizontal, 40)
                    if !results.top.isEmpty { top(results.top) }
                    if !results.episodes.isEmpty {
                        let next = Spoilers.next(among: results.episodes + (library.home?.continueWatching ?? []))
                        Shelf(title: "Episodes", items: results.episodes) { episode in
                            let row = SearchTitleRow(episode, servers: [],
                                next: hideSpoilers ? next(episode) : nil, hideSpoilers: hideSpoilers)
                            StillTile(item: episode, hidden: row.hidden, words: (row.title, row.detail))
                        }
                    }
                    if !results.videos.isEmpty { ClipShelf(title: "Videos", items: results.videos) }
                    if !results.collections.isEmpty {
                        Shelf(title: "Collections", items: results.collections) { PosterTile(item: $0) }
                    }
                    if !results.playlists.isEmpty {
                        // Two servers' playlists can share a name: with several servers, each says whose it is.
                        let several = library.accounts.count > 1
                        Shelf(title: "Playlists", items: results.playlists) { item in
                            PosterTile(item: item, detail: several ? library.serverName(item.representative.serverID) : nil)
                        }
                    }
                    if !results.people.isEmpty {
                        Shelf(title: "People", items: results.people, artHeight: FaceTile<Artwork>.size) { person in
                            FaceTile(name: person.title, hasFace: person.representative.imageTags?["Primary"] != nil) {
                                Artwork(ref: person.representative.image(.primary, maxWidth: 208))
                            }
                        }
                    }
                    if !results.notInLibrary.isEmpty {
                        SeerrShelf(title: "Not in Your Library", titles: results.notInLibrary)
                    }
                } else if model.unreachable {
                    ServersUnreachable { await model.search.retry() }.centeredInPage(taken: 60)
                } else if model.nothingFound {
                    if results?.complete == false {
                        // Not "check the spelling": a server that didn't answer may hold it.
                        ContentUnavailableView("No Results for “\(model.search.shownTerm)”", systemImage: "magnifyingglass",
                            description: Text(library.homeModel.awayLine?.text ?? EmptyStateWords.incomplete)).centeredInPage(taken: 60)
                    } else {
                        ContentUnavailableView.search(text: model.search.shownTerm).centeredInPage(taken: 60)
                    }
                } else if !model.search.term.isEmpty {
                    // Nothing held answers and the servers are still being asked: not "No Results" yet.
                    ProgressView().centeredInPage(taken: 60)
                }
            }
            .padding(.top, 20)
            .padding(.bottom, 40)
            // The page's width whatever it holds: with nothing found it was as wide as its words and sat centred.
            .frame(maxWidth: .infinity, alignment: .leading)
            .pageScrolling()
        }
        .background(Palette.window)
        .toolbar(removing: .title)
        // A library shown again: what is typed is looked for in it too.
        .onChange(of: library.visibility) { Task { await model.search.retry() } }
        // And on a server that is back, as on the iPhone.
        .onChange(of: library.homeModel.failingIDs) { old, _ in
            if library.isBack(after: old) { Task { await model.search.retry() } }
        }
        .onChange(of: results, initial: true) { _, results in
            if let results { last = results }
        }
    }

    private func top(_ items: [MergedItem]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Top Results")
                .font(.system(size: 17, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            // The library grid's columns: the same poster in the same place, whichever page it is found on.
            LazyVGrid(columns: [GridItem(.adaptive(minimum: posterWidth - 16), spacing: 20, alignment: .top)], alignment: .leading, spacing: 24) {
                ForEach(items) { item in
                    Button { library.open(item) } label: {
                        PosterTile(
                            item: item, width: nil, posterSize: posterWidth,
                            trailing: item.representative.type == .series ? "TV Show" : "Movie")
                    }
                    .buttonStyle(.plain)
                    .fetchedWhenPointedAt(item)
                    .itemMenu(item)
                    .overlay { if model.search.focused, item.id == model.search.best?.id { PosterRing() } }
                }
            }
        }
        .padding(.horizontal, 40)
    }
}

/// The toolbar's search field: the system's own. It is there on every page, a title's too, keeps what was typed
/// over a page opened from the results, and looks and behaves as a Mac's search field does (its glass, its clear
/// button, Esc). It was a capsule built by hand as a toolbar item of the sidebar's pages: a title's page had no
/// search at all, and twice it "felt off" (owner, 2026-12-02). ⌘F gives it the keys; Return opens the best match.
struct SearchField: ViewModifier {
    @Bindable var model: SearchModel
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .searchable(text: $model.text, placement: .toolbar, prompt: "Search")
            .searchFocused($focused)
            .onSubmit(of: .search) { model.submit() }
            // Up only: a search made anew, for another person, starts at none, and nobody pressed ⌘F.
            .onChange(of: model.asks) { before, asks in if asks > before { focused = true } }
            .onChange(of: focused) { _, now in model.focused = now }
    }
}
