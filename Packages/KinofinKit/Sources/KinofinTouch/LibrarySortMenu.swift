#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

struct LibrarySortMenu: View {
    let kind: GridKind
    let choice: GridChoice
    let servers: [SignedInServer]
    /// Movies' and TV Shows' genres, from what the grid holds.
    var genres: [String] = []
    /// Movies' and TV Shows' Show Folders; nil elsewhere.
    var folders: Binding<Bool>? = nil
    /// Only what is downloaded, or every title the page has a list of: nil while a server is in reach.
    var downloadedOnly: Binding<Bool>? = nil
    /// Favorites › Movies or › TV Shows: a grid of one kind, with no Filter to make it another.
    var fixedFavorites = false
    let select: @MainActor (GridChoice) -> Void
    var body: some View {
        let choices = GridSortChoices(kind: kind, fixedFavorites: fixedFavorites,
            servers: servers.map { ($0.id, $0.name) }, availableOn: choice.availableOn, genres: genres, genre: choice.genre)
        Menu {
            if let downloadedOnly {
                Section { Toggle(GridSortChoices.downloadedTitle, systemImage: "arrow.down.circle", isOn: downloadedOnly) }
            }
            group(GridSortChoices.sortTitle, GridSortChoices.sorts, chosen: choice.sort) { $0.pick($1) }
            group(GridSortChoices.orderTitle, GridSortChoices.orders, chosen: choice.ascending) { $0.ascending = $1 }
            if !choices.favoriteFilters.isEmpty {
                group(GridSortChoices.filterTitle, choices.favoriteFilters, chosen: choice.favoriteFilter) { $0.favoriteFilter = $1 }
            } else if !choices.filters.isEmpty {
                group(GridSortChoices.filterTitle, choices.filters, chosen: choice.filter) { $0.filter = $1 }
            }
            // Menus of their own: a library has as many genres as fill the screen.
            if !choices.genres.isEmpty {
                Picker(GridSortChoices.genreTitle, selection: Binding(get: { choice.genre }, set: { value in change { $0.genre = value } })) {
                    ForEach(choices.genres, id: \.0) { Text($0.1).tag($0.0) }
                }.pickerStyle(.menu)
            }
            if !choices.servers.isEmpty {
                Picker(GridSortChoices.serversTitle, selection: Binding(get: { choice.availableOn }, set: { value in change { $0.availableOn = value } })) {
                    ForEach(choices.servers, id: \.0) { Text($0.1).tag($0.0) }
                }.pickerStyle(.menu)
            }
            // The Mac's View › Show Folders: a library kept in folders browses as it is kept.
            if let folders {
                Section { Toggle("Show Folders", systemImage: "folder", isOn: folders) }
            }
        } label: {
            // Filled while anything narrows the grid, as Mail's filter shows it's on. The bar sizes the button: a circle
            // as Back is, not the capsule a frame of its own made.
            Image(systemName: narrowed ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
        }
        .accessibilityLabel("Sort and filter")
        .accessibilityValue(narrowed ? "Filtered" : "")
    }
    /// A group under its name, the choice checked. Toggles, as Play's own menu has them: a menu leaves out the title of a
    /// picker inside it, and picking the sort that is on turns it round.
    private func group<Value: Hashable>(_ title: String, _ rows: [(Value, String)], chosen: Value,
        pick: @escaping (inout GridChoice, Value) -> Void) -> some View {
        Section(title) {
            ForEach(rows, id: \.0) { value, name in
                Toggle(name, isOn: Binding(get: { value == chosen }, set: { _ in change { pick(&$0, value) } }))
            }
        }
    }
    private var narrowed: Bool {
        choice.narrows || kind == .favorites && !fixedFavorites && choice.favoriteFilter != .all || downloadedOnly?.wrappedValue == true
    }
    private func change(_ update: (inout GridChoice) -> Void) {
        var changed = choice; update(&changed)
        guard changed != choice else { return }
        // A menu plays its own feedback.
        select(changed)
    }
}
#endif
