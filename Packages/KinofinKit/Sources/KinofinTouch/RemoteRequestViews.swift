#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

/// A title not in the library, from Seerr: opened from Discover, Search's Not in Your Library, and Requests.
struct RemoteRequestPage: View {
    let title: SeerrTitle
    @Environment(SeerrModel.self) private var seerr

    var body: some View {
        RemoteRequestPageContent(page: seerr.page(title), initialTitle: title).id(seerr.accountID)
    }
}

private struct RemoteRequestPageContent: View {
    let page: RequestPageModel
    let initialTitle: SeerrTitle
    @Environment(TraktModel.self) private var trakt: TraktModel?
    @Environment(\.inFront) private var inFront
    @State private var arrived: SeerrTitle?

    var body: some View {
        RequestPageView(values: RequestPagePresentation(title: page.title, choices: page.choices, options: page.options, canRequest: page.canRequest,
                trakt: trakt?.scores(TraktRules.title(page.title)), mine: trakt?.rating(TraktRules.title(page.title))),
            defaultQuality: page.defaultQuality, requesting: page.requesting, canCancel: page.canCancel,
            seerrURL: page.seerrURL, refusal: page.refusal,
            dismissRefusal: { page.refusal = nil },
            request: { quality, target, seasons in
                await page.request(quality, to: target, seasons: seasons)
            },
            cancel: { await page.cancel() },
            load: { if !page.loaded || page.failed { await page.load() } }, options: page.options, profilesSettled: page.profilesSettled, loaded: page.loaded,
            failed: page.failed, failureMessage: page.loadFailure?.message,
            retry: { await page.load() }, retryOptions: { await page.retryOptions() },
            openInLibrary: { arrived = page.title }, initialTitle: initialTitle,
            related: AnyView(RemoteRequestRecommendations(title: initialTitle)))
        .modifier(LibraryDestinationToolbar())
        .navigationDestination(item: $arrived) { LibraryDestinationView(destination: .request($0)) }
        .task { await page.load() }
        .task(id: inFront) { if inFront { await page.follow() } }
    }
}

/// A show's seasons, asked from a one-tap Request (Search's poster, a Discover poster).
struct RemoteSeasonsSheet: View {
    let page: RequestPageModel
    let sent: @MainActor () -> Void

    var body: some View {
        RequestSeasonsSheet(title: page.title,
            choices: RequestPagePresentation(title: page.title, choices: page.choices, options: page.options, canRequest: page.canRequest).choices,
            quality: page.defaultQuality, refusal: page.refusal, dismissRefusal: { page.refusal = nil },
            load: { if !page.loaded || page.failed { await page.load() } }) { quality, target, seasons in
                let done = await page.request(quality, to: target, seasons: seasons)
                if done { sent() }
                return done
            }
    }
}

struct DiscoverRequestsToolbar<Destination: View>: ViewModifier {
    var available = true
    @ViewBuilder let destination: () -> Destination
    @State private var showing = false

    func body(content: Content) -> some View {
        content.toolbar {
            if available {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showing = true } label: { Label("Requests", systemImage: "tray.full") }
                        .accessibilityLabel("Requests")
                }
            }
        }
        .navigationDestination(isPresented: $showing, destination: destination)
    }
}

/// Explore › Discover, live: a poster opens its page, Integrations is a push away when Seerr can't be reached.
struct RemoteDiscover: View {
    @Environment(SeerrModel.self) private var seerr
    @State private var shelf: DiscoverShelf?
    @State private var genres: SeerrMediaType?
    @State private var integrations = false

    private var browse: DiscoverBrowseModel { seerr.discoverBrowse }

    var body: some View {
        RemoteDiscoverPosters { actions in
            DiscoverContent(reach: reach, failure: failure, shelves: shelves, openShelf: { shelf = $0 }, actions: actions,
                retry: { await load(refresh: true) }, openSettings: { integrations = true }, retryShelf: { row in
                    await browse.load(SeerrDiscoverQuery(row.feed), client: await seerr.client(), first: true, retry: true)
                }, categories: { AnyView(categories($0)) })
        }
        .modifier(DiscoverRequestsToolbar(available: seerr.hasSeerr == true) { RemoteRequestsView() })
        .navigationDestination(item: $shelf) { RemoteDiscoverResults(shelf: $0) }
        .navigationDestination(item: $genres) { RemoteDiscoverGenres(type: $0) }
        .navigationDestination(isPresented: $integrations) { RemoteSettingsView.page(.integrations) }
        .pageRefreshable { await load(refresh: true) }
        // Again once Settings, a sheet over this page, has connected another account: what was here went with the last.
        .task(id: seerr.accountID) { await load() }
    }

