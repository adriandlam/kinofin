import KinofinKit
import KinofinModels
import SwiftUI

/// Explore (board `Explore`): Library | Discover on the title line, the genres as wide tiles, then shelves of
/// the movies by decade and the titles like ones watched lately, taken in turn.
struct ExploreView: View {
    let model: ExploreLibraryModel
    @Environment(LibraryModel.self) private var library
    @State private var shownMode: ExploreLibraryModel.Mode?

    /// Discover's page once it has been shown, or built ahead while Explore is up: from then on both pages stay
    /// built and a switch only crossfades them. Rebuilding the Library page took 70–80 ms on 3,000 movies, mid-slide
    /// of the segment, which stuttered (owner, 2026-12-05).
    @State private var discoverBuilt = false

    var body: some View {
        ZStack {
            page(.library)
            if discoverBuilt || model.mode == .discover { page(.discover) }
        }
        .animation(Motion.easeOut(Motion.fade), value: model.mode)
        .background(Palette.window)
        .onChange(of: model.mode) { if model.mode == .discover { discoverBuilt = true } }
        // Disconnected with Discover showing: its placeholders stayed for good, with no switch left to leave them by.
        .onChange(of: library.seerr.hasSeerr, initial: true) { _, has in if has == false { model.mode = .library } }
        .toolbar {
            if library.hasSeerr, model.mode == .discover {
                ToolbarItem(placement: .primaryAction) {
                    Button(action: library.openRequests) { Label("Requests", systemImage: "tray.full") }
                        .help("Requests")
                        .accessibilityLabel("Requests")
                }
            }
        }
        .task { await library.loadExplore() }
        .onChange(of: library.homeModel.failingIDs) { old, _ in
            if library.isBack(after: old) { Task { await library.loadExplore() } }
        }
        // Connected, or connected anew in Settings with this page open: a refused key's message sends people there.
        .task(id: library.seerr.accountID) {
            guard library.hasSeerr else { return }
            await library.discover.load()
            // Built while nothing else moves, so the first switch is as light as the rest.
            try? await Task.sleep(for: .milliseconds(600))
            discoverBuilt = true
        }
    }

    /// The title line and the page's margins: what a message in the middle of the page shares the window with.
    private static let taken: CGFloat = 4 + 52 + 12 + 40

