#if os(iOS)
#if DEBUG
import Foundation
import KinofinKit
import KinofinModels
import SwiftUI
import UIKit

struct TitlePageGallery: View {
    /// `play-menu`: Play's menu drawn open (a gallery can't hold a system menu open), with Living Room.
    /// `movie-tracks`: the line under Play for a film on two servers, with a dub, a commentary and subtitles; `-menu`: its
    /// menu, open; `-one`: one of each, so nothing to choose; `-long`: the longest names; `-download`: a 720p download's
    /// own tracks; `-waiting`: the servers haven't said yet. `show-tracks`: a show whose next episode is on two servers;
    /// `-picked`: Bristol's chosen; `-menu`: that choice's menu, open. `show-more-menu`: More's, with the season's mark.
    /// `movie-loading`, `show-loading`: the page as it opens from Home's snapshot, the full title arriving 1.5 s later.
    /// `movie-kept`, `show-kept`: a page opened before, with no server in reach now.
    /// `movie-scrolled`: scrolled past the backdrop, the bar's edge back over the sections.
    /// `movie-critics`: the tomato at 92% and the star; `movie-rotten`: the splat at 41% and the star;
    /// `movie-trakt`: the tomato at 85%, the star and the person's own 4/5; Trakt's 77% in Information.
    static let names: Set<String> = ["movie", "movie-offline", "movie-more-like-this", "movie-critics", "movie-rotten", "movie-trakt", "show-partial", "movie-watched", "movie-watch-failed", "show-watched", "movie-sources", "movie-target", "movie-server-down", "show", "show-season-2", "title-rate", "download-morph", "play-menu",
        "movie-loading", "show-loading", "movie-kept", "show-kept", "movie-scrolled", "movie-info", "movie-logo-failed", "movie-overview-open", "show-seasons-menu", "movie-download-menu", "movie-download-paused", "movie-download-no-room", "movie-download-stop", "show-single-season",
        "movie-tracks", "movie-tracks-menu", "movie-tracks-one", "movie-tracks-long", "movie-tracks-download", "movie-tracks-waiting", "show-tracks", "show-tracks-picked", "show-tracks-menu", "show-more-menu",
        "movie-continue-menu", "movie-download-hold", "movie-download-full", "movie-download-full-limit", "movie-download-full-menu", "movie-downloaded-menu", "movie-download-from", "show-download-menu", "show-download-keeping", "show-download-season-done", "show-download-seasons", "show-download-seasons-servers", "episode-menu"]
    let name: String
    @State private var open = true
    var body: some View {
        TouchShell(hasMiniPlayer: name == "movie-target", homePage: AnyView(launcher)) {
                MiniPlayerView(presentation: TitlePageSamples.playback, open: {}, playPause: {})
            }
    }
    private var launcher: some View {
        Color.black.ignoresSafeArea()
            .navigationDestination(isPresented: $open) {
                if name.hasSuffix("-loading") || name.hasSuffix("-kept") {
                    TitleLoadingPage(show: name.hasPrefix("show"), kept: name.hasSuffix("-kept"))
                }
                else if name == "movie-watch-failed" { WatchedFailureGallery() }
                else if name == "movie-continue-menu" { ItemMenuGallery(item: TitlePageSamples.movie(resume: true), place: .page) }
                else { TitleGalleryPage(name: name) }
            }
    }
}

private struct WatchedFailureGallery: View {
    @State private var home = HomeModel(cache: HomeCache(file: FileManager.default.temporaryDirectory
        .appending(path: "watch-gallery-\(UUID())/home.json")))

    var body: some View {
        TitleGalleryPage(name: "movie")
            .watchedFailureAlert(home)
            // The sample servers, so the alert names them as the app does.
            .task {
                await home.replaceServers(TitlePageSamples.servers)
                await home.markWatched(TitlePageSamples.movie(resume: false), true)
            }
    }
}