    private var reach: SeerrReach {
        guard let hasSeerr = seerr.hasSeerr else { return .loading }
        guard hasSeerr else { return .notSetUp }
        let pages = DiscoverShelf.standard.map { browse.page(SeerrDiscoverQuery($0.feed)) }
        if pages.contains(where: \.loaded) || browse.genres.values.contains(where: { if case .loaded = $0 { true } else { false } }) {
            return .ready
        }
        let genresFailed = browse.genres.values.count(where: { if case .failed = $0 { true } else { false } }) == 2
        return pages.allSatisfy(\.failed) && genresFailed ? .down : .loading
    }

    /// When nothing came, each has its own reason: a refusal is the one to say.
    private var failure: SeerrError? {
        DiscoverShelf.standard.lazy.compactMap { browse.page(SeerrDiscoverQuery($0.feed)).failure }.first(where: \.refusesSignIn)
    }

    private var shelves: [DiscoverContent.Section] {
        var seen: Set<String> = []
        return DiscoverShelf.standard.map { row in
            let page = browse.page(SeerrDiscoverQuery(row.feed))
            guard page.loaded else {
                return DiscoverContent.Section(shelf: row, posters: [], reach: page.failed ? .down : .loading, failure: page.failure)
            }
            let firstShelfPage = page.titles.prefix(page.firstPageCount)
            let titles = row.feed == .watchlist ? Array(firstShelfPage) : firstShelfPage.filter { seen.insert($0.id).inserted }
            let posters = titles.map { SeerrPoster(seerr.shown($0)) }
            return DiscoverContent.Section(shelf: row, posters: posters, reach: .ready,
                hasResults: !page.titles.isEmpty || page.nextPage != nil)
        }
    }

    private func categories(_ type: SeerrMediaType) -> some View {
        Group {
            genreSection(type)
            DiscoverCompanyShelf(type: type, open: { shelf = $0 })
        }
    }

    private func genreSection(_ type: SeerrMediaType) -> some View {
        DiscoverGenreSection(type: type, state: browse.genres[type], preview: true,
            seeAll: { genres = type }, open: { shelf = $0 },
            retry: { await browse.loadGenres(type, client: await seerr.client(), refresh: true) })
    }

    private func load(refresh: Bool = false) async {
        guard let client = await seerr.client() else { return }
        await browse.loadShelves(client: client, refresh: refresh)
    }
}

private struct RemoteDiscoverGenres: View {
    let type: SeerrMediaType
    @Environment(SeerrModel.self) private var seerr
    @State private var shelf: DiscoverShelf?

    var body: some View {
        ScrollView {
            DiscoverGenreSection(type: type, state: seerr.discoverBrowse.genres[type], open: { shelf = $0 }, retry: load)
                .padding(.vertical)
        }
        .navigationTitle(type.discoverGenreTitle).browseTitle()
        .navigationDestination(item: $shelf) { RemoteDiscoverResults(shelf: $0) }
        .pageRefreshable { await load() }
        .task(id: seerr.accountID) { await seerr.discoverBrowse.loadGenres(type, client: await seerr.client()) }
    }

    private func load() async {
        await seerr.discoverBrowse.loadGenres(type, client: await seerr.client(), refresh: true)
    }
}

private struct RemoteDiscoverResults: View {
    let shelf: DiscoverShelf
    @Environment(SeerrModel.self) private var seerr
    @State private var query: SeerrDiscoverQuery
    @State private var filter: DiscoverCatalogFilter?

    init(shelf: DiscoverShelf) {
        self.shelf = shelf
        _query = State(initialValue: SeerrDiscoverQuery(shelf.feed))
    }

    var body: some View {
        let selection = query
        let browse = seerr.discoverBrowse
        RemoteDiscoverPosters { actions in
            DiscoverResultsGrid(name: shelf.name, page: browse.page(selection), query: $query, poster: { SeerrPoster(seerr.shown($0)) },
                actions: actions, loadMore: { await browse.load(selection, client: await seerr.client()) },
                retry: { await browse.load(selection, client: await seerr.client(), retry: true) }, openFilter: { filter = $0 })
        }
        .browseSubtitle(subtitle)
        .sheet(item: $filter) { DiscoverFilterScreen(filter: $0, query: $query, client: seerr.client) }
        .task(id: [selection, seerr.accountID] as [AnyHashable]) { await browse.load(selection, client: await seerr.client(), first: true) }
        .pageRefreshable { await browse.load(selection, client: await seerr.client(), refresh: true) }
    }

    private var subtitle: String {
        let language = query.originalLanguage.map { code in
            code == "all" ? "Any Language" : Locale.current.localizedString(forLanguageCode: code) ?? code
        }
        return [language, query.provider?.name].compactMap(\.self).joined(separator: ", ")
    }
}

private struct RemoteRequestRecommendations: View {
    let title: SeerrTitle
    @Environment(SeerrModel.self) private var seerr
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shelf: DiscoverShelf?
    /// Why it failed, while it is asked again by hand: the message stays, its button spinning, until Seerr answers.
    @State private var retrying: SeerrError?

