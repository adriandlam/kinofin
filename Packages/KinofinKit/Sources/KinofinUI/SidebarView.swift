import KinofinModels
import KinofinKit
import SwiftUI

/// Home and Explore, followed by the Library groups and playlist shortcuts.
struct SidebarView: View {
    let app: AppModel
    @Environment(LibraryModel.self) private var library

    var body: some View {
        @Bindable var library = library
        // Never empty: a click that would clear the selection keeps the row.
        // With search results up the page is no row's: none is lit, and a click on any ends the search.
        let selection = Binding<SidebarItem?>(
            get: { library.chosen ?? (library.path.contains(.search) ? nil : library.sidebar) },
            set: { if let item = $0 { library.choose(item) } })
        let groups = [LibraryLink.Group.catalog, .personal].filter { !library.sidebarRows(in: $0).isEmpty }
        List(selection: selection) {
            row(.home)
            row(.explore)
            ForEach(groups, id: \.self) { group in
                Section {
                    // `SidebarReorder` drags them; `onMove` only if it found no list.
                    ForEach(library.sidebarRows(in: group), id: \.self) { row($0) }
                        .onMove { library.moveSidebarRows(in: group, from: $0, to: $1) }
                }
            }
            Section { row(.downloads) }
            if !library.browse.hiddenSidebarRows.contains(LibraryLink.Kind.playlists.rawValue), !library.playlists.isEmpty {
                Section {
                    ForEach(library.playlists, id: \.self) { playlist in
                        let key = LibraryModel.key(playlist)
                        Label { Text(library.playlistTitle(playlist)).fontWeight(.regular) } icon: { Image(systemName: "list.and.film") }
                            .tag(SidebarItem.playlist(key))
                            .contextMenu { PlaylistMenu(playlist: playlist) }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .background {
            SelectionMotion(
                counts: groups.map { library.sidebarRows(in: $0).count },
                move: { group, from, to in
                    // As `onMove` counts: the place before which the row goes, in the order it is still in.
                    library.moveSidebarRows(in: groups[group], from: [from], to: to > from ? to + 1 : to)
                },
                again: { library.choose(library.sidebar) })
        }
        // An inset, not a bar: a bar draws a divider over the account row.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            AccountRow(app: app).padding(.horizontal, 10).padding(.bottom, 10)
        }
    }

    /// This SDK draws the selected row's title bold; only a weight on the `Text` itself keeps it as the others.
    private func row(_ item: SidebarItem) -> some View {
        Label {
            HStack {
                Text(item.title).fontWeight(.regular)
                if item == .downloads {
                    Spacer(minLength: 4)
                    DownloadsRing()
                }
            }
        } icon: {
            Image(systemName: item.symbol)
        }
        .tag(item)
    }
}

/// The bottom of the sidebar, as Loupe's server row: who is watching, and one line about the servers. A click opens
/// Settings › Servers, where everything about them is; a right-click switches person or adds one. A menu here felt
/// like a puzzle (owner, 2026-12-05).
struct AccountRow: View {
    let app: AppModel
    @Environment(LibraryModel.self) private var library
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let name = library.currentPerson ?? ""
        let line = Self.serversLine(servers: library.accounts, down: library.unreachable, signedOut: library.needsSignIn,
            refusing: library.refusing, trouble: library.health.trouble)
        Button {
            app.settingsPane = .servers
            openSettings()
        } label: {
            AccountRowContent(name: name, face: library.face(of: name), line: line.text, status: line.status)
        }
        .buttonStyle(.plain)
        .help("Account Settings")
        .contextMenu { PeopleMenuContent(app: app, library: library) }
    }

    /// "2 servers", or the one that needs something: a refused sign-in first, then one that isn't answering (down by
    /// `ServerHealth`'s checks, as Home dims its titles). `servers` has one account per server.
    /// `trouble`: what the click helps with, so it is named.
    static func serversLine(
        servers: [Account], down: [Account], signedOut: [Account], refusing: [Account] = [],
        trouble: [String: ServerTrouble] = [:]
    ) -> (text: String, status: ConnectionState) {
        func names(_ accounts: [Account]) -> [String] { ServersPane.servers(accounts).map(\.name) }
        let (out, away, shut, all) = (names(signedOut), names(down), names(refusing), names(servers))
        if out.count == 1 { return ("Signed out of \(out[0])", .signedOut) }
        if out.count > 1 { return ("Signed out of \(out.count) servers", .signedOut) }
        if away.count == 1 {
            let status = down.first.flatMap { trouble[$0.serverID] }.map(ConnectionState.init)
            return status.map { ("\(away[0]): \($0.title)", $0) } ?? ("Can’t reach \(away[0])", .notReachable)
        }
        if away.count > 1 { return ("Can’t reach \(away.count) servers", .notReachable) }
        if !shut.isEmpty { return ("No access to \(shut.count == 1 ? shut[0] : "\(shut.count) servers")", .refused) }
        return (all.count == 1 ? all[0] : "\(all.count) servers", .connected)
    }
}

/// The row itself, apart from the model, so every state can be drawn: the face, the name, and under it the servers'
/// dot and line. Lit under the pointer, as the rows above it.
struct AccountRowContent: View {
    let name: String
    let face: CGImage?
    let line: String
    let status: ConnectionState

    var body: some View {
        Hover { hovering in
            HStack(spacing: 8) {
                ProfileFace(name: name, size: 28, image: face)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.system(size: 13)).lineLimit(1)
                    HStack(spacing: 4) {
                        Circle().fill(status.color).frame(width: 6, height: 6)
                        Text(line).lineLimit(1).truncationMode(.middle)
                    }
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 44)
            .background(hovering ? Palette.fill : .clear, in: .rect(cornerRadius: 8, style: .continuous))
            .contentShape(.rect)
        }
        .accessibilityElement(children: .combine)
    }
}
