#if os(iOS)
#if DEBUG
import KinofinKit
import KinofinModels
import SwiftUI
import UIKit

public struct TouchGallery: View {
    private let page: AnyView
    /// Any screen's name with "-largest-text" after it: that screen at the largest text size.
    private let largestText: Bool

    public init?(arguments: [String]) {
        guard let index = arguments.firstIndex(of: "-gallery"), arguments.indices.contains(index + 1) else { return nil }
        largestText = arguments[index + 1].hasSuffix("-largest-text")
        let name = arguments[index + 1].replacing("-largest-text", with: "")
        if let gallery = Self.galleries.first(where: { $0.names.contains(name) }) {
            page = AnyView(gallery.make(name)
                .defaultAppStorage(name.hasSuffix("-posters") || name.hasSuffix("-no-titles") ? Self.posterSettings : .standard))
        } else if ["approve", "approve-one", "approve-working", "approve-done", "approve-failed", "approve-partial", "approve-unknown-server"].contains(name) {
            page = AnyView(ApproveGalleryView(name: name))
        } else if FirstRunGalleryView.names.contains(name) {
            page = AnyView(FirstRunGalleryView(name: name))
        } else if let remote = RemoteGallery(screen: name) {
            page = AnyView(remote)
        } else {
            return nil
        }
    }

    /// The fixed screens by gallery, in the order a name is matched; `approve*`, `first-run-*` and the remote's
    /// screens are dispatched above.
    @MainActor private static let galleries: [(names: Set<String>, make: @MainActor (String) -> AnyView)] = [
        (ButtonsGalleryView.names, { _ in AnyView(ButtonsGalleryView()) }),
        (PadGalleryView.names, { AnyView(PadGalleryView(name: $0)) }),
        (AwayGalleryView.names, { AnyView(AwayGalleryView(name: $0)) }),
        (DownloadsGalleryView.names, { AnyView(DownloadsGalleryView(name: $0)) }),
        (PlayerGalleryView.names, { AnyView(PlayerGalleryView(name: $0)) }),
        (ExploreGalleryView.names, { AnyView(ExploreGalleryView(name: $0)) }),
        (RequestGalleryView.names, { AnyView(RequestGalleryView(name: $0)) }),
        (SearchGalleryView.names, { AnyView(SearchGalleryView(name: $0)) }),
        (LibraryGalleryView.names, { AnyView(LibraryGalleryView(name: $0)) }),
        (TitlePageGallery.names, { AnyView(TitlePageGallery(name: $0)) }),
        (HomeGalleryView.names, { AnyView(HomeGalleryView(name: $0)) }),
        (SettingsGalleryView.names, { AnyView(SettingsGalleryView(name: $0)) }),
    ]

    /// Poster Size and Show Titles as a screen's name asks for them (`…-large-posters`, `…-no-titles`), the same at
    /// every launch and apart from the app's own.
    @MainActor static let posterSettings: UserDefaults = {
        let screen = UserDefaults.standard.string(forKey: "gallery") ?? ""
        let defaults = UserDefaults(suiteName: "gallery-posters")!
        defaults.set(screen.hasSuffix("-large-posters") ? SettingsChoices.posterSizes.upperBound
            : screen.hasSuffix("-small-posters") ? SettingsChoices.posterSizes.lowerBound
            : Preferences.Default.posterSize, forKey: Preferences.Key.posterSize.rawValue)
        defaults.set(!screen.hasSuffix("-no-titles"), forKey: Preferences.Key.showTitles.rawValue)
        return defaults
    }()

    public var body: some View {
        // On the window, so that its sheets and alerts have it too.
        page.onAppear {
            guard largestText else { return }
            for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
                for window in scene.windows { window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge }
            }
        }
    }

    static var samplePlayerDevices: [RememberedTargetEntry] { RemoteGallery.devices() }
}

private struct RemoteGallery: View {
    private let screen: String
    private let targets: [RememberedTargetEntry]
    @State private var destination: RemoteModel.Destination
    @State private var showingDevices: Bool
    @State private var nowPlaying: NowPlayingDevice?
    @State private var paused = false
    @State private var position: Int64 = 1_920 * 10_000_000
    @State private var volume = 40
    @State private var waitingCancelled = false

