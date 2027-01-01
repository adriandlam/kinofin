import KinofinKit
@testable import KinofinModels
import SwiftUI
import Testing

@testable import KinofinUI

extension ItemMenu {
    /// Every entry, each once.
    static let allEntries: [ItemMenuEntry] = [
        .play, .shuffle, .resume, .playFromBeginning, .playFrom([]), .trailer, .openWith, .markWatched, .markUnwatched,
        .addFavorite, .removeFavorite, .forgetTracks, .addToPlaylist, .removeFromPlaylist, .addToWatchlist,
        .removeFromWatchlist, .rateOnTrakt, .goToShow, .getInfo, .openInJellyfin, .download([]), .pauseDownload,
        .resumeDownload, .stopDownload, .removeDownload, .showInFinder, .downloadNow, .markEpisodes(season),
    ]
    static let season = EpisodesMark(title: "Mark Season 2 as Watched", detail: "Season 2, 10 episodes", played: true, episodes: [])
}

/// Every title action and every player action has a menu item, under one name everywhere, and no two menu-bar keys
/// collide (Playback's only work while the player is open, when the Title menu is off).
@Test func menuCoverage() {
    let names: [ItemMenuEntry: String] = [
        .play: "Play", .shuffle: "Shuffle", .resume: "Resume", .playFromBeginning: "Play from Beginning", .playFrom([]): "Play From",
        .trailer: "Watch Trailer", .openWith: "Open With", .markWatched: "Mark as Watched", .markUnwatched: "Mark as Unwatched",
        .addFavorite: "Add to Favorites", .removeFavorite: "Remove from Favorites", .addToPlaylist: "Add to Playlist",
        .removeFromPlaylist: "Remove from Playlist", .goToShow: "Go to Show",
        .getInfo: "Get Info", .openInJellyfin: "Open in Jellyfin",
        .forgetTracks: "Forget Track Choices for This Show",
        .addToWatchlist: "Add to Watchlist", .removeFromWatchlist: "Remove from Watchlist",
        .rateOnTrakt: "Rate",
        .download([]): "Download", .pauseDownload: "Pause Download", .resumeDownload: "Resume Download",
        .stopDownload: "Stop Download", .removeDownload: "Remove Download", .showInFinder: "Show in Finder",
        .downloadNow: "Download Now", .markEpisodes(ItemMenu.season): "Mark Season 2 as Watched",
    ]
    #expect(Set(ItemMenu.allEntries) == Set(names.keys))
    for entry in ItemMenu.allEntries { #expect(ItemMenuRule.title(entry) == names[entry]) }
    #expect(ItemMenu.shortcut(.play) == KeyboardShortcut("p") && ItemMenu.shortcut(.resume) == KeyboardShortcut("p"))
    #expect(ItemMenu.shortcut(.markWatched) == KeyboardShortcut("u", modifiers: [.command, .shift]))
    #expect(ItemMenu.shortcut(.addFavorite) == KeyboardShortcut("l") && ItemMenu.shortcut(.getInfo) == KeyboardShortcut("i"))

    let actions = PlayerAction.menu(step: 5, bigStep: 20, playing: true).map(\.action)
    for action: PlayerAction in [
        .toggle, .seek(-5), .seek(5), .seek(-20), .seek(20), .chapter(-1), .chapter(1), .speed(-1), .speed(1), .normalSpeed, .subtitleDelay(-1), .subtitleDelay(1), .audioDelay(-1), .audioDelay(1), .volume(0.1),
        .volume(-0.1), .pictureInPicture, .fullScreen, .toggleSubtitles, .cycleSubtitles, .cycleAudio, .info, .escape,
    ] {
        #expect(actions.contains(action), "\(action)")
    }
    // Each group ends where its divider goes; Quality, a submenu without a key, sits in the last, above Playback Info.
    let menu = PlayerAction.menu(step: 5, bigStep: 20, playing: true)
    #expect(PlayerAction.dividers.map { menu[$0].action } == [.toggle, .chapter(1), .normalSpeed, .mute, .fullScreen, .audioDelay(1)])
    #expect(menu[PlayerAction.dividers[PlayerAction.dividers.count - 1] + 1].action == .info)
    // Reduce Loud Sounds is a toggle without a key, placed after Audio Later, which keeps the group's divider.
    #expect(!actions.contains(.reduceLoudSounds))
    #expect(!actions.contains { if case .quality = $0 { true } else { false } })
    #expect(PlayerFocus(playing: true, step: 5, bigStep: 20, perform: { _ in }).allows(.quality(.limit(8_000_000))))
    // No two Playback keys are the same.
    let keys = PlayerAction.menu(step: 5, bigStep: 20, playing: true).map { "\($0.key.character)/\($0.modifiers.rawValue)" }
    #expect(Set(keys).count == keys.count, "\(keys)")
    // View's zoom keys work while the player is open, beside Playback's.
    let zoom = PlayerAction.zoomMenu.map { "\($0.key.character)/\($0.modifiers.rawValue)" }
    #expect(Set(keys).isDisjoint(with: zoom))

    // One key per command outside Playback: Title's (alternatives share one), Go's, View's, and the app's own.
    let title = Set([ItemMenuEntry.play, .markWatched, .addFavorite, .getInfo].compactMap(ItemMenu.shortcut).map(KeyName.init))
    let others = AppCommands.shortcuts.map(KeyName.init)
    #expect(Set(others).count == others.count)
    #expect(title.isDisjoint(with: others))
}

private struct KeyName: Hashable {
    let key: String
    let modifiers: Int
    init(_ shortcut: KeyboardShortcut) {
        key = String(shortcut.key.character)
        modifiers = shortcut.modifiers.rawValue
    }
}

/// What can't act is dimmed: subtitles where there are none, and the next audio track with only one.
@Test func trackCommandsNeedATrack() {
    let none = PlayerFocus(playing: true, step: 5, bigStep: 20, hasSubtitles: false, hasOtherAudio: false, perform: { _ in })
    #expect(!none.allows(.toggleSubtitles) && !none.allows(.cycleSubtitles) && !none.allows(.cycleAudio))
    let some = PlayerFocus(playing: true, step: 5, bigStep: 20, perform: { _ in })
    #expect(some.allows(.toggleSubtitles) && some.allows(.cycleSubtitles) && some.allows(.cycleAudio))
}

/// A channel has no length to move in and no speed; the rest of the menu is a film's.
@Test func aChannelsPlaybackMenu() {
    let film = PlayerFocus(playing: true, step: 5, bigStep: 20, chapters: true, mpvAvailable: true, perform: { _ in })
    var channel = film
    channel.live = true
    let gone: [PlayerAction] = [
        .seek(5), .seek(-20), .to(30), .chapter(1), .chapter(-1), .speed(1), .normalSpeed, .switchEngine,
    ]
    #expect(gone.allSatisfy(film.allows) && !gone.contains(where: channel.allows))
    let kept: [PlayerAction] = [
        .toggle, .volume(0.1), .mute, .fullScreen, .info, .escape, .close, .fill, .floatOnTop, .sleep(.minutes(15)),
        .quality(.original),
    ]
    #expect(kept.allSatisfy(channel.allows))
}
