#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

struct LibraryPlaylistScreen: View {
    let values: LibraryPlaylistPresentation
    let targets: [RemoteTarget]
    let play: @MainActor () -> Void
    let playItem: @MainActor (MergedItem, RemoteTarget?) -> Void
    let open: @MainActor (MergedItem) -> Void
    let retry: @MainActor () async -> Void
    /// Remove from Playlist, in each row's menu and its trailing swipe; true once the server has taken it out.
    var remove: @MainActor (PlaylistEntry) async -> Bool = { _ in false }
    /// Named in "Can’t Reach Your Servers", as Home and Explore name them.
    var serverNames: [String] = []
    /// The one server it lives on.
    var server: String? = nil
    /// The page's More, beside Play as on a collection's page.
    var more: AnyView? = nil
    var trailingAction: ((LibraryPlaylistEntry) -> AnyView?)? = nil
    var rowOffset: ((LibraryPlaylistEntry) -> CGFloat)? = nil
    @State private var removeFailed = 0
    /// A refused removal says so, as the title page's Add to Playlist does: the row coming back alone says nothing.
    @State private var removeFailedAlert = false
    @State private var question: DestructiveQuestion?
    @State private var removed = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(HomeModel.self) private var home: HomeModel?
    @AppStorage(Preferences.Key.hideSpoilers.rawValue) private var hideSpoilers = Preferences.Default.hideSpoilers

