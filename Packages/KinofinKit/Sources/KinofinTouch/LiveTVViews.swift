#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

/// Library's Live TV row: every server's channels with what is on now and next.
struct RemoteLiveTVView: View {
    @Environment(HomeModel.self) private var home
    @Environment(LibraryBrowseModel.self) private var library
    @Environment(RemoteModel.self) private var remote
    @Environment(\.playNotices) private var playNotices
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let model = library.liveTV
        let servers = home.liveTVServers
        LiveTVScreen(
            servers: servers, channels: model.channels, loaded: model.loaded, failed: model.failed, round: model.round,
            down: home.failingIDs, targets: remote.devices.map(\.target),
            programs: model.programs, keepsRoom: model.keepsRoom, want: model.want,
            isFavorite: { home.projectWatched($0.channel.item, server: $0.serverID).userData?.isFavorite == true },
            setFavorite: { row, on in Task { await home.change(row.merged, favorite: on) } },
            play: { playNotices.play($0.merged, on: $1, remote: remote) }, retry: refresh, serverNames: home.serverNames
        )
        .pageRefreshable { await refresh() }
        .modifier(LibraryDestinationToolbar())
        .task(id: [String(library.revision)] + servers.map(\.id)) { await load() }
        // The model asks only when one of them is back.
        .onChange(of: home.failingIDs) { Task { await load() } }
        // The row that led here is gone too: nobody may watch any more, or there is no tuner.
        .onChange(of: servers.isEmpty) { if $1 { dismiss() } }
    }

    private func refresh() async {
        await home.askAway()
        await load(force: true)
    }

    private func load(force: Bool = false) async {
        let refused = await library.liveTV.load(
            servers: home.liveTVServers, failing: home.failingIDs, force: force)
        // The right to watch was taken away: Home, asked again, has Library's row go.
        if refused { await home.refresh() }
    }
}

