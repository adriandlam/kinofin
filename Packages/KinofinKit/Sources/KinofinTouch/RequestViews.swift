#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

/// The short ease-out the Request button turns into its status with.
private let statusFade = TouchMotion.easeOut(0.2)

// MARK: Posters and shelves

/// A Seerr title's poster on Discover, as Search's Seerr tiles: Library's tile with its one status ("18 Dec",
/// "Requested", "Downloading" and the download's bar). Request is on its page and in its touch-and-hold menu.
struct SeerrPosterTile: View {
    let poster: SeerrPoster
    let open: @MainActor () -> Void
    var selection: RequestMenuSelection? = nil
    var request: (@MainActor (RequestQuality, RequestTarget?) -> Void)? = nil
    var sending = false
    var seasonsPicker: (() -> AnyView)? = nil
    @State private var showingSeasons = false
    /// The page it opens grows out of the poster; unique on the stack's pages.
    var zoom: String? = nil
    var inGrid = false

    var body: some View {
        VStack(alignment: .leading) {
            Button(action: open) {
                LibraryPosterView(seerr: poster, zoom: zoom).contentShape(.rect)
            }
            .buttonStyle(TilePress())
            .accessibilityAddTraits(.isButton)
            .holdHaptic().contextMenu {
                Button("Open", systemImage: TouchItemMenu.openSymbol, action: open)
                if poster.foot == .request && !sending && request != nil {
                    requestSelection.item(choose: choose)
                }
            } preview: {
                ItemMenuPreview(request: poster.picture, title: poster.name, detail: poster.line,
                    overview: poster.title.overview)
                    .onTapGesture(perform: open)
            }
            // No Request under the poster: a tap opens the page, where Request is; the long press keeps it.
            .touchOptions(isPresented: $showingSeasons, idealHeight: RequestSeasonsSheet.popoverHeight(seasons: poster.title.seasons.count)) {
                seasonsPicker?()
            }
        }
        .frame(width: inGrid ? nil : shelfWidth)
    }

    private var shelfWidth: CGFloat {
        let wide = PadLayout.wide(sizeClass)
        return Artwork.homeTile(landscape: false, wide: wide, scale: width / Artwork.shelfPoster, posterSize: posterSize).width
    }
    @Environment(\.horizontalSizeClass) private var sizeClass
    @AppStorage(Preferences.Key.posterSize.rawValue) private var posterSize = Preferences.Default.posterSize

    private var requestSelection: RequestMenuSelection { selection ?? RequestMenuSelection(title: poster.title) }

    private func choose(_ quality: RequestQuality, _ target: RequestTarget?) {
        if seasonsPicker != nil { showingSeasons = true } else { request?(quality, target) }
    }

    /// A shelf poster from the shared table, scaled with Dynamic Type.
    @ScaledMetric(relativeTo: .body) private var width = Artwork.shelfPoster

}

/// A row of posters under its heading: Discover's Trending, Requests' Downloading.
struct SeerrShelf<Tile: View>: View {
    let title: String
    let posters: [SeerrPoster]
    var seeAll: (() -> Void)? = nil
    @ViewBuilder let tile: (SeerrPoster) -> Tile

    var body: some View {
        VStack(alignment: .leading) {
            DiscoverHeading(title: title, seeAll: seeAll)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top) { ForEach(posters) { tile($0) } }.browseMargins().scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned).scrollClipDisabled().scrollIndicators(.hidden)
        }
    }
}

struct DiscoverHeading: View {
    let title: String
    var seeAll: (() -> Void)? = nil

    var body: some View {
        if let seeAll {
            Button(action: seeAll) {
                HStack {
                    SectionTitle(title)
                    Image(systemName: "chevron.right").font(.title3).foregroundStyle(.secondary).imageScale(.small)
                }
                .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .browseMargins()
            .accessibilityLabel("See All \(title)")
            .accessibilityAddTraits(.isHeader)
        } else {
            SectionTitle(title).frame(minHeight: 44, alignment: .leading).browseMargins()
        }
    }
}

/// Without Seerr: Try Again when it's set up but down, the way to Settings › Integrations when it isn't.
struct SeerrUnavailableView: View {
    let reach: SeerrReach
    /// A key or sign-in that Seerr refused is put right in Settings, and trying again can't help.
    var failure: SeerrError? = nil
    let retry: @MainActor () async -> Void
    /// Nil where there is no way to Settings from here: Try Again stands in, for when it has been put right there.
    var openSettings: (@MainActor () -> Void)? = nil

    var body: some View {
        switch reach {
        case .down where failure?.refusesSignIn == true:
            ContentUnavailableView {
                Label(ConnectionState.seerrFailure(failure!, signedIn: failure == .sessionRejected).title, systemImage: EmptyStateWords.signedOutSymbol)
            } description: {
                Text(failure!.message)
            } actions: {
                settingsButton
            }
        case .notSetUp:
            ContentUnavailableView {
                Label("Seerr Isn’t Set Up", systemImage: "puzzlepiece.extension")
            } description: {
                Text("Connect Seerr to request what your library doesn’t have.")
            } actions: {
                settingsButton
            }
        case .down:
            ContentUnavailableView {
                Label("Can’t Reach Seerr", systemImage: "wifi.exclamationmark")
            } description: {
                Text("Check its address in Settings › Integrations.")
            } actions: {
                TryAgainButton(retry: retry).controlSize(.large)
            }
        case .loading:
            LoadingIndicator().frame(maxWidth: .infinity, minHeight: 320, maxHeight: .infinity)
        case .ready:
            EmptyView()
        }
    }

