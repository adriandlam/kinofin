#if os(iOS)
#if DEBUG
import Foundation
import KinofinKit
import KinofinModels
import SwiftUI

/// Seerr's states with sample data: Library › Discover, the Request page and its choices, Library › Requests.
struct RequestGalleryView: View {
    static let names: Set<String> = ["discover", "discover-no-seerr", "discover-in-library", "discover-partial", "request", "request-quality", "request-menu", "request-menu-profiles", "request-profiles-failed", "request-loading", "request-no-trailer", "request-trailer-compact", "request-single-profile", "request-seasons",
        "request-seasons-profile", "request-menu-servers", "request-seasons-servers", "request-sent", "request-downloading", "request-more-menu", "request-more-menu-plain", "requests", "requests-empty", "requests-no-seerr",
        "discover-loading", "discover-section-down", "discover-genres", "discover-tv-genres", "discover-genres-loading", "discover-genres-empty",
        "discover-genres-down", "discover-genre-grid", "discover-studio-grid", "discover-network-grid", "discover-grid", "discover-grid-loading",
        "discover-grid-loading-more", "discover-grid-retry", "discover-grid-empty", "discover-grid-down", "discover-grid-sort", "discover-grid-trending",
        "discover-language-filter", "discover-service-filter", "discover-filter-loading", "discover-filter-down",
        "discover-watchlist", "discover-watchlist-empty",
        "request-recommendations", "request-recommendations-down", "request-seerr-down",
        "request-seasons-failed"]
    let name: String

    var body: some View {
        TouchShell(hasMiniPlayer: false, homePage: AnyView(GalleryShellHome()),
            libraryPage: AnyView(RequestGalleryRoot(name: name)), navigation: TouchShellNavigation(tab: .library)) { EmptyView() }
    }

    static func requests(name: String) -> some View {
        RequestsScreen(reach: name == "requests-no-seerr" ? .down : .ready, titles: name == "requests-empty" ? [] : RequestSamples.requests,
            destination: { title, _ in AnyView(page(title, name: "request")) }, retry: {}, openSettings: {},
            canCancel: { !RequestRules.cancellable($0, userID: 1).isEmpty })
            .environment(\.images, GalleryImages(posters: true).source)
    }

