#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

struct DiscoverResultsGrid: View {
    let name: String
    let page: DiscoverPaging
    @Binding var query: SeerrDiscoverQuery
    let poster: (SeerrTitle) -> SeerrPoster
    let actions: DiscoverPosterActions
    let loadMore: @MainActor () async -> Void
    let retry: @MainActor () async -> Void
    var openFilter: ((DiscoverCatalogFilter) -> Void)? = nil

    @AppStorage(Preferences.Key.posterSize.rawValue) private var posterSize = Preferences.Default.posterSize
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position = ScrollPosition(edge: .top)

    var body: some View {
        // Seerr's pages have twenty titles: the last one's.
        let last = Set(page.titles.suffix(20).map(\.id))
        ScrollView {
            LazyVStack {
                if !page.titles.isEmpty {
                    LazyVGrid(columns: Artwork.gridColumns(posterSize: posterSize, wide: PadLayout.wide(width), typeSize: typeSize), alignment: .leading, spacing: Artwork.gridRowSpacing) {
                        ForEach(page.titles) { title in
                            actions.tile(poster(title), zoom: "discover/grid/\(name)/\(title.id)", inGrid: true)
                                // The next page is asked for as the last one comes into view. Asked for at the spinner under
                                // it, each was a stop: 2.3 to 3 s in all down 200 posters, 60 ms from Seerr.
                                .onAppear { if last.contains(title.id) { Task { await loadMore() } } }
                        }
                    }
                    .browseMargins()
                }

                footer
            }
            .padding(.vertical)
            // The first posters fade in over the spinner, as a Library grid's do.
            .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: page.titles.isEmpty)
        }
        .scrollPosition($position)
        .onChange(of: query) { _, _ in position.scrollTo(edge: .top) }
        .background(Color(.systemBackground)).preferredColorScheme(.dark)
        .navigationTitle(name).browseTitle()
        .toolbar {
            if query.catalogType != nil || query.feed == .trending {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu { menuItems } label: {
                        Label("Sort and Filter", systemImage: "line.3.horizontal.decrease")
                    }
                }
            }
        }
    }

    @ViewBuilder private var footer: some View {
        if page.failed && page.titles.isEmpty {
            SeerrUnavailableView(reach: .down, failure: page.failure, retry: retry)
                .containerRelativeFrame([.horizontal, .vertical])
        } else if page.failed {
            VStack(spacing: 8) {
                Text("Couldn’t Load More Titles").font(.subheadline).foregroundStyle(.secondary)
                TryAgainButton(retry: retry)
            }
            .padding()
        } else if !page.loaded {
            ProgressView().accessibilityLabel("Loading Titles").containerRelativeFrame([.horizontal, .vertical])
        } else if let next = page.nextPage {
            ProgressView().accessibilityLabel("Loading More Titles").frame(maxWidth: .infinity, minHeight: 60)
                .onScrollVisibilityChange(threshold: 0.15) { isVisible in
                    if isVisible { Task { await loadMore() } }
                }
                .id(next)
                .id(query)
        } else if page.titles.isEmpty {
            ContentUnavailableView(query.feed == .watchlist ? "No Saved Titles" : "No Titles",
                systemImage: query.feed == .watchlist ? "bookmark" : "film")
                .containerRelativeFrame([.horizontal, .vertical])
        }
    }

    @ViewBuilder private var menuItems: some View {
        if query.catalogType != nil {
            Picker("Sort By", selection: $query.sort) {
                ForEach(SeerrDiscoverQuery.Sort.allCases, id: \.self) { sort in Text(sort.label).tag(sort) }
            }
            .pickerStyle(.inline)
            if let openFilter {
                Section {
                    Button("Original Language", systemImage: "globe") { openFilter(.language) }
                    Button("Streaming Service", systemImage: "tv") { openFilter(.provider) }
                }
            }
        } else {
            Picker("Media Type", selection: $query.mediaType) {
                Text("All").tag(nil as SeerrMediaType?)
                Text("Movies").tag(SeerrMediaType.movie as SeerrMediaType?)
                Text("TV Shows").tag(SeerrMediaType.tv as SeerrMediaType?)
            }
            .pickerStyle(.inline)
            Picker("Time Window", selection: $query.trendingThisWeek) {
                Text("Today").tag(false)
                Text("This Week").tag(true)
            }
            .pickerStyle(.inline)
        }
    }

}