    /// One mode's page in its own scroll view, kept while hidden so it keeps its place too.
    private func page(_ mode: ExploreLibraryModel.Mode) -> some View {
        let shown = model.mode == mode
        return ScrollView {
            // The title sits closer to the first section than the sections sit to each other, as on the board, and
            // by the same 12 pt whichever of Library and Discover shows (Discover's first shelf sat 20 pt lower).
            VStack(alignment: .leading, spacing: 12) {
                // The switch on the title's line, as the library grids' filter (owner, 2026-12-05); glass, where the
                // system's boxed control read as a stray one. Each page has its own, so it scrolls with its title.
                HStack {
                    Text("Explore")
                        .font(.system(size: 26, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if library.hasSeerr {
                        PageTabs(
                            selection: echoed(Bindable(model).mode, shown: $shownMode),
                            tabs: [(.library, "Library"), (.discover, "Discover")])
                    }
                }
                .frame(height: 52)
                .padding(.horizontal, 40)
                VStack(alignment: .leading, spacing: 32) {
                    if mode == .library {
                        if model.failed || library.homeModel.isOffline {
                            ServersUnreachable { await library.loadExplore(force: true) }.centeredInPage(taken: Self.taken)
                        } else {
                            genres
                            ForEach(Array(shelves.enumerated()), id: \.offset) { _, shelf in shelf }
                        }
                    } else if let discover = library.discover.shelves {
                        if discover.isEmpty {
                            ContentUnavailableView("No Titles", systemImage: "film").centeredInPage(taken: Self.taken)
                        }
                        ForEach(discover, id: \.0) { name, titles in SeerrShelf(title: name, titles: titles) }
                    } else if let failure = library.discover.failure {
                        SeerrUnavailable(failure: failure) { await library.discover.retry() }
                            .centeredInPage(taken: Self.taken)
                    } else {
                        SeerrShelf(title: "Trending", titles: nil)
                    }
                }
            }
            .padding(.top, 4)
            .padding(.bottom, 40)
            .pageScrolling()
        }
        .opacity(shown ? 1 : 0)
        .allowsHitTesting(shown)
        .accessibilityHidden(!shown)
    }

    private var shown: ExploreLibraryModel.Shown { model.shown(library.visibility, genres: library.browse.visibleGenres) }

    private var genres: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Genres")
                .font(.system(size: 17, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 40)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 16) {
                    if let tiles = shown.genres {
                        ForEach(tiles) { tile in
                            Button { library.show(.genre(tile.name)) } label: {
                                Hover { hovering in GenreTileView(tile: tile).environment(\.tileHovering, hovering) }
                            }
                                .buttonStyle(.plain)
                        }
                    } else {
                        ForEach(0..<5, id: \.self) { _ in GenreTileView(tile: .init(name: "Genre", art: nil)) }
                            .redacted(reason: .placeholder)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, 40, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .pagingArrows(artHeight: GenreTileView.size.height)
            .scrollClipDisabled()
        }
    }

    /// A decade, then a "Because You Watched", in turn, so neither kind sinks to the bottom.
    private var shelves: [AnyView] {
        let decades = shown.decades.map { decade in
            AnyView(
                Shelf(title: AttributedString("From the \(decade.label)"), items: library.shown(decade.items), seeAll: { library.show(.decade(decade.start)) }) {
                    PosterTile(item: $0)
                })
        }
        let because = shown.because.map { row in
            AnyView(Shelf(title: Self.becauseLabel(row.title), items: library.shown(row.items)) { PosterTile(item: $0) })
        }
        return ExploreRules.interleave(decades, because)
    }

    /// "Because You Watched" grey, then the title in the label colour.
    nonisolated static func becauseLabel(_ title: String) -> AttributedString {
        var lead = AttributedString(ExploreRules.becauseLead)
        lead.foregroundColor = .secondary
        return lead + AttributedString(title)
    }
}

struct GenresView: View {
    let model: ExploreLibraryModel
    @Environment(LibraryModel.self) private var library

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Genres").font(.system(size: 26, weight: .bold)).accessibilityAddTraits(.isHeader)
                if model.failed || library.homeModel.isOffline {
                    ServersUnreachable { await library.loadExplore(force: true) }.centeredInPage(taken: Self.taken)
                } else if let tiles = model.shown(library.visibility, genres: library.browse.visibleGenres).genres {
                    if tiles.isEmpty {
                        ContentUnavailableView("No Genres", systemImage: "square.grid.2x2").centeredInPage(taken: Self.taken)
                    } else {
                        ServersAwayLine()
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: GenreTileView.size.width), spacing: 16, alignment: .leading)], spacing: 16) {
                            ForEach(tiles) { tile in
                                Button { library.show(.genre(tile.name)) } label: {
                                    Hover { hovering in GenreTileView(tile: tile).environment(\.tileHovering, hovering) }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                } else {
                    ProgressView().centeredInPage(taken: Self.taken)
                }
            }
            .padding(.horizontal, 40).padding(.top, 4).padding(.bottom, 40)
            .pageScrolling()
        }
        .background(Palette.window)
        .task { await library.loadExplore() }
        .onChange(of: library.homeModel.failingIDs) { old, _ in
            if library.isBack(after: old) { Task { await library.loadExplore() } }
        }
    }

    /// The title line and the page's margins: what a message in the middle of the page shares the window with.
    private static let taken: CGFloat = 4 + 31 + 16 + 40
}

