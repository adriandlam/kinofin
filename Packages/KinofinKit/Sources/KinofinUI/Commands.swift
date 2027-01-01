import KinofinKit
import KinofinModels
import SwiftUI

/// Something the player does from a key or the Playback menu.
enum PlayerAction: Equatable {
    case toggle, seek(Double), volume(Float), mute, fullScreen, toggleSubtitles, cycleSubtitles, cycleAudio, info, escape
    /// The chapter after (1) or before (-1); a step faster (1) or slower (-1); back to 1×.
    case chapter(Int), speed(Int), normalSpeed
    /// To a time: a chapter picked by name.
    case to(Double)
    /// The subtitles, or mpv's audio, a step earlier (-1) or later (1).
    case subtitleDelay(Int), audioDelay(Int)
    /// Play with mpv, or back with AVPlayer, from where it is.
    case switchEngine
    /// Reduce Loud Sounds on or off: mpv's, a toggle without a key.
    case reduceLoudSounds
    /// Sleep Timer's choice; nil turns it off.
    case sleep(SleepTimer.Choice?)
    /// Quality's choice, for this playing session.
    case quality(Quality)
    /// A zoom step in (1) or out (-1); back to 100%; Fill Screen on or off.
    case zoom(Int), actualSize, fill
    /// Into Picture in Picture, or out of it.
    case pictureInPicture
    /// The command bar's: close at once (Esc puts a panel away first), the Episodes panel, Float on Top on or off.
    case close, episodes, floatOnTop

    struct Entry {
        let title: String
        let key: KeyEquivalent
        let modifiers: EventModifiers
        let action: PlayerAction
    }

    /// What a TV channel has nothing for: it has no length to move in, and mpv plays it unless it can't.
    var needsLength: Bool {
        switch self {
        case .seek, .to, .chapter, .speed, .normalSpeed, .switchEngine: true
        default: false
        }
    }

    /// The Playback menu, in order; the one table both the keys and the menu read.
    static func menu(
        step: Double, bigStep: Double, playing: Bool, muted: Bool = false, subtitles: Bool = false, pictureInPicture: Bool = false
    ) -> [Entry] {
        let s = Int(step), b = Int(bigStep)
        return [
            Entry(title: playing ? "Pause" : "Play", key: .space, modifiers: [], action: .toggle),
            Entry(title: "Back \(s) Seconds", key: .leftArrow, modifiers: [], action: .seek(-step)),
            Entry(title: "Forward \(s) Seconds", key: .rightArrow, modifiers: [], action: .seek(step)),
            Entry(title: "Back \(b) Seconds", key: .leftArrow, modifiers: .shift, action: .seek(-bigStep)),
            Entry(title: "Forward \(b) Seconds", key: .rightArrow, modifiers: .shift, action: .seek(bigStep)),
            // The TV app's keys for chapters; IINA's and mpv's for speed.
            Entry(title: "Previous Chapter", key: .leftArrow, modifiers: [.command, .shift], action: .chapter(-1)),
            Entry(title: "Next Chapter", key: .rightArrow, modifiers: [.command, .shift], action: .chapter(1)),
            Entry(title: "Slower", key: "[", modifiers: [], action: .speed(-1)),
            Entry(title: "Faster", key: "]", modifiers: [], action: .speed(1)),
            Entry(title: "Normal Speed", key: "\\", modifiers: [], action: .normalSpeed),
            Entry(title: "Volume Up", key: .upArrow, modifiers: [], action: .volume(0.1)),
            Entry(title: "Volume Down", key: .downArrow, modifiers: [], action: .volume(-0.1)),
            Entry(title: muted ? "Unmute" : "Mute", key: "m", modifiers: [], action: .mute),
            // A plain key the player had free; ⌘P is the Title menu's Play, which is off while a title plays.
            Entry(
                title: pictureInPicture ? "Exit Picture in Picture" : "Picture in Picture", key: "p", modifiers: [],
                action: .pictureInPicture),
            Entry(title: "Full Screen", key: "f", modifiers: [], action: .fullScreen),
            // YouTube's key, the one most people already know.
            Entry(title: subtitles ? "Hide Subtitles" : "Show Subtitles", key: "c", modifiers: [], action: .toggleSubtitles),
            Entry(title: "Next Subtitle Track", key: "s", modifiers: [], action: .cycleSubtitles),
            Entry(title: "Next Audio Track", key: "a", modifiers: [], action: .cycleAudio),
            // IINA's keys.
            Entry(title: "Subtitles Earlier", key: "z", modifiers: [], action: .subtitleDelay(-1)),
            Entry(title: "Subtitles Later", key: "x", modifiers: [], action: .subtitleDelay(1)),
            // mpv's own keys: ⌘− and ⌘= are View's zoom.
            Entry(title: "Audio Earlier", key: "-", modifiers: .control, action: .audioDelay(-1)),
            Entry(title: "Audio Later", key: "=", modifiers: .control, action: .audioDelay(1)),
            Entry(title: "Playback Info", key: "i", modifiers: .command, action: .info),
            Entry(title: "Close Player", key: .escape, modifiers: [], action: .escape),
        ]
    }

