#if os(iOS)
#if DEBUG
import Foundation
import KinofinKit
import KinofinModels
import SwiftUI

/// The phone's player at each moment of its mockups, over a solid frame with no video (`Player*.png`).
struct PlayerGalleryView: View {
    private static let engineGalleries: Set<String> = ["player-mpv", "player-info-engine"]
    static let names = Set([
        "player", "player-loading", "player-locked", "player-locked-unlock", "player-scrub", "player-skip-intro", "player-skip-recap", "player-skipped", "player-keep-up", "player-double-tap",
        "player-devices", "player-devices-empty", "player-devices-moving", "player-preparing", "player-subtitle-search", "player-subtitle-results",
        "player-subtitle-layout", "player-tracks", "player-tracks-offline", "player-episodes", "player-more", "player-more-offline",
        "player-info", "player-quality", "player-chapters", "player-sleep", "player-up-next", "player-upnext", "player-still-watching", "player-stillwatching",
        "handoff", "player-hold", "player-drag", "player-fill", "player-pip", "player-pip-waiting", "player-airplay", "open-player",
        "cant-play", "cant-play-again",
    ]).union(engineGalleries).union(liveGalleries)
    private static let liveGalleries: Set<String> = ["player-live", "player-live-behind", "player-live-no-guide"]

    let name: String
    private let controlsShown: Bool
    @State private var model: TouchPlayerModel
    @State private var playback = TouchPlayback()

    init(name: String) {
        self.name = name
        controlsShown = Self.engineGalleries.contains(name) ||
            ["player", "player-airplay", "player-tracks", "player-tracks-offline", "player-more", "player-more-offline",
             "player-info", "player-quality", "player-chapters", "player-sleep", "player-loading", "player-pip-waiting", "player-subtitle-layout",
             "player-episodes"].contains(name)
            || Self.liveGalleries.contains(name)
        _model = State(initialValue: Self.model(name))
    }