    var body: some View {
        let row = DiscoverShelf("More Like This", .recommendations(title.mediaType, title.tmdbID))
        let query = SeerrDiscoverQuery(row.feed)
        let browse = seerr.discoverBrowse
        let page = browse.page(query)
        let posters = page.titles.prefix(page.firstPageCount).map { SeerrPoster(seerr.shown($0)) }
        RemoteDiscoverPosters { actions in
            if !posters.isEmpty {
                SeerrShelf(title: row.name, posters: posters, seeAll: { shelf = row }) { poster in
                    actions.tile(poster, zoom: "discover/related/\(title.id)/\(poster.id)")
                }
                .transition(.opacity.animation(reduceMotion ? nil : TouchMotion.easeOut(0.2)))
            } else if page.failed || retrying != nil {
                VStack(alignment: .leading) {
                    DiscoverHeading(title: row.name)
                    SeerrUnavailableView(reach: .down, failure: page.failure ?? retrying, retry: {
                        retrying = page.failure
                        await browse.load(query, client: await seerr.client(), first: true, retry: true)
                        retrying = nil
                    })
                }
            } else {
                // Nothing to see while it's asked for, as on a title's page; the task below needs a view to run on.
                Color.clear.frame(height: 0)
            }
        }
        .navigationDestination(item: $shelf) { RemoteDiscoverResults(shelf: $0) }
        .task { await browse.load(query, client: await seerr.client(), first: true, retry: true) }
    }
}

private struct RemoteDiscoverPosters<Content: View>: View {
    @ViewBuilder let content: (DiscoverPosterActions) -> Content
    @Environment(SeerrModel.self) private var seerr
    @State private var sending: Set<String> = []
    @State private var sent = 0
    @State private var refusal: RequestRefusal?
    @State private var opened: ZoomPush<SeerrTitle>?

    var body: some View {
        content(DiscoverPosterActions(open: { opened = .init(page: $0, zoom: $1) }, request: request,
            selection: { title in RequestMenuSelection(title: title, options: seerr.requestOptions?[title.mediaType],
                settled: seerr.profilesSettled, lastQuality: seerr.lastQuality, retry: { await seerr.retryRequestOptions() }) }, sending: sending,
            seasonsPicker: { title in AnyView(RemoteSeasonsSheet(page: seerr.page(title)) { sent += 1 }) }))
            .navigationDestination(item: $opened) { LibraryDestinationView(destination: .request($0.page), zoom: $0.zoom) }
            .touchHaptic(.success, trigger: sent)
            .touchHaptic(.error, trigger: refusal) { _, new in new != nil }
            .refusalAlert($refusal)
            .task { await seerr.loadRequestOptions() }
    }

    private func request(_ title: SeerrTitle, _ quality: RequestQuality, _ target: RequestTarget?) {
        let page = seerr.page(title)
        sending.insert(title.id)
        Task {
            let done = await page.request(quality, to: target)
            sending.remove(title.id)
            if done {
                sent += 1
            } else {
                refusal = page.refusal
                page.refusal = nil
            }
        }
    }
}

/// Library › Requests, live.
struct RemoteRequestsView: View {
    @Environment(SeerrModel.self) private var seerr
    @State private var integrations = false
    @State private var refusal: RequestRefusal?

    var body: some View {
        RequestsScreen(reach: seerr.requestsReach, titles: seerr.shownRequests,
            destination: { AnyView(LibraryDestinationView(destination: .request($0), zoom: $1)) }, retry: { await seerr.loadRequests() }, openSettings: { integrations = true },
            canCancel: seerr.canCancel, cancel: { title in
                let page = seerr.page(title)
                // A page last seen before the request was made (or never opened) doesn't know it yet.
                if !page.canCancel { await page.load() }
                if await page.cancel() {
                    await seerr.loadRequests()
                } else {
                    refusal = page.refusal ?? RequestRefusal(title: "Couldn’t Cancel",
                        message: page.loadFailure?.message ?? "Seerr has no open request of yours for this title. Refresh Requests to see what’s current.")
                    page.refusal = nil
                }
            }, missing: seerr.requestsMissing, refused: seerr.requestsRefused)
            .modifier(LibraryDestinationToolbar())
            .navigationDestination(isPresented: $integrations) { RemoteSettingsView.page(.integrations) }
            .touchHaptic(.error, trigger: refusal) { _, new in new != nil }
            .refusalAlert($refusal)
            .pageRefreshable { await seerr.loadRequests() }
            .task(id: seerr.accountID) { await seerr.loadRequests() }
    }
}
extension View {
    /// Seerr's refusal of a request as the system's alert; closing it clears the refusal.
    func refusalAlert(_ refusal: Binding<RequestRefusal?>) -> some View {
        alert(refusal.wrappedValue?.title ?? "", isPresented: Binding(presence: refusal)) {
            Button("OK", role: .cancel) {}
        } message: { Text(refusal.wrappedValue?.message ?? "") }
    }
}
#endif