/// The live page's path (`RemoteTitleContent`): a `TitlePageModel` made from what Home knows, its presentation drawn
/// at once, then `load` fetching the full title through a client whose server answers after 1.5 s. `kept`: no server does,
/// and the title is there as its page last had it (`PageStore`).
private struct TitleLoadingPage: View {
    let show: Bool
    let kept: Bool
    @State private var model: TitlePageModel
    private let servers: [SignedInServer]
    private let full: MergedItem
    private let pages: PageStore
    init(show: Bool, kept: Bool) {
        self.show = show; self.kept = kept
        let folder = FileManager.default.temporaryDirectory.appending(path: "page-gallery-\(UUID())")
        let pages = PageStore(directory: folder)
        self.pages = pages
        let sample = show ? TitlePageSamples.show : TitlePageSamples.movie(resume: false)
        let listed = MergedItem(id: sample.id, copies: sample.copies.map { copy in
            var item = copy.item
            item.people = nil; item.mediaSources = nil; item.studios = nil
            item.backdropImageTags = ["home-backdrop"]
            item.imageTags = ["Primary": "home-poster"]
            if show { item.officialRating = nil }
            return ItemCopy(serverID: copy.serverID, item: item)
        })
        let full = MergedItem(id: sample.id, copies: sample.copies.map { copy in
            var item = copy.item
            item.backdropImageTags = ["home-backdrop"]
            item.imageTags = ["Primary": "home-poster", "Logo": "detail-logo"]
            item.criticRating = 92
            item.overview = (item.overview ?? "") + " When a storm cuts off the harbour, the family discovers that the crew has kept a secret for years."
            item.people = (item.people ?? []) + ["Ines Varga", "Tomas Hale", "Ruth Okafor", "Kai Lund", "Mira Sol"].enumerated().map { index, name in
                Person(id: "actor\(index)", name: name, role: ["Ada", "Wren", "Mae", "Ollie", "June"][index], type: "Actor")
            }
            return ItemCopy(serverID: copy.serverID, item: item)
        })
        self.full = full
        let servers = TitlePageSamples.servers(transport: SlowServer(full: full, show: show))
        self.servers = servers
        let snapshot = HomeSnapshot(hero: [listed], continueWatching: [], nextUp: [],
            recentMovies: show ? [] : [listed], recentShows: show ? [listed] : [], savedAt: .now)
        let home = HomePresentation(snapshot: snapshot, watchlist: [], servers: servers, allServersDown: false, targets: [])
        // Spotlight and the recent shelf pass these same untrimmed snapshot items to the destination.
        let item = show ? home.shelves.first { $0.kind == .shows }?.tiles?.first?.item : home.hero?.first?.item
        _model = State(initialValue: TitlePageModel(item ?? listed, home: snapshot, saved: kept
            ? SavedTitles(store: DownloadStore(root: folder), downloads: { [] }, pages: pages, person: { _ in "alex" }) : nil))
    }
    var body: some View {
        let down = kept ? Set(servers.map(\.id)) : []
        let values = model.presentation(servers: servers, destination: nil, down: down, display: .current(),
            idiom: DeviceIdiom.current, hideSpoilers: true)
        let server = DownloadSeasonChoice(id: "bristol", name: "Bristol", disabled: kept)
        TitlePageView(values: values, targets: [],
            action: { if case .season(let season) = $0 { model.season = season } }, playOn: { _ in }, retry: {}, tracksLoading: !values.loaded,
            download: show ? nil : { AnyView(TitleDownloadButton(symbolSize: $0, storage: nil, loading: false, start: { _ in })) },
            seasonDownloads: show ? TitleSeasonDownloadMenu(season: values.season, seasonServers: values.loaded ? [server] : [],
                    keepServers: [server], nextCount: 3, keeping: { _ in false }, download: { _ in },
                    keep: { _, _ in }) : nil,
            menuGroups: TouchItemMenu.groups(for: values.merged, place: .page, facts: .init(
                hasTrailer: model.extras.contains { $0.representative.type == .trailer },
                showsFavoriteButton: true, showsDownloadButton: true, mark: values.seasonMark, away: kept)))
            .environment(\.images, GalleryImages(backdrops: true, posters: true, logos: true).source)
            .task {
                for copy in kept ? full.copies : [] {
                    await pages.keep(copy.item, server: copy.serverID, user: "alex")
                    if show { await pages.keep(TitlePageSamples.episodes.map(\.representative), of: copy.item.id, server: copy.serverID, user: "alex") }
                }
                await model.load(servers: servers, down: down)
            }
    }
}

/// A server that answers the title page's requests from the samples, 1.5 s late.
private struct SlowServer: HTTPTransport {
    private let answers: [String: Data]
    private let details: [String: Data]
    @MainActor init(full: MergedItem, show: Bool) {
        func data(_ value: some Encodable) -> Data { (try? JSONEncoder().encode(value)) ?? Data("[]".utf8) }
        details = Dictionary(uniqueKeysWithValues: full.copies.map { ($0.serverID, data($0.item)) })
        let episodes = show ? TitlePageSamples.episodes.map(\.representative) : []
        let extras = show ? [] : TitlePageSamples.extras.map(\.representative)
        answers = ["LocalTrailers": data(Array(extras.prefix(1))), "SpecialFeatures": data(Array(extras.dropFirst())),
            "Episodes": data(Page(items: episodes)), "/Items": data(Page(items: []))]
    }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let key = answers.keys.sorted { $0.count > $1.count }.first { url.path.hasSuffix($0) }
        // The list lookups are immediate so the details, extras and episodes land together 1.5 s after opening.
        if url.path.contains("/Items/") || url.path.hasSuffix("/Episodes") {
            try await Task.sleep(for: .seconds(1.5))
        }
        let body = key.flatMap { answers[$0] } ?? details[url.host?.components(separatedBy: ".").first ?? ""] ?? Data()
        return (body, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
    private struct Page: Encodable {
        let items: [BaseItem]
        enum CodingKeys: String, CodingKey { case items = "Items", count = "TotalRecordCount" }
        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(items, forKey: .items); try container.encode(items.count, forKey: .count)
        }
    }
}

