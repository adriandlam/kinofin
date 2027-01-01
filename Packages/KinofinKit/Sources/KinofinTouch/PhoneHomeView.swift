#if os(iOS)
import Foundation
import KinofinKit
import KinofinModels
import SwiftUI

/// `zoom`: the tile or hero the title page grows out of.
enum HomePage: Hashable { case title(MergedItem, zoom: String?), request(SeerrTitle), shelf(HomeRow), edit }

extension HomePage {
    /// The page the spotlight's artwork opens: it grows out of the hero, and its Play out of the spotlight's.
    @MainActor static func spotlight(_ item: MergedItem) -> HomePage { .title(item, zoom: HomeHeroPager.zoom(item)) }
}

/// Play sent to another device: until the bar at the foot has the title, the phone itself shows nothing else.
struct PlayNotice: Equatable {
    let id = UUID()
    let text: String
    let symbol: String
    /// Where a Play went, for the bar that says so next.
    var device: RemoteTarget.ID? = nil
    init(device: String, id: RemoteTarget.ID? = nil, kind: RemoteTarget.Kind) {
        text = "Playing on \(device)"
        symbol = DestinationPresentation.glyph(for: kind)
        self.device = id
    }
}

/// Every page's "Playing on …", shown over the tab in view (Home keeps its own over its shelves).
@MainActor @Observable final class PlayNotices {
    var notice: PlayNotice?
    /// Nil (it plays here) leaves the last one to go on its own, as Home's does.
    func show(_ notice: PlayNotice?) { if let notice { self.notice = notice } }
}

extension EnvironmentValues {
    @Entry var playNotices: PlayNotices? = nil
    /// Opens a title's page from offline Home, over Home: it stays when the servers are back.
    @Entry var openTitle: (@MainActor (MergedItem) -> Void)? = nil
    /// The server whose own library a page shows: a tile's menu there plays from it.
    @Entry var playFrom: String? = nil
}

extension Optional where Wrapped == PlayNotices {
    /// Plays `item` on `target` (nil: here) through `remote`, with the notice while it starts; a screen with no notices still plays.
    @MainActor func play(_ item: MergedItem, on target: RemoteTarget? = nil, start: Int64? = nil, remote: RemoteModel, playFrom: String? = nil) {
        self?.show(remote.playNotice(for: target))
        Task { await remote.playFromLibrary(item, on: target, startPositionTicks: start, playFrom: playFrom) }
    }
}

extension RemoteModel {
    /// Where a Play goes when it isn't this device (nil target: the chosen destination); nil when the bar at
    /// the foot already names that device, as the notice would only repeat it.
    func playNotice(for target: RemoteTarget?) -> PlayNotice? {
        guard let target = target ?? destinationTarget, target.takesTitles else { return nil }
        if barDeviceID == target.id { return nil }
        return PlayNotice(
            device: DeviceSheetPresentation.name(for: target, among: targets), id: target.id, kind: target.kind)
    }
}

/// "Playing on …" at the foot of the page in view, announced to VoiceOver; it leaves after a moment or on a tap.
struct PlayNoticeOverlay: ViewModifier {
    @Binding var notice: PlayNotice?
    var shown = true
    /// A persistent notice stays until dismissed.
    var kept: PlayNotice? = nil
    /// The notice on screen.
    @State private var up: UUID?
    @Environment(RemoteModel.self) private var remote: RemoteModel?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if shown, let notice, notice.id == up {
                Label(notice.text, systemImage: notice.symbol)
                    .font(.subheadline.weight(.semibold)).lineLimit(1)
                    .padding()
                    // A notice floats over the page's content: glass is right here.
                    .glassEffect(.regular, in: .capsule)
                    .scenePadding(.horizontal).padding(.bottom)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    .onTapGesture { self.notice = nil }
                    .accessibilityAction(named: "Dismiss") { self.notice = nil }
            }
        }
        .animation(reduceMotion ? TouchMotion.easeOut(0.2) : TouchMotion.reveal, value: [notice?.id, up])
        .task(id: shown ? notice?.id : nil) {
            guard shown, let notice else { return }
            AccessibilityNotification.Announcement(notice.text).post()
            // The bar at the foot names the device too, with the title, and mostly at once: then nothing floats over it.
            if notice.device != nil { try? await Task.sleep(for: .seconds(0.4)) }
            if Task.isCancelled { return }
            up = notice.id
            if notice == kept { return }
            // Not time-boxed under VoiceOver: it stays until dismissed, the next Play, or VoiceOver turning off.
            if voiceOver { return }
            try? await Task.sleep(for: .seconds(2.5))
            if self.notice == notice { self.notice = nil }
        }
        .onChange(of: voiceOver) { _, on in if !on { notice = nil } }
        .onChange(of: remote?.barDeviceID) { _, id in
            if let id, id == notice?.device { notice = nil }
        }
        // The Play it speaks of went nowhere, and the alert says so.
        .onChange(of: remote?.playIssue == nil) { _, none in if !none { notice = nil } }
    }
}