    init?(screen: String) {
        self.screen = screen
        _showingDevices = State(initialValue: screen.hasPrefix("device-sheet"))
        switch screen {
        case "mini-player-waiting":
            targets = Self.devices()
            _destination = State(initialValue: .target(deviceID: "tv"))
        case "device-sheet", "device-sheet-same-name":
            targets = Self.devices(sameName: screen == "device-sheet-same-name")
            _destination = State(initialValue: .target(deviceID: "mac"))
        case "device-sheet-moving":
            targets = Self.moveDevices(tvOpen: false)
            _destination = State(initialValue: .target(deviceID: "mac"))
        case "now-playing-moving":
            targets = Self.moveDevices(tvOpen: true)
            _destination = State(initialValue: .target(deviceID: "tv"))
            _nowPlaying = State(initialValue: NowPlayingDevice(id: "mac"))
        case "device-sheet-empty", "settings-entry":
            targets = []
            _destination = State(initialValue: .phone)
        case "now-playing", "now-playing-issue", "now-playing-idle", "mini-player", "now-playing-art", "now-playing-chapters", "now-playing-skip-intro", "now-playing-next-episode", "now-playing-version", "now-playing-tracks", "now-playing-tracks-all", "now-playing-tracks-audio-only", "now-playing-menu", "now-playing-watched", "now-playing-scrub", "now-playing-scrub-plain", "now-playing-intro-skipped", "episodes", "episodes-no-spoilers", "episodes-error", "now-playing-episode":
            targets = screen == "now-playing-idle" ? Self.idleDevices : Self.playbackDevices
            _destination = State(initialValue: .target(deviceID: "playing-tv"))
            _nowPlaying = State(initialValue: screen == "mini-player" ? nil : NowPlayingDevice(id: "playing-tv"))
            if screen == "now-playing-intro-skipped" { _position = State(initialValue: 91 * 10_000_000) }
            if screen == "now-playing-skip-intro" { _position = State(initialValue: 60 * 10_000_000) }
            if screen == "now-playing-next-episode" { _position = State(initialValue: 3_100 * 10_000_000) }
        case "now-playing-mac", "now-playing-channel":
            targets = Self.playbackDevices
            _destination = State(initialValue: .target(deviceID: "playing-mac"))
            _paused = State(initialValue: true)
            _nowPlaying = State(initialValue: NowPlayingDevice(id: "playing-mac"))
        default: return nil
        }
    }

    private func deviceRows(_ idiom: DeviceIdiom) -> [DeviceSheetRow] {
        DeviceSheetPresentation.rows(
            targets: targets, destination: destination, idiom: idiom,
            source: screen == "device-sheet-moving" ? targets.first { $0.id == "mac" }?.target : nil,
            item: screen == "device-sheet-moving" ? Self.moveItem : nil, servingServerName: "Bristol")
    }

    var body: some View {
        let idiom = DeviceIdiom.current
        return TouchShell(
            hasMiniPlayer: screen.hasPrefix("mini-player") && playback != nil,
            person: FirstRunPerson(id: "alex", name: "Alex"),
            settingsPage: AnyView(SettingsGalleryView(name: "settings", embedded: true)), homePage: AnyView(GalleryShellHome())) {
                if let playback {
                    MiniPlayerView(
                        presentation: playback,
                        open: { nowPlaying = NowPlayingDevice(id: playback.deviceID) },
                        playPause: { paused.toggle() }, cancel: { waitingCancelled = true })
                }
            }
            // Play On over the shell, presented as the app presents it: a sheet on iPhone, a popover sized to its rows on iPad.
            .touchOptions(isPresented: $showingDevices) {
                DeviceSheetView(
                    rows: deviceRows(idiom),
                    select: {
                        destination = $0
                        showingDevices = false
                    }, close: { showingDevices = false })
            }
            .sheet(item: $nowPlaying) { device in
                GalleryNowPlayingView(
                    targets: targets, destination: $destination, paused: $paused, position: $position,
                    volume: $volume, issue: issue, movingTo: screen == "now-playing-moving" ? "tv" : nil,
                    galleryState: screen.hasPrefix("now-playing-") || screen.hasPrefix("episodes") ? screen : nil,
                    deviceID: device.id)
            }
    }

    private var issue: RemoteModel.Issue? {
        screen == "now-playing-issue" ? .targetDidNotRespond(deviceID: "playing-tv", name: "Living Room") : nil
    }