struct LiveTVScreen: View {
    let servers: [SignedInServer]
    let channels: [String: [LiveChannel]]
    let loaded: Bool
    let failed: Bool
    var round = 0
    var down: Set<String> = []
    var targets: [RemoteTarget] = []
    let programs: @MainActor (LiveTVRow) -> [LiveProgram]?
    var keepsRoom: @MainActor (LiveTVRow) -> Bool = { _ in true }
    var want: @MainActor (LiveTVRow) async -> Void = { _ in }
    let isFavorite: @MainActor (LiveTVRow) -> Bool
    let setFavorite: @MainActor (LiveTVRow, Bool) -> Void
    /// On this destination, or on a device the menu names.
    let play: @MainActor (LiveTVRow, RemoteTarget?) -> Void
    let retry: @MainActor () async -> Void
    var serverNames: [String] = []
    /// A gallery's own, which stands still.
    var now: @MainActor () -> Date = { .now }
    @State private var find = ""
    @State private var wide = false
    @State private var plays = 0
    @State private var hearts = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        let sections = LiveTVRules.sections(channels, servers: servers, isFavorite: isFavorite, find: find)
        let isEmpty = servers.allSatisfy { channels[$0.id]?.isEmpty != false }
        let silent = LiveTVRules.silent(channels, servers: servers)
        Group {
            if loaded && isEmpty && (failed || silent != nil) {
                ServersUnreachableView(serverNames: serverNames, server: failed ? nil : silent, retry: retry)
            } else if loaded && isEmpty {
                ContentUnavailableView(
                    "No Channels", systemImage: LibraryLink(.liveTV).symbol,
                    description: Text(EmptyStateWords.noChannels))
            } else if isEmpty {
                LoadingIndicator().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if sections.isEmpty {
                ContentUnavailableView.search(text: find)
            } else {
                list(sections)
            }
        }
        .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: isEmpty)
        .onGeometryChange(for: Bool.self) { [large = typeSize.isAccessibilitySize] in
            LiveTVRules.isWide($0.size.width, accessibilitySize: large)
        } action: {
            wide = $0
        }
        // Under the title on the iPad too: beside the tabs it shrank to a second magnifying glass next to Search's.
        .searchable(text: $find, placement: .navigationBarDrawer, prompt: Text("Find a channel"))
        // As on Search: while typing, the iPad's field took the place of the tabs and of the way back.
        .searchPresentationToolbarBehavior(PadLayout.wide(width) ? .avoidHidingContent : .automatic)
        .background { TypingEndsAtTabBar() }
        .touchHaptic(.impact(weight: .light), trigger: plays)
        .touchHaptic(.impact(weight: .light), trigger: hearts)
        .preferredColorScheme(.dark)
        .navigationTitle(LibraryLink(.liveTV).title).browseTitle()
    }

    private func list(_ sections: [LiveTVSection]) -> some View {
        // Once a minute the rows on screen say what is on: the sections are made outside, and a row that says the same
        // isn't drawn again.
        TimelineView(.everyMinute) { _ in
            let now = now()
            List {
                ServersAwayLine(retry: retry).listRowSeparator(.hidden)
                ForEach(sections) { section in
                    Section {
                        heading(section.title, columns: wide && section.id == sections.first?.id)
                        ForEach(section.rows) { row($0, at: now) }
                    }
                    .listSectionSeparator(.hidden)
                }
            }
            .listStyle(.plain)
        }
    }

    /// A row and not the section's header, which stays at the top with nothing behind it.
    @ViewBuilder private func heading(_ title: String?, columns: Bool) -> some View {
        if title != nil || columns {
            let name = Text(title ?? "").accessibilityAddTraits(.isHeader).accessibilityHidden(title == nil)
            Group {
                if columns {
                    LiveTVColumns {
                        name
                    } on: {
                        Text("On Now").accessibilityHidden(true)
                    } next: {
                        Text("Next").accessibilityHidden(true)
                    }
                } else {
                    // The whole width: in a third of an iPhone's, large text broke inside a word.
                    name.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(.headline).foregroundStyle(.secondary).listRowSeparator(.hidden)
        }
    }

    private func row(_ row: LiveTVRow, at now: Date) -> some View {
        let isFavorite = isFavorite(row)
        let isDown = down.contains(row.serverID)
        let known = programs(row)
        let line = LiveTVRules.line(row, programs: known, isFavorite: isFavorite, at: now)
        let entry = isFavorite ? ItemMenuEntry.removeFavorite : .addFavorite
        return Button {
            plays += 1
            play(row, nil)
        } label: {
            LiveChannelRow(
                name: row.channel.number.map { "\($0)  \(row.title)" } ?? row.title,
                logo: HomeWords.picture(item: row.merged, kind: .primary, servers: servers, width: 300, down: down),
                line: line, isFavorite: isFavorite, isWide: wide, keepsRoom: keepsRoom(row),
                nameLeads: known != nil && line.on == nil
            )
            .opacity(isDown ? 0.5 : 1)
        }
        .foregroundStyle(.primary)
        .accessibilityElement(children: .ignore).accessibilityLabel(line.spoken)
        .accessibilityValue(isDown ? "Server Unavailable" : "")
        .accessibilityAddTraits(.isButton)
        .itemMenu(row.merged, targets: targets, play: { play(row, $1) })
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(TouchItemMenu.title(entry), systemImage: TouchItemMenu.symbol(entry)) {
                if !isFavorite { hearts += 1 }
                setFavorite(row, !isFavorite)
            }
            .tint(TouchHeartButton.pink)
        }
        .listRowInsets(.vertical, 0)
        .task(id: [Int(now.timeIntervalSinceReferenceDate / 3600), round]) { await want(row) }
    }
}

/// The wide page's columns and the heart after them, the headings' and every row's: they start at the same place
/// whatever they hold.
private struct LiveTVColumns<Name: View, On: View, Next: View>: View {
    var isFavorite = false
    @ViewBuilder let name: Name
    @ViewBuilder let on: On
    @ViewBuilder let next: Next

    var body: some View {
        HStack(spacing: 24) {
            ZStack(alignment: .leading) { name }.frame(maxWidth: .infinity, alignment: .leading)
            ZStack(alignment: .leading) { on }.frame(maxWidth: .infinity, alignment: .leading)
            ZStack(alignment: .leading) { next }.frame(maxWidth: .infinity, alignment: .leading)
            LiveTVHeart(isFavorite: isFavorite)
        }
    }
}

/// Its place is kept on every row: a favorite's text is cut where any other's is.
private struct LiveTVHeart: View {
    let isFavorite: Bool