    static func page(_ title: SeerrTitle, name: String) -> some View {
        var initial = title
        initial.trailerURL = nil
        initial.runtime = nil
        initial.cast = []
        initial.directors = []
        // Seerr's lists name no genres.
        initial.genres = []
        let downloads = ["request-downloading", "request-more-menu-plain"].contains(name)
        var shown = name == "request-loading" ? initial : downloads ? RequestSamples.downloading(title) : title
        if name != "request-loading" {
            shown.ageRating = shown.mediaType == .tv ? "TV-14" : "PG-13"
            shown.studios = ["North Coast Pictures"]
        }
        if name == "request-sent" { shown.status = .requested }
        if name == "request-no-trailer" { shown.trailerURL = nil }
        // A show whose seasons never arrived: the sheet says so, with Try Again.
        if name == "request-seasons-failed" { shown.seasons = [] }
        // `request-seasons-profile`: 1080p's server has two profiles, the person may pick, so the sheet has Profile.
        let options: SeerrRequestOptions? = name == "request-profiles-failed" ? nil
            : name == "request-single-profile" ? SeerrRequestOptions(hd: RequestSamples.options.hd, uhd: nil, choosesProfile: true)
            // `request-menu`: one profile per quality, named like it (plain rows); `request-menu-profiles`: several.
            : name == "request-menu" ? RequestSamples.namedOptions
            // `request-menu-servers`, `request-seasons-servers`: a second 1080p server, so the menu's headers name each
            // and the sheet has Server.
            : ["request-menu-servers", "request-seasons-servers"].contains(name) ? RequestSamples.serverOptions
            : ["request-seasons-profile", "request-quality", "request-menu-profiles"].contains(name) ? RequestSamples.profileOptions : RequestSamples.options
        let choices = RequestRules.choices(shown, options: options, profiles: [:])
        let quality = RequestRules.defaultQuality(choices.filter(\.open), last: nil)
        let canCancel = !RequestRules.cancellable(shown, userID: 1).isEmpty
        let selection = RequestMenuSelection(title: shown, options: options, settled: name != "request-loading", lastQuality: quality)
        let kind: RequestStandInMenu.Kind? =
            ["request-quality", "request-menu", "request-menu-profiles", "request-menu-servers", "request-profiles-failed"].contains(name) ? .quality
            : name == "request-more-menu" ? .moreTrakt : name == "request-more-menu-plain" ? .more : nil
        let menu = kind.map { AnyView(RequestStandInMenu(kind: $0, selection: selection, canCancel: canCancel)) }
        return RequestPageView(values: RequestPagePresentation(title: shown, choices: choices, options: options,
                canRequest: RequestRules.open(shown.status)),
            defaultQuality: quality, canCancel: canCancel,
            seerrURL: URL(string: "https://seerr.example.com/\(shown.mediaType.rawValue)/\(shown.tmdbID)"), refusal: nil,
            dismissRefusal: {}, request: { _, _, _ in true }, cancel: {}, options: options, profilesSettled: name != "request-loading", loaded: name != "request-loading",
            failed: name == "request-seerr-down", initialTitle: initial,
            related: recommendations(name), requestOverlay: kind == .quality ? menu : nil, moreOverlay: kind == .quality ? nil : menu,
            scrollAnchor: name.hasPrefix("request-recommendations") ? .bottom : nil,
            seasonsFor: name.hasPrefix("request-seasons") ? RequestPageView.SeasonsChoice(quality: quality, target: nil) : nil)
            .environment(\.images, GalleryImages(backdrops: true, posters: true).source)
    }

    private static func recommendations(_ name: String) -> AnyView? {
        guard name.hasPrefix("request-recommendations") else { return nil }
        return AnyView(GalleryRecommendations(state: name))
    }
}

/// The Library tab with the page pushed, so its back button and tab bar show as they do live.
private struct RequestGalleryRoot: View {
    let name: String
    @State private var next: LibraryDestination?

    init(name: String) {
        self.name = name
        _next = State(initialValue: name.hasPrefix("discover") ? .discover : name.hasPrefix("requests") ? .requests
            : .request(name.hasPrefix("request-seasons") ? RequestSamples.tidewater : RequestSamples.farShore))
    }

    var body: some View {
        PhoneLibraryView(values: LibraryPresentation(snapshot: nil, servers: [], down: []),
            link: { kind in
                AnyView(Group {
                    LibraryGalleryDestination(destination: .link(kind), screen: name)
                })
            }, openItem: { _, _ in }, targets: [], play: { _, _ in }, openRecent: { next = .grid(.recentlyAdded) },
            hasSeerr: true, order: .constant([]), hidden: .constant([]))
            .navigationDestination(item: $next) { destination in
                switch destination {
                case .grid(.recentlyAdded): LibraryGalleryDestination(destination: destination, screen: name)
                case .discover: DiscoverGallery(name: name)
                case .requests: RequestGalleryPushed(name: name)
                case .request(let title):
                    if name == "request-trailer-compact" {
                        RequestGalleryView.page(title, name: name).dynamicTypeSize(.accessibility3)
                    } else {
                        RequestGalleryView.page(title, name: name)
                    }
                default: EmptyView()
                }
            }
    }
}

private struct RequestGalleryPushed: View {
    let name: String

    var body: some View { RequestGalleryView.requests(name: name) }
}

/// Library › Discover, settled: a poster's Request turns to Requested, a poster opens its page.
struct DiscoverGallery: View {
    let name: String
    @State private var requested: Set<String> = []
    @State private var opened: SeerrTitle?
    @State private var zoom: String?
    @State private var shelf: DiscoverShelf?
    @State private var genrePage: SeerrMediaType?

