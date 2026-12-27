#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

struct RemoteBrowseSettings: View {
    let editingHome: Bool
    var title = "Home"
    @Environment(TouchBrowsePreferences.self) private var preferences
    @Environment(SignedInAccounts.self) private var accounts
    @Environment(HomeModel.self) private var home
    @Environment(TraktModel.self) private var trakt

    var body: some View {
        @Bindable var preferences = preferences
        Group {
            if editingHome {
                HomeRowsSettingsView(rows: $preferences.values.home, hideWatched: $preferences.values.hideWatchedRecentlyAdded,
                    options: { await preferences.pinOptions(servers: servers, skipping: home.failingIDs) }, title: title, hasWatchlist: trakt.signedIn,
                    serverNames: Dictionary(uniqueKeysWithValues: servers.map { ($0.id, $0.name) }))
            } else {
                LibraryPreferencesView(values: $preferences.values, libraries: preferences.libraries, servers: servers.map { ($0.id, $0.name) },
                    setLibrary: preferences.setLibrary)
                    // Edit Home needs none until Add Row, which asks for them itself.
                    .task(id: LibraryLoad(revision: accounts.serversRevision, down: home.failingIDs)) {
                        await preferences.loadLibraries(servers: servers, skipping: home.failingIDs)
                    }
            }
        }
    }

    private struct LibraryLoad: Equatable {
        let revision: Int
        let down: Set<String>
    }

    private var servers: [SignedInServer] { accounts.servers }
}

struct HomeRowsSettingsView: View {
    @Binding var rows: HomeRows
    @Binding var hideWatched: Bool
    var options: @MainActor () async -> [HomePin]
    var title = "Home"
    var hasWatchlist = true
    var serverNames: [String: String] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirmReset = false
    @State private var resets = 0
    @State private var adding = false

    var body: some View {
        List {
            Section("Rows") {
                ForEach(listed) { entry in
                    Toggle(entry.row.title, isOn: $rows[enabled: entry.id])
                        .deleteDisabled(!entry.row.isPin)
                }
                .onMove { from, to in
                    var order = listed.map(\.id)
                    order.move(fromOffsets: from, toOffset: to)
                    rows.reorder(order)
                }
                .onDelete { indices in
                    let gone = Set(indices.map { listed[$0] }.filter(\.row.isPin).map(\.id))
                    rows.entries.removeAll { gone.contains($0.id) }
                }
            }
            Section {
                // A Button, not a NavigationLink: links don't open while the list is editing.
                Button { adding = true } label: { Label("Add Row", systemImage: "plus") }
            }
            Section {
                Button("Reset to Default", role: .destructive) {
                    confirmReset = true
                }
                .disabled(rows == HomeRows())
                .confirms($confirmReset, words: .resetHome) {
                    resets += 1
                    rows = HomeRows()
                }
            }
            Section {
                Toggle("Hide Watched in Recently Added", isOn: $hideWatched)
            }
        }
        .listStyle(.insetGrouped)
        .modifier(SettingsNavigation(title: title))
        // Always editing, like the system's own reorder lists, so every row shows its grip.
        .environment(\.editMode, .constant(.active))
        .navigationDestination(isPresented: $adding) {
            AddHomeRowView(rows: rows, options: options, serverNames: serverNames) { pin in
                rows = HomeRows(entries: rows.entries + [.init(row: .pin(pin))])
            }
        }
        .touchHaptic(.warning, trigger: resets)
        .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: rows.entries.map(\.id))
    }

    private var listed: [HomeRows.Entry] { rows.named(servers: serverNames).listed(watchlist: hasWatchlist) }
}

private struct AddHomeRowView: View {
    let rows: HomeRows
    let options: @MainActor () async -> [HomePin]
    let serverNames: [String: String]
    let add: (HomePin) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(TraktModel.self) private var trakt: TraktModel?
    @State private var choices: [HomePin]?

    var body: some View {
        List {
            if let choices {
                let sections = HomePinChoices.all(choices + (trakt?.listPins ?? []), in: rows, servers: serverNames)
                if sections.isEmpty { ContentUnavailableView("No Rows to Add", systemImage: "rectangle.stack") }
                ForEach(sections) { section($0) }
            } else {
                LoadingIndicator().frame(maxWidth: .infinity)
            }
        }
        .listStyle(.insetGrouped)
        .modifier(SettingsNavigation(title: "Add Row"))
        .task { if trakt?.lists == nil { await trakt?.refreshLists() } }
        .task {
            let found = await options()
            if !Task.isCancelled { choices = found }
        }
    }

    private func section(_ kind: HomePinChoices) -> some View {
        Section(kind.title) {
            ForEach(kind.choices) { choice in
                Button {
                    add(choice.pin)
                    dismiss()
                } label: {
                    VStack(alignment: .leading) {
                        Text(choice.pin.title)
                        if let server = choice.server {
                            Text(server).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}

struct LibraryPreferencesView: View {
    @Binding var values: BrowsePreferences
    let libraries: [BrowseLibrary]
    let servers: [(id: String, name: String)]
    let setLibrary: (LibraryID, Bool) -> Void

    var body: some View {
        let shown = libraries.filter(\.canHide)
        let listed = servers.filter { server in shown.contains { $0.id.server == server.id } }
        Form {
            ForEach(listed, id: \.id) { server in
                Section {
                    ForEach(shown.filter { $0.id.server == server.id }) { library in
                        Toggle(library.name, isOn: Binding(get: { !values.hiddenLibraries.contains(library.id) },
                            set: { setLibrary(library.id, $0) }))
                    }
                } header: {
                    Text(server.name)
                } footer: {
                    if server.id == listed.last?.id, let note = ServerLibraries.note(libraries) { Text(note) }
                }
            }
        }
        .modifier(SettingsNavigation(title: SettingsPresentation.Page.library.rawValue))
    }
}
#endif