/// A shelf's tiles, told whether they are in view. Kept by the page, that had every shelf's tiles made anew each time one
/// came or went under a scrolling finger.
private struct ShelfInView<Tiles: View>: View {
    @ViewBuilder let tiles: (Bool) -> Tiles
    @State private var shown = false

    var body: some View {
        tiles(shown).onScrollVisibilityChange(threshold: 0.15) { shown = $0 }
    }
}

struct PhoneHomeView: View {
    let values: HomePresentation
    let refresh: @MainActor () async -> Void
    let play: @MainActor (MergedItem, RemoteTarget?) -> Void
    /// Where a Play goes, when it isn't This iPhone (nil target: the chosen destination).
    var playsOn: @MainActor (RemoteTarget?) -> PlayNotice? = { _ in nil }
    /// A menu's Play from Beginning: from the start, where the destination is.
    var startOver: @MainActor (MergedItem) -> Void = { _ in }
    /// Drawn in place of Home's shelves (offline, signed out); the pages Home pushed stay where they are.
    var replacement: AnyView? = nil
    var editHome: AnyView? = nil
    var titlePage: @MainActor (MergedItem) -> AnyView = { AnyView(LibraryDestinationView(destination: .item($0))) }
    var scrollOnOpen: (@MainActor (ScrollViewProxy) async -> Void)? = nil
    var heroPressed = false
    var spotlightOffset: Int? = nil
    var spotlightTimer: SpotlightTimer? = nil
    var keptNotice: PlayNotice? = nil
    /// Run once Home is up, with the page it has pushed, to open and close one from outside.
    var drivesPage: (@MainActor (Binding<HomePage?>) async -> Void)? = nil
    @State var page: HomePage? = nil
    @Environment(HomeModel.self) private var home: HomeModel?
    @Environment(TouchDownloads.self) private var downloads: TouchDownloads?
    @Environment(TouchBrowsePreferences.self) private var preferences: TouchBrowsePreferences?
    @Environment(SeerrModel.self) private var seerr: SeerrModel?
    @State var notice: PlayNotice? = nil
    /// Every Play on Home: a light tap says it took.
    @State private var plays = 0
    @AppStorage(Preferences.Key.showSpotlight.rawValue) private var showSpotlight = Preferences.Default.showSpotlight
    @AppStorage(Preferences.Key.posterSize.rawValue) private var posterSize = Preferences.Default.posterSize
    @AppStorage(Preferences.Key.showTitles.rawValue) private var showTitles = Preferences.Default.showTitles
    /// The spotlight's words are still clear of the bar.
    @State private var heroShown = true
    @State private var contentWidth: CGFloat = 0
    /// The scroll view's height above the tab bar, used to cap Spotlight at standard text sizes.
    @State private var viewHeight: CGFloat = 0
    @State private var screenHeight: CGFloat = 0
    @State private var playWidths = PlayWidths()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.openURL) private var openURL
    /// The iPad's wide layout (`Pad-Home.png`): bigger tiles; the system's scene margins widen on their own.
    private var wide: Bool { PadLayout.wide(width) }
    /// 1 at the default text size; tiles grow with Dynamic Type.
    @ScaledMetric(relativeTo: .body) private var tileScale = 1.0

    var body: some View {
        playFeedback(ZStack { if let replacement { replacement.environment(\.openTitle) { page = .title($0, zoom: nil) } } else { content } }
            // Opened without the servers, Home's saved shelves are up for a moment: they fade into the offline page.
            .animation(reduceMotion ? nil : TouchMotion.easeOut(0.25), value: replacement == nil)
            .background(.black).preferredColorScheme(.dark), shown: page == nil)
        .task { await drivesPage?($page) }
        .navigationDestination(item: $page) { value in
            switch value {
            case .title(let item, let zoom):
                titlePage(item).zoomDestination(zoom).environment(\.playWidths, zoom == HomeHeroPager.zoom(item) ? playWidths : nil)
            case .request(let title): LibraryDestinationView(destination: .request(title))
            // Its Plays go through Home's: the notice and the tap show there too.
            case .shelf(let row): playFeedback(shelfPage(row), shown: true)
            case .edit: editHome
            }
        }
    }

    /// "Playing on …" and the light tap of a Play, on whichever of Home and its shelf's page is in view.
    private func playFeedback(_ view: some View, shown: Bool) -> some View {
        view.modifier(PlayNoticeOverlay(notice: $notice, shown: shown, kept: keptNotice))
            .touchHaptic(.impact(weight: .light), trigger: plays) { _, _ in shown }
    }

    /// The shelf's own page; it follows Home's values, so a refresh or a title watched shows there too.
    @ViewBuilder private func shelfPage(_ row: HomeRow) -> some View {
        // What Library has a page for opens that page: the Trakt lists, Sort and Filter, a collection's picture and Play.
        if row == .builtIn(.watchlist), home != nil {
            LibraryDestinationView(destination: .watchlist)
        } else if case .pin(let pin) = row, let home {
            switch pin.id {
            case .traktList(let id):
                RemoteTraktList(id: id, title: pin.title, targets: values.targets, play: send, playFromStart: restart,
                    titlePage: titlePage)
            case .genre(let name): LibraryDestinationView(destination: .grid(.genre(name)))
            case .collection(let id): PinnedCollection(id: id, title: pin.title)
            case .library(let id): LibraryDestinationView(destination: .grid(home.grid(library: id, title: pin.title)))
            }
        } else {
            HomeShelfScreen(values: HomeShelfPage(row: row, in: values), targets: values.targets, play: send, playFromStart: restart,
                titlePage: titlePage,
                liveValues: {
                    guard case .builtIn(let kind) = row else { return nil }
                    return home?.shelfPage(kind, preferences: preferences?.values ?? BrowsePreferences(),
                        visibility: preferences?.visibility ?? LibraryVisibility(), saved: downloads?.savedIDs ?? [])
                }, playsOnTap: row == .builtIn(.upNext))
        }
    }

    /// A menu's Play from Beginning: the notice too, when it plays elsewhere.
    private func restart(_ item: MergedItem) {
        plays += 1
        if let shown = playsOn(nil) { notice = shown }
        startOver(item)
    }

    private var content: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading) {
                    if showSpotlight {
                        hero.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
                    } else if values.hero == nil {
                        LoadingIndicator().frame(maxWidth: .infinity).padding()
                    }
                    if let line = home?.signedOutLine {
                        ServerStatusLine(text: line.text, online: true, signIn: line.signIn) {}.browseMargins().padding(.top)
                    }
                    VStack(alignment: .leading) {
                        ForEach(values.hero == nil ? [] : values.shelves) { shelf in
                            shelfView(shelf).padding(.top).id(shelf.id)
                        }
                    }
                    // A shelf's tiles arriving, and a tile taken off Continue Watching, fade as on the shelf's own page.
                    .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2),
                        value: values.hero == nil ? [] : values.shelves.map { $0.tiles?.map(\.id) })
                    .id("shelves")
                }
                .padding(.bottom)
                .refreshSpinnerBelowBar()
            }
            // With no titles to show, the shelves start under the bar, as every other screen's content does.
            .ignoresSafeArea(edges: showSpotlight && values.hero?.isEmpty != true ? .top : [])
            // On the iPad less the home indicator's 20 only: the mini player's bar is in that inset too, and as it came the
            // spotlight shrank and Home jumped up under the finger.
            .onGeometryChange(for: CGFloat.self) { [wide] in wide ? $0.size.height + $0.safeAreaInsets.bottom - 20 : $0.size.height } action: { viewHeight = $0 }
            // The whole screen's height, as the title page measures it, so the spotlight's words sit where the page's do.
            .background { Color.clear.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { screenHeight = $0 }.ignoresSafeArea() }
            // The artwork runs under a clear bar: no dark edge band over it at the top. Once its words near the bar, as on
            // a title's page, the system's edge comes back: Play covered the clock and text ran under the buttons.
            .onScrollGeometryChange(for: Bool.self) { [heroWordsTop] geometry in
                geometry.contentOffset.y + geometry.contentInsets.top < heroWordsTop - 120
            } action: { _, shown in heroShown = shown }
            .scrollEdgeEffectHidden(showSpotlight && heroShown && (values.hero?.isEmpty != true), for: .top)
            .pageRefreshable {
                // A pull asks Seerr nothing itself: the next look at the Watchlist's marks does, however fresh they are.
                seerr?.outdateRequests()
                await refresh()
            }
            // A keyboard here belongs to a sheet over Home: the spotlight shrank and jumped behind it.
            .ignoresSafeArea(.keyboard)
            .task { await scrollOnOpen?(proxy) }
        }
    }

    /// Where the spotlight's words start: the wide ones stand on its foot, the iPhone's where the title page's do. Never
    /// so high that the edge lies over the artwork of a page at rest, as it did with the largest text.
    private var heroWordsTop: CGFloat {
        wide ? max(170, min(TouchWindowLayout.homeHeroHeight(width: contentWidth, scaledHeight: 620 * tileScale), heroCap) - 330 * tileScale)
            : 176 + PhoneHero.lift(screenHeight > 0 ? screenHeight : PhoneHero.assumedHeight)
    }
    @ViewBuilder private var hero: some View {
        if let items = values.hero {
            if !items.isEmpty {
                HomeHeroPager(items: items, targets: values.targets, play: send,
                    open: { page = .spotlight($0) }, wide: wide, maxHeight: heroCap,
                    pageHeight: screenHeight, playWidths: playWidths, forcedPress: heroPressed, advances: spotlightTimer == nil,
                    shown: spotlightOffset ?? 0, timer: spotlightTimer ?? SpotlightTimer(count: 0, at: .now))
            }
        } else {
            LoadingIndicator().frame(maxWidth: .infinity,
                minHeight: min(wide ? TouchWindowLayout.homeHeroHeight(width: contentWidth, scaledHeight: 620 * tileScale) : 620 * tileScale, heroCap))
        }
    }
    /// iPhone: the view's height. iPad: less the first shelf's header, tiles and captions, so they show in full under
    /// the spotlight rather than run off the bottom; never so short the spotlight's words don't fit.
    private var heroCap: CGFloat {
        guard viewHeight > 0 else { return .infinity }
        guard wide, let first = values.shelves.first else { return viewHeight }
        return max(viewHeight - tileSize(first.landscape).height - captionHeight(first.landscape) - 68 * tileScale, 320 * tileScale)
    }

    /// Show Titles is the posters'. Continue Watching keeps its words: a still doesn't say which show or episode it is,
    /// nor how much is left.
    private func showsCaption(_ landscape: Bool) -> Bool { landscape || showTitles }
    private func captionHeight(_ landscape: Bool) -> CGFloat { showsCaption(landscape) ? 44 * tileScale : 0 }

    private func shelfView(_ shelf: HomeShelf) -> some View {
        VStack(alignment: .leading) {
            ShelfHeader(title: shelf.row.title) { page = .shelf(shelf.row) }
            if let tiles = shelf.tiles {
                ShelfInView { shown in
                    ShelfRow(spacing: shelf.landscape ? 16 : nil, first: tiles.first?.id) {
                        ForEach(tiles.enumerated(), id: \.element.id) { index, tile in
                            tileButton(tile, row: shelf.row)
                                .prefetchArtwork(in: tiles, after: index, count: 3, enabled: shown,
                                    landscape: shelf.landscape, request: \.picture)
                        }
                    }
                }
            } else {
                LoadingIndicator().frame(maxWidth: .infinity, minHeight: tileSize(shelf.landscape).height + captionHeight(shelf.landscape))
            }
        }
        // What Seerr is doing with a title is asked for here, as the Watchlist page does: none is known after a launch.
        .task(id: shelf.isOwned) {
            if shelf.row == .builtIn(.watchlist) { await seerr?.loadMarks(owned: shelf.isOwned) }
        }
    }

    /// Continue Watching plays where the destination is.
    private func tileButton(_ tile: HomeTile, row: HomeRow) -> some View {
        let zoom = "\(row.key)/\(tile.id)"
        let upNext = row == .builtIn(.upNext)
        // What Seerr is doing with a title no server has, as the Watchlist page and the Mac's Home say it.
        let status = tile.watchlist?.seerrTitle.flatMap { seerr?.watchlistStatuses[$0.id] }
        let missing = row == .builtIn(.watchlist) && tile.notInLibrary
            ? WatchlistRequests.missingLabel(status) ?? "Not in Library" : nil
        return Button {
            if upNext, let item = tile.item { return send(item, to: nil) }
            if let item = tile.item { page = .title(item, zoom: zoom) }
            // A watchlist title no server has opens its request page; on Trakt only without Seerr (owner, 2026-12-14).
            else if let title = tile.watchlist {
                if seerr?.hasSeerr == true, let request = title.seerrTitle { page = .request(request) } else { openURL(title.webURL) }
            }
        } label: { tileView(tile, zoom: zoom, missing: missing) }
            .buttonStyle(TilePress(title: upNext ? nil : tile.item)).hoverEffect(.lift)
            .accessibilityLabel(missing.map { "\(tile.title), \($0)" } ?? tile.accessibilityLabel)
            .accessibilityHint(tile.item == nil ? (seerr?.hasSeerr == true ? "Opens its request page" : "Opens on Trakt") : upNext ? "Plays" : "")
            .itemMenu(tile.item, targets: values.targets, play: send, playFromStart: restart,
                open: { page = .title($0, zoom: zoom) }, offersOpen: upNext,
                preview: ItemMenuPreview(request: tile.picture, symbol: tile.item.flatMap(PlaylistRules.symbol), landscape: tile.landscape, title: tile.title, detail: tile.menuDetail),
                watchlistTitle: row == .builtIn(.watchlist) ? tile.watchlist : nil)
    }

    /// Every Play on Home, and where it went when that isn't this phone; a light tap says it took.
    private func send(_ item: MergedItem, to target: RemoteTarget?) {
        plays += 1
        if let shown = playsOn(target) { notice = shown }
        play(item, target)
    }

    private func tileView(_ tile: HomeTile, zoom: String, missing: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HomePicture(request: tile.picture, artwork: .backdrop, fallbackTitle: showsCaption(tile.landscape) ? nil : tile.title,
                fallbackSymbol: tile.item.flatMap(PlaylistRules.symbol))
                .frame(width: tileSize(tile.landscape).width, height: tileSize(tile.landscape).height)
                .overlay(alignment: .bottom) { HomeTileProgress(progress: tile.progress) }
                .watchedArtwork(tile.watched, episode: tile.landscape, unavailable: tile.dimmed)
                .clipShape(.rect(cornerRadius: Artwork.cornerRadius))
                .zoomSource(zoom, cornerRadius: Artwork.cornerRadius)
            if showsCaption(tile.landscape) { HomeTileCaption(tile: tile, missing: missing) }
        }
        // Its server is away: as in Library's grids.
        .opacity(tile.dimmed ? 0.5 : 1)
        .frame(width: tileSize(tile.landscape).width, alignment: .leading)
    }

    /// Home's tiles from the shared table, scaled with Dynamic Type.
    private func tileSize(_ landscape: Bool) -> CGSize {
        Artwork.homeTile(landscape: landscape, wide: wide, scale: tileScale, posterSize: posterSize)
    }

}