    init(name: String) {
        self.name = name
        _genrePage = State(initialValue: name.hasPrefix("discover-genres") ? .movie : name == "discover-tv-genres" ? .tv : nil)
        let start: DiscoverShelf? = switch name {
        case "discover-genre-grid": DiscoverShelf("Adventure", .catalog(.movie, .genre(12)))
        case "discover-studio-grid": DiscoverShelf("Pixar", .catalog(.movie, .company(3)))
        case "discover-network-grid": DiscoverShelf("HBO", .catalog(.tv, .company(49)))
        case "discover-grid-trending": DiscoverShelf.standard.first { $0.feed == .trending }
        case "discover-watchlist", "discover-watchlist-empty": DiscoverShelf.standard.first { $0.feed == .watchlist }
        case let state where state.hasPrefix("discover-grid") || state.hasPrefix("discover-filter") || state.hasSuffix("-filter"):
            DiscoverShelf("Popular Movies", .catalog(.movie))
        default: nil
        }
        _shelf = State(initialValue: start)
    }

    var body: some View {
        DiscoverContent(reach: name == "discover-no-seerr" ? .down : name == "discover-loading" ? .loading : .ready,
            shelves: DiscoverShelf.standard.map { row in
                let titles = RequestSamples.shelf(row)
                let shown = name == "discover-partial" && row.feed == .trending ? [RequestSamples.partialShow] + titles : titles
                return DiscoverContent.Section(shelf: row, posters: shown.map(poster),
                    reach: name == "discover-section-down" && row.feed == .upcoming(.movie) ? .down : .ready)
            }, openShelf: { shelf = $0 }, actions: actions, retry: {}, openSettings: {}, categories: { AnyView(categories($0)) })
            .environment(\.images, GalleryImages(posters: true).source)
            .modifier(DiscoverRequestsToolbar { RequestGalleryView.requests(name: "requests") })
            .navigationDestination(item: $shelf) {
                GalleryDiscoverGrid(shelf: $0, state: name, poster: poster, actions: actions)
            }
            .navigationDestination(item: $genrePage) { type in
                GalleryDiscoverGenres(type: type, state: name, poster: poster, actions: actions)
            }
            .navigationDestination(item: $opened) { title in
                if title.isPartiallyAvailable { TitleGalleryPage(name: "show-partial").zoomDestination(zoom) }
                else if title.status == .available { TitlePageGallery(name: "movie").zoomDestination(zoom) }
                else { RequestGalleryView.page(title, name: "request").zoomDestination(zoom) }
            }
            .onAppear {
                // Signal Hill's poster opens the library's own title page.
                if name == "discover-in-library" { opened = RequestSamples.discover.first?.1.first { $0.status == .available } }
            }
    }

    private func categories(_ type: SeerrMediaType) -> some View {
        Group {
            DiscoverGenreSection(type: type, state: .loaded(RequestSamples.genres), preview: true,
                seeAll: { genrePage = type }, open: { shelf = $0 }, retry: {})
            DiscoverCompanyShelf(type: type, open: { shelf = $0 })
        }
    }

    private func poster(_ title: SeerrTitle) -> SeerrPoster {
        SeerrPoster(requested.contains(title.id) ? title.with(status: .requested) : title)
    }

    private var actions: DiscoverPosterActions {
        DiscoverPosterActions(
            open: { zoom = $1; opened = $0 }, request: { title, _, _ in requested.insert(title.id) },
            selection: { RequestMenuSelection(title: $0, options: RequestSamples.profileOptions) },
            seasonsPicker: { title in
                let options = RequestSamples.profileOptions
                let choices = RequestRules.choices(title, options: options, profiles: [:])
                let page = RequestPagePresentation(title: title, choices: choices, options: options, canRequest: true)
                return AnyView(RequestSeasonsSheet(title: title,
                    choices: page.choices, quality: .hd, refusal: nil, dismissRefusal: {}, load: {}) { _, _, _ in
                        requested.insert(title.id)
                        return true
                    })
            })
    }
}