    private var playback: NowPlayingPresentation? {
        if screen == "mini-player-waiting" {
            guard !waitingCancelled else { return nil }
            var queue = QueuedPlay()
            queue.enqueue(.init(deviceID: "tv", item: Self.moveItem), now: Date(timeIntervalSince1970: 0))
            return NowPlayingPresentation.miniPlayer(playing: nil, queued: queue, targets: targets, at: Date(timeIntervalSince1970: 0))
        }
        guard case .target(let id) = destination, let target = targets.first(where: { $0.id == id })?.target else { return nil }
        return NowPlayingPresentation(
            target: target, targets: targets, position: position, paused: paused, playing: true,
            volume: volume, controls: target.controls, step: 10, issue: issue)
    }

    private static var moveItem: MergedItem {
        var episode = BaseItem(id: "episode", name: "Don't Do Anything Rash", serverID: "bristol", type: "Episode")
        episode.seriesName = "Harbour Lights"
        return MergedItem(id: "episode", copies: [ItemCopy(serverID: "bristol", item: episode)])
    }

    private static func moveDevices(tvOpen: Bool) -> [RememberedTargetEntry] {
        let episode = RemoteNowPlayingItem(
            id: "episode", name: "Don't Do Anything Rash", seriesName: "Harbour Lights", parentIndexNumber: 4,
            indexNumber: 7, runTimeTicks: 3_200 * 10_000_000)
        func device(_ id: String, name: String, kind: RemoteTarget.Kind, server: String = "bristol", item: RemoteNowPlayingItem? = nil) -> RemoteTarget {
            RemoteTarget(name: name, deviceID: id, kind: kind, sessions: [TargetSession(
                serverID: server, session: RemoteSessionInfo(
                    id: id, userID: "owner", deviceID: id, deviceName: name, client: KinofinInfo.clientName,
                    supportedCommands: ["Play", "PlayState", "SetVolume"], nowPlayingItem: item,
                    playState: RemotePlayState(positionTicks: 1_920 * 10_000_000, isPaused: false, volumeLevel: 40, canSeek: true)))])
        }
        var live = [device("mac", name: "Den Mac", kind: .mac, item: episode),
            device("ipad", name: "Bedroom iPad", kind: .iPad, server: "edinburgh"),
            device("study", name: "Study Mac", kind: .mac)]
        if tvOpen { live.append(device("tv", name: "Living Room", kind: .tv)) }
        return RememberedTargets.join([
            RememberedTarget(name: "Living Room", deviceID: "tv", kind: .tv, lastSeen: Date(timeIntervalSince1970: 0)),
        ], live: live)
    }

    static func devices(sameName: Bool = false) -> [RememberedTargetEntry] {
        let mac = target(
            "mac", name: sameName ? "Living Room" : "Den Mac", kind: .mac,
            item: RemoteNowPlayingItem(id: "episode", name: "Trojan's Horse", seriesName: "Harbour Lights", parentIndexNumber: 2, indexNumber: 5))
        let ipad = target("ipad", name: "Bedroom iPad", kind: .iPad)
        let other = target("other", name: "Kitchen", kind: .other, client: "Jellyfin for Android TV")
        let tv = RememberedTarget(name: "Living Room", deviceID: "tv", kind: .tv, lastSeen: Date(timeIntervalSince1970: 0))
        return RememberedTargets.join([tv], live: [mac, ipad, other])
    }

    private static var playbackDevices: [RememberedTargetEntry] {
        let item = RemoteNowPlayingItem(
            id: "episode", name: "Don't Do Anything Rash", seriesName: "Harbour Lights", parentIndexNumber: 4,
            indexNumber: 7, runTimeTicks: 3_200 * 10_000_000)
        let tv = playbackTarget("playing-tv", name: "Living Room", kind: .tv, item: item, paused: false)
        let mac = playbackTarget("playing-mac", name: "Den Mac", kind: .mac, item: item, paused: true)
        return RememberedTargets.join([], live: [tv, mac])
    }

    private static var idleDevices: [RememberedTargetEntry] {
        var targets = playbackDevices.map(\.target)
        for index in targets.indices {
            for session in targets[index].sessions.indices {
                targets[index].sessions[session].session.nowPlayingItem = nil
                targets[index].sessions[session].session.playState = nil
            }
        }
        return RememberedTargets.join([], live: targets)
    }