/// A Home tile's words, online and offline alike: the title (a poster's on up to two lines, every poster in the row
/// keeping that room), then for Up Next what it is on the left and the time left against the tile's trailing edge.
struct HomeTileCaption: View {
    let tile: HomeTile
    /// A watchlist title no server has: what Seerr is doing with it, or that it isn't there.
    var missing: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(tile.title).font(.subheadline.weight(.semibold)).lineLimit(1)
            if tile.landscape, !tile.notInLibrary, !tile.trailing.isEmpty {
                HStack(spacing: 8) {
                    Text(tile.detail).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(tile.trailing).lineLimit(1).layoutPriority(1).contentTransition(.numericText())
                        .animation(reduceMotion ? nil : TouchMotion.reveal, value: tile.trailing)
                }
                .font(.subheadline).foregroundStyle(.secondary)
            } else {
                Text(missing ?? tile.shelfLine)
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

/// A resume point's thin white bar along a tile's foot: every poster and still draws this one. Its inset is the watched
/// mark's: 6 on a still, 8 on a poster.
struct HomeTileProgress: View {
    let progress: Double
    var inset: CGFloat = 6

    var body: some View {
        if progress > 0 {
            ProgressCapsule(fraction: progress)
                // On artwork as light as it is, its edge, and a dark ground for the part still to watch.
                .padding(1).background(.black.opacity(0.55), in: .capsule)
                .shadow(color: .black.opacity(0.35), radius: 1.5, y: 0.5)
                .padding(inset - 1)
        }
    }
}

/// A 3 pt bar whose white part keeps its round ends at any length (a scaled capsule squashes them flat).
struct ProgressCapsule: View {
    let fraction: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Capsule().fill(.fill.secondary).frame(height: 3)
            .overlay(alignment: .leading) {
                GeometryReader { bar in
                    Capsule().fill(.white).frame(width: max(bar.size.height, bar.size.width * min(max(fraction, 0), 1)))
                        .animation(reduceMotion ? nil : TouchMotion.reveal, value: fraction)
                }
            }
    }
}

private struct HomeHeroPager: View {
    let items: [HomeHero]
    /// For the menu's Play On.
    var targets: [RemoteTarget] = []
    let play: @MainActor (MergedItem, RemoteTarget?) -> Void
    let open: @MainActor (MergedItem) -> Void
    var wide = false
    /// The iPhone's height above the tab bar at standard text sizes; the iPad's, less the first shelf.
    var maxHeight: CGFloat = .infinity
    /// Home's full height, for the iPhone's content top: the title page's `176 + PhoneHero.lift`.
    var pageHeight: CGFloat = 0
    let playWidths: PlayWidths
    var forcedPress = false
    var advances = true
    /// The title in view; the scroll view's paging moves it, and so does the timer.
    @State var shown: Int? = 0
    @State private var spotlightVisible = false
    @State private var scrollPhase: ScrollPhase = .idle
    // Small on purpose: SwiftUI builds about half the range's pages on every redraw (2,048 at ±2,048: 15,000 page
    // builds a second while swiping, measured on the owner's iPhone). Idle recentering keeps the carousel endless.
    private static let edge = 20
    private var pages: Range<Int> { items.count > 1 ? -Self.edge..<(Self.edge + 1) : 0..<1 }
    @State var timer = SpotlightTimer(count: 0, at: .now)
    @State private var columnWidth: CGFloat = 0
    /// Back from a title's page: how much wider that page's Play was, shrinking to nothing.
    @State private var playStretch: CGFloat = 0
    /// The title page's circles' symbol, which makes its Play row this tall.
    @ScaledMetric(relativeTo: .body) private var symbolSize: CGFloat = 24
    @Environment(\.phonePlayerCoverRequested) private var playerCovers
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var heroHeight: CGFloat = 620
    /// The iPhone words' height, so the spotlight ends just under its description and the page dots sit close to it. The
    /// tallest title's at each text size: at the accessibility sizes the facts wrap, and the shelves would move with them.
    @State private var wordsHeight: [DynamicTypeSize: CGFloat] = [:]
    // The title page's sizes, so the zoom between them grows the picture without moving the words.
    @ScaledMetric(relativeTo: .largeTitle) private var headingHeight: CGFloat = 96
    // ponytail: the title page's top, written here again. Change both (`movie` and `home` galleries, title rows must
    // match).
    private var contentTop: CGFloat { 176 + PhoneHero.lift(pageHeight > 0 ? pageHeight : PhoneHero.assumedHeight) }