private struct GalleryDiscoverGenres: View {
    let type: SeerrMediaType
    let state: String
    let poster: (SeerrTitle) -> SeerrPoster
    let actions: DiscoverPosterActions
    @State private var shelf: DiscoverShelf?

    var body: some View {
        let genres: DiscoverBrowseModel.Genres = switch state {
        case "discover-genres-loading": .loading
        case "discover-genres-down": .failed(.unreachable)
        case "discover-genres-empty": .loaded([])
        default: .loaded(RequestSamples.genres)
        }
        ScrollView {
            DiscoverGenreSection(type: type, state: genres, open: { shelf = $0 }, retry: {}).padding(.vertical)
        }
        .environment(\.images, GalleryImages(posters: true).source)
        .navigationTitle(type.discoverGenreTitle)
        .navigationDestination(item: $shelf) { GalleryDiscoverGrid(shelf: $0, state: state, poster: poster, actions: actions) }
    }
}

private struct GalleryDiscoverGrid: View {
    let shelf: DiscoverShelf
    let state: String
    let poster: (SeerrTitle) -> SeerrPoster
    let actions: DiscoverPosterActions
    @State private var query: SeerrDiscoverQuery
    @State private var filter: DiscoverCatalogFilter?
    @State private var recovered = false

    init(shelf: DiscoverShelf, state: String, poster: @escaping (SeerrTitle) -> SeerrPoster, actions: DiscoverPosterActions) {
        self.shelf = shelf
        self.state = state
        self.poster = poster
        self.actions = actions
        _query = State(initialValue: SeerrDiscoverQuery(shelf.feed))
        _filter = State(initialValue: state == "discover-language-filter" || state.hasPrefix("discover-filter") ? .language
            : state == "discover-service-filter" ? .provider : nil)
    }

    var body: some View {
        DiscoverResultsGrid(name: shelf.name, page: page, query: $query, poster: poster, actions: actions,
            loadMore: {}, retry: { recovered = true }, openFilter: { filter = $0 })
            .overlay(alignment: .top) { if state == "discover-grid-sort" { menuPreview } }
            .environment(\.images, GalleryImages(posters: true).source)
            .sheet(item: $filter) { kind in
                if state == "discover-filter-loading" {
                    DiscoverFilterPicker(filter: kind, query: $query)
                } else {
                    DiscoverFilterScreen(filter: kind, query: $query, client: {
                        SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("gallery"),
                            transport: DiscoverGalleryTransport(unavailable: state == "discover-filter-down"))
                    })
                }
            }
    }

    private var menuPreview: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(SeerrDiscoverQuery.Sort.allCases, id: \.self) { sort in
                if sort != .popularity { Divider() }
                Button { query.sort = sort } label: {
                    HStack {
                        Text(sort.label)
                        Spacer()
                        if query.sort == sort { Image(systemName: "checkmark") }
                    }
                    .padding(12)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(width: 200)
        .background(.regularMaterial, in: .rect(cornerRadius: 16))
        .frame(maxWidth: .infinity, alignment: .trailing)
        .scenePadding(.horizontal)
    }

    private var page: DiscoverPaging {
        var page = DiscoverPaging()
        let first = page.begin() ?? 1
        if state == "discover-grid-loading" { return page }
        if state == "discover-grid-down" && !recovered {
            page.finish(first, with: nil)
            return page
        }
        let empty = state == "discover-grid-empty" || state == "discover-watchlist-empty"
        let tail = state == "discover-grid-retry" || state == "discover-grid-loading-more"
        let titles = RequestSamples.shelf(shelf)
        page.finish(first, with: SeerrDiscoverPage(titles: empty ? [] : tail ? Array(titles.prefix(3)) : titles,
            number: first, totalPages: tail ? 2 : 1))
        if tail, let next = page.begin(), state == "discover-grid-retry" {
            page.finish(next, with: recovered ? SeerrDiscoverPage(titles: Array(titles.dropFirst(3)), number: next, totalPages: 2) : nil)
        }
        return page
    }
}

