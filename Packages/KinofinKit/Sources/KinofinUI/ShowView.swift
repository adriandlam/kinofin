import KinofinKit
import KinofinModels
import SwiftUI

/// A show's page (canvas "Show"): the hero with Play aimed at the next episode, the seasons as tabs, a row of episode
/// stills with their watched and in-progress marks. A still plays its episode.
struct ShowView: View {
    let model: TitlePage
    @Environment(LibraryModel.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The season picked is to the right of the one it replaces: its episodes come in from that side.
    @State private var fromTrailing = true
    /// The tab just clicked, underlined before its episodes are built: they follow a turn later.
    @State private var shownSeason: Int?

    /// Whether `to`'s tab is after `from`'s in the row.
    static func arrivesFromTrailing(from: Int?, to: Int, in seasons: [Int]) -> Bool {
        guard let from, let was = seasons.firstIndex(of: from), let now = seasons.firstIndex(of: to) else { return true }
        return now > was
    }

    var body: some View {
        let bar = model.watchBar
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                DetailHero(item: model.merged, heightShare: 0.49) {
                    // Specials and Unknown Season have tabs but aren't seasons to count, as on the iPhone.
                    let seasons = model.seasons.count { $0 > 0 }
                    MetadataRow(
                        item: model.item, seasons: seasons > 0 ? seasons : nil,
                        critics: library.criticsScore(model.merged, item: model.item), trakt: library.traktFacts(model.merged))
                    if let overview = model.item.overview { Synopsis(text: overview) }
                    let down = library.awayNote(model.merged, playing: model.nextEpisode)
                    HStack(spacing: 8) {
                        PlayButton(
                            copies: [], selected: .constant(nil), title: model.showPlayTitle,
                            enabled: model.offersPlay && down == nil
                        ) {
                            await model.play()
                        }
                        // Music's pair: Play, and Shuffle beside it.
                        ShuffleButton { await library.shuffle(model.merged, playFrom: library.openedFrom) }
                            .disabled(!model.offersPlay || down != nil)
                    }
                    .actions(model)
                    .padding(.top, 12)
                    // 12 pt under the actions with the stack's 10; the bar then 16 under it, or 26 under the actions.
                    let line = down == nil && model.emptyNote == nil
                    if line { PageTracksLine(page: model).padding(.top, -10) }
                    WatchBarView(bar: bar).padding(.top, line ? -20 : -10)
                    if let down { PageDownLine(text: down, item: model.nextEpisode ?? model.merged) { await library.refreshHome(); await model.reload() } }
                    EmptyPageLine(page: model)
                }
                if !model.seasons.isEmpty {
                    // The underline's glide is the tabs' own animation, and the row's fade its transition's: under
                    // one animation over the whole page a row was also animated to where it starts, and the season
                    // holding the next episode slid 220 pt sideways as it came in while the others stood still.
                    seasonTabs.animation(reduceMotion ? nil : Motion.easeOut(0.2), value: shownSeason ?? model.season)
                    EpisodeRow(episodes: model.shownEpisodes, show: model.episodes, next: model.resumeItem, left: model.left,
                        opened: model.model.opened, answered: model.loaded, away: model.away)
                        .id(model.season)
                        .transition(Motion.seasonRow(fromTrailing: fromTrailing, reduceMotion: reduceMotion))
                } else if !model.loaded {
                    // The tabs' line too, so the stills don't drop when the seasons land.
                    tabLabel("Season 1")
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 40)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .overlay(alignment: .bottom) { tabRule }
                        .redacted(reason: .placeholder)
                    EpisodeRow(episodes: nil, next: nil).transition(.opacity.animation(Motion.easeOut(Motion.fade)))
                }
                // 32 pt under the episodes, as a movie's sections sit. What only the servers know fades in.
                CastShelf(item: model.item).padding(.top, 20)
                    .transition(.opacity.animation(Motion.easeOut(Motion.fade)))
                if !model.extras.isEmpty {
                    ExtrasShelf(extras: model.extras).padding(.top, 20)
                        .transition(.opacity.animation(Motion.easeOut(Motion.fade)))
                }
                SimilarShelf(model: model.model).padding(.top, 20)
            }
            .padding(.bottom, 40)
            .animation(Motion.easeOut(Motion.fade), value: bar)
            .pageScrolling()
        }
        .ignoresSafeArea(edges: .top)
        .background(Palette.window)
        .task(id: model.id) {
            await model.load()
            // The other seasons' first stills, for later: a season picked the first time then arrives as one seen
            // before does, whole, not as grey tiles filling in.
            let ahead = model.seasons.filter { $0 != model.season }.flatMap { season in
                PageRules.shownEpisodes(model.episodes, season: season).prefix(5)
            }
            await library.images.prefetch(ahead.compactMap { StillTile.still($0.representative, width: Int(EpisodeTile.width * 2)) })
        }
        // A server that is back, or lets this account in again, is asked for what it couldn't say, as on the iPhone.
        .onChange(of: library.homeModel.failingIDs) { if model.model.asksAgain(away: $0, now: $1) { Task { await model.reload() } } }
        // Play's episode, asked for once it is known and whenever it is another one: the button then starts it with nothing
        // more to ask, and the line under it says what plays.
        .task(id: model.loaded ? model.nextEpisode?.id : nil) {
            guard model.loaded else { return }
            await model.playing?.load()
            await model.holdIndex()
        }
        // Keyed by the IDs: a show opened from an episode knows them only once its page has loaded.
        .task(id: TraktRules.ids(model.merged)) { await library.trakt.loadScores(model.merged) }
        // No copy has a Tomatometer: Trakt, then Seerr, is asked, once, as soon as the title's TMDB id is known.
        .task(id: CriticsRules.seerrKey(model.merged, item: model.item).map { "\($0.type.rawValue)/\($0.tmdbID)" }) {
            await library.loadCritics(model.merged, item: model.item)
        }
        .focusedSceneValue(\.title, TitleFocus(item: model.merged, copies: model.copies, library: library, page: model))
        .navigationTitle(model.item.name)
        .toolbar(removing: .title)
    }

    /// The seasons as tabs, the chosen one underlined; the line glides to the next one picked. A show with more
    /// seasons than fit scrolls them sideways (in a plain row, twenty seasons squeezed until their names broke),
    /// opening on the chosen one.
    private var seasonTabs: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 24) {
                    ForEach(model.seasons, id: \.self) { number in
                        // Set whenever there are tabs.
                        let season = echoed(Binding(get: { model.season ?? 0 }, set: { model.season = $0 }), shown: $shownSeason)
                        let on = season.wrappedValue == number
                        Button {
                            fromTrailing = Self.arrivesFromTrailing(from: season.wrappedValue, to: number, in: model.seasons)
                            season.wrappedValue = number
                        } label: {
                            Hover { hovering in
                                tabLabel(EpisodesPresentation.seasonLabel(number))
                                    .foregroundStyle(on || hovering ? .primary : .secondary)
                                    .anchorPreference(key: ChosenTab.self, value: .bounds) { on ? $0 : nil }
                                    .contentShape(.rect)
                            }
                        }
                        .buttonStyle(.plain)
                        .contextMenu { SeasonTabMenu(page: model, season: number) }
                        .accessibilityAddTraits(on ? .isSelected : [])
                        .id(number)
                    }
                }
                // One line that moves, rather than one per tab matched across them: matched, the glide from Season 2
                // back to 1 differed from 1 to 2, as the line coming and the one going swapped which led (owner,
                // 2026-12-05).
                .overlayPreferenceValue(ChosenTab.self) { chosen in
                    GeometryReader { proxy in
                        if let chosen {
                            let frame = proxy[chosen]
                            Capsule().fill(.primary)
                                .frame(width: frame.width, height: 2)
                                .offset(x: frame.minX, y: frame.maxY - 2)
                        }
                    }
                }
            }
            .contentMargins(.horizontal, 40, for: .scrollContent)
            .scrollIndicators(.never)
            // As a shelf: clipped at the sidebar's edge, not running under it.
            .mask { Rectangle() }
            .onAppear { proxy.scrollTo(model.season, anchor: .center) }
        }
        .overlay(alignment: .bottom) { tabRule }
    }

    private func tabLabel(_ name: String) -> some View {
        Text(name).font(.system(size: 13, weight: .medium)).fixedSize().padding(.bottom, 10)
    }

    private var tabRule: some View { Rectangle().fill(.separator).frame(height: 0.5).padding(.horizontal, 40) }
}