extension SeerrDiscoverQuery.Sort {
    var label: String {
        switch self {
        case .popularity: "Popularity"
        case .releaseDate: "Release Date"
        case .rating: "Rating"
        }
    }
}

enum DiscoverCatalogFilter: String, Identifiable {
    case language, provider
    var id: Self { self }
    var title: String { self == .language ? "Original Language" : "Streaming Service" }
}

struct DiscoverFilterPicker: View {
    let filter: DiscoverCatalogFilter
    @Binding var query: SeerrDiscoverQuery
    var languages: [SeerrDiscoverLanguage]? = nil
    var providers: [SeerrDiscoverCategory]? = nil
    var failure: SeerrError? = nil
    var retry: @MainActor () async -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var region: String { Locale.current.region?.identifier ?? "US" }
    private var regionName: String { Locale.current.localizedString(forRegionCode: region) ?? region }

    var body: some View {
        NavigationStack {
            Group {
                if let failure {
                    SeerrUnavailableView(reach: .down, failure: failure, retry: retry)
                } else if languages != nil || providers != nil {
                    List {
                        Section {
                            if filter == .language {
                                choice("Seerr Default", selected: query.originalLanguage == nil) { query.originalLanguage = nil }
                                choice("Any Language", selected: query.originalLanguage == "all") { query.originalLanguage = "all" }
                            } else {
                                choice("Any Service", selected: query.provider == nil) { (query.provider, query.region) = (nil, nil) }
                            }
                        }
                        Section {
                            ForEach((languages ?? []).filter { matches($0.name) }) { item in
                                choice(item.name, selected: query.originalLanguage == item.id) { query.originalLanguage = item.id }
                            }
                            ForEach((providers ?? []).filter { matches($0.name) }) { item in
                                choice(item.name, selected: query.provider?.id == item.id) {
                                    query.provider = item
                                    query.region = region
                                }
                            }
                        } header: {
                            if filter == .provider { Text(regionName) }
                        }
                    }
                    .searchable(text: $search, prompt: filter == .language ? "Find a language" : "Find a service")
                } else {
                    ProgressView().accessibilityLabel("Loading Options")
                }
            }
            .navigationTitle(filter.title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
        }
        .tint(.white)
        .preferredColorScheme(.dark)
    }

    private func matches(_ name: String) -> Bool { search.isEmpty || name.localizedStandardContains(search) }

    private func choice(_ name: String, selected: Bool, apply: @escaping () -> Void) -> some View {
        Button {
            apply()
            dismiss()
        } label: {
            HStack {
                Text(name)
                Spacer()
                if selected { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint) }
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

}

struct DiscoverFilterScreen: View {
    let filter: DiscoverCatalogFilter
    @Binding var query: SeerrDiscoverQuery
    let client: () async -> SeerrClient?
    @State private var languages: [SeerrDiscoverLanguage]?
    @State private var providers: [SeerrDiscoverCategory]?
    @State private var failure: SeerrError?
    @State private var loading = false

    var body: some View {
        DiscoverFilterPicker(filter: filter, query: $query, languages: languages, providers: providers, failure: failure, retry: load)
            .task { await load() }
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        failure = nil
        defer { loading = false }
        guard let client = await client(), let type = query.catalogType else { failure = .unreachable; return }
        do {
            switch filter {
            case .language:
                languages = try await client.discoverLanguages().sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            case .provider:
                providers = try await client.discoverProviders(type, region: Locale.current.region?.identifier ?? "US").sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            }
        } catch { failure = error as? SeerrError ?? .unreachable }
    }
}

struct DiscoverGenreTiles: View {
    let genres: [SeerrDiscoverCategory]
    let type: SeerrMediaType
    var preview = false
    let open: (DiscoverShelf) -> Void
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        let wide = PadLayout.wide(width)
        LazyVGrid(columns: GenreTileView.columns(wide: wide), spacing: 12) {
            ForEach(genres.prefix(preview ? (wide ? 8 : 4) : genres.count)) { genre in
                Button { open(DiscoverShelf(genre.name, .catalog(type, .genre(genre.id)))) } label: {
                    GenreTileView(name: genre.name, picture: genre.backdropURL.map { URLRequest(url: $0) })
                }
                .buttonStyle(TilePress())
                .accessibilityHint("Shows the genre’s titles")
            }
        }
        .browseMargins()
    }
}

struct DiscoverGenreSection: View {
    let type: SeerrMediaType
    let state: DiscoverBrowseModel.Genres?
    var preview = false
    var seeAll: (() -> Void)? = nil
    let open: (DiscoverShelf) -> Void
    let retry: @MainActor () async -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Its own page's message or spinner has the middle, as on every page; under a heading on Discover it doesn't.
    private var frame: Axis.Set { preview ? .horizontal : [.horizontal, .vertical] }

    var body: some View {
        VStack(alignment: .leading) {
            if preview { DiscoverHeading(title: type.discoverGenreTitle, seeAll: seeAll) }
            switch state {
            case .loaded(let genres) where !genres.isEmpty:
                DiscoverGenreTiles(genres: genres, type: type, preview: preview, open: open)
                    .transition(.opacity.animation(reduceMotion ? nil : TouchMotion.easeOut(0.2)))
            case .loaded:
                ContentUnavailableView("No Genres", systemImage: "square.grid.2x2").browseMargins().containerRelativeFrame(frame)
            case .failed(let failure):
                SeerrUnavailableView(reach: .down, failure: failure, retry: retry).containerRelativeFrame(frame)
            case .loading, nil:
                ProgressView().accessibilityLabel("Loading Genres").frame(minHeight: 120).containerRelativeFrame(frame)
            }
        }
    }
}

struct DiscoverCompanyShelf: View {
    let type: SeerrMediaType
    let open: (DiscoverShelf) -> Void

    var body: some View {
        let companies = type == .movie ? DiscoverDirectories.studios : DiscoverDirectories.networks
        VStack(alignment: .leading) {
            DiscoverHeading(title: type == .movie ? "Studios" : "Networks")
            ScrollView(.horizontal) {
                LazyHStack {
                    ForEach(companies) { company in
                        Button { open(DiscoverShelf(company.name, .catalog(type, .company(company.id)))) } label: {
                            DiscoverCompanyTile(company: company)
                        }
                        .buttonStyle(TilePress())
                        .accessibilityLabel(company.name)
                        .accessibilityHint("Shows titles from \(company.name)")
                    }
                }
                .browseMargins().scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned).scrollClipDisabled().scrollIndicators(.hidden)
        }
    }
}

/// A studio or network by its logo alone, which already says the name (owner, 2026-12-21). In words until the logo is
/// here, and for good when it can't be loaded.
private struct DiscoverCompanyTile: View {
    let company: SeerrDiscoverCategory
    @ScaledMetric(relativeTo: .body) private var width = Artwork.shelfPoster
    @ScaledMetric(relativeTo: .body) private var height = 82.0

    var body: some View {
        HomePicture(request: company.logoURL.map { URLRequest(url: $0) }, fallbackColor: .clear,
            fallbackTitle: company.name, contentMode: .fit)
            .frame(width: width * 0.72, height: height * 0.5)
            .frame(width: width, height: height)
            .background(.fill.tertiary, in: .rect(cornerRadius: Artwork.cornerRadius))
            .contentShape(.rect(cornerRadius: Artwork.cornerRadius))
            .hoverEffect(.lift)
    }
}

extension SeerrMediaType {
    var discoverGenreTitle: String { self == .movie ? "Movie Genres" : "TV Genres" }
}
#endif
