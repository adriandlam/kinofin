import KinofinKit
import KinofinModels
import SwiftUI

/// A movie's page: Home's hero as it stood (the same height, picture, title, facts, two lines of synopsis and Play on
/// the same lines), so a click on the hero moves nothing; then the director, audio and subtitles, and the cast.
struct MovieView: View {
    let model: TitlePage
    @Environment(LibraryModel.self) private var library

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                DetailHero(item: model.merged, heightShare: 0.62, asHome: true) {
                    MetadataRow(item: model.item, critics: library.criticsScore(model.merged, item: model.item), trakt: library.traktFacts(model.merged))
                    if let overview = model.item.overview { Synopsis(text: overview) }
                    let down = library.awayNote(model.merged)
                    PlayButton(
                        copies: [], selected: .constant(nil), title: model.moviePlayTitle, enabled: model.offersPlay && down == nil
                    ) {
                        await model.play()
                    }
                    .actions(model)
                    .padding(.top, 12)
                } below: {
                    let down = library.awayNote(model.merged)
                    let download = library.download(of: model.merged)
                    let bar = model.watchBar
                    // A bar under it sits 16 pt away, not the 26 it keeps from the actions.
                    if down == nil, model.emptyNote == nil {
                        PageTracksLine(page: model).padding(.bottom, download != nil || bar != nil ? -20 : 0)
                    }
                    DownloadLine(
                        download: download, server: download.map { library.serverName($0.manifest.serverID) } ?? "",
                        rate: download.flatMap { library.downloads.rates[$0.id] }, aboveWatchBar: bar != nil)
                    WatchBarView(bar: bar)
                        .animation(Motion.easeOut(Motion.fade), value: bar)
                    if let down { PageDownLine(text: down, item: model.merged) { await library.refreshHome(); await model.reload() } }
                    EmptyPageLine(page: model)
                }
                About(item: model.item, copy: model.described).padding(.horizontal, 40).transition(.opacity)
                CastShelf(item: model.item).transition(.opacity)
                if !model.extras.isEmpty { ExtrasShelf(extras: model.extras).transition(.opacity) }
                SimilarShelf(model: model.model)
            }
            .padding(.bottom, 40)
            // What only the servers know (the director, the tracks, the cast) fades in under the hero.
            .animation(Motion.easeOut(Motion.fade), value: model.loaded)
            .pageScrolling()
        }
        .ignoresSafeArea(edges: .top)
        .background(Palette.window)
        // Every visit: the page shows what it had at once and takes the servers' latest state when it lands.
        .task(id: model.id) {
            await model.load()
            await model.holdIndex()
        }
        // A server that is back, or lets this account in again, is asked for what it couldn't say, as on the iPhone.
        .onChange(of: library.homeModel.failingIDs) { if model.model.asksAgain(away: $0, now: $1) { Task { await model.reload() } } }
        .task(id: TraktRules.ids(model.merged)) { await library.trakt.loadScores(model.merged) }
        // No copy has a Tomatometer: Trakt, then Seerr, is asked, once, as soon as the title's TMDB id is known.
        .task(id: CriticsRules.seerrKey(model.merged, item: model.item).map { "\($0.type.rawValue)/\($0.tmdbID)" }) {
            await library.loadCritics(model.merged, item: model.item)
        }
        .focusedSceneValue(\.title, TitleFocus(item: model.merged, copies: model.copies, library: library, page: model))
        .navigationTitle(model.item.name)
        .toolbar(removing: .title)
    }
}

/// The hero of a detail page: backdrop, logo or title, then the facts and actions the page passes in. What a page
/// hangs `below` them (a started title's bar, a server that is down) makes the hero that much taller, so the title,
/// the facts and Play stay on Home's lines whether or not it is there. The line of tracks alone fits in the hero's foot:
/// the picture stays Home's too.
struct DetailHero<Content: View, Below: View>: View {
    let name: String
    let heading: HeroContent
    let backdrop: AnyView
    var heightShare: CGFloat
    /// As tall as Home's hero, once Home has been laid out: a movie's page.
    var asHome = false
    @ViewBuilder var content: Content
    @ViewBuilder var below: Below
    @Environment(LibraryModel.self) private var library: LibraryModel?
    @State private var hangs: CGFloat = 0
    /// How tall the words are: the hero is never shorter than they need.
    @State private var words: CGFloat = 0