    /// The title page grows out of the hero its artwork opens.
    static func zoom(_ item: MergedItem) -> String { "hero/\(item.id)" }

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(pages, id: \.self) { page in
                    let item = items[SpotlightTimer.index(at: page, count: items.count)]
                    let current = page == shown
                    hero(item, current: current)
                        // Every page has a source of its own: with none on the others, a page was built anew as it
                        // became the current one, under the pages before it, whose pictures flashed.
                        .zoomSource(current ? Self.zoom(item.item) : "hero/\(page)")
                        .containerRelativeFrame([.horizontal, .vertical])
                        .accessibilityHidden(!current)
                        // The later page on top, whichever was built first: swiping back builds the earlier one last.
                        .zIndex(Double(page))
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $shown, anchor: .center)
        .scrollIndicators(.hidden)
        .scrollDisabled(items.count < 2)
        .frame(height: wide ? min(TouchWindowLayout.homeHeroHeight(width: columnWidth, scaledHeight: heroHeight), maxHeight)
            : wordsHeight[dynamicTypeSize].map { contentTop + $0 + 48 }
            ?? min(heroHeight, dynamicTypeSize.isAccessibilitySize ? .infinity : maxHeight))
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { columnWidth = $0 }
        .overlay(alignment: .bottom) { if items.count > 1 { indicator.padding(.bottom, 12) } }
        // A finger on it, dragging it or letting it settle holds the clock; a programmatic page turn doesn't.
        .onScrollPhaseChange { _, phase in
            scrollPhase = phase
            if phase == .idle { recenterIfNeeded() }
            hold(.touch, [.tracking, .interacting, .decelerating].contains(phase))
        }
        .onScrollVisibilityChange(threshold: 0.3) {
            spotlightVisible = $0
            hold(.offscreen, !$0)
        }
        .background {
            ForEach(spotlightItems) { item in
                Color.clear.prefetchTitles([item], once: true).accessibilityHidden(true)
            }
        }
        // Another tab, or a page pushed over Home.
        // Back from a title: a press or drag that opened it never ended here, so neither may keep the clock stopped.
        .onAppear {
            hold(.press, false); hold(.touch, false); hold(.hidden, false)
            playWidths.page = nil
            playStretch = 0
        }
        .onDisappear {
            hold(.hidden, true)
            if !wide, !reduceMotion, let page = playWidths.page, let own = playWidths.spotlight { playStretch = max(0, page - own) }
        }
        // A film played from Home covers it, and Home never hears that it is hidden.
        .onChange(of: playerCovers, initial: true) { _, on in hold(.player, on) }
        .onChange(of: scenePhase, initial: true) { _, phase in hold(.background, phase != .active) }
        .onChange(of: voiceOver || switchControl, initial: true) { _, on in hold(.voiceOver, on) }
        .onChange(of: reduceMotion, initial: true) { _, on in hold(.reduceMotion, on) }
        .onChange(of: items.map(\.id), initial: true) { old, ids in
            guard advances else { return }
            let offset = shown ?? 0
            let previous = old.isEmpty ? nil : old[SpotlightTimer.index(at: offset, count: old.count)]
            timer.update(count: ids.count, at: .now)
            let index = previous.flatMap { ids.firstIndex(of: $0) } ?? timer.index
            let next = ids.count > 1 ? offset - SpotlightTimer.index(at: offset, count: ids.count) + index : 0
            timer.show(index, at: .now)
            if shown != next { shown = next }
        }
        .onChange(of: shown) { _, page in
            guard let page else { return }
            // The clock and recentering already have the right indicator.
            let index = SpotlightTimer.index(at: page, count: items.count)
            if index != timer.index {
                timer.show(index, at: .now)
            }
            if scrollPhase == .idle { recenterIfNeeded() }
        }
        .task(id: timer.deadline) {
            await SpotlightTimer.wait(for: { timer.deadline }) {
                guard timer.tick(at: .now), items.indices.contains(timer.index) else { return }
                // Nothing automatic buzzes, and nothing on scroll.
                withAnimation(reduceMotion ? nil : TouchMotion.move) { shown = (shown ?? 0) + 1 }
            }
        }
    }