    private static func playbackTarget(
        _ id: String, name: String, kind: RemoteTarget.Kind, item: RemoteNowPlayingItem, paused: Bool
    ) -> RemoteTarget {
        RemoteTarget(name: name, deviceID: id, kind: kind, sessions: [TargetSession(
            serverID: "gallery", session: RemoteSessionInfo(
                id: id, userID: "owner", deviceID: id, deviceName: name,
                client: kind == .tv ? KinofinInfo.ClientName.tv.rawValue : KinofinInfo.clientName,
                supportedCommands: kind == .tv ? ["PlayState"] : ["PlayState", "SetVolume"], nowPlayingItem: item,
                playState: RemotePlayState(positionTicks: 1_920 * 10_000_000, isPaused: paused, volumeLevel: 40, canSeek: true)))])
    }

    private static func target(
        _ id: String, name: String, kind: RemoteTarget.Kind, item: RemoteNowPlayingItem? = nil,
        client: String = KinofinInfo.clientName
    ) -> RemoteTarget {
        RemoteTarget(name: name, deviceID: id, kind: kind, sessions: [TargetSession(
            serverID: "gallery", session: RemoteSessionInfo(
                id: id, userID: "owner", deviceID: id, deviceName: name, client: client, supportedCommands: SessionCapabilities.mac.supportedCommands, nowPlayingItem: item))])
    }
}

private struct GalleryNowPlayingView: View {
    @Environment(\.dismiss) private var dismiss
    let targets: [RememberedTargetEntry]
    @Binding var destination: RemoteModel.Destination
    @Binding var paused: Bool
    @Binding var position: Int64
    @Binding var volume: Int
    let issue: RemoteModel.Issue?
    var movingTo: String? = nil
    var galleryState: String? = nil
    @State private var showingEpisodes = false
    @State private var audioIndex: Int? = 1
    @State private var subtitleIndex: Int? = 3
    @State private var watchedIntro = false
    @State private var retriedCommand = false
    @State var deviceID: String

    private var target: RemoteTarget? {
        targets.first { $0.id == deviceID }?.target
    }

    var body: some View {
        if let target, galleryState == "now-playing-menu" {
            menuGallery(for: target)
        } else if let target {
            let page = presentation(for: target)
            NowPlayingView(
                presentation: page,
                showDevices: {}, showingEpisodes: $showingEpisodes,
                episodes: { AnyView(EpisodesGallerySheet(hideSpoilers: galleryState != "episodes-no-spoilers", failed: galleryState == "episodes-error", close: { showingEpisodes = false })) },
                command: { command in
                    switch command {
                    case .playPause: paused.toggle()
                    case .seek(let ticks): position = ticks
                    case .rewind: position = max(0, position - 100_000_000)
                    case .fastForward: position = min(target.nowPlayingItem?.runTimeTicks ?? .max, position + 100_000_000)
                    case .setVolume(let value): volume = value
                    case .nextTrack: position = 0
                    case .audio(let index): audioIndex = index
                    case .subtitle(let index): subtitleIndex = index
                    default: break
                    }
                }, close: { dismiss() }, watchSkipped: { watchedIntro = true; position = 30 * 10_000_000 }, playHere: {},
                retryCommand: galleryState == "now-playing-issue" ? { retriedCommand = true } : nil,
                // As RemoteNowPlayingView passes it: the header presents it through touchOptions, a popover on iPad.
                deviceOptions: { close in
                    AnyView(DeviceSheetView(
                        rows: DeviceSheetPresentation.rows(
                            targets: targets, destination: destination,
                            idiom: DeviceIdiom.current),
                        select: {
                            deviceID = target.deviceID
                            if case .target(let id) = $0 { deviceID = id }
                            destination = $0
                            close()
                        }, close: close))
                },
                transportAccessory: galleryState?.hasPrefix("now-playing-tracks") == true ? AnyView(GalleryNowPlayingTracks(presentation: page)) : nil,
                scrubFrame: galleryState == "now-playing-scrub" ? AnyView(GalleryScrubFrame()) : nil,
                scrubPosition: galleryState == "now-playing-scrub" || galleryState == "now-playing-scrub-plain" ? 1_481 * 10_000_000 : nil,
                scrubRate: galleryState == "now-playing-scrub" ? .half : .full)
                .environment(\.images, GalleryImages(stills: ["now-playing-art", "now-playing-chapters", "now-playing-skip-intro", "now-playing-next-episode", "now-playing-version", "now-playing-tracks", "now-playing-tracks-all", "now-playing-tracks-audio-only", "now-playing-scrub", "now-playing-scrub-plain", "now-playing-intro-skipped", "episodes", "episodes-no-spoilers", "episodes-error", "now-playing-episode"].contains(galleryState ?? "")).source)
                .task {
                    if galleryState?.hasPrefix("episodes") == true { showingEpisodes = true }
                }
        }
    }

