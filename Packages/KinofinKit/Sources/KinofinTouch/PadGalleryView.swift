#if os(iOS) && DEBUG
import KinofinKit
import KinofinModels
import SwiftUI

/// The iPad's mockups (`Pad-Home.png`, `Pad-Show.png`, `Pad-Player.png`, `Pad-Target.png`) and their states, from the
/// production views. Run on an iPad simulator to see the regular-width layout.
struct PadGalleryView: View {
    static let names: Set<String> = [
        "pad-home", "pad-show", "pad-player", "pad-player-external", "pad-target", "pad-target-settings",
        "pad-library", "pad-search", "pad-now-playing", "pad-player-clean", "pad-player-hidden", "pad-device", "pad-info", "pad-request", "pad-request-seasons",
        "pad-discover-explore", "pad-discover",
    ]
    let name: String
    @Environment(\.horizontalSizeClass) private var width
    @State private var inspector = false
    @State private var deviceName = "Kitchen iPad"
    @State private var allowed = true
    @State private var prompt = true
    @State private var paused = false
    @State private var position: Int64 = 1_940 * PlaybackClock.tick
    @State private var model: TouchPlayerModel

    init(name: String) {
        self.name = name
        _model = State(initialValue: PlayerGalleryView.model(name == "pad-player" ? "player-tracks" : "player"))
    }

    var body: some View {
        Group {
            switch name {
            case "pad-player", "pad-player-external", "pad-player-clean", "pad-player-hidden":
                PlayerGalleryScreen(name: name == "pad-player" ? "player-tracks" : "player", model: model,
                    controlsShown: name != "pad-player-hidden",
                    external: name == "pad-player-external" ? "External Display" : nil, cable: name == "pad-player-external")
            case "pad-show", "pad-now-playing":
                GeometryReader { window in
                    let useInspector = TouchWindowLayout.showsNowPlayingInspector(regular: PadLayout.wide(width), width: window.size.width)
                    TouchShell(hasMiniPlayer: !inspector,
                        person: person, settingsPage: AnyView(SettingsGalleryView(name: "settings", embedded: true)),
                        homePage: AnyView(HomeGalleryView.page(name: "home")),
                        libraryPage: AnyView(TitleGalleryPage(name: "show", destination: "Living Room")
                            .navigationDestination(for: LibraryLink.Kind.self) {
                                LibraryGalleryDestination(destination: .link($0), screen: name)
                            }),
                        deviceButton: AnyView(GalleryDeviceButton(playingOnTV: false)),
                        navigation: TouchShellNavigation(tab: .library)) {
                            MiniPlayerView(presentation: presentation, open: { inspector = true }, playPause: { paused.toggle() })
                        }
                        .inspector(isPresented: Binding(get: { inspector && useInspector }, set: { if useInspector { inspector = $0 } })) {
                            nowPlaying(inspector: true).inspectorColumnWidth(300)
                        }
                        .sheet(isPresented: Binding(get: { inspector && !useInspector }, set: { if !useInspector { inspector = $0 } })) {
                            nowPlaying(inspector: false)
                        }
                        .task { if name == "pad-now-playing" { inspector = true } }
                }
            case "pad-library":
                LibraryGalleryView(name: "library")
            case "pad-discover", "pad-discover-explore":
                LibraryGalleryView(name: "pad-discover")
            case "pad-search":
                SearchGalleryView(name: "search-results")
            case "pad-device":
                HomeGalleryView(name: "home", startDevices: true)
            case "pad-info":
                TitlePageGallery(name: "movie-info")
            case "pad-request":
                RequestGalleryView(name: "request")
            case "pad-request-seasons":
                RequestGalleryView(name: "request-seasons-profile")
            case "pad-target-settings":
                TouchShell(hasMiniPlayer: false, person: person,
                    settingsPage: AnyView(general), homePage: AnyView(GalleryShellHome()), navigation: TouchShellNavigation(showingSettings: true)) { EmptyView() }
            default:
                // "pad-target" puts the first run's card over Home.
                HomeGalleryView(name: "home")
                    .sheet(isPresented: Binding(get: { name == "pad-target" && prompt }, set: { prompt = $0 })) {
                        PadTargetCard(name: $deviceName, allowed: $allowed) { prompt = false }
                            .presentationSizing(.fitted)
                    }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func nowPlaying(inspector: Bool) -> some View {
        NowPlayingView(presentation: presentation, showDevices: {}, command: command, close: { self.inspector = false },
            playHere: {}, inspector: inspector)
            .environment(\.images, GalleryImages(stills: true).source)
    }

    private var person: FirstRunPerson { FirstRunPerson(id: "alex", name: "Alex") }
    private var general: some View {
        GeneralSettingsView(values: GeneralSettingsPresentation(customName: deviceName,
                identity: ClientIdentity(deviceID: "pad", deviceName: deviceName), defaultName: "iPad", idiom: .pad),
            namePage: AnyView(EmptyView()), cacheSize: { 214_000_000 })
    }
    /// Living Room playing S4, E7 with its tracks, so the inspector's bottom row has Subtitles as drawn.
    private var target: RemoteTarget {
        var target = TitlePageSamples.target
        target.sessions = target.sessions.map { entry in
            var entry = entry
            entry.session.capabilities = .init(supportedCommands: entry.session.supportedCommands + ["SetAudioStreamIndex", "SetSubtitleStreamIndex"])
            entry.session.nowPlayingItem?.mediaStreams = [
                MediaStream(type: "Audio", index: 1, language: "eng"), MediaStream(type: "Audio", index: 2, language: "fra"),
                MediaStream(type: "Subtitle", index: 3, language: "eng"), MediaStream(type: "Subtitle", index: 4, language: "fra"),
            ]
            return entry
        }
        return target
    }
    private var entries: [RememberedTargetEntry] { RememberedTargets.join([], live: [target]) }
    private var presentation: NowPlayingPresentation {
        NowPlayingPresentation(target: target, targets: entries, position: position, paused: paused, playing: true, volume: nil,
            controls: target.controls, step: 10, issue: nil,
            pill: .intro(endTicks: 90 * PlaybackClock.tick))
    }
    private func command(_ command: RemoteCommand) {
        switch command {
        case .playPause: paused.toggle()
        case .seek(let ticks): position = ticks
        default: break
        }
    }
}
#endif