    var body: some View {
        List {
            // The list's first row, as Downloads' filter is: a plain list would pin a header over the titles.
            VStack(alignment: .leading, spacing: 16) {
                Text(values.summary).font(.subheadline).foregroundStyle(.secondary)
                if let server, let home, !values.rows.isEmpty, let note = home.awayNote([server]), !home.health.pending.contains(server) {
                    ServerStatusLine(text: note, online: home.online, signIn: home.signedOutIDs.contains(server) ? server : nil, retry: retry)
                }
                // No Shuffle, at a title page's Play width.
                TitleActionRow { PlayButton(play: play).disabled(values.rows.isEmpty) } circles: { more }
                    .font(.body)
            }
            .listRowSeparator(.hidden)
            contents
        }
        // Plain, as Playlists and Downloads are.
        .listStyle(.plain)
        .animation(reduceMotion ? nil : TouchMotion.move, value: values.rows.map(\.id))
        .touchHaptic(.error, trigger: removeFailed)
        .asksFirst($question)
        .touchHaptic(.warning, trigger: removed)
        .alert("Couldn’t Remove from Playlist", isPresented: $removeFailedAlert) { Button("OK", role: .cancel) {} }
            message: { Text(PagePresentation.playlistRefusedMessage) }
        .preferredColorScheme(.dark)
        .navigationTitle(values.title).navigationBarTitleDisplayMode(.inline)
    }
    @ViewBuilder private var contents: some View {
        if values.failed && values.rows.isEmpty {
            ServersUnreachableView(serverNames: serverNames, server: server, retry: retry).listRowSeparator(.hidden)
        } else if !values.loaded && values.rows.isEmpty {
            LoadingIndicator().frame(maxWidth: .infinity, minHeight: 200).listRowSeparator(.hidden)
        } else if values.loaded && values.rows.isEmpty {
            ContentUnavailableView("Nothing in This Playlist", systemImage: "list.and.film",
                description: Text(EmptyStateWords.playlist)).listRowSeparator(.hidden)
        } else {
            let known = home?.snapshot?.continueWatching ?? []
            let hidden = values.spoilerRows(on: hideSpoilers, known: known)
            let ahead = values.rowsAhead(on: hideSpoilers, known: known)
            ForEach(values.rows) { row in
                // Not a Label: its icon slot is a symbol's width, so a still in it ran out past the row's inset.
                Button { open(row.entry.item) } label: {
                    HStack(spacing: 12) {
                        // As wide in the largest text: a still that grew with it left the words two letters a line.
                        picture(row).frame(width: Artwork.rowHeight * 16 / 9, height: Artwork.rowHeight)
                            .spoilerHidden(hidden.contains(row.id))
                            .overlay(alignment: .bottom) { HomeTileProgress(progress: row.progress) }
                            .watchedArtwork(PageRules.tileIsWatched(row.entry.item), episode: true)
                            .clipShape(.rect(cornerRadius: Artwork.cornerRadius))
                        // Two lines each, so the runtime beside them never cuts an ordinary title short. At the
                        // accessibility sizes the runtime goes under them: the title keeps the row's width.
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.title).lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                            Text(row.detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                            if typeSize.isAccessibilitySize, !row.runtime.isEmpty {
                                Text(row.runtime).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                        // All the room there is: a spacer took half of it, and "Sprite Fright" went on two lines.
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if !typeSize.isAccessibilitySize {
                            Text(row.runtime).font(.subheadline).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).layoutPriority(1)
                        }
                        // It opens the title's page, as a list's row that pushes shows.
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(.rect)
                    .offset(x: rowOffset?(row) ?? 0)
                }
                .foregroundStyle(.primary)
                .accessibilityElement(children: .ignore).accessibilityLabel(row.accessibilityLabel)
                .accessibilityAddTraits(.isButton)
                .itemMenu(
                    row.entry.item, targets: targets, play: playItem, open: open,
                    removeFromPlaylist: { await removeReporting(row.entry) },
                    preview: ItemMenuPreview(
                        request: row.picture, landscape: true, title: row.title,
                        overview: ahead.contains(row.id) ? "" : nil, hidden: hidden.contains(row.id))
                )
                // The list's own gesture for the row's one destructive action; VoiceOver offers it as an action too.
                // Not the destructive role, which would take the row away before the question is answered.
                .swipeActions(edge: .trailing) {
                    Button(ItemMenuRule.title(.removeFromPlaylist), systemImage: TouchItemMenu.symbol(.removeFromPlaylist)) {
                        DestructiveQuestion.perform(.removeFromPlaylist, question: $question, words: .removeFromPlaylist(row.title)) {
                            removed += 1
                            Task { if !(await removeReporting(row.entry)) { removeFailed += 1 } }
                        }
                    }
                    .tint(.red)
                }
                .overlay(alignment: .trailing) { trailingAction?(row) }
                .listRowInsets(.vertical, 8)
            }
            .listSectionSeparator(.hidden)
        }
    }
    /// The menu buzzes on its own; the swipe buzzes here. Both explain.
    private func removeReporting(_ entry: PlaylistEntry) async -> Bool {
        let removed = await remove(entry)
        if !removed { removeFailedAlert = true }
        return removed
    }
    @ViewBuilder private func picture(_ row: LibraryPlaylistEntry) -> some View {
        HomePicture(request: row.picture, artwork: .poster(title: row.title, badged: false))
    }
}

/// The playlist's ellipsis, beside the page's Play: Play On, as a collection's and a title's More have it. No Share (the
/// owner's call).
struct LibraryPlaylistMenu: View {
    let targets: [RemoteTarget]
    let playOn: @MainActor (RemoteTarget) -> Void
    /// The playlist's name, which Rename… starts from and Delete's question names.
    var name = ""
    /// True once the server has taken the new name.
    var rename: (@MainActor (String) async -> Bool)? = nil
    /// True once the server has deleted it; the page that asked then goes back.
    var delete: (@MainActor () async -> Bool)? = nil
    @State private var renaming = false
    @State private var newName = ""
    @State private var question: DestructiveQuestion?
    @State private var failure: String?
    @State private var deleted = 0
    @ScaledMetric(relativeTo: .body) private var symbolSize: CGFloat = 24
    var body: some View {
        Menu {
            if !targets.isEmpty {
                Menu("Play On", systemImage: "play.tv") {
                    PlayOnTargets(targets: targets, play: playOn)
                }
            }
            if rename != nil {
                Button("Rename…", systemImage: "pencil") { newName = name; renaming = true }
            }
            if let delete {
                Section {
                    Button("Delete Playlist", systemImage: "trash", role: .destructive) {
                        question = DestructiveQuestion(.deletePlaylist(name)) {
                            Task {
                                if await delete() { deleted += 1 } else { failure = "Couldn’t Delete Playlist" }
                            }
                        }
                    }
                }
            }
        } label: { Image(systemName: "ellipsis").frame(width: symbolSize, height: symbolSize) }
        .menuIndicator(.hidden).circleButton(floating: true).accessibilityLabel("More")
        .alert("Rename Playlist", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                let name = newName
                Task { if !(await rename?(name) ?? true) { failure = "Couldn’t Rename Playlist" } }
            }
            .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .asksFirst($question)
        .touchHaptic(.warning, trigger: deleted)
        .touchHaptic(.error, trigger: failure) { _, new in new != nil }
        .alert(failure ?? "", isPresented: Binding(presence: $failure)) {
            Button("OK", role: .cancel) {}
        } message: { Text(PagePresentation.playlistRefusedMessage) }
    }
}
#endif