    var body: some View {
        Group {
            if name.hasPrefix("player-devices") {
                let targets = name == "player-devices-empty" ? [] : TouchGallery.samplePlayerDevices
                let moving = name == "player-devices-moving"
                DeviceSheetView(rows: DeviceSheetPresentation.moveRows(targets: targets, item: nil, serverName: model.copy.serverName),
                    select: { _ in }, close: {}, moving: moving, movingTo: moving ? .target(deviceID: "mac") : nil)
            } else if name == "player-preparing" {
                PlayerPreparingView(title: model.title, close: {})
            } else if name == "player-subtitle-search" || name == "player-subtitle-results" {
                PhoneSubtitleSearch(fetch: model.searchSubtitles, save: model.downloadSubtitle,
                    search: SubtitleSearch(results: name == "player-subtitle-results" ? Self.subtitleResults : []))
            } else if name == "open-player" {
                // The real cover, opened over a page and closed again, to film the turn both ways.
                LibraryGalleryView(name: "movies").phonePlayer(playback) {}
                    .task {
                        try? await Task.sleep(for: .seconds(3))
                        playback.prepare(model.title)
                        try? await Task.sleep(for: .seconds(3))
                        await playback.close()
                    }
            } else if name.hasPrefix("cant-play") {
                // The real alert over a page: at first, and once trying again has failed too.
                LibraryGalleryView(name: "movies").phonePlayer(playback) {}
                    .task {
                        playback.fail(
                            PlaybackFailure.text(server: model.copy.serverName, landed: false, code: -12938, http: 404),
                            again: name == "cant-play-again")
                    }
            } else if name == "handoff" {
                HomeGalleryView(name: "handoff")
            } else if name == "player-pip" {
                // Picture in Picture is the system's window over the app: drawn here as it would sit over Movies.
                LibraryGalleryView(name: "movies")
                    .overlay(alignment: .bottomTrailing) {
                        PlayerStandInFrame(title: model.title)
                            .overlay(alignment: .bottom) {
                                PhoneSubtitleLines(cues: PlayerGalleryDisplay(name: name, item: model.item, countdownSeconds: model.countdownSeconds).cues, video: .zero, fills: false, clearing: 0)
                            }
                            .frame(width: 214, height: 120)
                            .clipShape(.rect(cornerRadius: 12))
                            .shadow(color: .black.opacity(0.5), radius: 12)
                            .padding(.trailing, 16)
                            .padding(.bottom, 92)
                    }
            } else {
                PlayerGalleryScreen(name: name, model: model, controlsShown: controlsShown)
                    .onAppear { PlayerOrientation.landscape(true) }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { if name.hasPrefix("player") { PlayerOrientation.landscape(true) } }
    }

    private static var subtitleResults: [RemoteSubtitle] {
        let sample = """
            [
              {"Id":"1","Name":"English","ProviderName":"OpenSubtitles","Format":"srt","IsHashMatch":true},
              {"Id":"2","Name":"English (SDH)","ProviderName":"OpenSubtitles","Format":"srt"}
            ]
            """
        return (try? JSONDecoder().decode([RemoteSubtitle].self, from: Data(sample.utf8))) ?? []
    }

    static func model(_ name: String) -> TouchPlayerModel {
        if liveGalleries.contains(name) { return channel(name) }
        var item = BaseItem(id: "s4e7", name: "Don’t Do Anything Rash", serverID: "bristol", type: "Episode")
        (item.seriesName, item.seriesID, item.parentIndexNumber, item.indexNumber) = ("Harbour Lights", "show", 4, 7)
        item.runTimeTicks = 3_180 * PlaybackClock.tick
        let copy = PlayableCopy(serverID: "bristol", serverName: "Bristol", itemID: item.id,
            source: MediaSource(id: "s4e7", container: "mp4", supportsDirectPlay: true, mediaStreams: [MediaStream(type: "Video", index: 4, codec: "h264", width: 1920, height: 1080)], bitrate: 9_800_000))
        let client = JellyfinClient(baseURL: URL(string: "https://bristol.invalid")!,
            identity: ClientIdentity(deviceID: "gallery", deviceName: "iPhone"), transport: GalleryOfflineTransport())
        let model = TouchPlayerModel(copy: copy, item: item, client: client, start: .resume(nil))
        // Read by the real More menu, which a test can open.
        model.freeze(time: 1_940, duration: 3_180, buffered: 2_268, chapters: PlayerGalleryDisplay.chapters, playing: true)
        if name.hasSuffix("-offline") {
            model.localManifest = DownloadManifest(itemID: item.id, serverID: "bristol", sourceID: item.id, container: "mp4", total: 1)
        }
        return model
    }

    /// About twenty minutes into the news, whatever the time is: the times under the line are the real ones around now.
    private static func channel(_ name: String) -> TouchPlayerModel {
        let item = BaseItem(id: "c1", name: "Harbour News", serverID: "bristol", type: .channel)
        let client = JellyfinClient(
            baseURL: URL(string: "https://bristol.invalid")!,
            identity: ClientIdentity(deviceID: "gallery", deviceName: "iPhone"), transport: GalleryOfflineTransport())
        let model = TouchPlayerModel(
            copy: .channel(ItemCopy(serverID: "bristol", item: item), serverName: "Bristol"), item: item,
            client: client, start: .exact(0))
        model.freeze(time: 0, duration: 0, buffered: 0, chapters: [], playing: true)
        let now = (Date.now.timeIntervalSinceReferenceDate / 300).rounded() * 300
        let start = Date(timeIntervalSinceReferenceDate: now - 1_200)
        let news = LiveProgram(channelID: "c1", name: "News at Eight", start: start, end: start + 1_800)
        model.live?.freeze(name == "player-live-no-guide" ? nil : news, isBehind: name == "player-live-behind")
        return model
    }
}

/// Galleries: a 16:9 frame with the title faint on it, standing in for the video.
struct PlayerStandInFrame: View {
    let title: String
    var fills = false

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let fitted = CGSize(width: min(size.width, size.height * 16 / 9), height: min(size.height, size.width * 9 / 16))
            ZStack {
                Color(red: 0.14, green: 0.2, blue: 0.3)
                Text(title).font(.largeTitle.bold()).foregroundStyle(.white.opacity(0.12))
            }
            .frame(width: fills ? size.width : fitted.width, height: fills ? size.height : fitted.height)
            .position(x: size.width / 2, y: size.height / 2)
        }
    }
}