private struct DiscoverGalleryTransport: HTTPTransport {
    let unavailable: Bool

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let path = request.url!.path
        let body = path.hasSuffix("/languages")
            ? #"[{"iso_639_1":"en","english_name":"English"},{"iso_639_1":"fr","english_name":"French"},{"iso_639_1":"ko","english_name":"Korean"}]"#
            : #"[{"id":8,"name":"Netflix"},{"id":350,"name":"Apple TV"},{"id":337,"name":"Disney+"}]"#
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: unavailable ? 503 : 200, httpVersion: nil, headerFields: nil)!)
    }
}

private struct GalleryRecommendations: View {
    let state: String
    @State private var opened: SeerrTitle?

    var body: some View {
        if state == "request-recommendations" {
            SeerrShelf(title: "More Like This", posters: RequestSamples.discover.first?.1.map { SeerrPoster($0) } ?? []) { poster in
                SeerrPosterTile(poster: poster, open: { opened = poster.title })
            }
            .navigationDestination(item: $opened) { RequestGalleryView.page($0, name: "request") }
        } else {
            DiscoverHeading(title: "More Like This")
            SeerrUnavailableView(reach: .down, retry: {})
        }
    }
}

@MainActor enum RequestSamples {
    static let genres = ["Adventure", "Animation", "Comedy", "Crime", "Documentary", "Drama", "Family", "Mystery"]
        .enumerated().map { SeerrDiscoverCategory(id: $0.offset + 12, name: $0.element) }

    static func shelf(_ shelf: DiscoverShelf) -> [SeerrTitle] {
        if let existing = discover.first(where: { $0.0 == shelf.name }) { return existing.1 }
        switch shelf.feed {
        case .watchlist: return [farShore, tidewater]
        case .catalog(.tv, _), .upcoming(.tv):
            return ["Hidden Reef", "Crosswinds", "The Long Mile", "Ninth Wave", "Still Water", "The Breakers"].enumerated().map {
                title(680 + $0.offset, $0.element, .tv, year: 2026)
            }
        case .catalog(.movie, _):
            return ["Island Road", "Pine Street", "The Crossing", "Bedrock", "One Fine Day", "Treetops"].enumerated().map {
                title(660 + $0.offset, $0.element, year: 2025)
            }
        default: return []
        }
    }