struct TitleGalleryPage: View {
    let name: String
    let initial: MergedItem?
    @State private var season: Int
    @State private var favorite = false
    @State private var watched = false
    @State private var selected: PlayableCopy?
    @State private var picks: TrackPicks?
    @State private var rating: Int? = 6
    @State private var demoDownload: TitleDownloadGlyph.Phase = .idle
    @State private var storageWarning: DownloadStorageWarning?
    @State private var keeping = false
    @State private var downloadQuality = DownloadRules.Copy.original
    /// The device Play goes to, chosen from Play's menu; "movie-target" starts on Living Room.
    @State private var chosen: RemoteModel.Destination
    init(name: String, destination: String? = nil) {
        self.name = name; initial = nil; _season = State(initialValue: name == "show-season-2" ? 2 : name == "show-single-season" ? 1 : 4)
        _favorite = State(initialValue: name.hasPrefix("show"))
        _keeping = State(initialValue: name == "show-download-keeping")
        _watched = State(initialValue: name.hasSuffix("-watched"))
        _chosen = State(initialValue: destination != nil || name == "movie-target" ? .target(deviceID: "tv") : .phone)
        let picked = TitlePageSamples.picked(name)
        _selected = State(initialValue: picked)
        if name == "movie-tracks-long", let picked { _picks = State(initialValue: TrackPicks(copy: picked, audio: 2, subtitle: 5)) }
    }
    init(item: MergedItem) {
        name = item.representative.type == .series ? "show" : "movie"; initial = item; _season = State(initialValue: 4)
        _favorite = State(initialValue: item.isFavorite)
        _watched = State(initialValue: item.isPlayed)
        _chosen = State(initialValue: .phone)
    }
    private var merged: MergedItem {
        let item = initial ?? (name.hasPrefix("movie-tracks") ? TitlePageSamples.tracks(name) : name == "episode-menu" ? TitlePageSamples.episodes.first { $0.representative.parentIndexNumber == 4 }! : name.hasPrefix("show") ? TitlePageSamples.show : TitlePageSamples.movie(resume: ["movie-target", "title-rate", "play-menu"].contains(name), onlyDown: ["movie-server-down", "movie-offline"].contains(name)))
        if name == "movie-critics" || name == "movie-rotten" {
            return MergedItem(id: item.id, copies: item.copies.map { copy in
                var title = copy.item
                title.criticRating = name == "movie-rotten" ? 41 : 92
                return ItemCopy(serverID: copy.serverID, item: title)
            })
        }
        let shown = name == "movie-overview-open" ? MergedItem(id: item.id, copies: item.copies.map { copy in
            var title = copy.item
            title.overview = "A lighthouse keeper’s daughter crosses a winter sea to find the ship that left without her. When a storm cuts off the harbour, she discovers the crew has kept a secret for years. To bring them home, she must convince the island to light the beacon again."
            return ItemCopy(serverID: copy.serverID, item: title)
        }) : item
        return shown.updatingUserData { $0.isFavorite = favorite; $0.played = watched }
    }
    private var values: PagePresentation {
        let title = merged
        let copies = PageRules.copies(title.copies.map { ($0.serverID, $0.item) }, names: ["bristol": "Bristol", "edinburgh": "Edinburgh"])
        return PagePresentation(merged: title, copies: copies, episodes: title.representative.type == .series ? TitlePageSamples.episodes(onTwoServers: name.hasPrefix("show-tracks")).map { episode in
                guard name == "show-watched" else { return episode }
                return episode.updatingUserData { $0.played = watched; $0.playbackPositionTicks = 0 }
            }.filter {
                name != "show-single-season" || $0.representative.parentIndexNumber == 1
            } : [],
            extras: title.representative.type == .series ? [] : TitlePageSamples.extras, season: season,
            playlists: [PagePlaylistRow(serverID: "bristol", playlistID: "friday", itemID: title.representative.id, title: "Friday Films")],
            destination: chosen == .phone ? nil : TitlePageSamples.target.name, selected: selected, servers: TitlePageSamples.servers,
            down: ["movie-server-down", "movie-offline"].contains(name) ? ["edinburgh"] : [], hideSpoilers: name != "show-season-2",
            trakt: name == "movie-trakt" ? TraktScores(trakt: TraktScore(rating: 7.7158, votes: 16_964), critics: 85) : nil, mine: name == "movie-trakt" ? 8 : nil,
            online: name != "movie-offline")
    }
    /// The line under Play, worked out from the samples as the live page does, so a choice shows in it.
    private var playingCopies: [PlayableCopy] {
        PageRules.copies((values.resumeItem?.copies ?? []).map { ($0.serverID, $0.item) }, names: TitlePageSamples.servers.names)
    }
    private var playingCopy: PlayableCopy? { selected ?? picks?.copy ?? playingCopies.first }
    private var tracks: PageTracks? {
        PageTracks(playingCopy, among: PageSourceRow.rows(playingCopies, selected: selected, destination: DeviceIdiom.current.thisDevice,
            down: [], loaded: true, speeds: [:]), picks: picks,
            prefs: TrackPrefs(audioLanguage: "eng", subtitleLanguage: nil, subtitlesOn: false, showSDH: false), audioDescription: false,
            elsewhere: chosen != .phone)
    }
    private func pick(audio: Int? = nil, subtitle: Int? = nil) {
        picks = playingCopy.map { TrackPicks(copy: $0, audio: audio ?? picks?.audio, subtitle: subtitle ?? picks?.subtitle) }
    }
    private var activeDownload: (status: String, progress: Double, stopped: Bool, outOfSpace: Bool)? {
        if case .progress(let fraction, let paused) = demoDownload {
            return (fraction.formatted(.percent.precision(.fractionLength(0))), fraction, paused, false)
        }
        return switch name {
        case "movie-download-menu", "movie-download-stop": ("6.3 GB, 4 min left", 0.42, false, false)
        case "movie-download-paused": ("Paused, 42%", 0.42, true, false)
        case "movie-download-no-room": (DownloadRules.notEnoughStorage.text, 0.42, false, true)
        default: nil
        }
    }