    /// The entries a divider follows: Play's, the skips', speed's, volume's, the window's group (Picture in Picture,
    /// Full Screen, Float on Top and Sleep Timer) and the tracks'. Quality goes in the last group, above Playback Info.
    static let dividers = [0, 6, 9, 12, 14, 21]

    /// View's items for the video, under Poster Size: Preview's zoom keys, and ⌘9 (Preview's Zoom to Fit) for Fill
    /// Screen. The Go menu's ⌘1 to ⌘7 stop short of it.
    static let zoomMenu: [Entry] = [
        Entry(title: "Actual Size", key: "0", modifiers: .command, action: .actualSize),
        Entry(title: "Zoom In", key: "=", modifiers: .command, action: .zoom(1)),
        Entry(title: "Zoom Out", key: "-", modifiers: .command, action: .zoom(-1)),
        Entry(title: "Fill Screen", key: "9", modifiers: .command, action: .fill),
    ]

    static func `for`(key: KeyEquivalent, modifiers: EventModifiers, step: Double, bigStep: Double) -> PlayerAction? {
        menu(step: step, bigStep: bigStep, playing: true)
            .first { $0.key.character == key.character && $0.modifiers == modifiers }?.action
    }
}

/// A key as the Mac's menus write it, for the command bar's rows: modifiers in ⌃⌥⇧⌘ order, then the key.
enum KeyLabel {
    static func text(_ key: KeyEquivalent, _ modifiers: EventModifiers) -> String {
        let marks: [(EventModifiers, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        let name =
            switch key {
            case .leftArrow: "←"
            case .rightArrow: "→"
            case .upArrow: "↑"
            case .downArrow: "↓"
            case .space: "Space"
            case .escape: "Esc"
            default: String(key.character).uppercased()
            }
        return marks.filter { modifiers.contains($0.0) }.map(\.1).joined() + name
    }
}

/// The open player, for the Playback menu.
struct PlayerFocus {
    let playing: Bool
    var muted = false
    let step: Double
    let bigStep: Double
    /// The title has chapters to jump between; subtitles are showing.
    var chapters = false
    /// Every chapter by name, and the one playing.
    var chapterList: [(start: Double, name: String)] = []
    var currentChapter: Int?
    var subtitles = false
    /// A full subtitle track is on screen, not only a forced one: Show or Hide Subtitles.
    var subtitlesShown = false
    /// There are subtitles to turn on, and another audio track to go to.
    var hasSubtitles = true
    var hasOtherAudio = true
    var searchSubtitles: (() -> Void)?
    /// The sleep timer's choice and what is left of it ("23 min"); a movie's ends at End of Movie.
    var sleep: SleepTimer.Choice?
    var sleepLabel: String?
    var movie = false
    /// Quality's rows and the one checked.
    var quality: Quality?
    var qualityRows: [QualityRow] = []
    /// The video's zoom, and Fill Screen.
    var zoom: Double = 1
    var fills = false
    /// Picture in Picture is on; the window floats over other apps'.
    var pictureInPicture = false
    var floatOnTop = false
    /// What plays the title, and whether mpv is in the build: audio delay is mpv's.
    var engine: Engine = .avPlayer
    var mpvAvailable = false
    var reduceLoudSounds = false
    var dolbyAudio = false
    /// Settings' Night Audio, which reduces loud sounds by itself.
    var nightAudio = false
    var nextTitle = "Next Episode"
    var playNextEpisode: (@MainActor () -> Void)?
    var playPreviousEpisode: (@MainActor () -> Void)?
    /// A TV channel plays.
    var live = false
    let perform: (PlayerAction) -> Void

    /// Whether there is anything for the action to act on.
    func allows(_ action: PlayerAction) -> Bool {
        if live, action.needsLength { return false }
        return switch action {
        case .chapter: chapters
        case .toggleSubtitles, .cycleSubtitles: hasSubtitles
        case .cycleAudio: hasOtherAudio
        case .subtitleDelay: subtitles
        case .audioDelay: engine == .mpv
        // mpv draws its own picture, which AVKit can't float.
        case .pictureInPicture: engine != .mpv
        case .reduceLoudSounds: engine == .mpv && dolbyAudio && !nightAudio
        case .switchEngine: mpvAvailable
        case .actualSize: zoom != 1
        case .zoom(let steps): steps > 0 ? zoom < PlayerLayerHost.zooms.last ?? 2 : zoom > PlayerLayerHost.zooms[0]
        default: true
        }
    }
}

extension FocusedValues {
    @Entry var player: PlayerFocus?
}

/// Playback: every key the player answers to, enabled only while it is open.
public struct PlaybackCommands: Commands {
    @FocusedValue(\.player) private var player
    @AppStorage(Preferences.Key.floatOnTop.rawValue) private var floatOnTop = Preferences.Default.floatOnTop

    public init() {}

    public var body: some Commands {
        CommandMenu("Playback") {
            ForEach(
                Array(
                    PlayerAction.menu(
                        step: player?.step ?? Double(Preferences.shared.seekStep),
                        bigStep: player?.bigStep ?? Double(Preferences.Default.bigSeekStep), playing: player?.playing ?? false,
                        muted: player?.muted ?? false, subtitles: player?.subtitlesShown ?? false,
                        pictureInPicture: player?.pictureInPicture ?? false
                    ).enumerated()),
                id: \.offset
            ) { index, entry in
                if entry.action == .info { quality }
                Button(entry.title) { player?.perform(entry.action) }
                    .keyboardShortcut(entry.key, modifiers: entry.modifiers)
                    .disabled(player?.allows(entry.action) == false)
                if entry.action == .chapter(1) {
                    ChaptersMenu(player: player)
                    Button("Previous Episode") { player?.playPreviousEpisode?() }
                        .disabled(player?.playPreviousEpisode == nil)
                    Button(player?.nextTitle ?? "Next Episode") { player?.playNextEpisode?() }
                        .disabled(player?.playNextEpisode == nil)
                }
                if entry.action == .cycleSubtitles {
                    Button(SubtitleSearch.menuTitle) { player?.searchSubtitles?() }
                        .disabled(player?.searchSubtitles == nil)
                }
                if entry.action == .audioDelay(1) {
                    Toggle(
                        MenuCommand.reduceLoudSounds.title,
                        isOn: Binding(get: { player?.reduceLoudSounds ?? false }, set: { _ in player?.perform(.reduceLoudSounds) })
                    )
                    .disabled(player?.allows(.reduceLoudSounds) != true)
                    .help(player?.engine != .mpv ? "Needs mpv" : player?.dolbyAudio != true ? "Needs Dolby Digital audio" : "")
                }
                if entry.action == .info {
                    Button(MenuCommand.switchEngine(from: player?.engine).title) { player?.perform(.switchEngine) }
                        .disabled(player?.allows(.switchEngine) != true)
                }
                // QuickTime Player's name for it; kept between titles, and only the player's window floats.
                if entry.action == .fullScreen {
                    Toggle(MenuCommand.floatOnTop.title, isOn: $floatOnTop)
                    sleepTimer
                }
                if PlayerAction.dividers.contains(index) { Divider() }
            }
            .disabled(player == nil)
        }
    }
}

/// Each chapter by name with its start, the one playing checked. Toggles, not a picker: the checked one picked again
/// goes back to its start. Dimmed for a title without.
struct ChaptersMenu: View {
    let player: PlayerFocus?

    var body: some View {
        if let player, !player.chapterList.isEmpty {
            Menu("Chapters") {
                ForEach(Array(player.chapterList.enumerated()), id: \.offset) { index, chapter in
                    Toggle(
                        chapter.name,
                        isOn: Binding(get: { index == player.currentChapter }, set: { _ in player.perform(.to(chapter.start)) })
                    )
                    .badge(Text(PlaybackClock.text(chapter.start)))
                }
            }
        } else {
            Button("Chapters") {}.disabled(true)
        }
    }
}

extension PlaybackCommands {
    /// Off, the minutes, and the end of what is playing, the choice checked; the title says what is left.
    private var sleepTimer: some View {
        Picker(
            player?.sleepLabel.map { "Sleep Timer: \($0)" } ?? "Sleep Timer",
            selection: Binding(get: { player?.sleep }, set: { player?.perform(.sleep($0)) })
        ) {
            Text("Off").tag(SleepTimer.Choice?.none)
            Divider()
            ForEach(SleepTimer.choices(live: player?.live == true), id: \.self) { choice in
                if choice == .endOfTitle { Divider() }
                Text(choice.title(movie: player?.movie ?? false)).tag(Optional(choice))
            }
        }
    }
}

extension PlaybackCommands {
    /// Original, then the limits, the choice checked. Beside Playback Info, which says what it is doing.
    @ViewBuilder private var quality: some View {
        if let player, !player.qualityRows.isEmpty {
            Picker("Quality", selection: Binding(get: { player.quality }, set: { if let q = $0 { player.perform(.quality(q)) } })) {
                ForEach(player.qualityRows, id: \.self) { row in
                    Text(row.title).tag(Optional(row.quality))
                    if row.quality == .original { Divider() }
                }
            }
        } else {
            Button("Quality") {}.disabled(true)
        }
    }
}

/// The title the menu bar's Title menu acts on: the open page's.
struct TitleFocus {
    let item: MergedItem
    let copies: [PlayableCopy]
    let library: LibraryModel
    /// A movie's or show's page, whose own ⋯ this menu matches.
    var page: TitlePage?
}

extension FocusedValues {
    @Entry var title: TitleFocus?
}

/// Title: the open page's menu, with its keys. Off while the player is open: its keys are Playback's then.
public struct TitleCommands: Commands {
    @FocusedValue(\.title) private var title
    @FocusedValue(\.player) private var player

    public init() {}

    public var body: some Commands {
        // ⌘P plays; nothing here prints.
        CommandGroup(replacing: .printItem) {}
        CommandMenu("Title") {
            if let title, player == nil, title.item.representative.type == .playlist {
                PlaylistMenu(playlist: title.item.copies[0]).environment(title.library)
            } else if let title, player == nil {
                ItemMenuContent(item: title.item, copies: title.copies, page: title.page, inMenuBar: true).environment(title.library)
            } else {
                // The menu keeps its shape with nothing to act on.
                ForEach([ItemMenuEntry.play, .playFromBeginning], id: \.self) { placeholder($0) }
                Divider()
                ForEach([ItemMenuEntry.markWatched, .addFavorite, .addToPlaylist], id: \.self) { placeholder($0) }
                Divider()
                ForEach([ItemMenuEntry.getInfo, .openInJellyfin], id: \.self) { placeholder($0) }
            }
        }
    }

    private func placeholder(_ entry: ItemMenuEntry) -> some View {
        Button(ItemMenuRule.title(entry)) {}.keyboardShortcut(ItemMenu.shortcut(entry)).disabled(true)
    }
}

/// The menu bar's command names and keys, with the symbols the command bar uses.
struct MenuCommand {
    let title: String
    let symbol: String?
    let shortcut: KeyboardShortcut?

    init(_ title: String, symbol: String? = nil, shortcut: KeyboardShortcut? = nil) {
        self.title = title
        self.symbol = symbol
        self.shortcut = shortcut
    }

    static let switchUser = Self("Switch User", symbol: "person.2")
    static let copyDiagnostics = Self("Copy Diagnostics", symbol: "stethoscope")
    static let sendFeedback = Self("Send Feedback…", symbol: "envelope")
    static let reportBug = Self("Report a Bug on GitHub", symbol: "ladybug")
    static let supportKinofin = Self("Support Kinofin", symbol: "heart")
    static let privacy = Self("Privacy Policy", symbol: "hand.raised")
    static let acknowledgements = Self("Acknowledgements", symbol: "text.book.closed")
    static let addServer = Self("Add Server…", symbol: "plus")
    static let help = Self("Kinofin Help", symbol: "questionmark.circle", shortcut: KeyboardShortcut("?"))
    static let pauseAll = Self("Pause All", symbol: "pause.circle")
    static let resumeAll = Self("Resume All", symbol: "arrow.down.circle")
    static let showDownloads = Self("Show in Finder", symbol: "folder")
    static let refresh = Self("Refresh", symbol: "arrow.clockwise", shortcut: KeyboardShortcut("r"))
    static let showFolders = Self("Show Folders", symbol: "folder")
    static let editHome = Self("Edit Home…", symbol: "house")
    static let posterSize = Self("Poster Size", symbol: "square.grid.3x2")
    static let back = Self("Back", symbol: "chevron.backward", shortcut: KeyboardShortcut("["))
    static let requests = Self("Requests", symbol: "tray.full")
    static let search = Self("Search", symbol: "magnifyingglass", shortcut: KeyboardShortcut("f"))
    static let commandBar = Self("Command Bar", shortcut: KeyboardShortcut("k"))

    // The system installs and localizes these two menu items.
    static let sidebar = Self("Toggle Sidebar", symbol: "sidebar.left", shortcut: KeyboardShortcut("s", modifiers: [.command, .control]))
    static let enterFullScreen = Self("Enter Full Screen", symbol: "arrow.up.left.and.arrow.down.right",
        shortcut: KeyboardShortcut("f", modifiers: [.command, .control]))
    static let exitFullScreen = Self("Exit Full Screen", symbol: enterFullScreen.symbol, shortcut: enterFullScreen.shortcut)

    static let floatOnTop = Self("Float on Top", symbol: "macwindow.on.rectangle")
    static let reduceLoudSounds = Self("Reduce Loud Sounds", symbol: "speaker.badge.exclamationmark")
    static let playWithAVPlayer = Self("Play with AVPlayer", symbol: "play.rectangle")
    static let playWithMPV = Self("Play with mpv", symbol: playWithAVPlayer.symbol)

    static func switchEngine(from engine: Engine?) -> Self { engine == .mpv ? playWithAVPlayer : playWithMPV }
}

/// File, View and Go.
public struct AppCommands: Commands {
    let app: AppModel
    @FocusedValue(\.player) private var player
    @Environment(\.openSettings) private var openSettings
    @AppStorage(Preferences.Key.posterSize.rawValue) private var posterSize = Preferences.Default.posterSize

    public init(app: AppModel) {
        self.app = app
    }

    // The player's Fill Screen uses ⌘9.
    static let sidebarShortcutCount = 8

    static func sidebarShortcut(at index: Int) -> KeyboardShortcut? {
        guard (0..<sidebarShortcutCount).contains(index) else { return nil }
        return KeyboardShortcut(KeyEquivalent(Character(String(index + 1))))
    }

    /// Every key these menus and the system's own (Settings, Close, Quit, Hide, Minimize, Sidebar, Full Screen) answer
    /// to, for keeping the Title menu's apart.
    static let shortcuts: [KeyboardShortcut] = [
        MenuCommand.back, .search, .commandBar, .sidebar, .refresh, .help, .enterFullScreen,
    ].compactMap(\.shortcut) + [
        KeyboardShortcut(","), KeyboardShortcut("w"), KeyboardShortcut("q"), KeyboardShortcut("h"), KeyboardShortcut("m"),
    ] + (0..<sidebarShortcutCount).compactMap { sidebarShortcut(at: $0) }
        + PlayerAction.zoomMenu.map { KeyboardShortcut($0.key, modifiers: $0.modifiers) }

    public var body: some Commands {
        SidebarCommands()
        // Where the Mac keeps who is using an app: under its own menu, below Settings.
        CommandGroup(before: .systemServices) {
            if let library = app.library, app.phase == .library {
                Menu(MenuCommand.switchUser.title) { PeopleMenuContent(app: app, library: library) }
            } else {
                // A button: a disabled menu with nothing in it isn't dimmed.
                Button(MenuCommand.switchUser.title) {}.disabled(true)
            }
            Divider()
        }
        // In place of the system's own Help item, which has no help book to open.
        CommandGroup(replacing: .help) {
            Link(MenuCommand.help.title, destination: KinofinInfo.helpURL)
                .keyboardShortcut(MenuCommand.help.shortcut)
            Divider()
            Button(MenuCommand.copyDiagnostics.title) { Task { await app.copyDiagnostics() } }
            Button(MenuCommand.sendFeedback.title) { Task { await app.sendFeedback() } }
            Link(MenuCommand.reportBug.title, destination: KinofinInfo.reportBugURL)
            Divider()
            Link(MenuCommand.privacy.title, destination: KinofinInfo.privacyURL)
            // HIG, the menu bar: the Help menu is where an app's own reference goes. A window, since it is read and
            // not acted on.
            Button(MenuCommand.acknowledgements.title) { AcknowledgementsWindow.show() }
            Link(MenuCommand.supportKinofin.title, destination: KinofinInfo.sponsorURL)
        }
        CommandGroup(after: .newItem) {
            Button(MenuCommand.addServer.title) { app.showAddServer() }
                .disabled(!app.canAddServer)
            // The Downloads page's own menu.
            Menu(SidebarItem.downloads.title) {
                Button(MenuCommand.pauseAll.title) { app.library?.pauseAll() }
                    .disabled(app.library?.canPauseAll != true)
                Button(MenuCommand.resumeAll.title) { app.library?.resumeAll() }
                    .disabled(app.library?.canResumeAll != true)
                Divider()
                Button(MenuCommand.showDownloads.title) { app.library?.showDownloadsInFinder() }
                    .disabled(app.library?.shownDownloads.isEmpty != false)
            }
        }
        CommandGroup(after: .sidebar) {
            Divider()
            Button(MenuCommand.refresh.title) { app.refresh() }
                .keyboardShortcut(MenuCommand.refresh.shortcut)
                .disabled(!app.canRefresh)
            Divider()
            // A library kept in folders on disk browses as it is kept.
            Toggle(MenuCommand.showFolders.title, isOn: Binding(get: { app.showsFolders }, set: { _ in app.toggleFolders() }))
                .disabled(!app.canShowFolders)
            // HIG, the menu bar: the View menu changes what the window shows.
            Button(MenuCommand.editHome.title) {
                app.settingsPane = .home
                openSettings()
            }
            .disabled(app.phase != .library)
            // Set a turn later: the menu closes first, and the grid is laid out again after.
            Picker(MenuCommand.posterSize.title, selection: Binding(get: { posterSize }, set: { size in DispatchQueue.main.async { posterSize = size } })) {
                ForEach(SettingsChoices.namedPosterSizes, id: \.size) { Text($0.name).tag($0.size) }
            }
            Divider()
            ForEach(PlayerAction.zoomMenu, id: \.title) { entry in
                if entry.action == .fill {
                    Toggle(entry.title, isOn: Binding(get: { player?.fills ?? false }, set: { _ in player?.perform(.fill) }))
                        .keyboardShortcut(entry.key, modifiers: entry.modifiers)
                } else {
                    Button(entry.title) { player?.perform(entry.action) }
                        .keyboardShortcut(entry.key, modifiers: entry.modifiers)
                        .disabled(player?.allows(entry.action) == false)
                }
            }
            .disabled(player == nil)
            Divider()
        }
        CommandMenu("Go") {
            Button(MenuCommand.back.title) { app.goBack() }
                .keyboardShortcut(MenuCommand.back.shortcut)
                .disabled(!app.canGoBack)
            Divider()
            ForEach(Array(app.goTitles.enumerated()), id: \.offset) { index, title in
                Button(title) { app.go(toRow: index) }
                    .keyboardShortcut(Self.sidebarShortcut(at: index))
            }
            .disabled(app.phase != .library)
            Button(MenuCommand.requests.title) { app.openRequests() }
                .disabled(!app.canOpenRequests)
            Divider()
            Button(MenuCommand.search.title) { app.focusSearch() }
                .keyboardShortcut(MenuCommand.search.shortcut)
                .disabled(app.phase != .library)
            Button(MenuCommand.commandBar.title) { app.toggleCommandBar() }
                .keyboardShortcut(MenuCommand.commandBar.shortcut)
                .disabled(app.phase != .library)
        }
    }
}