private enum PlayerGalleryDrawer: String {
    case tracksMenu, subtitleLayout, more, quality, chapters, sleep
}

private struct PlayerGalleryMenus: View {
    let model: TouchPlayerModel
    let display: PlayerGalleryDisplay
    @Binding var panel: PlayerGalleryDrawer?
    let presentedPanel: PlayerGalleryDrawer
    let insets: EdgeInsets
    let actions: PhonePlayerOverlayActions
    @State private var selection = 0

    var body: some View {
        ZStack {
            PlayerScrim { panel = nil }
            if presentedPanel == .tracksMenu || presentedPanel == .subtitleLayout {
                Group {
                    if presentedPanel == .subtitleLayout { subtitleLayout }
                    else { tracksMenu }
                }
                .frame(width: 250)
                .padding(.vertical, 12).panelSurface(.rect(cornerRadius: 28))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(.bottom, 12)
                .padding(insets)
            } else {
                contents(presentedPanel)
                    .frame(width: 250)
                    .padding(.vertical, 12).panelSurface(.rect(cornerRadius: 28))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.top, 16)
                    .padding(insets)
            }
        }
        .foregroundStyle(.white).buttonStyle(.plain)
        .touchHaptic(.selection, trigger: selection)
    }

    @ViewBuilder private func contents(_ panel: PlayerGalleryDrawer) -> some View {
        switch panel {
        case .more: more
        case .quality: quality
        case .chapters: chapters
        case .sleep: sleep
        case .tracksMenu, .subtitleLayout: EmptyView()
        }
    }

    /// Galleries can't hold a system menu open. Show its sections over the player for the capture, in a system menu's
    /// metrics: footnote section titles, body rows 44 tall.
    private var tracksMenu: some View {
        let subtitles = display.streams.filter { $0.type == .subtitle }
        let audio = display.streams.filter { $0.type == .audio }
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Subtitles").font(.footnote).foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                trackMenuRow("Off", checked: display.subtitleIndex == nil)
                ForEach(subtitles, id: \.index) { stream in
                    trackMenuRow(TrackLabels.label(stream, among: subtitles), checked: stream.index == display.subtitleIndex)
                }
                if model.allowsSubtitleSearch { trackMenuRow(SubtitleSearch.menuTitle) }
                Divider().padding(.vertical, 4)
                Text("Audio").font(.footnote).foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                ForEach(audio, id: \.index) { stream in
                    trackMenuRow(TrackLabels.label(stream, among: audio), checked: stream.index == display.audioIndex)
                }
                Divider().padding(.vertical, 4)
                trackMenuRow("Speed", detail: PlaybackClock.speedLabel(model.speed), submenu: true)
                trackMenuRow("Subtitle Delay", detail: SubtitleSync.label(model.subtitleOffset), submenu: true)
                    .foregroundStyle(display.subtitleIndex == nil ? .secondary : .primary)
                trackMenuRow("Size and Position", submenu: true)
            }
            .padding(.horizontal, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: 320)
    }

    private func trackMenuRow(_ title: String, checked: Bool = false, detail: String? = nil, submenu: Bool = false) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark").opacity(checked ? 1 : 0).accessibilityHidden(true)
            Text(title)
            Spacer(minLength: 0)
            if let detail { Text(detail).foregroundStyle(.secondary) }
            if submenu { Image(systemName: "chevron.forward").foregroundStyle(.secondary).accessibilityHidden(true) }
        }
        // A system menu's row: body text, 44 tall.
        .frame(minHeight: 44)
        .accessibilityAddTraits(checked ? .isSelected : [])
    }

    private var subtitleLayout: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Size").font(.footnote).foregroundStyle(.secondary)
            ForEach(SubtitleStyle.Size.allCases, id: \.self) { size in trackMenuRow(size.title) }
            trackMenuRow("Follow System", checked: true)
            Divider().padding(.vertical, 4)
            Text("Position").font(.footnote).foregroundStyle(.secondary)
            trackMenuRow("Bottom", checked: true)
            trackMenuRow("Raised")
            trackMenuRow("Middle")
        }.padding(.horizontal, 16)
    }

    // MARK: More

    /// More is the system's menu on the ellipsis (`PlayerControlsOverlay.more`). Galleries can't hold a system menu
    /// open: these draw it, and its Quality, Chapters and Sleep Timer submenus, where it opens (`player-more`, `-quality`,
    /// `-chapters`, `-sleep`).
    private var more: some View {
        VStack(spacing: 0) {
            action("Play On…", symbol: "play.tv") { panel = nil; actions.showDevices() }
            if model.allowsQualityChange {
                action("Quality", detail: qualityLabel, symbol: "4k.tv", submenu: true) { panel = .quality }
            }
            action("Chapters", symbol: "list.bullet", submenu: true) { panel = .chapters }
            action("Sleep Timer", detail: model.session.sleepTimer?.choice.title(movie: model.item.type == .movie) ?? "Off", symbol: "moon.zzz", submenu: true) { panel = .sleep }
            action("Lock Screen", symbol: "lock", act: { panel = nil; actions.lockScreen() })
            action("Playback Info", symbol: "info.circle") { panel = nil; actions.showPlaybackInfo() }
        }.padding(.horizontal, 16)
    }
    private func action(_ title: String, detail: String? = nil, symbol: String? = nil, checked: Bool = false, submenu: Bool = false,
        act: @escaping () -> Void) -> some View {
        Button { model.session.noteInput(); act() } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol ?? "checkmark").frame(width: 18).opacity(symbol != nil || checked ? 1 : 0)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body)
                    if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
                if submenu { Image(systemName: "chevron.forward").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary) }
            }.frame(minHeight: 44).contentShape(.rect)
        }.accessibilityAddTraits(checked ? .isSelected : [])
    }
    private var qualityLabel: String {
        if case .limit(let cap) = model.quality { KeepUpOffer.bitrateLabel(cap) } else { "Original" }
    }
    private var quality: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Quality").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.leading, 30).padding(.bottom, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(model.qualityRows, id: \.quality) { row in
                        let detail = row.quality == .original ? model.copy.source.bitrate.map(KeepUpOffer.bitrateLabel) : nil
                        action(row.title, detail: detail, checked: model.quality == row.quality) { choose(row.quality) }
                    }
                }.scrollTargetLayout()
            }.frame(height: 232).scrollTargetBehavior(.viewAligned)
        }.padding(.horizontal, 16)
    }
    private func choose(_ value: Quality) { selection += 1; panel = nil; Task { await model.chooseQuality(value) } }
    private var chapters: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Chapters").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.leading, 30)
            ScrollView {
                ForEach(Array(model.chapters.enumerated()), id: \.offset) { index, chapter in
                    action(chapter.name, detail: PlaybackClock.text(chapter.start), checked: index == model.currentChapter) { panel = nil }
                }
            }.frame(height: 232)
        }.padding(.horizontal, 16)
    }
    private var sleep: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Sleep Timer").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.leading, 30)
            action("Off", checked: model.session.sleepTimer == nil) {
                if model.session.sleepTimer != nil { model.session.setSleepTimer(nil); selection += 1 }
                panel = nil
            }
            ForEach(SleepTimer.choices, id: \.self) { choice in
                action(choice.title(movie: model.item.type == .movie), checked: model.session.sleepTimer?.choice == choice) {
                    if model.session.sleepTimer?.choice != choice { model.session.setSleepTimer(choice); selection += 1 }
                    panel = nil
                }
            }
        }.padding(.horizontal, 16)
    }
}