    var body: some View {
        let devices = DeviceSheetPresentation.rows(targets: RememberedTargets.join([], live: [TitlePageSamples.target]),
            destination: chosen, idiom: .phone)
        let showsDownloadMenu = name == "movie-download-menu" || name == "movie-download-paused"
        TitlePageView(values: values, targets: [TitlePageSamples.target], action: { (action: TitlePageAction) -> Void in
            switch action {
            case .season(let number): season = number
            case .favorite: favorite.toggle()
            case .source(let id):
                selected = playingCopies.first { $0.id == id }
                picks = playingCopy.flatMap { picks?.moved(to: $0) }
            case .audio(let index): pick(audio: index)
            case .subtitle(let index): pick(subtitle: index)
            case .menu(.addFavorite): favorite = true
            case .menu(.removeFavorite): favorite = false
            case .menu(.markWatched): watched = true
            case .menu(.markUnwatched): watched = false
            default: break
            }
        }, playOn: { _ in }, retry: {},
            devices: devices,
            chooseDevice: { chosen = $0 },
            tracks: name == "movie-tracks-waiting" ? nil : tracks, tracksLoading: name == "movie-tracks-waiting",
            download: { size in
                if name == "movie-downloaded-menu" || name == "movie-tracks-download" || demoDownload == .downloaded {
                    AnyView(Button {} label: { TitleDownloadLabel(size: size) }
                        .accessibilityLabel("Downloaded"))
                } else { AnyView(downloadButton(size)) }
            }, seasonDownloads: values.isShow ? seasonMenu : nil, keepingEpisodes: keeping,
            downloaded: name == "movie-downloaded-menu" || name == "movie-tracks-download" || demoDownload == .downloaded,
            downloadLoading: demoDownload == .waiting, activeDownload: activeDownload,
            trakt: name == "title-rate" ? PageTraktRating(rating: rating) : nil, rate: { rating = $0 },
            menuGroups: TouchItemMenu.groups(for: values.merged.updatingUserData { $0.played = values.watched }, place: .page, facts: TouchItemMenu.Facts(watchlisted: name == "title-rate" ? false : nil,
                download: name == "episode-menu" ? .available : nil, hasTrailer: name.hasPrefix("movie"),
                showsFavoriteButton: true, showsDownloadButton: true, mark: values.seasonMark)),
            markUpTo: { PageRules.mark(upTo: $0, in: TitlePageSamples.episodes) },
            personPage: { AnyView(PersonGalleryPage(person: $0)) },
            // Never the title itself, as the real list leaves it out.
            related: name == "movie-more-like-this" ? LibrarySamples.movies.filter { $0.representative.name != values.item.name }.prefix(8).map {
                LibraryPoster($0, servers: TitlePageSamples.servers, down: [])
            } : [], relatedPage: { AnyView(TitleGalleryPage(item: $0)) },
            requestMoreSeasons: name == "show-partial" ? {
                AnyView(RequestSeasonsSheet(title: RequestSamples.partialShow,
                    quality: .hd, refusal: nil, dismissRefusal: {}) { _, _, _ in true })
            } : nil,
            playOverlay: name == "play-menu" ? AnyView(devicesGallery(devices)) : nil,
            downloadOverlay: (downloadMenuPreview ?? (showsDownloadMenu ? activeDownload.map { active in
                AnyView(VStack(alignment: .leading, spacing: 12) {
                    Label(TouchItemMenu.title(active.stopped ? .resumeDownload : .pauseDownload), systemImage: active.stopped ? "arrow.down.circle" : "pause.circle")
                    Label("Stop Download", systemImage: "xmark").foregroundStyle(.red)
                })
            } : nil)).map { AnyView($0.padding(16).background(.regularMaterial, in: .rect(cornerRadius: 24)).padding(.trailing, 16)) },
            seasonOverlay: name == "show-seasons-menu" ? AnyView(seasonMenuOverlay) : nil,
            initialScrollY: ["movie-scrolled", "movie-more-like-this"].contains(name) ? { 560 + $0 } : nil,
            overviewExpanded: name == "movie-overview-open", episodeAnchor: name == "show" && values.season == 4 ? "s4e5" : nil,
            stopQuestion: name == "movie-download-stop" ? DestructiveQuestion(.stop(values.item.name, episodes: 0)) {} : nil,
            choosingSeasons: name.hasPrefix("show-download-seasons"), showingInfo: name == "movie-info", showingRating: name == "title-rate")
        .environment(\.images, GalleryImages(backdrops: true, posters: true, logoWords: name == "movie-logo-failed").source)
        .downloadStorageAlert($storageWarning)
        .task { if name == "movie-download-full" || name == "movie-download-full-limit" { startDownload(nil) } }
        .task {
            // The system's own menu, opened as a tap opens it: More's, which ends its row, or that of the line under Play,
            // the first at the leading edge.
            guard name == "show-more-menu" || name == "movie-sources" || name.hasSuffix("tracks-menu") else { return }
            try? await Task.sleep(for: .seconds(1))
            func controls(_ view: UIView) -> [UIControl] { [view as? UIControl].compactMap(\.self) + view.subviews.flatMap(controls) }
            func place(_ view: UIView) -> CGRect { view.convert(view.bounds, to: nil) }
            let menus = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).flatMap(controls)
                .filter(\.showsMenuAsPrimaryAction)
            let edge = menus.map { place($0).minX }.min() ?? 0
            let menu = name == "show-more-menu" ? menus.max { place($0).maxX < place($1).maxX }
                : menus.filter { place($0).minX < edge + 20 }.min { place($0).minY < place($1).minY }
            menu?.performPrimaryAction()
        }
        .task { if name == "download-morph" { try? await loopDownload() } }
    }

    /// Play's menu drawn open.
    private func devicesGallery(_ devices: [DeviceSheetRow]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Play On").font(.footnote).foregroundStyle(.secondary).padding(.vertical, 8)
            ForEach(devices) { row in
                HStack(spacing: 8) {
                    Image(systemName: "checkmark").opacity(row.isSelected ? 1 : 0).frame(width: 14)
                    CaptionFactsView(facts: row.nameCaption)
                    Spacer(minLength: 12)
                    Image(systemName: row.glyph).foregroundStyle(.secondary)
                }
                .frame(minHeight: 44)
            }
        }
        .padding(16).background(.regularMaterial, in: .rect(cornerRadius: 24))
        .frame(maxWidth: 262, alignment: .leading)
    }

    private var seasonMenuOverlay: some View {
        VStack(alignment: .leading) {
            ForEach(values.seasons, id: \.self) { season in
                Label(EpisodesPresentation.seasonLabel(season), systemImage: "checkmark")
                    .labelStyle(SeasonGalleryLabel(checked: season == values.season))
                    .frame(minHeight: 32)
            }
        }
        .padding(16).background(.regularMaterial, in: .rect(cornerRadius: 24)).padding(.leading, 16)
        // Upward from the season row, as a system menu near the screen's foot opens: the checked season stays clear of the tab bar.
        .alignmentGuide(.top) { $0[.bottom] }
    }

    private func loopDownload() async throws {
        while !Task.isCancelled {
            demoDownload = .idle
            try await Task.sleep(for: .seconds(2))
            demoDownload = .waiting
            try await Task.sleep(for: .milliseconds(1850))
            demoDownload = .progress(0, paused: false)
            for step in 1...16 {
                try await Task.sleep(for: .milliseconds(250))
                demoDownload = .progress(Double(step) / 16, paused: false)
            }
            demoDownload = .downloaded
            try await Task.sleep(for: .milliseconds(2300))
        }
    }

    private var storage: DownloadRules.Storage {
        let item = merged.representative
        let source = item.mediaSources?.first
        return DownloadRules.Storage(original: DownloadRules.bytes(item, source: source, copy: .original),
            smaller: DownloadRules.bytes(item, source: source, copy: .smaller),
            available: name.hasPrefix("movie-download-full") ? 4_000_000_000 : 112_000_000_000, limited: name.hasSuffix("-limit"))
    }

    private func downloadButton(_ size: CGFloat) -> TitleDownloadButton {
        TitleDownloadButton(symbolSize: size, storage: storage, loading: demoDownload == .waiting, start: startDownload,
            serverChoices: { name == "movie-download-from" ? downloadServers($0) : [] },
            startFrom: { _, copy in startDownload(copy) })
    }
    /// `movie-download-from`: the movie on Bristol and Edinburgh, so a tap asks which.
    private func downloadServers(_ quality: DownloadRules.Copy) -> [DownloadRules.ServerChoice] {
        DownloadRules.serverChoices(values.merged.copies, names: Dictionary(uniqueKeysWithValues: TitlePageSamples.servers.map { ($0.id, $0.name) }),
            excluding: [], copy: quality)
    }

    private func startDownload(_ copy: DownloadRules.Copy?) {
        let copy = copy ?? .original
        if !storage.fits(copy) {
            storageWarning = DownloadStorageWarning(storage: storage, copy: copy, smaller: {})
        }
    }

    /// `show-download-seasons`: Season 1 already downloaded, the rest with their episode counts, the page's chosen;
    /// `show-download-seasons-servers`: a second server that has the last two.
    static let seasonPicks = [
        DownloadRules.SeasonPick(number: 1, episodes: 8, downloaded: true), DownloadRules.SeasonPick(number: 2, episodes: 10, downloaded: false),
        DownloadRules.SeasonPick(number: 3, episodes: 10, downloaded: false), DownloadRules.SeasonPick(number: 4, episodes: 9, downloaded: false),
    ]

    private var seasonMenu: TitleSeasonDownloadMenu {
        let done = name == "show-download-season-done"
        let server = DownloadSeasonChoice(id: "bristol", name: "Bristol", disabled: done)
        var lists = [DownloadSeasonServer(id: "bristol", name: "Bristol", picks: Self.seasonPicks)]
        if name == "show-download-seasons-servers" { lists.append(.init(id: "leeds", name: "Leeds", picks: Self.seasonPicks.suffix(2))) }
        return TitleSeasonDownloadMenu(season: values.season, seasonServers: [server], keepServers: [server],
            nextCount: DownloadRules.nextCount(0), keeping: { _ in keeping }, download: { _ in },
            keep: { _, on in keeping = on }, seasonHeld: done, seasonLists: lists,
            downloadSeasons: { _, _, _ in nil })
    }

    private func galleryRow(_ title: String, checked: Bool) -> some View {
        Label { Text(title) } icon: { Image(systemName: "checkmark").opacity(checked ? 1 : 0) }
    }

    private var downloadMenuPreview: AnyView? {
        switch name {
        case "movie-download-hold", "movie-download-full-menu":
            AnyView(VStack(alignment: .leading, spacing: 12) {
                ForEach(DownloadRules.Copy.allCases, id: \.self) { copy in
                    VStack(alignment: .leading) {
                        Text(copy.rawValue)
                        if let subtitle = downloadButton(24).subtitle(copy) {
                            Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .opacity(storage.fits(copy) ? 1 : 0.5)
                }
            })
        case "movie-download-from":
            // Download From drawn open: each server, what its copy is and its size, the best first.
            AnyView(VStack(alignment: .leading, spacing: 12) {
                Text("Download From").font(.footnote).foregroundStyle(.secondary)
                ForEach(downloadServers(downloadQuality)) { server in
                    VStack(alignment: .leading) {
                        Text(server.name)
                        if !server.detail.isEmpty { Text(server.detail).font(.subheadline).foregroundStyle(.secondary) }
                    }
                }
                Divider()
                Text("Quality").font(.footnote).foregroundStyle(.secondary)
                ForEach(DownloadRules.Copy.allCases, id: \.self) { copy in
                    Button { downloadQuality = copy } label: {
                        Label { Text(copy.rawValue) } icon: {
                            Image(systemName: "checkmark").opacity(copy == downloadQuality ? 1 : 0)
                        }
                    }
                    .buttonStyle(.plain)
                }
            })
        case "movie-downloaded-menu":
            // The finished download's menu: its header says what it is, then Delete Download.
            AnyView(VStack(alignment: .leading, spacing: 12) {
                Text(DownloadRules.downloadedHeader(source: TitlePageSamples.movie(resume: false).representative.mediaSources?.first, bytes: 2_100_000_000))
                    .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                Label(TouchItemMenu.title(.removeDownload), systemImage: "trash").foregroundStyle(.red)
            })
        case "show-download-menu", "show-download-keeping", "show-download-season-done":
            // As the system draws a menu: a checkmark only on what's on, and room for one on every row.
            AnyView(VStack(alignment: .leading, spacing: 12) {
                // `show-download-season-done`: a show of one season, already here.
                let done = name == "show-download-season-done"
                galleryRow(done ? DownloadRules.seasonInDownloads(1) : "Download Seasons…", checked: done).opacity(done ? 0.5 : 1)
                galleryRow("Keep Next \(seasonMenu.nextCount) Episodes", checked: keeping)
            })
        case "episode-menu":
            AnyView(VStack(alignment: .leading, spacing: 12) {
                let groups = TouchItemMenu.groups(for: values.merged, place: .tile, facts: .init(download: .available, opensShow: true))
                ForEach(groups.flatMap(\.entries), id: \.self) { entry in
                    Label(TouchItemMenu.title(entry), systemImage: TouchItemMenu.symbol(entry))
                }
            })
        default: nil
        }
    }
}

@MainActor enum TitlePageSamples {
    static var servers: [SignedInServer] { servers(transport: TouchPictures.transport) }
    static func servers(transport: any HTTPTransport) -> [SignedInServer] {
        ["Bristol", "Edinburgh"].map { name in
            SignedInServer(id: name.lowercased(), name: name,
                client: JellyfinClient(baseURL: URL(string: "https://\(name.lowercased()).invalid")!,
                    identity: ClientIdentity(deviceID: "gallery", deviceName: "iPhone"), userID: "alex", transport: transport))
        }
    }
    static func movie(resume: Bool, onlyDown: Bool = false) -> MergedItem {
        let copies = (onlyDown ? ["edinburgh"] : ["edinburgh", "bristol"]).map { server in
            var item = BaseItem(id: "movie", name: "The Long Voyage", serverID: server, type: "Movie")
            item.productionYear = 2026; item.genres = ["Adventure"]; item.runTimeTicks = 173 * 600_000_000
            item.officialRating = "14A"; item.communityRating = 7.3
            item.overview = "A lighthouse keeper's daughter crosses a winter sea to find the ship that left without her."
            item.userData = UserData(playbackPositionTicks: resume ? 101 * 600_000_000 : 0)
            var video = MediaStream(type: "Video", index: 0); video.width = server == "edinburgh" ? 3840 : 1920
            video.height = server == "edinburgh" ? 2160 : 1080; video.videoRangeType = server == "edinburgh" ? "DOVI" : "SDR"
            item.mediaSources = [MediaSource(id: "source-\(server)", container: "mkv", mediaStreams: [video,
                MediaStream(type: "Audio", index: 1, language: "eng"), MediaStream(type: "Audio", index: 2, language: "fra"),
                MediaStream(type: "Subtitle", index: 3, language: "eng"), MediaStream(type: "Subtitle", index: 4, language: "fra"),
                MediaStream(type: "Subtitle", index: 5, language: "spa")], size: server == "edinburgh" ? 58_200_000_000 : 9_400_000_000)]
            item.people = [Person(id: "director", name: "Mara Ilves", type: "Director")]
            item.studios = [.init(name: "North Coast Pictures")]
            return ItemCopy(serverID: server, item: item)
        }
        return MergedItem(id: "movie", copies: copies)
    }
    static var show: MergedItem {
        var item = BaseItem(id: "show", name: "Harbour Lights", serverID: "bristol", type: "Series")
        item.productionYear = 2024; item.genres = ["Drama"]; item.officialRating = "14+"
        item.overview = "A lighthouse family keeps the harbour lit through four winters, and the town keeps its secrets."
        item.userData = UserData(isFavorite: true)
        return MergedItem(id: "show", copies: [ItemCopy(serverID: "bristol", item: item)])
    }
    private static func track(_ type: StreamKind, _ index: Int, _ language: String, _ title: String? = nil, channels: Int? = nil) -> MediaStream {
        var stream = MediaStream(type: type, index: index, language: language, channels: channels)
        stream.title = title
        return stream
    }
    private static func file(_ server: String, _ width: Int, range: String = "SDR", size: Int64, _ tracks: [MediaStream]) -> MediaSource {
        MediaSource(id: "file-\(server)", container: "mkv", mediaStreams: [MediaStream(type: .video, index: 0, videoRangeType: range,
            width: width, height: width * 9 / 16)] + tracks, size: size)
    }
    /// The film with other files, for the line under Play (`movie-tracks` and its kin).
    static func tracks(_ name: String) -> MergedItem {
        let edinburgh = file("edinburgh", 3840, range: "DOVI", size: 58_200_000_000, [track(.audio, 1, "eng", channels: 8),
            track(.audio, 2, "eng", "Director’s Commentary", channels: 2), track(.audio, 3, "fre", channels: 6),
            track(.subtitle, 4, "eng"), track(.subtitle, 5, "chi", "Chinese (Traditional)"), track(.subtitle, 6, "chi", "Chinese (Simplified)"),
            track(.subtitle, 7, "fre")])
        let bristol = file("bristol", 1920, size: 9_400_000_000, [track(.audio, 1, "eng", channels: 6), track(.audio, 2, "fre", channels: 6), track(.subtitle, 3, "eng")])
        let files = switch name {
        case "movie-tracks-one": ["bristol": file("bristol", 1920, size: 9_400_000_000, [track(.audio, 1, "eng", channels: 6)])]
        case "movie-tracks-download": ["bristol": file("bristol", 1280, size: 1_400_000_000, [track(.audio, 1, "eng", channels: 2), track(.subtitle, 3, "eng"), track(.subtitle, 4, "fre")])]
        default: ["edinburgh": edinburgh, "bristol": bristol]
        }
        return MergedItem(id: "movie", copies: movie(resume: false).copies.compactMap { copy in
            files[copy.serverID].map { file in
                var item = copy.item
                item.mediaSources = [file]
                return ItemCopy(serverID: copy.serverID, item: item)
            }
        })
    }
    /// The copy chosen as the screen opens.
    static func picked(_ name: String) -> PlayableCopy? {
        let (item, server): (MergedItem?, String) = switch name {
        case "movie-tracks-long": (tracks(name), "edinburgh")
        case "show-tracks-picked", "show-tracks-menu": (PageRules.next(in: episodes(onTwoServers: true)), "bristol")
        default: (nil, "")
        }
        return PageRules.copies((item?.copies ?? []).map { ($0.serverID, $0.item) }, names: servers.names).first { $0.serverID == server }
    }
    /// `onTwoServers`: the next one is on Edinburgh too, in 4K.
    static func episodes(onTwoServers: Bool) -> [MergedItem] {
        guard onTwoServers else { return episodes }
        return episodes.map { episode in
            guard episode.id == "s4e7", var item = episode.copies.first?.item else { return episode }
            item.mediaSources = [file("bristol", 1920, size: 2_300_000_000, [track(.audio, 1, "eng", channels: 6), track(.subtitle, 2, "eng")])]
            var better = item
            better.serverID = "edinburgh"
            better.mediaSources = [file("edinburgh", 3840, range: "HDR10", size: 8_100_000_000, [track(.audio, 1, "eng", channels: 6), track(.audio, 2, "fre", channels: 6),
                track(.subtitle, 3, "eng"), track(.subtitle, 4, "fre")])]
            return MergedItem(id: episode.id, copies: [ItemCopy(serverID: "edinburgh", item: better), ItemCopy(serverID: "bristol", item: item)])
        }
    }
    static var episodes: [MergedItem] {
        ([1, 2, 3, 4, 0]).flatMap { season in (1...(season == 0 ? 1 : 10)).map { number in
            var item = BaseItem(id: "s\(season)e\(number)", name: season == 4 && number == 7 ? "Don't Do Anything Rash" : number == 8 ? "Night Crossing" : "The Harbour at Night", serverID: "bristol", type: "Episode")
            item.parentIndexNumber = season; item.indexNumber = number; item.seriesName = "Harbour Lights"; item.seriesID = "show"
            item.runTimeTicks = 50 * 600_000_000
            // A file, so `episode-menu`'s page plays and shows no "Couldn’t load" line behind the menu.
            item.mediaSources = [MediaSource(id: "source-\(item.id)", container: "mkv", mediaStreams: [MediaStream(type: "Video", index: 0)])]
            item.userData = UserData(playbackPositionTicks: season == 4 && number == 7 ? 29 * 600_000_000 : 0,
                played: season < 4 || (season == 4 && number < 7))
            item.overview = "The lighthouse keeps its own hours as the winter storm closes in on the harbour."
            return MergedItem(id: item.id, copies: [ItemCopy(serverID: "bristol", item: item)])
        } }
    }
    static var extras: [MergedItem] {
        ["Trailer", "Behind the Scenes"].enumerated().map { index, name in
            var item = BaseItem(id: "extra\(index)", name: name, serverID: "bristol", type: index == 0 ? "Trailer" : "Video")
            item.runTimeTicks = (index == 0 ? 2 : 14) * 600_000_000
            return MergedItem(id: item.id, copies: [ItemCopy(serverID: "bristol", item: item)])
        }
    }
    static var target: RemoteTarget {
        RemoteTarget(name: "Living Room", deviceID: "tv", kind: .tv, sessions: [TargetSession(serverID: "bristol",
            session: RemoteSessionInfo(id: "session", userID: "alex", deviceID: "tv", deviceName: "Living Room",
                client: KinofinInfo.ClientName.tv.rawValue,
                supportedCommands: ["Play", "PlayState"], nowPlayingItem: RemoteNowPlayingItem(id: "s4e7", name: "Don't Do Anything Rash",
                    seriesName: "Harbour Lights", parentIndexNumber: 4, indexNumber: 7, runTimeTicks: 50 * 600_000_000),
                playState: RemotePlayState(positionTicks: 29 * 600_000_000, isPaused: false, canSeek: true)))])
    }
    static var playback: NowPlayingPresentation {
        NowPlayingPresentation(target: target, targets: RememberedTargets.join([], live: [target]), position: 29 * 600_000_000,
            paused: false, playing: true, volume: nil, controls: target.controls, step: 10, issue: nil)
    }
}

private struct SeasonGalleryLabel: LabelStyle {
    let checked: Bool
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.icon.opacity(checked ? 1 : 0)
            configuration.title
        }
    }
}

#endif
#endif