    static var partialShow: SeerrTitle {
        var title = SeerrTitle(tmdbID: 887, mediaType: .tv, title: "Harbour Lights", year: 2024,
            posterPath: nil, backdropPath: nil, overview: nil, status: .available, download: nil)
        title.partiallyAvailableHD = true
        title.hdStatus = .available
        title.seasons = [1, 2, 3, 4, 5]
        title.librarySeasons = [1, 2, 3, 4]
        title.seasonEpisodes = [5: 9]
        return title
    }
    static var options: SeerrRequestOptions {
        SeerrRequestOptions(hd: SeerrQualityServer(serverID: 1, profileID: 4, profiles: [SeerrProfile(id: 4, name: "HD-1080p")], name: "Bristol"),
            uhd: SeerrQualityServer(serverID: 2, profileID: 5, profiles: [SeerrProfile(id: 5, name: "Ultra-HD")], name: "Edinburgh"),
            choosesProfile: false)
    }
    /// One profile per quality, each named like its quality, as many people set Seerr up.
    static var namedOptions: SeerrRequestOptions {
        SeerrRequestOptions(hd: SeerrQualityServer(serverID: 1, profileID: 4, profiles: [SeerrProfile(id: 4, name: "1080p")], name: "Bristol"),
            uhd: SeerrQualityServer(serverID: 2, profileID: 5, profiles: [SeerrProfile(id: 5, name: "4K")], name: "Edinburgh"),
            choosesProfile: true)
    }
    static var profileOptions: SeerrRequestOptions {
        SeerrRequestOptions(hd: SeerrQualityServer(serverID: 1, profileID: 4,
                profiles: [SeerrProfile(id: 4, name: "HD-1080p"), SeerrProfile(id: 6, name: "Any")], name: "Bristol"),
            uhd: SeerrQualityServer(serverID: 2, profileID: 5, profiles: [SeerrProfile(id: 5, name: "Ultra-HD")], name: "Edinburgh"),
            choosesProfile: true)
    }
    /// `profileOptions` with one of Seerr's other 1080p servers, its own profiles to pick.
    static var serverOptions: SeerrRequestOptions {
        var options = profileOptions
        options.additionalHD = [SeerrQualityServer(serverID: 3, profileID: 8,
            profiles: [SeerrProfile(id: 8, name: "HD-1080p"), SeerrProfile(id: 9, name: "Remux")], name: "Cardiff")]
        return options
    }

    /// The UTC day a release falls on, as Seerr writes it.
    private static func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    private static func title(_ id: Int, _ name: String, _ type: SeerrMediaType = .movie, year: Int, status: SeerrStatus = .notRequested,
        released: Date? = nil, download: SeerrDownload? = nil) -> SeerrTitle {
        var title = SeerrTitle(tmdbID: id, mediaType: type, title: name, year: year, posterPath: nil, backdropPath: nil,
            overview: "Two pilots take the last ferry route across a drowned coast, and only one of them means to come back.",
            status: status, download: download)
        (title.released, title.genres, title.runtime, title.rating) = (released, ["Science Fiction"], 157, 7.9)
        title.directors = ["Tomas Okoro"]
        title.cast = [("Ines Varga", "Ada"), ("Tomas Hale", "Wren"), ("Ruth Okafor", "Mae"), ("Kai Lund", "Ollie"), ("Mira Sol", "June")]
            .map { SeerrPerson(name: $0.0, role: $0.1, photoPath: nil) }
        title.trailerURL = URL(string: "https://www.youtube.com/watch?v=farshore")
        return title
    }

    private static func downloadingFor(_ minutes: Double, _ fraction: Double) -> SeerrDownload {
        SeerrDownload(finishes: Date().addingTimeInterval(minutes * 60), fraction: fraction)
    }

    static var farShore: SeerrTitle { title(601, "Far Shore", year: 2027, released: day(2027, 12, 18)) }

    static var tidewater: SeerrTitle {
        var show = title(602, "Tidewater", .tv, year: 2027)
        (show.seasons, show.librarySeasons) = ([1, 2, 3, 4], [1, 2])
        return show
    }

    static func downloading(_ title: SeerrTitle) -> SeerrTitle {
        // The longest time there is to fit.
        var shown = title.with(status: .downloading, download: downloadingFor(432, 0.3))
        shown.requestIDs = [7]
        shown.openRequests = [SeerrOpenRequest(id: 7, requestedBy: 1)]
        shown.hdStatus = .downloading
        return shown
    }

    /// Upcoming Movies repeats North Light, as Seerr's lists do; Discover shows it under Trending only.
    static var discover: [(String, [SeerrTitle])] {
        ShelvesOnce.apply([("Trending", [title(603, "The Paper Fleet", year: 2019), title(604, "Glass Coast", year: 2026, status: .searching),
            title(605, "North Light", year: 2024), tidewater, title(611, "Signal Hill", year: 2021, status: .available),
            title(606, "Second Harbour", year: 2023)]),
         ("Upcoming Movies", [title(601, "Far Shore", year: 2027, released: day(2027, 12, 18)),
            title(607, "Low Tide", year: 2025, status: .downloading, download: downloadingFor(20, 0.72)),
            title(608, "Quiet Orbit", year: 2027, status: .requested, released: day(2027, 6, 1)),
            title(605, "North Light", year: 2024), title(609, "Kestrel", year: 2027, released: day(2027, 7, 9))])]) { $0.id }
    }