/// A season's own menu. A view of its own: its episodes are looked through once it opens, not with every tab drawn.
private struct SeasonTabMenu: View {
    let page: TitlePage
    let season: Int

    var body: some View {
        if let mark = PageRules.mark(season: season, in: page.episodes) {
            Button(mark.title) { Task { await page.library.mark(mark) } }
            Divider()
        }
        SeasonDownloadMenu(show: page.merged, season: season)
    }
}

/// One season's episodes, starting at the one that opened the page, else at the next one to watch.
private struct EpisodeRow: View {
    let episodes: [MergedItem]?
    /// Every season's, for Hide Spoilers.
    var show: [MergedItem] = []
    let next: MergedItem?
    var left: MergedItem?
    var opened: MergedItem?
    /// The servers have answered: until then these are the page's as it was kept.
    var answered = false
    /// The servers nothing plays from: an episode only they have, and not downloaded, is there to read.
    var away: Set<String> = []
    @Environment(LibraryModel.self) private var library
    @AppStorage(Preferences.Key.hideSpoilers.rawValue) private var hideSpoilers = Preferences.Default.hideSpoilers

    var body: some View {
        let stand = EpisodeStand(
            opened: opened.flatMap { opened in episodes?.first { $0.sharesCopy(with: opened) }?.id },
            next: episodes?.first { $0.id == next?.id }?.id, answered: answered)
        let gate = Spoilers.gates(next: hideSpoilers ? left : nil, in: show)
        ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 16) {
                    if let episodes {
                        ForEach(episodes) { episode in
                            let dimmed = Reachability.dimmed(episode, down: away, saved: library.downloadedIDs)
                            // As on the iPhone, what was picked under Play goes along when it is about this episode.
                            Button { Task { await library.play(episode, page: library.detail(episode).model) } } label: {
                                EpisodeTile(episode: episode, behind: gate(episode))
                            }
                            // Off, the plain style fades it as a poster whose server is away.
                            .buttonStyle(.plain)
                            .disabled(dimmed)
                            .fetchedWhenPointedAt(episode, plays: true)
                            .itemMenu(episode, omit: [.goToShow], mark: { PageRules.mark(upTo: episode, in: show) })
                            .id(episode.id)
                        }
                    } else {
                        ForEach(0..<5, id: \.self) { _ in EpisodeTile(episode: Shelf<EmptyView>.placeholder) }
                            .redacted(reason: .placeholder)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, 40, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .pagingArrows(artHeight: EpisodeTile.width * 9 / 16, stand: stand)
            .scrollClipDisabled()
            .padding(.top, 4)
    }
}

/// A title's synopsis in its hero, whole. It was two lines and a click for the rest, which cut nearly every one
/// mid-sentence (owner, 2026-12-02: "shouldnt be clamping / truncating descriptions of media no?"). The hero grows
/// for a long one (`DetailHero.height`).
struct Synopsis: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 13))
            .lineSpacing(5)
            .foregroundStyle(Palette.onMediaSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// An episode: its still with one mark, "7. Title", then the time left or the runtime, and its synopsis.
/// Three lines are kept for the synopsis whatever it says, so every tile, and so every season's row, is one height.
struct EpisodeTile: View {
    let episode: MergedItem
    /// The episode to watch before this one shows, when Hide Spoilers holds it back.
    var behind: BaseItem?
    @Environment(LibraryModel.self) private var library: LibraryModel?

    var body: some View {
        let base = episode.representative
        let hidden = behind != nil
        let mark = hidden ? .none : TileMark.of(episode)
        Hover { hovering in
            VStack(alignment: .leading, spacing: 0) {
                SpoilerStill(ref: StillTile.still(base, width: Int(Self.width * 2)), hidden: hidden)
                    .frame(width: Self.width, height: Self.width * 9 / 16)
                    .tileArt(cornerRadius: 10, mark: mark)
                    .environment(\.tileHovering, hovering)
                Text(base.indexNumber.map { "\($0). \(base.name)" } ?? base.name)
                    .font(.system(size: 12, weight: .medium)).lineLimit(1).padding(.top, 8)
                HStack(spacing: 5) {
                    Text(Self.status(episode, mark: mark))
                    // The download's state in the text line, never on the still: the still keeps its one mark.
                    if let download = library?.download(of: episode) {
                        if download.state == .done {
                            Image(systemName: "arrow.down.circle.fill").accessibilityLabel("Downloaded")
                        } else if DownloadRow.of(download.state) == .downloading {
                            DownloadRing(fraction: DownloadRules.fraction(bytes: download.bytes, total: download.manifest.total))
                        }
                    }
                }
                .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary).padding(.top, 2)
                // Three lines are held at the text's own spacing: `reservesSpace` leaves the spacing out.
                Text(" \n \n ").hidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .topLeading) {
                        Text(behind.map { Spoilers.synopsis(for: base, next: $0) } ?? base.overview ?? "")
                            .foregroundStyle(.secondary).lineLimit(3)
                            // Three lines keep the row one height; the rest of a longer one is the pointer's rest
                            // away, as the Mac shows any text it has cut.
                            .help(hidden ? "" : base.overview ?? "")
                    }
                    .font(.system(size: 11)).lineSpacing(3)
                    .padding(.top, 4)
            }
            .frame(width: Self.width, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    /// The still every row uses (Home's were 280 and these 264).
    static var width: CGFloat { 280 }

    static func status(_ episode: MergedItem, mark: TileMark) -> String {
        let runtime = episode.representative.runTimeTicks
        switch mark {
        // Watched says nothing the still's check doesn't: the runtime, as an unwatched one (owner, 2026-12-05).
        case .progress:
            if let ticks = episode.resumeTicks, let runtime {
                return HomeWords.timeLeft(ticks: max(runtime - ticks, 0))
            }
        default: break
        }
        return runtime.map(EpisodeLabels.runtime(ticks:)) ?? ""
    }
}

/// The chosen tab's bounds, for the one underline (a show's seasons) or capsule (a page's tabs) that moves.
struct ChosenTab: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}