struct PlayerGalleryScreen: View {
    let name: String
    let model: TouchPlayerModel
    let controlsShown: Bool
    var external: String? = nil
    var cable = false
    @State private var panel: PlayerGalleryDrawer?
    @State private var locked: Bool

    init(name: String, model: TouchPlayerModel, controlsShown: Bool, external: String? = nil, cable: Bool = false) {
        self.name = name
        self.model = model
        self.controlsShown = controlsShown
        self.external = external
        self.cable = cable
        let panel: PlayerGalleryDrawer? = switch name {
        case "player-more-offline": .more
        case "player-tracks", "player-tracks-offline": .tracksMenu
        case "player-subtitle-layout": .subtitleLayout
        default: PlayerGalleryDrawer(rawValue: name.replacingOccurrences(of: "player-", with: ""))
        }
        _panel = State(initialValue: panel)
        _locked = State(initialValue: name.hasPrefix("player-locked"))
    }

    var body: some View {
        let display = PlayerGalleryDisplay(name: name, item: model.item, countdownSeconds: model.countdownSeconds)
        let overlay = panel.map { shown in
            PhonePlayerOverlay(tracksSelected: shown == .tracksMenu || shown == .subtitleLayout, close: { panel = nil },
                content: { insets, actions in
                    AnyView(PlayerGalleryMenus(model: model, display: display, panel: $panel, presentedPanel: shown,
                        insets: insets, actions: actions))
                })
        }
        PhonePlayerView(model: model, surface: nil, close: {}, controlsShown: controlsShown, keepsControls: controlsShown,
            scrubbingAt: name == "player-scrub" ? 1_481 : nil,
            level: name == "player-drag" ? (.brightness, 0.65) : nil,
            notice: name == "player-fill" ? "Fill Screen" : nil,
            airPlay: external ?? (name == "player-airplay" ? "Living Room" : nil), cable: cable,
            fills: name == "player-fill", panel: name == "player-episodes" ? .episodes : nil,
            display: display, pictureContent: { AnyView(PlayerStandInFrame(title: model.title, fills: $0)) },
            optionsOverlay: overlay, sheet: name == "player-info" || name == "player-info-engine" ? .playbackInfo : nil,
            locked: $locked, showsUnlock: name == "player-locked-unlock",
            unlockHintDuration: name == "player-locked-unlock" ? nil : .seconds(3), canStartPiP: name != "player-pip-waiting")
            .environment(\.images, GalleryImages().source)
    }
}