    @ViewBuilder private var settingsButton: some View {
        if let openSettings {
            Button("Open Integrations", action: openSettings).secondaryButton().controlSize(.large)
        } else {
            TryAgainButton(retry: retry).controlSize(.large)
        }
    }
}

/// Discover (Explore › Discover): Seerr's shelves; a poster opens its page.
struct DiscoverContent: View {
    struct Section {
        let shelf: DiscoverShelf
        let posters: [SeerrPoster]
        let reach: SeerrReach
        var failure: SeerrError? = nil
        var hasResults = true
    }

    let reach: SeerrReach
    /// Why, when it's down.
    var failure: SeerrError? = nil
    let shelves: [Section]
    let openShelf: (DiscoverShelf) -> Void
    let actions: DiscoverPosterActions
    let retry: @MainActor () async -> Void
    let openSettings: @MainActor () -> Void
    var retryShelf: ((DiscoverShelf) async -> Void)? = nil
    /// A group's genres and its studios or networks, after its shelves.
    var categories: ((SeerrMediaType) -> AnyView)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        Group {
            if reach == .ready {
                ScrollView {
                    // Watchlist (when it has titles) and Trending, then Movies, then TV Shows, each under its title.
                    VStack(alignment: .leading, spacing: 24) {
                        sections(shelves.filter { $0.shelf.group == nil && !($0.shelf.feed == .watchlist && $0.posters.isEmpty) })
                        ForEach(DiscoverShelf.groups, id: \.self) { type in
                            Text(type == .movie ? "Movies" : "TV Shows").font(.title.bold())
                                .accessibilityAddTraits(.isHeader).browseMargins().padding(.top)
                            sections(shelves.filter { $0.shelf.group == type })
                            categories?(type)
                        }
                    }
                    // No top padding: the first heading sits where Library's "Genres" does.
                    .padding(.bottom)
                    // Posters fade in as they arrive, as Home's do.
                    .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: shelves.map { $0.posters.map(\.id) })
                }
            } else {
                SeerrUnavailableView(reach: reach, failure: failure, retry: retry, openSettings: openSettings)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .navigationTitle("Discover").browseTitle()
        .navigationBarTitleDisplayMode(PadLayout.wide(width) ? .large : .automatic)
        .preferredColorScheme(.dark)
    }

    private func sections(_ shelves: [Section]) -> some View {
        ForEach(shelves, id: \.shelf.id) { section in
            let shelf = section.shelf
            switch section.reach {
            case .ready:
                if !section.posters.isEmpty {
                    SeerrShelf(title: shelf.name, posters: section.posters, seeAll: { openShelf(shelf) }) { poster in
                        actions.tile(poster, zoom: "\(shelf.name)/\(poster.id)")
                            .animation(reduceMotion ? nil : statusFade, value: poster.foot)
                    }
                } else {
                    DiscoverHeading(title: shelf.name, seeAll: { openShelf(shelf) })
                    if !section.hasResults {
                        ContentUnavailableView(shelf.feed == .watchlist ? "No Saved Titles" : "No Titles",
                            systemImage: shelf.feed == .watchlist ? "bookmark" : "film")
                            .browseMargins()
                    }
                }
            default:
                DiscoverHeading(title: shelf.name)
                SeerrUnavailableView(reach: section.reach, failure: section.failure, retry: { await retryShelf?(shelf) }, openSettings: openSettings)
            }
        }
    }
}

struct DiscoverPosterActions {
    /// A poster opened, and the id its page grows out of.
    let open: @MainActor (SeerrTitle, String) -> Void
    let request: @MainActor (SeerrTitle, RequestQuality, RequestTarget?) -> Void
    var selection: ((SeerrTitle) -> RequestMenuSelection)? = nil
    var sending: Set<String> = []
    var seasonsPicker: ((SeerrTitle) -> AnyView)? = nil