    init(
        item: MergedItem, heightShare: CGFloat, asHome: Bool = false, @ViewBuilder content: () -> Content,
        @ViewBuilder below: () -> Below
    ) {
        name = item.title
        heading = HeroContent.for(item)
        backdrop = AnyView(Artwork(ref: item.image(.backdrop, maxWidth: TitlePage.backdropWidth)))
        self.heightShare = heightShare
        self.asHome = asHome
        self.content = content()
        self.below = below()
    }

    static var foot: CGFloat { 36 }
    /// Clear of the toolbar, which the page runs under.
    static var headroom: CGFloat { 76 }

    /// The hero's height: its share of the window, or what its words need when a long synopsis needs more. They are
    /// set from the bottom up, so a hero too short for them pushed its title up under the toolbar.
    static func height(share: CGFloat, words: CGFloat) -> CGFloat {
        max(share, words + foot + headroom)
    }

    var body: some View {
        let tucked = hangs <= PageTracksLine.height ? hangs : 0
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HeroHeading(name: name, content: heading)
                content
            }
            VStack(alignment: .leading, spacing: 10) { below }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { hangs = $0 }
        }
        .frame(width: 560, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { words = $0 }
        .foregroundStyle(Palette.onMedia)
        .padding(.leading, 40)
        .padding(.bottom, Self.foot - tucked)
        .frame(maxWidth: .infinity, alignment: .bottomLeading)
        .containerRelativeFrame(.vertical, alignment: .bottom) { [shelf = asHome ? library?.homeShelfHeight ?? 0 : 0, heightShare, hangs = hangs - tucked, words = words - tucked] height, _ in
            Self.height(share: (shelf > 0 ? HeroView.height(in: height, shelf: shelf) : height * heightShare) + hangs, words: words)
        }
        .background {
            ZStack {
                Palette.fill
                backdrop
                HeroScrim()
            }
            .backgroundExtensionEffect()
        }
    }
}

/// Under the hero, the facts that help decide: who directed it, and the audio and subtitle languages of the copy Play
/// plays. The synopsis is in the hero, as on Home and a show's page.
private struct About: View {
    let item: BaseItem
    let copy: PlayableCopy?

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
            ForEach(PageRules.about(item, copy: copy)) { row in fact(row.label, row.value) }
        }
        .font(.system(size: 12))
        .frame(maxWidth: 560, alignment: .leading)
    }

    @ViewBuilder private func fact(_ label: String, _ value: String) -> some View {
        if !value.isEmpty {
            GridRow {
                Text(label).foregroundStyle(.secondary).frame(width: 72, alignment: .leading)
                Text(value)
            }
        }
    }
}

/// A title's trailers and special features, on its page: stills that play in Kinofin's player. A page with none has
/// no row: no heading over nothing.
struct ExtrasShelf: View {
    let extras: [MergedItem]

    var body: some View {
        Shelf(title: "Extras", items: extras, plays: true) { StillTile(item: $0) }
    }
}

/// More Like This, last on a movie's page and a show's: what the title's server suggests, with each one's copies on the
/// other servers. Asked for once the page's end, where it goes, first scrolls into view; nothing suggested, no row.
struct SimilarShelf: View {
    let model: TitlePageModel
    @Environment(LibraryModel.self) private var library
    @State private var wanted = false
    @State private var titles: [MergedItem] = []
    @State private var foundFor: [String] = []

    var body: some View {
        Group {
            let shown = library.shown(library.visibility.items(titles))
            if shown.isEmpty {
                Color.clear.frame(height: 1).onScrollVisibilityChange { if $0 { wanted = true } }
            } else {
                Shelf(title: "More Like This", items: shown) { PosterTile(item: $0) }
                    .transition(.opacity.animation(Motion.easeOut(Motion.fade)))
            }
        }
        .task(id: wanted ? model.similarSource.map { [$0.serverID, $0.item.id] } : nil) {
            // Run again each time the page comes back, it keeps what it found: a server gives them in another order each time.
            guard wanted, let source = model.similarSource, foundFor != [source.serverID, source.item.id] else { return }
            let found = await TitlePageModel.similar(to: source, servers: library.detailServers, down: library.failingIDs,
                held: library.heldForSearch() ?? [])
            guard !Task.isCancelled else { return }
            titles = found
            foundFor = found.isEmpty ? [] : [source.serverID, source.item.id]
        }
    }
}