private struct PlayerGalleryDisplay: PhonePlaybackReading {
    let isLive: Bool
    let time: Double
    let duration: Double = 3_180
    let buffered: Double = 2_268
    static let chapters: [(Double, String)] = [
        (0, "Low Tide"), (610, "The Keeper"), (1_058, "The Harbour at Night"), (1_500, "Fog"), (1_850, "The Crossing"), (2_735, "Morning"),
    ]
    var chapterStarts: [Double] { isLive ? [] : Self.chapters.map(\.0).filter { $0 > 1 } }
    func chapterName(at seconds: Double) -> String? { Self.chapters.last { $0.0 <= seconds }?.1 }
    let showsPlaying = true
    let showsSpinner: Bool
    let isSwitching = false
    let cues: [SubtitleCue]
    let offer: SegmentAction?
    let skipLeft: Double?
    let skipped: MediaSegment.Kind?
    let keepUp: KeepUpOffer?
    let run: SeekRun?
    let holding: Bool
    let episodes: [BaseItem]
    let nextEpisode: BaseItem?
    let streams: [MediaStream]
    var audioIndex: Int? { streams.first { $0.type == .audio }?.index }
    var subtitleIndex: Int? { streams.first { $0.type == .subtitle }?.index }
    let method: PlayMethod? = .directPlay
    let engineKind: Engine
    var engineReason: String? { engineKind == .mpv ? "These subtitles keep their own style." : nil }
    let upNext: BaseItem?
    let asksStillWatching: Bool
    var countingDown: Bool { upNext != nil && !asksStillWatching }
    let countdownSeconds: Int
    let countdownDeadline: Date? = nil