    private var spotlightItems: [MergedItem] {
        guard spotlightVisible, let shown, !items.isEmpty else { return [] }
        return (0..<min(2, items.count)).map { offset in
            items[SpotlightTimer.index(at: shown + offset, count: items.count)].item
        }
    }

    private func recenterIfNeeded() {
        guard let page = shown, abs(page) >= Self.edge / 2 else { return }
        // Move between identical artwork while idle, long before reaching the end of the scroll view.
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { shown = SpotlightTimer.index(at: page, count: items.count) }
    }

    private func hold(_ hold: SpotlightTimer.Hold, _ on: Bool) {
        guard advances else { return }
        timer.hold(hold, on, at: .now)
    }

    /// A capsule per title; the current one is wider and fills over its dwell. Under Reduce Motion it's simply full.
    private var indicator: some View {
        // It grows 54 pixels in six seconds: at ten steps a second still less than one each time. At thirty it took
        // more of the processor than all the rest of a Home left open.
        TimelineView(.animation(minimumInterval: 1.0 / 10, paused: !timer.isRunning)) { _ in
            let progress = reduceMotion ? 1 : timer.progress(at: .now)
            HStack(spacing: 6) {
                ForEach(items.indices, id: \.self) { index in
                    let current = index == timer.index
                    Capsule().fill(.overArtworkSecondary.opacity(0.5))
                        .overlay {
                            if current { Capsule().fill(.white).frame(width: max(6, 24 * progress)).frame(maxWidth: .infinity, alignment: .leading) }
                        }
                        .clipShape(.capsule)
                        .frame(width: current ? 24 : 6, height: 6)
                }
            }
        }
        .animation(reduceMotion ? nil : TouchMotion.reveal, value: timer.index)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .contentShape(.rect)
        .accessibilityElement()
        .accessibilityLabel("Spotlight")
        .accessibilityValue("\(timer.index + 1) of \(items.count)")
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 1 : direction == .decrement ? -1 : 0
            withAnimation(reduceMotion ? nil : TouchMotion.move) { shown = (shown ?? 0) + step }
        }
    }

    /// The artwork and its words are one button that opens the title; Play sits over it as its own. No heart: these
    /// are recommendations, and Favorite is on the title's page and in its long-press menu (owner, 2026-12-08).
    private func hero(_ item: HomeHero, current: Bool) -> some View {
        return Button { open(item.item) } label: { artwork(item, current: current) }
            .buttonStyle(TilePress(shrinks: false, forced: forcedPress, title: item.item, pressed: { hold(.press, $0) }))
            .accessibilityLabel("Open \(item.title)")
            .accessibilityValue([item.dimmed ? "Server Unavailable" : nil, item.metadata, item.rating, item.score, item.overview].compactMap { $0 }.joined(separator: ", "))
            .accessibilityAction(named: item.playTitle) { play(item.item, nil) }
            .itemMenu(item.item, targets: targets, play: play, open: open,
                preview: ItemMenuPreview(request: item.picture, landscape: true, title: item.title,
                    overview: item.overview, metadata: item.line))
            .overlay(alignment: wide ? .bottomLeading : .topLeading) {
                if wide {
                    // The description's two lines are held under Play, as in the artwork's own words.
                    VStack(alignment: .leading, spacing: 16) {
                        actions(item)
                        overview(item).hidden()
                    }
                    .browseMargins().padding(.bottom, 44)
                } else {
                    // Play on the title page's Play row: the same boxes above it, hidden.
                    VStack(alignment: .leading, spacing: 16) {
                        Color.clear.frame(height: headingHeight)
                        heroMetadata(item).hidden()
                        actions(item)
                    }
                    .browseMargins().padding(.top, contentTop)
                    .spotlightWordsTransition()
                }
            }
            .foregroundStyle(.white)
    }


    private func artwork(_ item: HomeHero, current: Bool) -> some View {
        ZStack(alignment: .bottomLeading) {
            // Extend the iPad hero artwork to the edges of the scene.
            if wide {
                picture(item.picture).saturation(item.dimmed ? 0.15 : 1).backgroundExtensionEffect()
                LinearGradient(colors: [.black.opacity(0.05), .clear, .black.opacity(0.75), .black], startPoint: .top, endPoint: .bottom)
                    .shadedUnderBar(leading: true)
            } else {
                // Swiping, the artwork and its shade hold still together and crossfade into the next title's: no
                // edge between pages. Pinned to the screen by the page's exact place; only the later page, drawn on
                // top, fades, so the picture never dims mid-swipe. One gone past the edge draws nothing.
                ZStack {
                    TallBackdrop { picture(item.picture).saturation(item.dimmed ? 0.15 : 1) }
                    LinearGradient(colors: [.black.opacity(0.05), .clear, .black.opacity(0.75), .black], startPoint: .top, endPoint: .bottom)
                }
                .visualEffect { art, page in
                    let x = page.frame(in: .scrollView(axis: .horizontal)).minX
                    let away = x / max(1, page.size.width)
                    return art.offset(x: -x).opacity(away > 0 ? 1 - min(1, away) : away > -1 ? 1 : 0)
                }
            }
            if wide {
                VStack(alignment: .leading, spacing: 16) {
                    // The title box keeps Play in place as the logo loads.
                    TitleLogo(request: item.logo, title: item.title, height: headingHeight)
                    metadata(item)
                    // Room for the buttons drawn over the artwork, then the description, as on the iPhone and a title's page.
                    actions(item).hidden()
                    overview(item)
                }
                .browseMargins().padding(.bottom, 44)
            } else {
                // The title page's order and positions: title, facts and ratings, Play, then the description.
                VStack(alignment: .leading, spacing: 16) {
                    TitleLogo(request: item.logo, title: item.title, height: headingHeight)
                    heroMetadata(item)
                    actions(item).hidden()
                    overview(item)
                }
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { wordsHeight[dynamicTypeSize] = max(wordsHeight[dynamicTypeSize] ?? 0, $0) }
                .browseMargins().padding(.top, contentTop)
                .frame(maxHeight: .infinity, alignment: .top)
                .spotlightWordsTransition()
            }
        }
        .foregroundStyle(.white)
        .contentShape(.rect)
    }


    private func overview(_ item: HomeHero) -> some View {
        Text(item.overview).font(.callout).foregroundStyle(.overArtworkSecondary).lineLimit(2, reservesSpace: true)
            .frame(maxWidth: wide ? 520 : .infinity, alignment: .leading)
    }

    private func metadata(_ item: HomeHero) -> some View {
        MetadataLineView(line: item.line, showsScore: false)
    }

    private func heroMetadata(_ item: HomeHero) -> some View {
        MetadataLineView(line: item.line, showsScore: false, reservesRows: true, reservesRatings: true)
    }

    private func actions(_ item: HomeHero) -> some View {
        HStack(spacing: 8) {
            Button { play(item.item, nil) } label: {
                let verb = Label(item.playTitle, systemImage: "play.fill")
                Group {
                    if let timeLeft = item.timeLeft {
                        let remaining = Text(timeLeft).font(.subheadline).fontWeight(.regular).monospacedDigit()
                        // Keep the words at the reader's size, even when only Resume fits on the first line.
                        ViewThatFits(in: .horizontal) {
                            HStack { verb; remaining }.fixedSize()
                            VStack(spacing: 2) { verb; remaining }
                                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                        }
                    } else { verb.fixedSize() }
                }
                .frame(minHeight: symbolSize).padding(.horizontal, playStretch / 2)
            }
            .primaryButton(floating: true)
            // Here, not around the change: the words beside it would move too.
            .animation(playStretch == 0 ? TouchMotion.move : nil, value: playStretch)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { if playStretch == 0 { playWidths.spotlight = $0 } }
        }
        .font(.body.weight(.semibold)).controlSize(.large)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func picture(_ request: URLRequest?) -> some View {
        HomePicture(request: request, artwork: .backdrop)
    }
}

extension View {
    /// The spotlight's title, details and Play fade and soften as their page leaves, and sharpen as the next arrives.
    fileprivate func spotlightWordsTransition() -> some View {
        scrollTransition(.interactive, axis: .horizontal) { words, phase in
            words.opacity(1 - min(1, abs(phase.value) * 1.6)).blur(radius: abs(phase.value) * 10)
        }
    }
}

#endif
