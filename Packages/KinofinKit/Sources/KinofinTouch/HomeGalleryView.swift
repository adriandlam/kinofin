#if os(iOS)
#if DEBUG
import Foundation
import KinofinKit
import KinofinModels
import SwiftUI

struct HomeGalleryView: View {
    static let names: Set<String> = ["handoff", "home", "home-hero-pressed", "home-scrolled", "home-first-run", "home-servers-down", "home-signed-out", "home-empty",
        "home-spotlight", "home-spotlight-wrapped", "home-playing-on", "home-shelf", "home-pinned-row", "home-shelf-up-next", "home-shelf-watchlist", "home-continue-menu", "home-continue-removed", "home-continue-remove-error",
        "home-opens-title", "home-small-posters", "home-large-posters", "home-no-titles", "home-videos-row"]
    let name: String
    var startDevices = false
    @State private var showingResumeFailure = true

    var body: some View {
        if name == "home-continue-menu" {
            ItemMenuGallery(item: episode)
        } else {
            shell.alert("Couldn’t Remove from Continue Watching", isPresented: Binding(
                get: { name == "home-continue-remove-error" && showingResumeFailure },
                set: { showingResumeFailure = $0 })) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text("Bristol didn’t save the change.")
                }
        }
    }

    private var shell: some View {
        // The accessory only while something plays on another device (`home-scrolled`, `handoff`).
        TouchShell(hasMiniPlayer: ["home-scrolled", "handoff", "home-playing-on"].contains(name),
            person: FirstRunPerson(id: "alex", name: "Alex"),
            settingsPage: AnyView(SettingsGalleryView(name: "settings", embedded: true)),
            homePage: AnyView(page),
            deviceButton: AnyView(GalleryDeviceButton(playingOnTV: name == "home-playing-on", startDevices: startDevices))) {
                if name == "handoff" { HandoffCard(device: "Office Mac", glyph: DestinationPresentation.glyph(for: .mac), title: "The Long Voyage", open: {}, play: {}) }
                else { MiniPlayerView(presentation: playback, open: {}, playPause: {}) }
            }
            // Outside the shell's stack, so a pushed shelf page draws the sample posters too.
            .environment(\.images, GalleryImages(backdrops: true, posters: true).source)
    }

    /// Home alone, for other galleries' shells.
    static func page(name: String) -> some View { HomeGalleryView(name: name).page }

    private var page: some View {
        // Play goes to Living Room here, so the hero's Play shows where it went (`home-playing-on` keeps it up).
        let notice = name == "home-playing-on" ? PlayNotice(device: "Living Room", kind: .tv) : nil
        let shelf: HomeShelfKind? = ["home-shelf": .movies, "home-shelf-up-next": .upNext, "home-shelf-watchlist": .watchlist][name]
        let offset = ["home-spotlight": 0, "home-spotlight-wrapped": -1][name]
        let values = values
        let timer = offset.flatMap { offset -> SpotlightTimer? in
            guard let count = values.hero?.count, count > 1 else { return nil }
            var timer = SpotlightTimer(count: count, index: SpotlightTimer.index(at: offset, count: count),
                at: .now.advanced(by: .seconds(-3.4)))
            timer.hold(.hidden, true, at: .now)
            return timer
        }
        return PhoneHomeView(values: values, refresh: {}, play: { _, _ in },
            playsOn: { PlayNotice(device: ($0 ?? target).name, kind: ($0 ?? target).kind) },
            // Every server refused the session (`home-signed-out`), or none answers and nothing is downloaded
            // (`home-servers-down`), or one answers with nothing (`home-empty`): what RemoteHomeView draws in place
            // of the shelves.
            replacement: name == "home-signed-out" ? AnyView(ServersUnreachableView(serverNames: [], page: .signedOut(["Bristol", "Edinburgh"]), retry: {}))
                : name == "home-servers-down" ? AnyView(OfflineHomeView(model: DownloadGalleryLibrary(empty: true), serverNames: ["Bristol", "Edinburgh"]))
                : name == "home-empty" ? AnyView(HomeEmptyView(detail: EmptyStateWords.home(servers: 1), retry: {}))
                : nil,
            titlePage: { AnyView(TitleGalleryPage(item: $0)) }, scrollOnOpen: { proxy in
                if name == "home-scrolled" || name.hasPrefix("home-continue-") || name.hasSuffix("-posters") || name.hasSuffix("-no-titles") {
                    await Task.yield()
                    proxy.scrollTo("shelves", anchor: .top)
                }
                if name == "home-pinned-row" || name == "home-videos-row",
                    let shelf = values.shelves.first(where: { if case .pin = $0.row { true } else { false } }) {
                    await Task.yield()
                    proxy.scrollTo(shelf.id, anchor: .top)
                }
            }, heroPressed: name == "home-hero-pressed", spotlightOffset: offset, spotlightTimer: timer,
            keptNotice: notice,
            // The spotlight's title opens and closes by itself, to record the zoom (`home-opens-title`).
            drivesPage: name != "home-opens-title" ? nil : { page in
                guard let item = values.hero?.first?.item else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    page.wrappedValue = page.wrappedValue == nil ? .spotlight(item) : nil
                }
            },
            page: shelf.map { .shelf(.builtIn($0)) }, notice: notice)
            .environment(\.images, GalleryImages(backdrops: true, posters: true).source)
    }

    private var entries: [RememberedTargetEntry] { RememberedTargets.join([], live: [target]) }
    private var target: RemoteTarget {
        RemoteTarget(name: "Living Room", deviceID: "tv", kind: .tv, sessions: [TargetSession(serverID: "bristol",
            session: RemoteSessionInfo(id: "tv-session", userID: "alex", deviceID: "tv", deviceName: "Living Room",
                client: KinofinInfo.ClientName.tv.rawValue, supportedCommands: ["Play", "PlayState"],
                nowPlayingItem: RemoteNowPlayingItem(id: "episode", name: "Don't Do Anything Rash", seriesName: "Harbour Lights",
                    parentIndexNumber: 4, indexNumber: 7, runTimeTicks: 51 * 600_000_000),
                playState: RemotePlayState(positionTicks: 30 * 600_000_000, isPaused: false, canSeek: true)))])
    }
    private var playback: NowPlayingPresentation {
        NowPlayingPresentation(target: target, targets: entries, position: 30 * 600_000_000, paused: false,
            playing: true, volume: nil, controls: target.controls, step: 10, issue: nil)
    }
    private var values: HomePresentation {
        let firstRun = name == "home-first-run"
        let movies = [item("The Long Way Home", type: "Movie"), item("A Quiet Harbour", type: "Movie").updatingUserData { $0.played = true },
            item("The Last Crossing", type: "Movie"), item("Low Tide", type: "Movie")]
        let series = [item("Harbour Lights", type: "Series"), item("North of Here", type: "Series"), item("The Observatory", type: "Series")]
        // As Latest lists them, a show with one new episode by that episode; Home's own rule makes each a whole show.
        let latest = [newEpisode(1, of: "Harbour Lights"), series[1].representative, newEpisode(2, of: "The Observatory"),
            newEpisode(3, of: "Harbour Lights")]
        let shows = HomeSnapshotBuilder.wholeShows(latest, series: series.map(\.representative))
            .map { MergedItem(id: $0.id, copies: [ItemCopy(serverID: "bristol", item: $0)]) }
        let hero = name.hasPrefix("home-spotlight") ? [movies[0], shows[0], movies[1], shows[1]] : [movies[0], shows[0]]
        let next = item("North of Here", type: "Episode")
        let watching = name == "home-continue-removed" ? [next] : [episode, next]
        let snapshot = HomeSnapshot(hero: hero, continueWatching: watching,
            nextUp: [], recentMovies: movies, recentShows: shows, savedAt: Date(timeIntervalSince1970: 0))
        let watchlist = [WatchlistEntry(title: TraktTitle(kind: .movie, title: "The Long Way Home", year: 2026,
            ids: TraktIDs(trakt: 1)), owned: movies[0]), WatchlistEntry(title: TraktTitle(kind: .movie, title: "A New Horizon", year: 2026, ids: TraktIDs(trakt: 2)))]
        let identity = ClientIdentity(deviceID: "gallery", deviceName: "iPhone")
        let servers = ["Bristol", "Edinburgh"].map { name in
            SignedInServer(id: name.lowercased(), name: name,
                client: JellyfinClient(baseURL: URL(string: "https://\(name.lowercased()).invalid")!, identity: identity,
                    transport: TouchPictures.transport))
        }
        var preferences = BrowsePreferences()
        var pinned: [HomePin.Source: [MergedItem]] = [:]
        if name == "home-videos-row" {
            let pin = HomePin(.library(LibraryID(server: "bristol", item: "bristol-Home Videos")), title: "Home Videos")
            preferences.home.entries.append(.init(row: .pin(pin)))
            pinned[pin.id] = LibrarySamples.homeVideos.filter { !GridRules.isFolder($0) }
        }
        if name == "home-pinned-row" {
            let pin = SettingsGalleryView.documentaryPin
            preferences.home.entries.insert(.init(row: .pin(pin)), at: 1)
            pinned[pin.id] = ["Mapping the Pacific", "The Forest Underfoot", "A Year on the Coast", "The Quiet North"].map { item($0, type: "Movie") }
        }
        return HomePresentation(snapshot: firstRun ? nil : snapshot, watchlist: firstRun ? [] : watchlist,
            servers: servers, allServersDown: false, targets: [target], preferences: preferences, pinned: pinned)
    }
    private var episode: MergedItem {
        var base = BaseItem(id: "episode", name: "Don't Do Anything Rash", serverID: "bristol", type: "Episode")
        base.runTimeTicks = 51 * 600_000_000
        base.seriesName = "Harbour Lights"; base.seriesID = "show"; base.parentIndexNumber = 4; base.indexNumber = 7
        base.userData = UserData(playbackPositionTicks: 30 * 600_000_000)
        return MergedItem(id: "episode", copies: [ItemCopy(serverID: "bristol", item: base)])
    }
    private func newEpisode(_ number: Int, of show: String) -> BaseItem {
        var base = BaseItem(id: "\(show) \(number)", name: "Episode \(number)", serverID: "bristol", type: "Episode")
        base.seriesID = show; base.seriesName = show; base.parentIndexNumber = 1; base.indexNumber = number
        return base
    }
    private func item(_ title: String, type: ItemKind) -> MergedItem {
        var base = BaseItem(id: title, name: title, serverID: "bristol", type: type)
        base.productionYear = 2026; base.runTimeTicks = (type == .movie ? 112 : 51) * 600_000_000
        base.genres = ["Drama"]; base.officialRating = "TV-14"; base.communityRating = 8.4
        base.overview = "Along a quiet coast, an unexpected arrival brings old friends together and changes the course of a summer."
        // A file to play, so the page it opens offers Play.
        if type == .movie { base.mediaSources = [MediaSource(id: title, container: "mkv", mediaStreams: [MediaStream(type: "Video", index: 0)])] }
        return MergedItem(id: title, copies: [ItemCopy(serverID: "bristol", item: base)])
    }
}

/// Home's device button with the sample devices: This iPhone, or the Living Room when Home plays there.
struct GalleryDeviceButton: View {
    let playingOnTV: Bool
    var startDevices = false
    @State private var destination: RemoteModel.Destination?
    @State private var showing = false

    var body: some View {
        let targets = TouchGallery.samplePlayerDevices
        let chosen = destination ?? (playingOnTV ? .target(deviceID: "tv") : .phone)
        let idiom = DeviceIdiom.current
        let current = DestinationPresentation(destination: chosen, targets: targets, idiom: idiom)
        let rows = DeviceSheetPresentation.rows(targets: targets, destination: chosen, idiom: idiom, source: nil, item: nil,
            servingServerName: "Bristol")
        Button(current.label, systemImage: current.glyph) { showing = true }
            .labelStyle(.iconOnly)
            .accessibilityLabel("Play On")
            .accessibilityValue(current.label)
            .task { if startDevices { showing = true } }
            .touchOptions(isPresented: $showing) {
                DeviceSheetView(rows: rows, select: { destination = $0; showing = false }, close: { showing = false })
            }
    }
}
#endif
#endif
