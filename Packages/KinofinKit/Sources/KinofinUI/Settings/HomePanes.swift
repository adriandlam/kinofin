import AppKit
import KinofinKit
import KinofinModels
import SwiftUI

/// Home: its rows in their order, each shown or not, and those added to it. The iPhone's Edit Home, by the same rules.
struct HomePane: View {
    let app: AppModel
    @State private var selection: HomeRow.ID?
    @State private var options: [HomePin]?
    @State private var confirmReset = false

    var body: some View {
        if let library = app.library {
            pane(library, browse: library.browse)
        } else {
            SignedOutPane()
        }
    }

    private func pane(_ library: LibraryModel, browse: TouchBrowsePreferences) -> some View {
        @Bindable var browse = browse
        let names = library.detailServers.names
        let listed = browse.values.home.named(servers: names).listed(watchlist: library.trakt.signedIn)
        let picked = listed.first { $0.id == selection }
        func move(_ from: Int, _ to: Int) {
            var order = listed.map(\.id)
            order.insert(order.remove(at: from), at: to)
            browse.values.home.reorder(order)
        }
        func remove(_ entry: HomeRows.Entry?) {
            guard let entry, entry.row.isPin else { return }
            browse.values.home.entries.removeAll { $0.id == entry.id }
        }
        return Form {
            Section("Rows") {
                // A list of its own: a form's rows can't be put in order.
                List(selection: $selection) {
                    ForEach(Array(listed.enumerated()), id: \.element.id) { index, entry in
                        Toggle(entry.row.title, isOn: $browse.values.home[enabled: entry.id])
                            .toggleStyle(.checkbox)
                            .lineLimit(1)
                            .contextMenu {
                                // The drag's other way, for the keyboard and VoiceOver.
                                if index > 0 { Button("Move Up") { move(index, index - 1) } }
                                if index < listed.count - 1 { Button("Move Down") { move(index, index + 1) } }
                                if entry.row.isPin {
                                    Divider()
                                    Button("Remove") { remove(entry) }
                                }
                            }
                    }
                    // `RowReorder` drags them; `onMove` only if it found no list.
                    .onMove { from, to in from.first.map { move($0, to > $0 ? to - 1 : to) } }
                }
                .listStyle(.bordered)
                // Nine rows, and taller with more, up to sixteen: one just added is in sight, and can be dragged to the top.
                .frame(height: CGFloat(min(max(listed.count, 9), 16)) * 24.5)
                .background { RowReorder(count: listed.count, move: move) }
                .onDeleteCommand { remove(picked) }
                HStack(spacing: 8) {
                    addMenu(browse, options.map { HomePinChoices.all($0 + library.trakt.listPins, in: browse.values.home, servers: names) })
                    Button { remove(picked) } label: { Image(systemName: "minus").frame(width: 14, height: 14) }
                        .buttonStyle(.borderless)
                        .disabled(picked?.row.isPin != true)
                        .help("Remove Row")
                        .accessibilityLabel("Remove Row")
                    Spacer()
                    Button("Reset to Default…") { confirmReset = true }
                        .disabled(browse.values.home == HomeRows())
                        .confirms($confirmReset, words: .resetHome) { browse.values.home = HomeRows() }
                }
            }
            Section {
                Toggle("Hide watched in Recently Added", isOn: $browse.values.hideWatchedRecentlyAdded)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        // By what shows, not what is hidden: a library just hidden is still being listed, and its server held back.
        .task(id: [AnyHashable(library.session.serversRevision), AnyHashable(library.failingIDs), AnyHashable(browse.visibility)]) {
            let found = await browse.pinOptions(servers: library.detailServers, skipping: library.homeModel.failingIDs)
            if !Task.isCancelled { options = found }
        }
        .task { if library.trakt.lists == nil { await library.trakt.refreshLists() } }
    }

    private func addMenu(_ browse: TouchBrowsePreferences, _ kinds: [HomePinChoices]?) -> some View {
        Menu {
            if let kinds {
                if kinds.isEmpty { Button("No Rows to Add") {}.disabled(true) }
                ForEach(kinds) { kind in
                    Menu(kind.title) {
                        ForEach(kind.choices) { choice in
                            Button(choice.server.map { "\(choice.pin.title) (\($0))" } ?? choice.pin.title) {
                                browse.values.home = HomeRows(entries: browse.values.home.entries + [.init(row: .pin(choice.pin))])
                                selection = .pin(choice.pin.id)
                            }
                        }
                    }
                }
            } else {
                Button("Loading…") {}.disabled(true)
            }
        } label: {
            Image(systemName: "plus").frame(width: 14, height: 14)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Add Row")
        .accessibilityLabel("Add Row")
    }
}

/// Libraries: which of the sidebar's own rows show, then each server's libraries. One switched off leaves Home, the
/// grids, search and Explore; Continue Watching keeps what was started.
struct LibrariesPane: View {
    let app: AppModel

    var body: some View {
        if let library = app.library {
            pane(library, browse: library.browse)
        } else {
            SignedOutPane()
        }
    }

    private func pane(_ library: LibraryModel, browse: TouchBrowsePreferences) -> some View {
        let kinds = [LibraryLink.Group.catalog, .personal].flatMap {
            $0.rows(hasSeerr: false, hasTrakt: library.trakt.signedIn, hasLibraries: library.libraries.isOffered,
                hasLiveTV: !library.homeModel.liveTVServers.isEmpty,
                order: browse.sidebarOrder)
        }
        let shown = browse.libraries.filter(\.canHide)
        let servers = library.detailServers.map { server in (server, shown.filter { $0.id.server == server.id }) }
            .filter { !$0.1.isEmpty }
        // A pane is as tall as its rows, until that is taller than a small screen: then it scrolls.
        let tall = kinds.count + servers.reduce(0) { $0 + $1.1.count + 2 } > 15
        return Form {
            Section("Sidebar") {
                ForEach(kinds, id: \.self) { kind in
                    Toggle(LibraryLink(kind).title, isOn: Binding(
                        get: { !browse.hiddenSidebarRows.contains(kind.rawValue) },
                        set: { shown in
                            var hidden = browse.hiddenSidebarRows
                            if shown { hidden.remove(kind.rawValue) } else { hidden.insert(kind.rawValue) }
                            browse.setHiddenSidebarRows(hidden)
                        }))
                }
            }
            ForEach(servers, id: \.0.id) { server, libraries in
                Section {
                    ForEach(libraries) { item in
                        Toggle(item.name, isOn: Binding(
                            get: { !browse.values.hiddenLibraries.contains(item.id) }, set: { browse.setLibrary(item.id, shown: $0) }))
                    }
                } header: {
                    Text(server.name)
                } footer: {
                    if server.id == servers.last?.0.id, let note = ServerLibraries.note(browse.libraries) {
                        Text(note).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: !tall)
        .frame(height: tall ? 640 : nil)
        .task(id: [AnyHashable(library.session.serversRevision), AnyHashable(library.failingIDs)]) {
            await browse.loadLibraries(servers: library.detailServers, skipping: library.homeModel.failingIDs)
        }
    }
}

/// Nobody is signed in: there is no Home to arrange and no library to hide.
private struct SignedOutPane: View {
    var body: some View {
        ContentUnavailableView("Sign In First", systemImage: "server.rack", description: Text("Your servers’ libraries appear here."))
            .frame(height: 240)
    }
}

/// The sidebar's drag (`SidebarReorder`) on the list this is behind.
private struct RowReorder: NSViewRepresentable {
    let count: Int
    let move: (_ from: Int, _ to: Int) -> Void

    func makeNSView(context: Context) -> RowReorderView { RowReorderView() }

    func updateNSView(_ view: RowReorderView, context: Context) {
        view.reorder.counts = [count]
        view.reorder.move = { _, from, to in move(from, to) }
    }
}

final class RowReorderView: NSView {
    let reorder = SidebarReorder()

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        reorder.detach()
        guard window != nil else { return }
        // The list is made in the same update as this view: look once it is in the hierarchy.
        DispatchQueue.main.async { [weak self] in self?.attach() }
    }

    private func attach() {
        guard window != nil else { return }
        var ancestor = superview
        while let view = ancestor {
            if let table = Self.table(in: view) {
                // The rows' own margin, the box and the gap before the name.
                reorder.checkbox = 30
                reorder.shape = { (NSEdgeInsets(), 0) }
                return reorder.attach(table)
            }
            ancestor = view.superview
        }
    }

    private static func table(in view: NSView) -> NSTableView? {
        view as? NSTableView ?? view.subviews.lazy.compactMap(table).first
    }
}
