#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI
import UIKit

struct TouchNavigationCommands {
    let destinations: [TouchNavigation.Destination]
    let go: (TouchNavigation.Destination) -> Void
    let search: () -> Void
    let settings: (() -> Void)?
    /// nil while the page on screen has no pull to refresh.
    let refresh: (() -> Void)?
}

/// The pages on screen that a pull refreshes, the front one last, and how often View › Refresh was chosen: the front page
/// answers it as it answers a pull.
@MainActor @Observable final class PageRefresh {
    var pages: [UUID] = []
    var asks = 0
}

private struct PageRefreshable: ViewModifier {
    let action: @MainActor () async -> Void
    @Environment(PageRefresh.self) private var refresh: PageRefresh?
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content.refreshable { await action() }
            .onAppear { refresh?.pages.append(id) }
            .onDisappear { refresh?.pages.removeAll { $0 == id } }
            .onChange(of: refresh?.asks) { if refresh?.pages.last == id { Task { await action() } } }
    }
}

extension View {
    /// `refreshable`, for a page: the iPad's ⌘R does what the pull does.
    func pageRefreshable(_ action: @escaping @MainActor () async -> Void) -> some View {
        modifier(PageRefreshable(action: action))
    }
}

/// What the iPad's menus reach in the open player: the title, and its screen's zoom and Playback Info, nil while locked.
struct TouchPlayerCommands {
    let player: TouchPlayerModel
    let fills: Bool
    let fill: ((Bool) -> Void)?
    let info: (() -> Void)?
}

extension FocusedValues {
    @Entry var touchNavigation: TouchNavigationCommands?
    @Entry var touchPlayer: TouchPlayerCommands?
}

public struct TouchCommands: Commands {
    @FocusedValue(\.touchNavigation) private var navigation
    @FocusedValue(\.touchPlayer) private var player
    @AppStorage(Preferences.Key.posterSize.rawValue) private var posterSize = Preferences.Default.posterSize

    public init() {}

    public var body: some Commands {
        if UIDevice.current.userInterfaceIdiom == .pad {
            CommandGroup(after: .toolbar) {
                // The Mac's View menu, in its order.
                Button("Refresh") { navigation?.refresh?() }
                    .keyboardShortcut("r")
                    .disabled(navigation?.refresh == nil)
                Divider()
                Picker("Poster Size", selection: $posterSize) {
                    ForEach(Array(stride(from: SettingsChoices.posterSizes.lowerBound,
                        through: SettingsChoices.posterSizes.upperBound, by: SettingsChoices.posterStep)), id: \.self) {
                        Text(SettingsChoices.posterSizeTitle($0)).tag($0)
                    }
                }
                // A submenu, which carries the name: as plain rows the sizes didn't say of what.
                .pickerStyle(.menu)
                .disabled(navigation == nil)
                // As the Mac's View menu has it. No ⌘9: Go's ninth destination can own it.
                Toggle("Fill Screen", isOn: Binding(get: { player?.fills ?? false }, set: { player?.fill?($0) }))
                    .disabled(player?.fill == nil)
            }
            CommandMenu("Go") {
                ForEach(Array((navigation?.destinations ?? []).enumerated()), id: \.element) { index, destination in
                    Button(title(destination)) { navigation?.go(destination) }
                        .keyboardShortcut(index < 9 ? KeyboardShortcut(KeyEquivalent(Character(String(index + 1)))) : nil)
                }
                Divider()
                Button("Search") { navigation?.search() }
                    .keyboardShortcut("f")
                    .disabled(navigation == nil)
            }
            PlaybackMenu()
            CommandGroup(replacing: .appSettings) {
                // In the system item's place, which left for the Settings app: Kinofin's own, under the same name and key.
                Button("Kinofin Settings…", systemImage: "gear") { navigation?.settings?() }
                    .keyboardShortcut(",")
                    .disabled(navigation?.settings == nil)
            }
        }
    }