/// No server answered and nothing is held: the iPhone's state, in its words (`HomeModel.blankPage`). `server`: the one a
/// playlist lives on. `showAll`: nothing here is downloaded, but the page has a list to show. `retry`: what the page
/// asks again, beside Home.
struct ServersUnreachable: View {
    var server: String? = nil
    var showAll: (title: String, run: () -> Void)? = nil
    var retry: () async -> Void = {}
    @Environment(LibraryModel.self) private var library
    @Environment(\.signInAgain) private var signInAgain

    var body: some View {
        content(library.homeModel.blankPage(on: server))
            .task { await library.homeModel.findOut(server.map { [$0] }) }
    }

    @ViewBuilder private func content(_ page: BlankPage) -> some View {
        if page == .connecting {
            ProgressView(page.title)
        } else {
            ContentUnavailableView {
                Label(page.title, systemImage: page.symbol)
            } description: {
                Text(page.detail(device: DeviceIdiom.current.name))
            } actions: {
                VStack(spacing: 8) {
                    if let account = helped(page) {
                        Button(library.homeModel.action(for: account.serverID)) { signInAgain(account) }
                    } else {
                        TryAgainButton {
                            await library.health.check()
                            async let home: Void = library.refreshHome()
                            await retry()
                            await home
                        }
                    }
                    if let showAll { Button(showAll.title, action: showAll.run).buttonStyle(.borderless) }
                }
            }
        }
    }

    /// Whose server only the person can bring back, where trying again doesn't.
    private func helped(_ page: BlankPage) -> Account? {
        switch page {
        case .signedOut: library.needsSignIn.first { server == nil || $0.serverID == server }
        case .blocked(let id, _, _): library.accounts.first { $0.serverID == id }
        default: nil
        }
    }
}

/// Over a list while a server is away, in the iPhone's words, with what brings it back.
/// `note`: the page's own, when the servers are there and only this list went unanswered.
struct ServersAwayLine: View {
    var note: String? = nil
    @Environment(LibraryModel.self) private var library
    @Environment(\.signInAgain) private var signInAgain

    var body: some View {
        let away = library.homeModel.awayLine
        if let text = away?.text ?? note {
            HStack(spacing: 12) {
                Text(text).font(.system(size: 13)).foregroundStyle(.secondary)
                if let help = library.help(with: text, signIn: away?.signIn) {
                    Button(help.action) { signInAgain(help.account) }.controlSize(.small)
                } else if away?.canRetry ?? true {
                    TryAgainButton { await library.refreshPage() }.controlSize(.small)
                }
            }
            .task { await library.homeModel.findOut() }
        }
    }
}

extension LibraryModel {
    /// What stands in Try Again's place in a line about a server that only the person can bring back, as on the iPhone:
    /// its sign-in, its headers or its certificate.
    func help(with line: String, signIn: String?) -> (account: Account, action: String)? {
        guard let id = signIn ?? homeModel.blocked(in: line), let account = accounts.first(where: { $0.serverID == id })
        else { return nil }
        return (account, homeModel.action(for: id))
    }
}

extension EnvironmentValues {
    /// Opens what helps with a server: the window's sheet where it refused its saved sign-in, else Settings › Servers.
    @Entry var signInAgain: @MainActor (Account) -> Void = { _ in }
}

/// A genre: a backdrop from its newest title under a dark fade, the name over its foot.
private struct GenreTileView: View {
    let tile: ExploreRules.GenreTile
    static let size = CGSize(width: 200, height: 112)

    var body: some View {
        Artwork(ref: tile.art?.representative.image(.backdrop, maxWidth: 400))
            .overlay {
                LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
            }
            .overlay(alignment: .bottomLeading) {
                Text(tile.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.onMedia)
                    .lineLimit(1)
                    .padding(12)
            }
            .frame(width: Self.size.width, height: Self.size.height)
            .tileArt(cornerRadius: 10, mark: .none)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(tile.name)
            .accessibilityAddTraits(.isButton)
    }
}