/// The cast, on a movie's page and a show's: faces in circles, names and roles under them; a face opens what that
/// person is in.
struct CastShelf: View {
    let item: BaseItem

    var body: some View {
        let cast = PageRules.cast(item)
        if !cast.isEmpty {
            let roles = PageRules.roles(cast)
            Shelf(title: "Cast", items: PageRules.people(cast, serverID: item.serverID), artHeight: FaceTile<Artwork>.size) { person in
                FaceTile(name: person.title, detail: roles[person.id] ?? "", hasFace: person.representative.imageTags?["Primary"] != nil) {
                    Artwork(ref: person.representative.image(.primary, maxWidth: Int(FaceTile<Artwork>.size * 2)))
                }
            }
        }
    }
}

extension DetailHero where Below == EmptyView {
    init(item: MergedItem, heightShare: CGFloat, @ViewBuilder content: () -> Content) {
        self.init(item: item, heightShare: heightShare, content: content) {}
    }

    /// A title not in the library: its name set large over TMDB's backdrop.
    init(name: String, backdropURL: URL?, heightShare: CGFloat, @ViewBuilder content: () -> Content) {
        self.name = name
        heading = .title(name)
        backdrop = AnyView(RemoteArt(url: backdropURL, symbolSize: 0, pixels: 1280).opacity(backdropURL == nil ? 0 : 1))
        self.heightShare = heightShare
        self.content = content()
        below = EmptyView()
    }
}

/// A started title's watch bar under its actions, the download bar's twin in the neutral fill: what resumes on the
/// left, the time left on the right (canvas Show board).
struct WatchBarView: View {
    let bar: PageWatchBar?

    var body: some View {
        if let bar {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    if let label = bar.label {
                        Text(label).fontWeight(.semibold).foregroundStyle(Palette.onMedia).lineLimit(1)
                    }
                    Spacer(minLength: 12)
                    Text(bar.timeLeft).monospacedDigit().foregroundStyle(Palette.onMediaSecondary)
                }
                .font(.system(size: 13))
                ProgressBar(fraction: bar.fraction)
            }
            .frame(width: 300)
            .padding(.top, 26)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([bar.label, bar.timeLeft].compactMap { $0 }.joined(separator: ", "))
            .transition(.opacity)
        }
    }
}

/// `DownLine` on a title's page: what helps stands beside the reason. A server that signed this person out wants a sign-in,
/// not Try Again, and one behind a login proxy its headers.
struct PageDownLine: View {
    let text: String
    /// What Play would play: the movie, or the show's next episode.
    let item: MergedItem
    let retry: () async -> Void
    @Environment(LibraryModel.self) private var library
    @Environment(\.signInAgain) private var signInAgain

    var body: some View {
        let account = library.needsSignIn.first { account in item.copies.contains { $0.serverID == account.serverID } }
        let help = library.help(with: text, signIn: account?.serverID)
        DownLine(text: text, action: help.map { help in (help.action, { signInAgain(help.account) }) }, retry: retry)
    }
}

/// Under a dimmed Play whose servers are all in reach: nothing to play, or a request that failed.
struct EmptyPageLine: View {
    let page: TitlePage

    var body: some View {
        if let note = page.emptyNote {
            if note.failed {
                DownLine(text: note.text) { await page.reload() }
            } else {
                Text(note.text).font(.system(size: 13)).foregroundStyle(Palette.onMediaSecondary).padding(.top, 12).transition(.opacity)
            }
        }
    }
}

/// Under a page's actions while its only copies are on servers that are down, or Seerr is for a request's page: which,
/// in red, and Try Again, or `action` where that is what helps.
struct DownLine: View {
    let text: String
    var action: (label: String, run: @MainActor () -> Void)?
    let retry: () async -> Void

    var body: some View {
        HStack {
            Text(text).foregroundStyle(Palette.red)
            Spacer()
            Group {
                if let action { Button(action.label, action: action.run) } else { TryAgainButton(retry: retry) }
            }
            .buttonStyle(TextActionStyle(size: 13, color: Palette.onMediaSecondary))
        }
        .font(.system(size: 13))
        .frame(width: 360)
        .padding(.top, 12)
        .transition(.opacity)
    }
}