    static var requests: [SeerrTitle] {
        [title(607, "Low Tide", year: 2025, status: .downloading, download: downloadingFor(20, 0.72)),
         title(602, "Tidewater", .tv, year: 2027, status: .downloading, download: downloadingFor(120, 0.18)),
         title(604, "Glass Coast", year: 2026, status: .searching),
         title(609, "Kestrel", year: 2027, status: .needsApproval),
         title(610, "Ninth Wave", .tv, year: 2026, status: .declined),
         title(608, "Quiet Orbit", year: 2027, status: .comingSoon(day(2027, 6, 1)), released: day(2027, 6, 1)),
         title(601, "Far Shore", year: 2027, status: .comingSoon(day(2027, 12, 18)), released: day(2027, 12, 18))]
    }
}

/// Galleries can't hold a system menu open: a drawing of it where it opens (`Request-Quality.png`,
/// `Request-Downloading.png`).
private struct RequestStandInMenu: View {
    enum Kind { case quality, more, moreTrakt }

    let kind: Kind
    let selection: RequestMenuSelection
    let canCancel: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch kind {
            case .quality:
                if selection.options == nil {
                    Text(selection.defaultQuality.title).padding(12)
                    Text("Couldn’t Load Profiles").foregroundStyle(.secondary).padding(12)
                    Label("Try Again", systemImage: "arrow.clockwise").padding(12)
                } else {
                    ForEach(selection.lines) { line in
                        switch line {
                        case .profiles(_, _, let header, let profiles, let open):
                            Text(header).font(.footnote).foregroundStyle(.secondary).padding(10)
                            ForEach(profiles) { profile in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(profile.name)
                                    if let note = profile.note { Text(note).font(.caption).foregroundStyle(.secondary) }
                                }.padding(.horizontal, 16).padding(.vertical, 6).opacity(open ? 1 : 0.45)
                            }
                        case .quality(let quality, _, let detail, let open):
                            VStack(alignment: .leading, spacing: 2) {
                                Text(quality.title)
                                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                            }.padding(12).opacity(open ? 1 : 0.45)
                        }
                    }
                    if selection.missingProfiles { Text("Couldn’t Load Profiles").foregroundStyle(.secondary).padding(12) }
                }
            case .more, .moreTrakt:
                if kind == .moreTrakt {
                    // Trakt's entries are their own section in the real menu.
                    Label(TouchItemMenu.title(.addToWatchlist), systemImage: TouchItemMenu.symbol(.addToWatchlist)).padding(16)
                    Label(TouchItemMenu.title(.rateOnTrakt), systemImage: TouchItemMenu.symbol(.rateOnTrakt))
                        .padding(.horizontal, 16).padding(.bottom, 14)
                    Divider().padding(.horizontal, 16)
                }
                Label("Open in Seerr", systemImage: "arrow.up.forward.square").padding(16)
                if canCancel {
                    Divider().padding(.horizontal, 16)
                    Label("Cancel Request", systemImage: "xmark").foregroundStyle(.red).padding(16)
                }
            }
        }
        .labelStyle(StandInLabel())
        .padding(.vertical, 4).frame(width: 230, alignment: .leading)
        .background(.regularMaterial, in: .rect(cornerRadius: 28))
    }
}

/// A menu's fixed icon column, so the stand-in's labels start on one edge as a system menu's do.
private struct StandInLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.icon.frame(width: 24)
            configuration.title
        }
    }
}

#endif
#endif