    private static var streams: [MediaStream] {
        let languages = ["eng", "eng", "fra", "deu", "spa", "ita", "por", "nld", "swe", "dan", "nor", "fin",
            "pol", "ces", "hun", "ron", "ell", "tur", "ara", "heb", "hin", "jpn", "kor", "zho"]
        return [MediaStream(type: "Audio", index: 1, language: "eng"), MediaStream(type: "Audio", index: 2, language: "fra")]
            + languages.enumerated().map { offset, language in
                var stream = MediaStream(type: "Subtitle", index: offset + 3, language: language)
                if offset == 1 { stream.isHearingImpaired = true }
                return stream
            }
    }

    private func menuGallery(for target: RemoteTarget) -> some View {
        let value = presentation(for: target)
        // As the live menu: Play Here first, then the commands under the version line as their header.
        return List {
            Label("Play Here", systemImage: DeviceIdiom.current.glyph)
                .listRowSeparator(.hidden)
            Section {
                ForEach(value.menu, id: \.self) { item in
                    VStack(alignment: .leading, spacing: 12) {
                        if item == .stop { Rectangle().fill(.secondary.opacity(0.3)).frame(height: 0.5) }
                        Label(item.label, systemImage: item.symbol)
                    }
                    .listRowSeparator(.hidden)
                }
            } header: {
                if let header = value.menuHeader { Text(header) }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func presentation(for target: RemoteTarget) -> NowPlayingPresentation {
        let chapters = ["now-playing-scrub", "now-playing-scrub-plain", "now-playing-chapters"].contains(galleryState ?? "") ? (0..<6).map { Chapter(startPositionTicks: Int64($0) * 500 * 10_000_000, name: $0 == 2 ? "The Harbour at Night" : nil) } : []
        let segments: [MediaSegment]
        switch galleryState ?? "" {
        case "now-playing-skip-intro": segments = [MediaSegment(kind: .intro, start: 30, end: 90)]
        case "now-playing-next-episode": segments = [MediaSegment(kind: .outro, start: 3_000, end: 3_200)]
        default: segments = []
        }
        let item = BaseItem(id: "episode", name: "Don't Do Anything Rash", serverID: "gallery", type: "Episode")
        var target = target
        if galleryState == "now-playing-watched" {
            target.sessions[0].session.nowPlayingItem?.userData = UserData(played: true)
        }
        if galleryState == "now-playing-channel" {
            target.sessions[0].session.nowPlayingItem = RemoteNowPlayingItem(
                id: "news", name: "Harbour News", channelType: "TV")
        }
        let extras = ["now-playing-version", "now-playing-tracks", "now-playing-tracks-all", "now-playing-tracks-audio-only", "now-playing-menu", "episodes", "episodes-no-spoilers", "episodes-error", "now-playing-episode"].contains(galleryState ?? "")
        var controls = target.controls
        if extras {
            controls.formUnion([.audio, .displayContent])
            if galleryState != "now-playing-tracks-audio-only" { controls.insert(.subtitle) }
            target.sessions[0].session.nowPlayingItem?.mediaStreams = Self.streams
        }
        return NowPlayingPresentation(
            target: target, targets: targets, position: position, paused: movingTo != nil || paused, playing: true,
            volume: volume, controls: controls, step: 10, issue: retriedCommand ? nil : issue,
            chip: movingTo.flatMap { id in targets.first { $0.id == id }?.target }, isMoving: movingTo != nil,
            chapters: chapters, pill: galleryState == "now-playing-intro-skipped" && !watchedIntro ? .skipped(kind: .intro, startTicks: 30 * 10_000_000) : NowPlayingExtras.pill(item: item, position: position, segments: segments, controls: target.controls),
            version: extras ? CaptionFacts(["1080p", "Dolby Digital Plus 5.1", "Bristol"]) : nil,
            menuHeader: extras ? "1080p, Direct Play, Bristol" : nil,
            audioIndex: audioIndex, subtitleIndex: subtitleIndex, preferredLanguages: ["eng", "fra"])
    }

}


/// A quiet office window, drawn from shapes so gallery captures never fetch artwork.
struct GalleryPictureScene: View {
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color(red: 0.15, green: 0.24, blue: 0.25)
                HStack(spacing: 6) {
                    ForEach(0..<4) { _ in
                        Rectangle().fill(Color(red: 0.46, green: 0.61, blue: 0.62))
                            .overlay(alignment: .bottom) { Rectangle().fill(.black.opacity(0.3)).frame(height: geometry.size.height * 0.25) }
                    }
                }
                .padding(.horizontal, geometry.size.width * 0.15).padding(.vertical, geometry.size.height * 0.1)
                Rectangle().fill(Color(red: 0.08, green: 0.13, blue: 0.14))
                    .frame(height: geometry.size.height * 0.08).offset(y: geometry.size.height * 0.25)
                RoundedRectangle(cornerRadius: 6).fill(Color(red: 0.17, green: 0.18, blue: 0.16))
                    .frame(width: geometry.size.width * 0.16, height: geometry.size.height * 0.33)
                    .offset(x: geometry.size.width * 0.2, y: geometry.size.height * 0.31)
            }
        }
    }
}