    @MainActor func tile(_ poster: SeerrPoster, zoom: String, inGrid: Bool = false) -> some View {
        let picker = poster.title.mediaType == .tv ? seasonsPicker.map { make in { make(poster.title) } } : nil
        return SeerrPosterTile(poster: poster, open: { open(poster.title, zoom) }, selection: selection?(poster.title), request: { request(poster.title, $0, $1) },
            sending: sending.contains(poster.id), seasonsPicker: picker, zoom: zoom, inGrid: inGrid)
    }
}

// MARK: Requests

/// Requests (Library › Requests, `Requests.png`): All, Movies or TV Shows under the title, then the Mac's sections as
/// Library's poster grids, each poster's status under it. A long press offers Cancel Request.
struct RequestsScreen: View {
    let reach: SeerrReach
    let titles: [SeerrTitle]
    /// A title's page, and the poster it grows out of.
    let destination: @MainActor (SeerrTitle, String?) -> AnyView
    let retry: @MainActor () async -> Void
    let openSettings: @MainActor () -> Void
    var canCancel: @MainActor (SeerrTitle) -> Bool = { _ in false }
    /// Cancel Request, from a poster's long-press menu.
    var cancel: @MainActor (SeerrTitle) async -> Void = { _ in }
    /// Requests whose title pages Seerr didn't give: counted under the sections, not hidden. A pull asks again.
    var missing = 0
    var refused: SeerrError? = nil
    @State private var filter = RequestsFilter.all
    @State private var opened: ZoomPush<SeerrTitle>?
    @State private var question: DestructiveQuestion?
    @State private var cancelled = 0
    /// Settings › General › Poster size, as Library's grids.
    @AppStorage(Preferences.Key.posterSize.rawValue) private var posterSize = Preferences.Default.posterSize
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // The filter only when there are both movies and shows to tell apart, as Downloads' is.
        let offers = Set(titles.map(\.mediaType)).count > 1
        let sections = RequestsRules.sections(titles, filter: offers ? filter : .all)
        Group {
            if reach != .ready {
                SeerrUnavailableView(reach: reach, failure: refused, retry: retry, openSettings: openSettings)
            } else if titles.isEmpty {
                // In a scroll view, so a pull asks Seerr again for a request made on the Mac or the web.
                ScrollView {
                    ContentUnavailableView("No Requests", systemImage: "tray.full", description: Text("Titles you request show here."))
                        .containerRelativeFrame([.horizontal, .vertical])
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading) {
                        if offers {
                            Picker("Show", selection: $filter) {
                                ForEach(RequestsFilter.allCases, id: \.self) { Text($0.title).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            // iPad: three short labels at a fitting width, not stretched across the page.
                            .frame(maxWidth: PadLayout.wide(width) ? 360 : .infinity)
                        }
                        ForEach(sections, id: \.0) { section, titles in
                            SectionTitle(section.title).padding(.top)
                            LazyVGrid(columns: Artwork.gridColumns(posterSize: posterSize, wide: PadLayout.wide(width), typeSize: typeSize), alignment: .leading, spacing: Artwork.gridRowSpacing) {
                                ForEach(titles.map { SeerrPoster($0, onRequests: true) }) { poster in tile(poster) }
                            }
                        }
                        // Titles that fall in no section leave nothing to show: say so rather than a blank page.
                        if sections.isEmpty {
                            ContentUnavailableView("No Requests", systemImage: "tray.full").padding(.top, 80)
                        }
                        if let line = RequestsRules.missingLine(missing) {
                            Text(line).font(.footnote).foregroundStyle(.secondary).padding(.top)
                        }
                    }
                    .browseMargins()
                    .animation(reduceMotion ? nil : TouchMotion.move,
                        value: sections.flatMap { section, titles in titles.map { "\(section.title)/\($0.id)" } })
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .preferredColorScheme(.dark)
        .navigationTitle("Requests").browseTitle()
        .navigationDestination(item: $opened) { destination($0.page, $0.zoom) }
        .asksFirst($question)
        .touchHaptic(.warning, trigger: cancelled)
    }

    private func tile(_ poster: SeerrPoster) -> some View {
        // The page grows out of the poster, as from every other grid.
        let id = "requests/\(poster.id)"
        let open = { opened = .init(page: poster.title, zoom: id) }
        return Button(action: open) {
            LibraryPosterView(seerr: poster, zoom: id)
        }
        .buttonStyle(TilePress())
        .holdHaptic().contextMenu {
            Button("Open", systemImage: TouchItemMenu.openSymbol, action: open)
            // Only an open request: a declined one has nothing to withdraw.
            if canCancel(poster.title) {
                Button("Cancel Request", systemImage: "xmark", role: .destructive) {
                    // The same question as the request page's.
                    question = DestructiveQuestion(.cancelRequest(poster.name), cancelLabel: "Keep Request") {
                        cancelled += 1
                        Task { await cancel(poster.title) }
                    }
                }
            }
        } preview: {
            ItemMenuPreview(request: poster.picture, title: poster.name, detail: poster.line,
                overview: poster.title.overview)
                .onTapGesture(perform: open)
        }
    }

}

// MARK: The Request page

/// A title not in the library: the title page's layout, Request with its choices, Trailer and the ellipsis;
/// once asked for, its status in the button's place.
struct RequestPageView: View {
    let values: RequestPagePresentation
    let defaultQuality: RequestQuality
    /// On its way to Seerr: the tap took, before the status says so.
    var requesting = false
    let canCancel: Bool
    let seerrURL: URL?
    let refusal: RequestRefusal?
    let dismissRefusal: @MainActor () -> Void
    /// A quality, with the server and profile chosen for it, and a show's seasons; true once Seerr has it.
    let request: @MainActor (RequestQuality, RequestTarget?, [Int]?) async -> Bool
    let cancel: @MainActor () async -> Void
    /// Whether the seasons sheet has what it needs (a title found by search doesn't know its seasons until loaded).
    var load: @MainActor () async -> Void = {}
    var options: SeerrRequestOptions? = nil
    var profilesSettled = true
    var loaded = true
    /// Seerr couldn't be reached for the page: said under the buttons with Try Again, and Request waits for it.
    var failed = false
    var failureMessage: String? = nil
    var retry: @MainActor () async -> Void = {}
    /// Request's menu: the profiles asked for again after they failed to load.
    var retryOptions: (@MainActor () async -> Void)? = nil
    /// Its own page, with Play, once it has arrived.
    var openInLibrary: @MainActor () -> Void = {}
    var initialTitle: SeerrTitle? = nil
    var related: AnyView? = nil
    var requestOverlay: AnyView? = nil
    var moreOverlay: AnyView? = nil
    var scrollAnchor: UnitPoint? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @State var seasonsFor: SeasonsChoice? = nil
    @State private var sent = 0
    @State private var cancelQuestion: DestructiveQuestion?
    @State private var cancelled = 0
    @Environment(TraktModel.self) private var trakt: TraktModel?
    @State private var traktFailed = 0
    @State private var traktFailure: TraktChangeFailure?
    @State private var showingRating = false
    /// The backdrop still under the bar.
    @State private var backdropShown = true
    @Environment(\.horizontalSizeClass) private var width
    /// Every circle's symbol box and Request's label height, as on the title page.
    @ScaledMetric(relativeTo: .body) private var symbolSize: CGFloat = 24
    /// A cast face, from the shared table, scaled with Dynamic Type.
    @ScaledMetric(relativeTo: .body) private var faceSize = Artwork.face

    @Namespace private var actionGlass

    struct SeasonsChoice: Identifiable {
        let quality: RequestQuality
        let target: RequestTarget?
        var id: RequestQuality { quality }
    }

    var body: some View {
        GeometryReader { geometry in
            // The title's top, level with a title page's: on the phone a share of the page's height down (`PhoneHero`),
            // known before the first frame is drawn.
            let lift = PadLayout.wide(width) ? 0 : PhoneHero.lift(geometry.screenHeight)
            let titleTop = PadLayout.wide(width) ? 225 : 231 + lift
            ScrollView {
                VStack(alignment: .leading) {
                    hero(titleTop: titleTop, lift: lift)
                    // The title page's space between sections.
                    VStack(alignment: .leading, spacing: 36) {
                        cast
                        information
                        // After Information has its last row, or each one pushed the shelf down.
                        if loaded { related }
                    }
                    .padding(.top)
                }
                .padding(.bottom)
            }
            .defaultScrollAnchor(scrollAnchor, for: .initialOffset)
            .animation(reduceMotion ? nil : TouchMotion.toggle, value: failed)
            // As on a title's page: no dark band over the artwork until the title nears the bar.
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top < titleTop - 175
            } action: { _, shown in backdropShown = shown }
            .scrollEdgeEffectHidden(backdropShown, for: .top)
        }
        .ignoresSafeArea(edges: .top)
        .background(Color(.systemBackground)).preferredColorScheme(.dark)
        // The hero says the title; the bar keeps it for the way back.
        .navigationTitle(values.title.title).navigationBarTitleDisplayMode(.inline).toolbar(removing: .title)
        .touchHaptic(.success, trigger: sent)
        // A failed request; the seasons sheet buzzes its own.
        .touchHaptic(.error, trigger: refusal) { _, new in new != nil && seasonsFor == nil }
        .alert(refusal?.title ?? "", isPresented: Binding(get: { refusal != nil && seasonsFor == nil }, set: { if !$0 { dismissRefusal() } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(refusal?.message ?? "") }
    }

    private func hero(titleTop: CGFloat, lift: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            // No "Not in Your Library": the Request button says it.
            Text(initialTitle?.title ?? values.title.title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            metadata
            buttons
            // Under the Request it turns off, as a title page's is under Play (owner, 2026-12-19).
            if failed {
                ServerStatusLine(text: failureMessage ?? SeerrError.unreachable.message, online: true, retry: retry)
                    // Without Home's servers: asking those again isn't connecting to Seerr.
                    .environment(nil as HomeModel?)
                    .transition(.opacity)
            }
            PageOverview(text: values.title.overview ?? initialTitle?.overview ?? "", loading: !loaded, spins: false, reservesSpace: true)
        }
        .frame(maxWidth: PadLayout.wide(width) ? 520 : .infinity, alignment: .leading)
        .browseMargins().padding(.top, titleTop).padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .top) {
            // The title page's artwork: its height, and how it is cropped.
            let backdrop = picture(values.title.backdropURL.map { URLRequest(url: $0) })
            Group { if PadLayout.wide(width) { backdrop.shadedUnderBar(leading: true) } else { TallBackdrop { backdrop } } }
                .frame(height: PadLayout.wide(width) ? 600 : 500 + lift)
                .overlay { LinearGradient.heroScrim }
        }
        .overlay(alignment: .topLeading) {
            requestOverlay?.padding(.leading, 16).offset(y: 398 + titleTop - 272)
        }
        .zIndex(requestOverlay != nil || moreOverlay != nil ? 1 : 0)
    }

    private var metadata: some View {
        let seasons = values.title.seasons.count
        let length = values.title.mediaType == .tv && seasons > 0
            ? "\(seasons) \(seasons == 1 ? "Season" : "Seasons")" : values.length
        // As a library title's page: the facts' row and the ratings' row both keep their place, so neither the page's
        // details nor the ratings Trakt and Seerr give on their own later move anything when they arrive.
        return MetadataLineView(line: MetadataLine([values.genre, values.year, length], rating: values.title.ageRating, badges: values.badges),
            showsScore: false, reservesRows: true, reservesRatings: true)
            .frame(minHeight: metadataHeight)
            // In whole with the page's details: a list knows only the year and TMDB's score, and both slid along their
            // rows as the genre and the age rating came in before them (owner, 2026-12-21).
            .opacity(loaded ? 1 : 0)
            .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: loaded)
    }

    @ScaledMetric(relativeTo: .subheadline) private var metadataHeight: CGFloat = 20

    private var selection: RequestMenuSelection {
        RequestMenuSelection(title: values.title, options: options, settled: profilesSettled, lastQuality: defaultQuality, retry: retryOptions)
    }

    private var buttons: some View {
        TitleActionRow(adaptsLastSecondary: showsTrailerSlot, primaryShrinks: values.status != nil) {
            ZStack {
                if let status = values.status {
                    // A tap on it opens what can be done about the request (owner, 2027-01-01).
                    Menu {
                        statusEntries
                    } label: {
                        // The other quality, on its way.
                        actionCaption.waits(requesting, tint: .white)
                    }
                    .allowsHitTesting(!requesting)
                    .menuIndicator(.hidden)
                    .secondaryButton(floating: true)
                    .accessibilityLabel(status.headline)
                    .accessibilityValue(status.detail ?? "")
                    .transition(.opacity)
                } else {
                    requestButton.transition(.opacity)
                }
            }
            .glassEffectID("request", in: actionGlass)
            .glassEffectTransition(reduceMotion ? .identity : .matchedGeometry)
        } circles: {
            circles
        }
        .animation(reduceMotion ? statusFade : TouchMotion.toggle, value: values.status?.headline)
        .animation(reduceMotion ? nil : TouchMotion.easeOut(0.25), value: showsTrailerSlot)
        .zIndex(requestOverlay != nil || moreOverlay != nil ? 1 : 0)
        // On the row: the status that asked is gone once the answer is yes.
        .asksFirst($cancelQuestion)
        .touchHaptic(.warning, trigger: cancelled)
    }

    private var showsTrailerSlot: Bool { values.title.trailerURL != nil }

    @ViewBuilder private var circles: some View {
        more
        if let url = values.title.trailerURL { trailer(url).transition(.opacity) }
    }

    private func trailer(_ url: URL) -> some View {
        let open = { openURL(url) }
        return ViewThatFits(in: .horizontal) {
            Button(action: open) {
                Label("Trailer", systemImage: TouchItemMenu.symbol(.trailer)).labelStyle(.titleAndIcon).frame(minHeight: symbolSize)
            }
            .secondaryButton(floating: true)
            Button(action: open) {
                Image(systemName: TouchItemMenu.symbol(.trailer)).frame(width: symbolSize, height: symbolSize)
            }
            .circleButton(floating: true)
        }
        .accessibilityLabel("Trailer")
    }

    private var requestButton: some View {
        RequestControl(selection: selection, choose: { choose($0, target: $1) }) {
            // The spinner in the caption's place, as while the profiles load: the button keeps its size.
            actionCaption.waits(requesting, tint: .black)
        }
        .allowsHitTesting(!requesting)
        .menuIndicator(.hidden)
        .primaryButton(floating: true)
        .accessibilityLabel(values.accessibilityLabel)
        // Not while it is on its way: switched off, it turned to grey glass and its dark ring could hardly be seen
        // (owner, 2027-01-01).
        .disabled(failed || !(values.canRequest || requesting))
        .touchOptions(isPresented: Binding(presence: $seasonsFor),
            idealHeight: RequestSeasonsSheet.popoverHeight(seasons: values.title.seasons.count)) {
            if let choice = seasonsFor {
                RequestSeasonsSheet(title: values.title, choices: values.choices, quality: choice.quality,
                    target: choice.target, refusal: refusal, dismissRefusal: dismissRefusal, load: load) { quality, target, seasons in
                        let done = await request(quality, target, seasons)
                        if done { sent += 1 }
                        return done
                    }
            }
        }
    }

    /// Under how far a download is: another quality while one is open (4K after 1080p), Seerr's page, Cancel Request.
    @ViewBuilder private var statusEntries: some View {
        Section {
            if SeerrInLibrary.looks(values.title) {
                let movie = values.title.mediaType == .movie
                Button(
                    movie ? "Go to Movie" : TouchItemMenu.title(.goToShow),
                    systemImage: movie ? TouchItemMenu.openSymbol : TouchItemMenu.symbol(.goToShow),
                    action: openInLibrary)
            }
            if values.canRequest && !failed { selection.item(choose: { choose($0, target: $1) }) }
            openInSeerr
        } header: {
            if let amount = values.amount { Text(amount) }
        }
        if canCancel {
            Section {
                Button("Cancel Request", systemImage: "xmark", role: .destructive) {
                    cancelQuestion = DestructiveQuestion(.cancelRequest(values.title.title), cancelLabel: "Keep Request") {
                        cancelled += 1
                        Task { await cancel() }
                    }
                }
            }
        }
    }

    @ViewBuilder private var openInSeerr: some View {
        if let url = seerrURL {
            Button("Open in Seerr", systemImage: "arrow.up.forward.square") { openURL(url) }
        }
    }

    /// Trakt's watchlist and rating first, as on a library title's menu (Home's Trakt Watchlist shelf already holds
    /// titles the library hasn't got); Jellyfin's favorites and playlists only hold library titles, so they aren't
    /// offered.
    /// What is to do about the request itself is behind its status.
    private var more: some View {
        Menu {
            Section {
                ForEach(TraktRules.requestEntries(watchlisted: trakt?.onWatchlist(traktTitle)), id: \.self) {
                    traktEntry($0)
                }
            }
            openInSeerr
        } label: {
            Image(systemName: "ellipsis").frame(width: symbolSize, height: symbolSize)
        }
        .menuIndicator(.hidden)
        .circleButton(floating: true)
        .accessibilityLabel("More")
        .popover(isPresented: $showingRating) {
            TraktRatingPopover(title: values.title.title, rating: trakt?.rating(traktTitle), rate: rate)
        }
        .traktFailureAlert(traktFailure, trigger: traktFailed)
        .overlay(alignment: .topTrailing) {
            moreOverlay?.fixedSize().alignmentGuide(.top) { $0[.top] - symbolSize - 32 }
        }
    }

    private var traktTitle: TraktTitle { TraktRules.title(values.title) }

    @ViewBuilder private func traktEntry(_ entry: ItemMenuEntry) -> some View {
        if entry == .rateOnTrakt, let trakt {
            Button(TouchItemMenu.title(entry), systemImage: trakt.rating(traktTitle) == nil ? "star" : "star.fill") {
                showingRating = true
            }
        } else {
            Button(TouchItemMenu.title(entry), systemImage: TouchItemMenu.symbol(entry)) {
                Task { reportTraktFailure(await trakt?.setWatchlist(traktTitle, entry == .addToWatchlist)) }
            }
        }
    }

    private func rate(_ rating: Int?) {
        Task { reportTraktFailure(await trakt?.rate(traktTitle, rating)) }
    }

    private func reportTraktFailure(_ failure: TraktChangeFailure?) {
        guard let failure else { return }
        traktFailure = failure
        traktFailed += 1
    }

    private var actionCaption: some View {
        let status = values.status
        // Trailer's gap after the symbol, and Play's (owner, 2027-01-01).
        return HStack(spacing: 8) {
            if let bar = status?.bar {
                // As a download to this iPhone has it. A bar under the words hung low in the button. A symbol's size,
                // and the room a symbol has at its sides: the line alone stood closer to the word.
                DownloadProgressRing(progress: max(0.04, bar)).padding(1.25)
                    .frame(width: statusRing * 1.2, height: statusRing)
            } else {
                Image(systemName: statusSymbol)
                    .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                    // VoiceOver took the checkmark to mean that the button is selected.
                    .accessibilityHidden(true)
            }
            // The second part under the first: beside it, the button had the row to itself and the others went under it
            // (owner, 2026-12-31).
            VStack(alignment: .leading, spacing: 0) {
                // A status alone matches Trailer, its glass neighbour; the smaller size only makes room for a second part.
                Text(status?.headline ?? "Request")
                    .font(status == nil ? .body.weight(.semibold) : status?.detail == nil ? .body : .subheadline.weight(.semibold))
                if let detail = status?.detail { Text(detail).font(.caption).monospacedDigit() }
            }
            // Two lines in the height of Request's one, so nothing below moves when a request turns into a download.
            .padding(.vertical, status?.detail == nil ? 0 : -6)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        // iPad: one width for Request and the one-word statuses after it, so Trailer and More hold still.
        .frame(minWidth: PadLayout.wide(width) ? actionMinWidth : nil, maxWidth: PadLayout.wide(width) ? nil : .infinity, minHeight: symbolSize)
    }

    @ScaledMetric(relativeTo: .body) private var actionMinWidth: CGFloat = 120
    @ScaledMetric(relativeTo: .body) private var statusRing: CGFloat = 20

    private var statusSymbol: String {
        guard values.status != nil else { return "plus" }
        switch values.title.status {
        case .needsApproval, .comingSoon: return "clock"
        case .declined: return "xmark"
        default: return "checkmark"
        }
    }

    private var information: some View {
        let first = initialTitle ?? values.title
        let directors = values.title.directors.isEmpty ? first.directors : values.title.directors
        let writers = values.title.writers.isEmpty ? first.writers : values.title.writers
        let releaseDay = values.title.released ?? first.released
        let release = releaseDay.map { RequestsRules.releaseDay($0, month: .abbreviated, year: true) } ?? ""
        let initialScore = first.rating.map { $0.formatted(.number.precision(.fractionLength(1))) }
        let studios = values.title.studios ?? first.studios
        // The facts a list can know (the date, TMDB's score) first, so the order is the same wherever the page opened.
        let rows = [
            (first.released != nil, PageFact(first.mediaType == .movie ? "In Theaters" : "First Aired", release)),
            (first.language != nil, PageFact("Language", RequestPagePresentation.language(values.title) ?? RequestPagePresentation.language(first) ?? "")),
            (first.rating != nil, PageFact("Community Rating from TMDB", values.score ?? initialScore ?? "")),
            // As a library title's page lists its Tomatometer; it comes from Trakt or Seerr after the page, so it fills in below.
            (false, values.critics?.fact ?? PageFact("Critics", "")),
            (false, values.trakt?.fact ?? PageFact("Trakt Rating", "")),
            (!first.directors.isEmpty, PageFact(directors.count > 1 ? "Directors" : "Director", directors.formatted(.list(type: .and)))),
            (first.studios?.isEmpty == false, PageFact((studios?.count ?? 0) > 1 ? "Studios" : "Studio", studios?.formatted(.list(type: .and)) ?? "")),
            (!first.writers.isEmpty, PageFact(writers.count > 1 ? "Writers" : "Writer", writers.formatted(.list(type: .and)))),
            // As a library title's page: a rating given from this page's Rate on Trakt shows here.
            (false, TraktRatingPopover.fact(trakt?.rating(traktTitle)))
        ]
        // Details fill in below the facts the list already had.
        let ordered = rows.filter { $0.0 } + rows.filter { !$0.0 }
        return PageInformation(rows: ordered.map { $0.1 }, loading: !loaded)
    }

    /// Keep Information in place while cast arrives, including titles with no credits.
    private var cast: some View {
        VStack(alignment: .leading) {
            SectionTitle("Cast").browseMargins()
                .opacity(loaded && values.cast.isEmpty ? 0 : 1)
                .accessibilityHidden(loaded && values.cast.isEmpty)
            ZStack(alignment: .topLeading) {
                castFace(nil).hidden().accessibilityHidden(true)
                if !values.cast.isEmpty {
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 16) {
                            ForEach(values.cast) { person in castFace(person) }
                        }
                        .browseMargins().scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.viewAligned).scrollClipDisabled().scrollIndicators(.hidden)
                    .transition(.opacity.animation(reduceMotion ? nil : TouchMotion.easeOut(0.2)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay { if values.cast.isEmpty && !loaded { LoadingIndicator() } }
        }
    }

    private func castFace(_ person: RequestCast?) -> some View {
        VStack {
            picture(person?.picture).frame(width: faceSize, height: faceSize).clipShape(.circle)
                .overlay { if person?.picture == nil { Image(systemName: "person.fill").font(.title2).foregroundStyle(.secondary) } }
            VStack(spacing: 2) {
                Text(person?.name ?? " ").font(.subheadline).lineLimit(2, reservesSpace: person == nil)
                Text(person?.role ?? " ").font(.caption).foregroundStyle(.secondary).lineLimit(2, reservesSpace: person == nil)
            }
            .multilineTextAlignment(.center)
            // Never cut to the first face's height, which the lazy row gives them all.
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: faceSize)
        .accessibilityElement(children: .ignore).accessibilityLabel(person?.accessibilityLabel ?? "")
    }

    /// A show asks which seasons first; a movie is asked for at once.
    private func choose(_ quality: RequestQuality, target: RequestTarget?) {
        if values.title.mediaType == .tv {
            seasonsFor = SeasonsChoice(quality: quality, target: target)
        } else {
            Task { if await request(quality, target, nil) { sent += 1 } }
        }
    }

    private func picture(_ request: URLRequest?) -> some View {
        HomePicture(request: request, artwork: .backdrop)
    }
}

/// A show's Request (`Request-Seasons.png`): a standard sheet, iOS's own selection circles, All Seasons above the seasons,
/// those in the library or asked for greyed and not selectable.
struct RequestSeasonsSheet: View {
    let title: SeerrTitle
    /// Request's qualities; with more than one open, a Quality row comes first.
    var choices: [RequestChoiceRow] = []
    let quality: RequestQuality
    /// The server and profile picked in Request's menu, for `quality`; nil is Seerr's default.
    var target: RequestTarget? = nil
    let refusal: RequestRefusal?
    let dismissRefusal: @MainActor () -> Void
    var load: @MainActor () async -> Void = {}
    /// The quality, its server and profile (nil for Seerr's default) and the seasons.
    let send: @MainActor (RequestQuality, RequestTarget?, [Int]) async -> Bool
    @State private var picking: RequestQuality?
    /// The server and profile picked here, by quality; a quality not picked for starts on the menu's, else Seerr's default.
    @State private var targets: [RequestQuality: RequestTarget] = [:]
    private var shownQuality: RequestQuality { picking ?? quality }
    private var shownRow: RequestChoiceRow? { choices.first { $0.quality == shownQuality } }
    private var shownTarget: RequestTarget? { targets[shownQuality] ?? (shownQuality == quality ? target : nil) }
    /// The servers the quality on show can go to, Seerr's default first; more than one is the Server picker.
    private var servers: [SeerrQualityServer] { shownRow?.servers ?? [] }
    /// The one picked among them: one of Seerr's others when the target names it, else the default.
    private var shownServer: SeerrQualityServer? { servers.dropFirst().first { $0.serverID == shownTarget?.server } ?? servers.first }
    /// One of Seerr's other servers is picked: its id goes with the request.
    private var additional: Bool { shownServer != nil && shownServer?.serverID != servers.first?.serverID }
    /// A lone server's name, said in a plain row; one that only repeats the quality is left off.
    private var serverName: String? {
        guard servers.count == 1, let name = servers[0].name, !name.isEmpty, name != shownQuality.title else { return nil }
        return name
    }
    /// The Mac's Profile picker, for a server with more than one: the default's when the person may choose (the
    /// row's own rule); one of Seerr's others is only offered to someone who may.
    private var profileServer: SeerrQualityServer? {
        additional ? shownServer.flatMap { $0.profiles.count > 1 ? $0 : nil } : shownRow?.profiles.flatMap { $0.profiles.count > 1 ? $0 : nil }
    }
    private var shownProfile: Int? { shownTarget?.profile }
    /// What Request sends beside the quality: one of Seerr's other servers with the profile picked on it, else the
    /// profile picked on the default; nil where there is nothing to pick.
    private var sentTarget: RequestTarget? {
        if additional, let server = shownServer { return RequestTarget(server: server.serverID, profile: shownProfile) }
        return profileServer == nil ? nil : RequestTarget(profile: shownProfile)
    }
    private var qualities: [RequestChoiceRow] { choices.filter { $0.taken == nil } }
    /// The seasons as the quality on show has them: 4K keeps its own.
    private var rows: [RequestSeasonRow] { RequestPagePresentation.seasons(title, quality: shownQuality) }

    /// An iPad popover's height for a show's seasons: Quality and Profile, All Seasons, every season and the footer
    /// without scrolling, up to what the screen holds. A title that doesn't know its seasons yet gets a tall one.
    static func popoverHeight(seasons: Int) -> CGFloat {
        seasons == 0 ? 620 : min(720, 350 + 52 * CGFloat(seasons))
    }

    var body: some View {
        // The list Download Seasons shares: its own here is the Quality and Profile rows and Seerr's refusal.
        SeasonSelectionSheet(title: "Seasons", action: "Request",
            rows: rows.map { SeasonSelectionRow(number: $0.number, title: $0.title,
                note: $0.taken ?? RequestPagePresentation.episodes($0.episodes), open: $0.taken == nil) },
            allDetail: RequestPagePresentation.allEpisodes(rows), load: load,
            send: { await send(shownQuality, sentTarget, $0) }) {
            if qualities.count > 1 || profileServer != nil || servers.count > 1 || serverName != nil {
                Section {
                    if qualities.count > 1 {
                        Picker("Quality", selection: Binding(get: { picking ?? quality }, set: { picking = $0 })) {
                            ForEach(qualities) { Text($0.title).tag($0.quality) }
                        }
                    }
                    if servers.count > 1, let picked = shownServer {
                        // Seerr's default goes by no id, so its own choice still applies; a new server starts on its own profile.
                        Picker("Server", selection: Binding(get: { picked.serverID },
                            set: { id in targets[shownQuality] = RequestTarget(server: id == servers.first?.serverID ? nil : id) })) {
                            ForEach(Array(servers.enumerated()), id: \.element.serverID) { index, server in
                                Text(RequestRules.serverName(server, type: title.mediaType, additional: index > 0) ?? "Default").tag(server.serverID)
                            }
                        }
                    } else if let name = serverName {
                        LabeledContent("Server", value: name)
                    }
                    if let server = profileServer {
                        Picker("Profile", selection: Binding(get: { shownProfile ?? server.profileID },
                            set: { id in targets[shownQuality] = RequestTarget(server: additional ? server.serverID : nil, profile: id) })) {
                            // Two lines in one item: the menu shows the second as its subtitle.
                            ForEach(server.profiles) { profile in
                                VStack {
                                    Text(profile.name)
                                    if let note = RequestRules.profileNote(profile, server: server) { Text(note) }
                                }
                                .tag(profile.id)
                            }
                        }
                    }
                }
            }
        }
        .alert(refusal?.title ?? "", isPresented: Binding(get: { refusal != nil }, set: { if !$0 { dismissRefusal() } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(refusal?.message ?? "") }
    }
}
#endif