    init(name: String, item: BaseItem, countdownSeconds: Int) {
        isLive = item.type == .channel
        let line = SubtitleCue(text: AttributedString("Keep the lamp lit until I’m back."))
        let episodes = (5...10).map { number -> BaseItem in
            let titles = [5: "Give Us a Moment", 6: "The Keeper’s Log", 7: "Don’t Do Anything Rash", 8: "Night Crossing", 9: "The Lamp", 10: "Morning"]
            var episode = BaseItem(id: "s4e\(number)", name: titles[number]!, serverID: "bristol", type: "Episode")
            episode.seriesID = item.seriesID; episode.seriesName = item.seriesName; episode.parentIndexNumber = 4
            episode.indexNumber = number
            episode.userData = UserData(played: number < 7)
            episode.runTimeTicks = 50 * 600_000_000
            return episode
        }
        // Keep every section visible in the menu stand-in. The player gallery still has a long track list.
        let extraLanguages = name.hasPrefix("player-tracks") ? [] :
            ["spa", "deu", "ita", "por", "nld", "swe", "nor", "dan", "fin", "pol", "ces", "ell", "tur", "jpn", "kor", "zho", "hin", "tha", "vie", "heb", "ara"]
        let allEpisodes = episodes + [1, 2, 3, 0].compactMap { season in
            TitlePageSamples.episodes.first { $0.representative.parentIndexNumber == season }?.representative
        }
        let streams = [
            MediaStream(type: "Subtitle", index: 2, codec: "srt", language: "eng"),
            MediaStream(type: "Subtitle", index: 3, codec: "srt", language: "fra"),
            MediaStream(type: "Audio", index: 0, codec: "eac3", language: "eng", channels: 6),
            MediaStream(type: "Audio", index: 1, codec: "aac", language: "fra", channels: 2)
        ] + extraLanguages
            .enumerated().map { MediaStream(type: "Subtitle", index: $0.offset + 14, codec: "srt", language: $0.element) }
        time = name == "player-scrub" ? 1_481 : 1_940
        showsSpinner = name == "player-loading"
        cues = name == "player-scrub" || name == "player-airplay" || isLive ? [] : [line]
        offer = name == "player-skip-intro" ? .offer(to: 90, kind: .intro)
            : name == "player-skip-recap" ? .offer(to: 75, kind: .recap) : nil
        skipLeft = name == "player-skip-recap" ? 3.2 : nil
        skipped = name == "player-skipped" ? .intro : nil
        keepUp = name == "player-keep-up" ? KeepUpOffer(limit: nil, sdr: false, why: .roomy) : nil
        run = name == "player-double-tap" ? SeekRun(seconds: 10, presses: 1) : nil
        holding = name == "player-hold"
        self.episodes = allEpisodes
        nextEpisode = isLive ? nil : PlayerPolicy.episode(item, in: allEpisodes)
        self.streams = streams
        engineKind = ["player-mpv", "player-info-engine"].contains(name) ? .mpv : .avPlayer
        upNext = name.contains("next") || name.contains("watching") ? episodes[3] : nil
        asksStillWatching = name.contains("watching")
        self.countdownSeconds = countdownSeconds
    }
}

struct GalleryOfflineTransport: HTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        throw URLError(.notConnectedToInternet)
    }
}

#endif
#endif