/// Artwork supplied locally by the gallery host, including the empty result for unknown requests.
@MainActor
struct GalleryImages {
    var backdrops = false
    var posters = false
    var stills = false
    var logos = false
    var logoWords = false

    var source: TouchImageSource {
        TouchImageSource(picture: { request, artwork in
            switch artwork {
            case .backdrop where backdrops, .still where stills:
                AnyView(GalleryPictureScene())
            case let .poster(title, badged) where posters:
                AnyView(LibraryFixtureArt(title: title, badged: badged))
            case let .thumbnail(title) where posters:
                AnyView(LibraryFixtureArt(title: title, showsTitle: false))
            case let .logo(title) where logoWords:
                // TitleLogo's own words: Large Title, bold, two lines at most.
                AnyView(Text(title).font(.largeTitle.bold()).foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.7)
                    .transition(.opacity))
            case let .logo(title) where logos && request != nil:
                AnyView(Text(title).font(.system(.largeTitle, design: .serif).bold().italic())
                    .foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.7).transition(.opacity))
            default:
                nil
            }
        }, data: { _ in nil }, prefetch: { _ in })
    }
}


struct GalleryShellHome: View {
    var body: some View {
        if UIDevice.current.userInterfaceIdiom == .pad { HomeGalleryView.page(name: "home") }
        else { Text("Home") }
    }
}


private struct GalleryScrubFrame: View {
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color(red: 0.08, green: 0.16, blue: 0.23)
                Circle().fill(.white.opacity(0.8)).frame(width: 28, height: 28)
                    .offset(x: geometry.size.width * 0.25, y: -geometry.size.height * 0.25)
                VStack(spacing: 3) {
                    Spacer()
                    Rectangle().fill(.black.opacity(0.4)).frame(height: geometry.size.height * 0.12)
                    Rectangle().fill(Color(red: 0.12, green: 0.27, blue: 0.35)).frame(height: geometry.size.height * 0.35)
                }
            }
        }
        .transition(.opacity)
    }
}

private struct GalleryNowPlayingTracks: View {
    let presentation: NowPlayingPresentation

    /// Galleries can't hold a system menu open: its sections drawn over the bottom row for the capture, in a menu's
    /// metrics (footnote section titles, body rows 44 tall), as the player's stand-in.
    var body: some View {
        let columns = [presentation.allTracks.subtitles, presentation.allTracks.audio].compactMap { $0 }
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(columns, id: \.title) { column in
                Text(column.title).font(.footnote).foregroundStyle(.secondary).padding(.top, 8)
                ForEach(column.rows.prefix(5)) { row in
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark").opacity(row.selected ? 1 : 0).frame(width: 14)
                        Text(row.label).lineLimit(1)
                    }
                    .frame(minHeight: 44)
                }
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 8)
        .frame(width: 250, alignment: .leading)
        .panelSurface(.rect(cornerRadius: 28))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#endif
#endif