    private func title(_ destination: TouchNavigation.Destination) -> String {
        switch destination {
        case .tab(.home): "Home"
        case .tab(.library): "Library"
        case .libraryRow(let kind): LibraryLink(kind).title
        case .tab(.downloads): "Downloads"
        case .tab(.search): "Search"
        }
    }
}

private struct PlaybackMenu: Commands {
    @FocusedValue(\.touchPlayer) private var commands
    private var player: TouchPlayerModel? { commands?.player }
    @AppStorage(Preferences.Key.seekStep.rawValue) private var savedSeekSeconds: Int?
    @AppStorage(Preferences.Key.bigSeekStep.rawValue) private var bigSeekSeconds = Preferences.Default.bigSeekStep
    private var seekSeconds: Int {
        // Keep the command labels up to date when Settings writes the value.
        _ = savedSeekSeconds
        return max(Preferences.shared.seekStep, 1)
    }
    private var big: Int { PlaybackSettingsPresentation.bigStep(bigSeekSeconds, step: seekSeconds) }

    var body: some Commands {
        CommandMenu("Playback") {
            Group {
                Button(player?.showsPlaying == true ? "Pause" : "Play") { player?.togglePlayback() }
                    .keyboardShortcut(.space, modifiers: [])
                Divider()
                Group {
                    Button("Back \(seekSeconds) Seconds") { seek(-seekSeconds) }
                        .keyboardShortcut(.leftArrow, modifiers: [])
                    Button("Forward \(seekSeconds) Seconds") { seek(seekSeconds) }
                        .keyboardShortcut(.rightArrow, modifiers: [])
                    Button("Back \(big) Seconds") { seek(-big) }
                        .keyboardShortcut(.leftArrow, modifiers: .shift)
                    Button("Forward \(big) Seconds") { seek(big) }
                        .keyboardShortcut(.rightArrow, modifiers: .shift)
                }
                // A TV channel has nowhere to skip to, and no chapters below.
                .disabled(player?.isLive == true)
                Button("Previous Chapter") { player?.chapter(-1) }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .shift])
                    .disabled(player?.chapterStarts.isEmpty != false)
                Button("Next Chapter") { player?.chapter(1) }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .shift])
                    .disabled(player?.chapterStarts.isEmpty != false)
                Button("Previous Episode") { if let previous { player?.session.play(previous) } }
                    .disabled(previous == nil)
                Button(player?.nextEpisode.map(SkipLabels.next) ?? "Next Episode") { if let next = player?.nextEpisode { player?.session.play(next) } }
                    .disabled(player?.nextEpisode == nil)
                Divider()
                Button(showsSubtitles ? "Hide Subtitles" : "Show Subtitles") { player?.toggleSubtitles() }
                .keyboardShortcut("c", modifiers: [])
                .disabled(!hasTrack(.subtitle))
                Button("Next Subtitle Track") { player?.nextSubtitle() }
                .keyboardShortcut("s", modifiers: [])
                .disabled(!hasTrack(.subtitle))
                Button("Next Audio Track") { player?.nextAudio() }
                .keyboardShortcut("a", modifiers: [])
                .disabled((player?.streams.count { $0.type == .audio } ?? 0) < 2)
                Divider()
                Button("Playback Info") { commands?.info?() }
                    .keyboardShortcut("i")
                    .disabled(commands?.info == nil)
            }.disabled(player == nil)
        }
    }

    private func seek(_ seconds: Int) { player?.seek(by: Double(seconds)) }
    private func hasTrack(_ type: StreamKind) -> Bool { player?.hasTrack(type) == true }

    private var showsSubtitles: Bool {
        guard let player else { return false }
        return player.streams.contains { $0.index == player.subtitleIndex && $0.type == .subtitle && $0.isForced != true }
    }

    private var previous: BaseItem? { player.flatMap { UpNext.previous(before: $0.item, in: $0.episodes) } }
}
#endif