    var body: some View {
        Image(systemName: "heart.fill").font(.footnote).foregroundStyle(TouchHeartButton.pink)
            .opacity(isFavorite ? 1 : 0).accessibilityHidden(true)
    }
}

/// One channel: its logo, number and name, what is on and how far that has got, and what comes next.
private struct LiveChannelRow: View {
    let name: String
    let logo: URLRequest?
    let line: LiveLine
    let isFavorite: Bool
    let isWide: Bool
    /// As tall before its programs are in as after. Not where the guide says nothing about it and those around it.
    let keepsRoom: Bool
    /// Nothing is known to be on, so the channel's name is what the row is about. A list without a guide was all grey.
    let nameLeads: Bool
    @ScaledMetric(relativeTo: .headline) private var scale = 1.0
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var isStacked: Bool { typeSize.isAccessibilitySize }
    private var says: Bool { line.on != nil || line.last != nil }

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: says)
    }

    @ViewBuilder private var content: some View {
        if isWide {
            LiveTVColumns(isFavorite: isFavorite) {
                HStack(spacing: 12) {
                    picture
                    nameText
                }
            } on: {
                if keepsRoom { room { onNow } } else { onNow }
            } next: {
                if let time = line.time, let next = line.next {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(time).monospacedDigit()
                        Text(next)
                    }
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1).transition(.opacity)
                } else {
                    lastText
                }
            }
            .padding(.vertical, 10)
        } else {
            let layout =
                isStacked
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                : AnyLayout(HStackLayout(alignment: keepsRoom ? .top : .center, spacing: 12))
            layout {
                picture
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        nameText.frame(maxWidth: .infinity, alignment: .leading)
                        LiveTVHeart(isFavorite: isFavorite)
                    }
                    if keepsRoom {
                        room {
                            onNow
                            lastText
                        }
                    } else {
                        onNow
                        lastText
                    }
                }
            }
            .padding(.vertical, 10)
        }
    }

    private var picture: some View {
        let scale = min(scale, 1.5)
        return HomePicture(request: logo, fallbackColor: .clear, contentMode: .fit)
            .padding(4)
            .overlay { if logo == nil { Image(systemName: "tv").font(.title3).foregroundStyle(.white) } }
            .frame(width: 64 * scale, height: 40 * scale)
            // Between black and white: logos are drawn for either, and one of them was invisible.
            .background(Color(red: 0x63 / 255, green: 0x63 / 255, blue: 0x66 / 255), in: .rect(cornerRadius: 6))
    }

    private var nameText: some View {
        ZStack(alignment: .leading) {
            // As tall small as large: the answer that says which it is must not move the rows below.
            if keepsRoom, !isWide { Text(verbatim: " ").font(.headline).hidden() }
            // In a column of their own the names all look alike, and two lines are no taller than the logo: upright, one
            // cut most of them.
            Text(name).font(nameLeads && !isWide ? .headline : .subheadline)
                .foregroundStyle(nameLeads || isWide ? .primary : .secondary)
                .monospacedDigit().lineLimit(isStacked ? nil : isWide ? 2 : 1).multilineTextAlignment(.leading)
        }
    }

    @ViewBuilder private var onNow: some View {
        if let on = line.on {
            VStack(alignment: .leading, spacing: 0) {
                Text(on).font(.headline).lineLimit(isStacked ? nil : 1).multilineTextAlignment(.leading)
                if let fraction = line.fraction { ProgressCapsule(fraction: fraction).padding(.vertical, 5) }
            }
            .transition(.opacity)
        }
    }

    @ViewBuilder private var lastText: some View {
        if let last = line.last {
            Text(last).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                .lineLimit(isStacked ? nil : 1).multilineTextAlignment(.leading).transition(.opacity)
        }
    }

    /// Room for a program's name, its thin line and, where it stands under them, the next program.
    private func room(@ViewBuilder _ content: () -> some View) -> some View {
        ZStack(alignment: isWide ? .leading : .topLeading) {
            VStack(alignment: .leading, spacing: 2) {
                VStack(spacing: 0) {
                    Text(verbatim: " ").font(.headline)
                    Color.clear.frame(width: 1, height: 13)
                }
                if !isWide { Text(verbatim: " ").font(.subheadline) }
            }
            .hidden()
            VStack(alignment: .leading, spacing: 2) { content() }
        }
    }
}
#endif
