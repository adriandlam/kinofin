import KinofinKit
import KinofinModels
import SwiftUI

/// The sidebar's Live TV row: every server's channels with what is on now and next, as on the iPhone and iPad.
struct LiveTVView: View {
    /// A test's own.
    var now: @MainActor () -> Date = { .now }
    @Environment(LibraryModel.self) private var library
    @State private var find = ""
    @State private var wide = false
    @State private var chosen: String?
    @FocusState private var focused: Bool

    var body: some View {
        let model = library.liveTV
        let servers = library.homeModel.liveTVServers
        let sections = LiveTVRules.sections(model.channels, servers: servers, isFavorite: isFavorite, find: find)
        let isEmpty = servers.allSatisfy { model.channels[$0.id]?.isEmpty != false }
        // As on the iPhone: once a minute the rows on screen say what is on, and the sections are made outside.
        TimelineView(.everyMinute) { _ in
            let now = now()
            List(selection: $chosen) {
                ForEach(sections) { section in
                    heading(section.title, columns: wide && section.id == sections.first?.id)
                    ForEach(section.rows) { row($0, at: now) }
                }
                .listRowInsets(.horizontal, ListPage.inset)
            }
        }
        .modifier(ListPage())
        .focused($focused)
        .onKeyPress(.return) {
            guard let row = chosenRow(sections) else { return .ignored }
            play(row)
            return .handled
        }
        .onGeometryChange(for: Bool.self) {
            LiveTVRules.isWide($0.size.width, accessibilitySize: false)
        } action: {
            wide = $0
        }
        .overlay {
            if isEmpty {
                let silent = LiveTVRules.silent(model.channels, servers: servers)
                if model.loaded, model.failed || silent != nil {
                    ServersUnreachable(server: model.failed ? nil : silent) { await library.loadLiveTV(force: true) }
                } else if model.loaded {
                    ContentUnavailableView(
                        "No Channels", systemImage: LibraryLink(.liveTV).symbol,
                        description: Text(EmptyStateWords.noChannels))
                } else {
                    ProgressView()
                }
            } else if sections.isEmpty {
                ContentUnavailableView.search(text: find)
            }
        }
        .safeAreaInset(edge: .top) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(LibraryLink(.liveTV).title).font(.system(size: 26, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    TextField("Find a channel", text: $find).textFieldStyle(.roundedBorder).frame(width: 200)
                        .onExitCommand { (find, focused) = ("", true) }
                }
                if !isEmpty { ServersAwayLine() }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 40).padding(.vertical, 8)
        }
        // A favorite taken away goes from Favorites: its channel stays chosen, in its own place, or ⌘L again did nothing.
        .onChange(of: sections.first?.rows.map(\.id)) {
            guard find.isEmpty, let old = chosen, old.hasPrefix("favorites/"), chosenRow(sections) == nil else {
                return
            }
            chosen = "all/" + old.dropFirst("favorites/".count)
        }
        // The arrows are the list's from the start, not the field's.
        .onAppear { focused = true }
        // The player took the keys as it opened. After it the next channel is an arrow and Return away.
        .onChange(of: library.playing == nil) { if $1 { focused = true } }
        // Another person switched to has a model of their own. The clients too: signed in again, or found at another
        // address, a server keeps its ID.
        .task(id: library.accounts.map(\.id) + servers.map { TargetSessions.key($0.client) }) {
            await library.loadLiveTV()
        }
        // The model asks only when one of them is back.
        .onChange(of: library.homeModel.failingIDs) { Task { await library.loadLiveTV() } }
        // The Title menu, with ⌘P and ⌘L, is the chosen channel's.
        .focusedSceneValue(
            \.title, chosenRow(sections).map { TitleFocus(item: shown($0), copies: [], library: library) })
    }

    private func chosenRow(_ sections: [LiveTVSection]) -> LiveTVRow? {
        chosen.flatMap { id in sections.lazy.flatMap(\.rows).first { $0.id == id } }
    }

    private func shown(_ row: LiveTVRow) -> MergedItem { library.homeModel.projectWatched(row.merged) }

    private func isFavorite(_ row: LiveTVRow) -> Bool {
        library.homeModel.projectWatched(row.channel.item, server: row.serverID).userData?.isFavorite == true
    }

    private func play(_ row: LiveTVRow) { Task { await library.play(row.merged) } }

    /// A row and not the section's header, as on the iPhone.
    @ViewBuilder private func heading(_ title: String?, columns: Bool) -> some View {
        if title != nil || columns {
            let name = Text(title ?? "").accessibilityAddTraits(.isHeader).accessibilityHidden(title == nil)
            Group {
                if columns {
                    HStack(spacing: LiveChannelRow.heartSpacing) {
                        LiveTVColumns {
                            name
                        } on: {
                            Text("On Now").accessibilityHidden(true)
                        } next: {
                            Text("Next").accessibilityHidden(true)
                        }
                        Color.clear.frame(width: LiveChannelRow.heartWidth, height: 1)
                    }
                } else {
                    // The whole width: in a third of it a server's long name took two lines.
                    name.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(.headline).foregroundStyle(.secondary).padding(.top, 8)
            .listRowSeparator(.hidden).selectionDisabled()
        }
    }

    private func row(_ row: LiveTVRow, at now: Date) -> some View {
        let item = shown(row)
        let isFavorite = item.isFavorite
        let isDown = library.unreachableIDs.contains(row.serverID)
        let known = library.liveTV.programs(row)
        let line = LiveTVRules.line(row, programs: known, isFavorite: isFavorite, at: now)
        return Hover { hovering in
            LiveChannelRow(
                name: row.channel.number.map { "\($0)  \(row.title)" } ?? row.title,
                logo: item.representative.image(.primary, maxWidth: 200), line: line, isFavorite: isFavorite,
                isWide: wide,
                keepsRoom: library.liveTV.keepsRoom(row), nameLeads: known != nil && line.on == nil,
                showsHeart: isFavorite || hovering || chosen == row.id, isDown: isDown,
                play: {
                    chosen = row.id
                    play(row)
                }, toggle: { Task { await library.setFavorite(item, !isFavorite) } }
            )
            .background {
                if hovering { RoundedRectangle(cornerRadius: 8).fill(Palette.fill).padding(.horizontal, -8) }
            }
        }
        .itemMenu(item)
        .listRowInsets(.vertical, 0)
        .task(id: [Int(now.timeIntervalSinceReferenceDate / 3600), library.liveTV.round]) {
            await library.liveTV.want(row)
        }
    }
}

/// The wide page's columns, the headings' and every row's: they start at the same place whatever they hold.
private struct LiveTVColumns<Name: View, On: View, Next: View>: View {
    @ViewBuilder let name: Name
    @ViewBuilder let on: On
    @ViewBuilder let next: Next

    var body: some View {
        HStack(spacing: 24) {
            ZStack(alignment: .leading) { name }.frame(maxWidth: .infinity, alignment: .leading)
            ZStack(alignment: .leading) { on }.frame(maxWidth: .infinity, alignment: .leading)
            ZStack(alignment: .leading) { next }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// One channel: its logo, number and name, what is on and how far that has got, what comes next, and its heart.
private struct LiveChannelRow: View {
    static let heartSpacing: CGFloat = 12
    static let heartWidth: CGFloat = 24
    let name: String
    let logo: ImageRef?
    let line: LiveLine
    let isFavorite: Bool
    let isWide: Bool
    /// As tall before its programs are in as after. Not where the guide says nothing about it and those around it.
    let keepsRoom: Bool
    /// Nothing is known to be on, so the channel's name is what the row is about, as on the iPhone.
    let nameLeads: Bool
    let showsHeart: Bool
    let isDown: Bool
    let play: () -> Void
    let toggle: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Beside the name where the program stands under it.
        let isTop = keepsRoom && !isWide
        HStack(alignment: isTop ? .top : .center, spacing: Self.heartSpacing) {
            Button(action: play) {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                    .animation(reduceMotion ? nil : Motion.easeOut(0.2), value: line.on != nil || line.last != nil)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(line.spoken).accessibilityValue(isDown ? "Server Unavailable" : "")
            // Its place is kept on every row: the text beside it stays where it is.
            Button(action: toggle) {
                Image(systemName: isFavorite ? "heart.fill" : "heart").font(.system(size: 13))
                    .foregroundStyle(isFavorite ? AnyShapeStyle(Palette.favorite) : AnyShapeStyle(.secondary))
                    .frame(width: Self.heartWidth, height: Self.heartWidth).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(isFavorite ? "Remove from Favorites" : "Add to Favorites")
            .accessibilityLabel(isFavorite ? "Remove from Favorites" : "Add to Favorites")
            .opacity(showsHeart ? 1 : 0)
            .padding(.top, isTop ? 5 : 0)
        }
        .opacity(isDown ? 0.5 : 1)
    }

    @ViewBuilder private var content: some View {
        if isWide {
            LiveTVColumns {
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
            .padding(.vertical, 8)
        } else {
            HStack(alignment: keepsRoom ? .top : .center, spacing: 12) {
                picture
                VStack(alignment: .leading, spacing: 2) {
                    nameText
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
            .padding(.vertical, 8)
        }
    }

    private var picture: some View {
        Artwork(ref: logo, contentMode: .fit)
            .padding(4)
            .overlay { if logo == nil { Image(systemName: "tv").font(.title3).foregroundStyle(.white) } }
            .frame(width: 64, height: 40)
            // Between black and white: logos are drawn for either, and one of them was invisible.
            .background(Color(red: 0x63 / 255, green: 0x63 / 255, blue: 0x66 / 255), in: .rect(cornerRadius: 6))
    }

    private var nameText: some View {
        ZStack(alignment: .leading) {
            // As tall small as large: the answer that says which it is must not move the rows below.
            if keepsRoom, !isWide { Text(verbatim: " ").font(.headline).hidden() }
            // In a column of their own the names all look alike, and two lines are no taller than the logo.
            Text(name).font(isWide ? .body : nameLeads ? .headline : .subheadline)
                .foregroundStyle(nameLeads || isWide ? .primary : .secondary)
                .monospacedDigit().lineLimit(isWide ? 2 : 1).multilineTextAlignment(.leading)
        }
    }

    @ViewBuilder private var onNow: some View {
        if let on = line.on {
            VStack(alignment: .leading, spacing: 0) {
                Text(on).font(.headline).lineLimit(1)
                if let fraction = line.fraction { ProgressBar(fraction: fraction, height: 3).padding(.vertical, 5) }
            }
            .transition(.opacity)
        }
    }

    @ViewBuilder private var lastText: some View {
        if let last = line.last {
            Text(last).font(.subheadline).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                .transition(.opacity)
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
