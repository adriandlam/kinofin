import AVFoundation
import Foundation
@testable import KinofinKit
import KinofinModels
import KinofinTestSupport
import SwiftUI
import Testing

@testable import KinofinUI

private func title(_ id: String, _ name: String) -> MergedItem {
    MergedItem(id: id, copies: [ItemCopy(serverID: "s1", item: BaseItem(id: id, name: name, serverID: "s1", type: "Movie"))])
}

private let resume = CommandAction(id: "resume", title: "Resume", detail: "S4, E7", symbol: "play.fill") {}
private let watched = CommandAction(id: "watched", title: "Mark as Watched", symbol: "checkmark.circle") {}
private let goTo: [CommandRow] = [.goTo(.home, shortcut: "⌘1"), .goTo(.movies, shortcut: "⌘3"), .openSettings]

/// Nothing typed: the open page's actions under its title, then Continue Watching, then Go To.
@MainActor @Test func emptyOrder() {
    let sections = CommandBarModel.sections(
        query: "", pageTitle: "Invincible", actions: [resume, watched], continueWatching: [title("a", "Amélie")], goTo: goTo, titles: [])
    #expect(sections.map(\.title) == ["Invincible", "Continue Watching", "Go To"])
    #expect(sections[0].rows == [.action(resume), .action(watched)])
    #expect(sections[2].rows == goTo)
}

/// Typed: what's here matches first, prefix before contains, then the servers' titles, then Show All Results.
@MainActor @Test func showAllLast() {
    let sections = CommandBarModel.sections(
        query: "mo", pageTitle: nil, actions: [resume, watched], continueWatching: [], goTo: goTo,
        titles: [title("m1", "Moonrise"), title("m2", "The Mole")])
    let rows = sections.flatMap(\.rows)
    #expect(rows.first == .goTo(.movies, shortcut: "⌘3"))
    #expect(rows.contains(.title(title("m1", "Moonrise"))))
    #expect(rows.last == .showAll("mo"))
}

/// A title already offered from Continue Watching isn't offered twice when the servers find it too.
@MainActor @Test func typedFindsContinueWatching() {
    let amelie = title("a", "Amélie")
    let sections = CommandBarModel.sections(
        query: "amelie", pageTitle: nil, actions: [], continueWatching: [amelie], goTo: goTo, titles: [amelie])
    #expect(sections.flatMap(\.rows) == [.title(amelie), .showAll("amelie")])
}

@MainActor @Test(arguments: ["up next", "continue watching"])
func typingTheShelfNameFindsContinueWatching(_ query: String) {
    let item = title("a", "Amélie")
    let sections = CommandBarModel.sections(
        query: query, pageTitle: nil, actions: [], continueWatching: [item], goTo: goTo, titles: [item])
    #expect(sections.first?.title == "Continue Watching")
    #expect(sections.flatMap(\.rows) == [.title(item), .showAll(query)])
}

/// The command bar keeps inside a short window: 440 pt of rows in a 900 pt window, fewer at the smallest.
@MainActor @Test func commandBarFitsAShortWindow() {
    #expect(CommandBar.listHeight(window: 900, top: 160) == 440)
    #expect(CommandBar.listHeight(window: 600, top: 108) == 400)
    // The field, the rows and the 40 pt under them end at the window's bottom.
    #expect(108 + 52 + CommandBar.listHeight(window: 600, top: 108) + 40 == 600)
}

private func track(_ id: String, _ label: String, checked: Bool = false) -> CommandAction {
    CommandAction(id: id, title: label, symbol: "", checked: checked) {}
}
private let subtitles = [track("sub-off", "Off", checked: true), track("sub-3", "English"), track("sub-4", "French"), track("sub-5", "German")]
private let oneAudio = [track("audio-1", "English", checked: true)]
private let playFrom = CommandAction(id: "copy-2", title: "Play From", detail: "4K Home", symbol: "server.rack") {}
private let changeSubtitles = CommandBarModel.trackLists(subtitles: subtitles, audio: oneAudio)[0]

/// In the player, with nothing typed: one Change Subtitles row, not a row for every track (owner, 2026-12-06:
/// "instead of so many options like this should be like Change subtitle language with an arrow"). Change Audio only
/// when there is a choice.
@MainActor @Test func theBarListsOneSubtitlesRowNotEveryTrack() {
    #expect(changeSubtitles.title == "Change Subtitles" && changeSubtitles.detail == "Off" && changeSubtitles.list?.title == "Subtitles")
    #expect(CommandBarModel.trackLists(subtitles: subtitles, audio: oneAudio).count == 1)
    let both = CommandBarModel.trackLists(subtitles: subtitles, audio: oneAudio + [track("audio-2", "Commentary")])
    #expect(both.map(\.title) == ["Change Subtitles", "Change Audio"] && both[1].detail == "English")
    let sections = CommandBarModel.sections(
        query: "", pageTitle: "Invincible", actions: [changeSubtitles, playFrom], continueWatching: [], goTo: goTo, titles: [])
    #expect(sections[0].rows == [.action(changeSubtitles), .action(playFrom)])
}

/// Change Subtitles opens the tracks in the bar, the one playing checked; typing narrows them.
@MainActor @Test func choosingChangeSubtitlesShowsTheTracks() async throws {
    let page = CommandBarModel.sections(
        query: "", pageTitle: "Invincible", actions: [changeSubtitles, playFrom], continueWatching: [], goTo: goTo, titles: [],
        opened: changeSubtitles)
    #expect(page.map(\.title) == ["Subtitles"])
    let rows = page.flatMap(\.rows)
    #expect(rows.map(\.name) == ["Off", "English", "French", "German"])
    #expect(rows == subtitles.map(CommandRow.action))
    #expect(rows.compactMap { if case .action(let a) = $0, a.checked { a.title } else { nil } } == ["Off"])
    let typed = CommandBarModel.sections(
        query: "fr", pageTitle: nil, actions: [], continueWatching: [], goTo: goTo, titles: [], opened: changeSubtitles)
    #expect(typed.flatMap(\.rows).map(\.name) == ["French"])

    // Chosen, the row opens its page and the bar stays, on the track playing.
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    library.toggleCommandBar()
    let bar = try #require(library.commandBar)
    bar.run(.action(changeSubtitles), play: false) {}
    #expect(bar.opened == changeSubtitles && library.commandBar === bar)
}

/// Escape (or ←, or Delete in the empty field) goes back to the main list, with what was typed there and the row that
/// opened the page highlighted; Escape again closes.
@MainActor @Test func escapeGoesBackThenCloses() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    let bar = CommandBarModel(library: library)
    bar.query = "sub"
    bar.run(.action(changeSubtitles), play: false) {}
    #expect(bar.opened == changeSubtitles && bar.query == "")
    bar.query = "fr"
    #expect(bar.back())
    #expect(bar.opened == nil && bar.query == "sub")
    #expect(!bar.back())
}

/// Typed in the main list, a track is still found by its name, and runs at once; the name of the kind finds the one
/// row that opens them all, not every track. Both words find it too: "subtitles fr".
@MainActor @Test func typingStillFindsATrack() {
    var ran: [String] = []
    let french = CommandAction(id: "sub-4", title: "French", symbol: "") { ran.append("French") }
    let parent = CommandBarModel.trackLists(subtitles: [subtitles[0], french], audio: oneAudio)[0]
    func rows(_ query: String) -> [CommandRow] {
        CommandBarModel.sections(query: query, pageTitle: nil, actions: [parent, playFrom], continueWatching: [], goTo: goTo, titles: [])
            .flatMap(\.rows)
    }
    guard case .action(let found)? = rows("french").first else { Issue.record("no row for french"); return }
    #expect(found.title == "Subtitles" && found.detail == "French" && found.symbol == "captions.bubble" && found.list == nil)
    #expect(rows("subtitles fr").first == .action(found))
    found.run()
    #expect(ran == ["French"])
    #expect(rows("sub") == [.action(parent), .showAll("sub")])
    // The track playing is beside the row, not its name: typing it finds the track.
    let playingEnglish = CommandBarModel.trackLists(subtitles: [track("sub-3", "English", checked: true)], audio: [])[0]
    let english = CommandBarModel.sections(query: "english", pageTitle: nil, actions: [playingEnglish], continueWatching: [], goTo: goTo, titles: [])
    #expect(english.flatMap(\.rows).map(\.id) == ["action/subtitles/sub-3", "all"])
}

/// Typing in a page narrows its tracks only: the servers aren't asked for "fr", and the main list's search is still
/// there, unchanged, when the page closes.
@MainActor @Test func typingInAPageLeavesTheSearchAlone() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    let bar = CommandBarModel(library: library)
    bar.query = "sub"
    bar.run(.action(changeSubtitles), play: false) {}
    bar.query = "fr"
    #expect(bar.search.text == "sub")
    #expect(bar.back())
    #expect(bar.search.text == "sub")
}

/// Something that can't be taken back asks first, in the bar: the row opens its question with one red answer, so it
/// takes Return twice. Typing never finds the answer from the main list, and only the answer runs it.
@MainActor @Test func aQuestionAsksInTheBar() async throws {
    var ran = 0
    let signOut = CommandAction(id: "trakt-sign-out", title: "Sign Out of Trakt", symbol: "rectangle.portrait.and.arrow.right") { ran += 1 }
    let asking = CommandAction.confirming(signOut, question: "Sign Out of Trakt?")
    #expect(asking.title == "Sign Out of Trakt…" && !asking.destructive)
    let typed = CommandBarModel.sections(query: "sign out", pageTitle: nil, actions: [], global: [asking], continueWatching: [], goTo: goTo, titles: [])
    #expect(typed.flatMap(\.rows) == [.action(asking), .showAll("sign out")])

    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    library.toggleCommandBar()
    let bar = try #require(library.commandBar)
    bar.run(.action(asking), play: false) {}
    #expect(ran == 0 && library.commandBar === bar && bar.opened == asking)
    // The question is the field's: no heading repeats it.
    let page = CommandBarModel.sections(
        query: "", pageTitle: nil, actions: [], global: [asking], continueWatching: [], goTo: goTo, titles: [], opened: asking)
    #expect(bar.placeholder == "Sign Out of Trakt?" && page.map(\.title) == [nil])
    let rows = page.flatMap(\.rows)
    guard case .action(let answer)? = rows.first, rows.count == 1 else { Issue.record("no answer"); return }
    #expect(answer.title == "Sign Out of Trakt" && answer.destructive && bar.selection == 0)
    bar.run(.action(answer), play: false) {}
    #expect(ran == 1 && library.commandBar == nil)
}

/// Rows for anywhere wait to be typed: with nothing typed only the page's own and Go To show.
@MainActor @Test func globalRowsAreTypedOnly() {
    let anywhere = CommandAction(id: "switch", title: "Switch User", symbol: "person.2") {}
    let empty = CommandBarModel.sections(query: "", pageTitle: nil, actions: [watched], global: [anywhere], continueWatching: [], goTo: goTo, titles: [])
    #expect(!empty.flatMap(\.rows).contains(.action(anywhere)))
    let typed = CommandBarModel.sections(query: "switch", pageTitle: nil, actions: [watched], global: [anywhere], continueWatching: [], goTo: goTo, titles: [])
    #expect(typed.flatMap(\.rows).first == .action(anywhere))
}

/// A library with no servers, and a player for `item` that opens nothing.
@MainActor private func playing(_ item: BaseItem, folder: URL) -> (LibraryModel, PlayerModel) {
    let transport = FakeTransport { request in
        request.url?.path.hasSuffix("/PlaybackInfo") == true ? (200, Fixture.data("playbackinfo-remux.json")) : (204, Data())
    }
    let library = makeLibrary(
        accounts: AccountStore(
            file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain(), service: "t")),
        identity: ClientIdentity(deviceID: "D1", deviceName: "Den"), transport: transport,
        cache: HomeCache(file: folder.appending(path: "home.json")),
        imageCache: DiskImageCache(directory: folder.appending(path: "images")))
    let client = JellyfinClient(
        baseURL: URL(string: "https://a.example.com")!, identity: ClientIdentity(deviceID: "D1", deviceName: "Den"), token: "T",
        userID: "u1", transport: transport)
    let copy = PlayableCopy(serverID: "s1", serverName: "home", itemID: item.id, source: MediaSource(id: "m1", container: "mkv"))
    library.playing = LibraryModel.PlayRequest(item: item, copy: copy, start: .resume(nil))
    let model = PlayerModel(
        copy: copy, client: client, start: .resume(nil), title: item.name, item: item,
        prefs: Preferences(defaults: testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)")!),
        sleep: { _ in try await Task.sleep(for: .seconds(3600)) }, makePlayer: { _ in AVPlayer() })
    return (library, model)
}

/// Closed, the player leaves ⌘K: no section under its title and none of its rows. Minimised to Picture in Picture it
/// still plays, so it stays until then (owner: the bar still showed the episode after it closed, 2026-12-06).
@MainActor @Test func aClosedPlayerLeavesTheCommandBar() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, model) = playing(BaseItem(id: "e7", name: "Pilot", serverID: "s1", type: "Episode"), folder: folder)
    library.activePlayer = model
    library.playerMinimized = true
    #expect(CommandBarModel(library: library).sections.first?.title == "Pilot")
    library.closePlayer()
    let sections = CommandBarModel(library: library).sections
    #expect(!sections.contains { $0.title == "Pilot" })
    #expect(!sections.flatMap(\.rows).contains { $0.id == "action/subtitles" || $0.id == "action/audio" })
}

/// The player on screen, closed, is let go: neither the Space key's monitor nor a closure it handed out holds it.
@MainActor @Test func aClosedPlayerIsLetGo() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    weak var released: PlayerModel?
    do {
        let (library, model) = playing(BaseItem(id: "e7", name: "Pilot", serverID: "s1", type: "Episode"), folder: folder)
        released = model
        let (host, window) = offscreen(PlayerView(model: model, close: {}).environment(library), size: CGSize(width: 640, height: 360))
        host.layoutSubtreeIfNeeded()
        await waitUntil { library.activePlayer === model && model.player != nil }
        library.closePlayer()
        window.contentView = nil
        // As the app takes it away: the view is told it left, then goes.
        await waitUntil { model.onQuality == nil }
    }
    await waitUntil { released == nil }
}

/// ⌘K, "pip", Return: Picture in Picture from the bar, as from P (owner, 2026-12-06: "should be able to do everything
/// in the app with just command bar"). The row wears its key; in Picture in Picture it leaves it; mpv offers none.
@MainActor @Test func pictureInPictureFromTheBar() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, model) = playing(BaseItem(id: "m1", name: "Heat", serverID: "s1", type: "Movie"), folder: folder)
    library.activePlayer = model
    var performed: [PlayerAction] = []
    var floating = false
    var engine = Engine.avPlayer
    model.focus = {
        PlayerFocus(playing: true, step: 5, bigStep: 20, pictureInPicture: floating, engine: engine) { performed.append($0) }
    }
    func first(_ query: String) -> CommandAction? {
        let bar = CommandBarModel(library: library)
        bar.query = query
        guard case .action(let action)? = bar.rows.first else { return nil }
        return action
    }
    let pip = try #require(first("pip"))
    #expect(pip.title == "Picture in Picture" && pip.symbol == "pip.enter" && pip.shortcut == "P")
    #expect(first("mini")?.id == pip.id && first("picture")?.id == pip.id)

    library.toggleCommandBar()
    let bar = try #require(library.commandBar)
    bar.run(.action(pip), play: false) {}
    #expect(performed == [.pictureInPicture] && library.commandBar == nil)

    floating = true
    #expect(first("pip")?.title == "Exit Picture in Picture" && first("pip")?.symbol == "pip.exit")
    #expect(first("pip")?.shortcut == "P")
    // Back in the library while it floats, P is the search field's letter: the row claims no key it doesn't have.
    library.playerMinimized = true
    #expect(first("pip")?.title == "Exit Picture in Picture" && first("pip")?.shortcut == nil)
    engine = .mpv
    #expect(first("pip") == nil)
}

/// A page open on the player's tracks follows the player: closed under it, the page holds none of its old rows to run.
@MainActor @Test func anOpenPageLetsAClosedPlayersTracksGo() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, model) = playing(BaseItem(id: "m1", name: "Heat", serverID: "s1", type: "Movie"), folder: folder)
    library.activePlayer = model
    library.toggleCommandBar()
    let bar = try #require(library.commandBar)
    let change = try #require(bar.rows.first { $0.id == "action/subtitles" })
    bar.run(change, play: false) {}
    #expect(bar.rows.map(\.name) == ["Off"])
    library.closePlayer()
    #expect(bar.opened != nil && bar.rows.isEmpty)
}

/// Nothing typed, the page offers at most eight of its rows; typing finds the rest.
@MainActor @Test func emptyShowsAtMostEightContextRows() {
    let many = (1...12).map { CommandAction(id: "a\($0)", title: "Action \($0)", symbol: "circle") {} }
    let empty = CommandBarModel.sections(query: "", pageTitle: "Heat", actions: many, continueWatching: [], goTo: goTo, titles: [])
    #expect(empty[0].rows.count == 8)
    let typed = CommandBarModel.sections(query: "action 12", pageTitle: "Heat", actions: many, continueWatching: [], goTo: goTo, titles: [])
    #expect(typed.flatMap(\.rows).first?.id == "action/a12")
}

/// A player with Quality's rows, chapters and subtitles on, mpv or not, its actions recorded.
@MainActor private func playerBar(_ folder: URL, engine: Engine = .avPlayer, performed: @escaping (PlayerAction) -> Void = { _ in })
    -> (LibraryModel, PlayerModel)
{
    let (library, model) = playing(BaseItem(id: "m1", name: "Heat", serverID: "s1", type: "Movie"), folder: folder)
    library.activePlayer = model
    model.focus = {
        PlayerFocus(
            playing: true, step: 5, bigStep: 20, chapters: true, chapterList: [(0, "Low Tide"), (600, "The Keeper")], currentChapter: 1,
            subtitles: true, sleep: .minutes(30), sleepLabel: "23 min", movie: true,
            quality: .limit(20_000_000),
            qualityRows: [
                QualityRow(quality: .original, title: "Original"),
                QualityRow(quality: .limit(20_000_000), title: "20 Mbps"),
            ],
            zoom: 1.5, engine: engine, mpvAvailable: true, dolbyAudio: true, playPreviousEpisode: {}, perform: performed)
    }
    return (library, model)
}

/// Every row's name, a list's rows as typing finds them ("Zoom" "Zoom In"), each with its key.
@MainActor private func everyRow(_ library: LibraryModel) -> [(title: String, shortcut: String?)] {
    let bar = CommandBarModel(library: library)
    let (shown, typed) = bar.here
    return (shown + typed).flatMap { action in
        [(action.title, action.shortcut)] + (action.list?.rows() ?? []).map { ($0.title, $0.shortcut) }
    }
}

/// The bar does all the Playback menu does, and View's zoom, each row with the menu's key (owner, 2026-12-06: "should
/// be able to do everything in the app with just command bar like changing quality"). mpv's rows when mpv plays.
@MainActor @Test func everyPlaybackEntryHasABarRow() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    // The library holds its player weakly: each is kept here.
    let (avLibrary, avPlayer) = playerBar(folder), (mpvLibrary, mpvPlayer) = playerBar(folder, engine: .mpv)
    let rows = withExtendedLifetime((avPlayer, mpvPlayer)) { everyRow(avLibrary) + everyRow(mpvLibrary) }
    let entries = PlayerAction.menu(step: 5, bigStep: 20, playing: true) + PlayerAction.zoomMenu
    for entry in entries {
        let row = rows.first { $0.title == entry.title }
        #expect(row?.shortcut == KeyLabel.text(entry.key, entry.modifiers), "\(entry.title)")
    }
    let titles = Set(rows.map(\.title))
    for title in ["Change Quality", "20 Mbps", "Change Speed", "1.25×", "Sleep Timer", "End of Movie", "Float on Top", "Reduce Loud Sounds", "Play with mpv", "Play with AVPlayer", "Zoom", "Chapters", "The Keeper"] {
        #expect(titles.contains(title), "\(title)")
    }
    let here = withExtendedLifetime(avPlayer) { CommandBarModel(library: avLibrary).here }
    for symbol in Set((here.shown + here.typed).map(\.symbol)) where !symbol.isEmpty {
        #expect(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil, "\(symbol)")
    }
}

/// Nothing typed, the player offers what it is mostly asked for; the rest of the menu waits to be typed.
@MainActor @Test func thePlayersMostAskedComeFirst() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, model) = playerBar(folder)
    defer { withExtendedLifetime(model) {} }
    let bar = CommandBarModel(library: library)
    #expect(bar.sections[0].rows.compactMap { if case .action(let a) = $0 { a.title } else { nil } } == [
        "Pause", "Change Subtitles", "Change Quality", "Picture in Picture", "Change Speed", "Sleep Timer", "Full Screen",
    ])
    bar.query = "back 5"
    guard case .action(let back)? = bar.rows.first else { Issue.record("no Back 5 Seconds"); return }
    #expect(back.title == "Back 5 Seconds" && back.shortcut == "←")
}

/// Quality, Speed and Sleep Timer open in the bar, the choice checked beside the row; a row runs the player's own.
@MainActor @Test func qualitySpeedAndSleepFromTheBar() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    var performed: [PlayerAction] = []
    let (library, model) = playerBar(folder) { performed.append($0) }
    let bar = CommandBarModel(library: library)
    func row(_ id: String) -> CommandAction? { bar.here.shown.first { $0.id == id } }
    let quality = try #require(row("quality"))
    #expect(quality.detail == "20 Mbps" && quality.list?.rows().first(where: \.checked)?.title == "20 Mbps")
    quality.list?.rows().first { $0.title == "Original" }?.run()
    let sleep = try #require(row("sleep"))
    #expect(sleep.detail == "23 min" && sleep.list?.rows().map(\.title).first == "Off")
    sleep.list?.rows().first?.run()
    #expect(performed == [.quality(.original), .sleep(nil)])
    let speed = try #require(row("speed"))
    #expect(speed.detail == "Normal" && speed.list?.rows().map(\.title) == ["0.5×", "0.75×", "Normal", "1.25×", "1.5×", "1.75×", "2×"])
    speed.list?.rows().first { $0.title == "1.5×" }?.run()
    #expect(model.speed == 1.5)
    // Typed, one step: "quality orig" is Original.
    bar.query = "quality orig"
    guard case .action(let original)? = bar.rows.first else { Issue.record("no Original"); return }
    #expect(original.title == "Quality" && original.detail == "Original")
}

/// A channel has no length and no end: nothing that moves in it, no speed, and a timer in minutes alone.
@MainActor @Test func aChannelsCommands() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let channel = BaseItem(id: "c1", name: "Harbour News", serverID: "s1", type: .channel)
    let (library, model) = playing(channel, folder: folder)
    library.activePlayer = model
    model.focus = {
        PlayerFocus(
            playing: true, step: 5, bigStep: 20, hasSubtitles: false, hasOtherAudio: false, quality: .original,
            qualityRows: [QualityRow(quality: .original, title: "Original")], engine: .mpv, mpvAvailable: true,
            live: true, perform: { _ in })
    }
    let shown = CommandBarModel(library: library).here.shown.map(\.title)
    #expect(shown == ["Pause", "Change Quality", "Sleep Timer", "Full Screen"])
    let titles = everyRow(library).map(\.title)
    for title in ["15 Minutes", "Mute", "Playback Info", "Float on Top", "Close Player"] {
        #expect(titles.contains(title), "\(title)")
    }
    let gone = [
        "Speed", "Slower", "Faster", "1.5×", "End of", "Back", "Forward", "Chapter", "Subtitle", "Audio Track",
        "Play with", "Episode", "Play From",
    ]
    for title in titles { #expect(!gone.contains { title.contains($0) }, "\(title)") }
}

/// Close Player closes, whatever is open: Esc's key, but not Esc, which would put a panel away first.
@MainActor @Test func closePlayerFromTheBarCloses() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    var performed: [PlayerAction] = []
    let (library, model) = playerBar(folder) { performed.append($0) }
    defer { withExtendedLifetime(model) {} }
    let bar = CommandBarModel(library: library)
    bar.query = "close player"
    guard case .action(let close)? = bar.rows.first else { Issue.record("no Close Player"); return }
    #expect(close.shortcut == "Esc")
    close.run()
    #expect(performed == [.close])
}

/// What is happening now comes first: the Skip button's, Up Next's, the skipped pill's.
@MainActor @Test func theMomentsRowsComeFirst() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, model) = playerBar(folder)
    var next = BaseItem(id: "e3", name: "Pilot", serverID: "s1", type: "Episode")
    (next.indexNumber, next.parentIndexNumber) = (3, 1)
    let rows = CommandBarModel.moments(offer: .offer(to: 90, kind: .intro), upNext: next, skipped: .outro, player: model)
    #expect(rows.map(\.title) == ["Skip Intro", "Play Next Episode", "Watch Credits"])
    #expect(rows[1].detail == "S1, E3")
}

/// A list's name and a choice's, typed with a word between them in the name: "sleep 30" is 30 Minutes, one Return.
@MainActor @Test func sleepThirtyFromTheBar() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, model) = playerBar(folder)
    defer { withExtendedLifetime(model) {} }
    let bar = CommandBarModel(library: library)
    bar.query = "sleep 30"
    guard case .action(let thirty)? = bar.rows.first else { Issue.record("no 30 Minutes"); return }
    #expect(thirty.title == "Sleep Timer" && thirty.detail == "30 Minutes")
}

/// A row run from ⌘K is someone there, as a key is: skipping from the bar for three episodes doesn't ask whether
/// anyone is still watching.
@MainActor @Test func aRowFromTheBarIsSomeoneThere() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, model) = playerBar(folder)
    defer { withExtendedLifetime(model) {} }
    library.toggleCommandBar()
    let bar = try #require(library.commandBar)
    bar.query = "speed 1.5"
    bar.run(try #require(bar.rows.first), play: false) {}
    #expect(model.speed == 1.5 && model.session.attended)
}

/// Minimised to Picture in Picture, the player's window is hidden: the bar offers nothing that acts on it. Full Screen
/// filled the library's window, and Playback Info and Zoom changed what nobody could see.
@MainActor @Test func minimisedOffersNothingForTheHiddenWindow() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, model) = playerBar(folder)
    defer { withExtendedLifetime(model) {} }
    func ids() -> Set<String> {
        let (shown, typed) = CommandBarModel(library: library).here
        return Set((shown + typed).map(\.id))
    }
    #expect(ids().isSuperset(of: ["fullScreen", "info", "zoom"]))
    library.playerMinimized = true
    #expect(ids().isDisjoint(with: ["fullScreen", "info", "zoom"]) && ids().contains("toggle"))
}

private func menuCopy(_ server: String, _ height: Int) -> PlayableCopy {
    PlayableCopy(
        serverID: server, serverName: server == "s1" ? "home" : "edinburgh", itemID: "m-\(server)",
        source: MediaSource(id: "ms-\(server)", container: "mkv", mediaStreams: [MediaStream(type: "Video", index: 0, width: height * 16 / 9, height: height)], size: 4_000_000_000))
}

/// The bar does all a title's menu does, each row with the menu's name and key (owner, 2026-12-06: "should be able to
/// do everything in the app with just command bar"): every entry there is, and a started movie's whole menu.
@MainActor @Test func everyItemMenuEntryHasABarRowWithTheMenuTitleAndSymbol() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    let movie = title("m1", "Heat")
    let copies = [menuCopy("s1", 1080), menuCopy("s2", 2160)]
    let rows = CommandBarModel.titleRows(ItemMenu.allEntries, item: movie, copies: copies, next: nil, library: library)
    for entry in ItemMenu.allEntries {
        let row = try #require(rows.first { $0.id == "\(entry.base)" })
        // A question's row ends in "…", as a menu item that asks does.
        #expect(row.title == ItemMenu.menuTitle(entry))
        #expect(row.symbol == TouchItemMenu.symbol(entry))
        #expect(row.shortcut == ItemMenu.shortcut(entry).map { KeyLabel.text($0.key, $0.modifiers) }, "\(ItemMenuRule.title(entry))")
        #expect(NSImage(systemSymbolName: row.symbol, accessibilityDescription: nil) != nil, "\(ItemMenuRule.title(entry))")
    }
    let menu = ItemMenuRule.entries(for: movie, copies: copies, hasTrailer: true, omit: [], watchlisted: true, download: .available).joined()
    let titles = CommandBarModel.titleRows(Array(menu), item: movie, copies: copies, next: nil, library: library).map(\.title)
    #expect(titles == menu.map { ItemMenu.menuTitle($0) })
}

/// Play From, Open With, Add to Playlist, Rate on Trakt and Download (from more than one copy) open their lists in the
/// bar; typing finds a copy or a rating in one step, never an app (asking the system for them on every key is slow).
@MainActor @Test func aTitlesSubmenusOpenInTheBar() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    let movie = title("m1", "Heat")
    let copies = [menuCopy("s1", 1080), menuCopy("s2", 2160)]
    let entries: [ItemMenuEntry] = [.playFrom(copies), .openWith, .addToPlaylist, .rateOnTrakt, .download(copies)]
    let rows = CommandBarModel.titleRows(entries, item: movie, copies: copies, next: nil, library: library)
    #expect(rows.allSatisfy { $0.list != nil })
    #expect(rows[0].list?.rows().map(\.title) == ["1080p home", "4K edinburgh"])
    #expect(rows[1].list?.flattens == false)
    #expect(rows[2].list?.rows().first?.title == "New Playlist…")
    #expect(rows[3].list?.rows().map(\.title).prefix(2) == ["5  Totally Ninja!", "4.5  Superb"])
    #expect(rows[4].list?.rows().map(\.title) == ["1080p", "4K"] && rows[4].list?.rows().first?.detail == "4 GB from home")
    // One copy: Download downloads it.
    #expect(CommandBarModel.titleRows([.download([copies[0]])], item: movie, copies: [copies[0]], next: nil, library: library)[0].list == nil)

    let typed = CommandBarModel.sections(query: "play from 4k", pageTitle: "Heat", actions: rows, continueWatching: [], goTo: goTo, titles: [])
    guard case .action(let fourK)? = typed.flatMap(\.rows).first else { Issue.record("no 4K"); return }
    #expect(fourK.title == "Play From" && fourK.detail == "4K edinburgh")
    // New Playlist… from the bar asks for the name, as the menu's does.
    rows[2].list?.rows().first?.run()
    #expect(library.newPlaylistFor == movie)
}

/// What can't be taken back asks first in the bar, where Return is quicker than a click: forgetting a show's track
/// choices, stopping or removing a download, and removing a playlist entry.
@MainActor @Test func aTitlesLossesAskFirst() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    let entries: [ItemMenuEntry] = [.forgetTracks, .stopDownload, .removeDownload, .removeFromPlaylist, .markWatched]
    let rows = CommandBarModel.titleRows(entries, item: title("m1", "Heat"), copies: [], next: nil, library: library)
    #expect(rows.map { $0.list?.isQuestion == true } == [true, true, true, true, false])
    #expect(rows[2].list?.title == "Remove Download?")
}

/// A list that isn't searched from the main list is never asked for its rows while typing.
@MainActor @Test func aListThatDoesNotFlattenIsNeverAsked() {
    var asked = 0
    let apps = CommandAction(id: "open-with", title: "Open With", symbol: "arrow.up.forward.app", list: CommandList(title: "Open With", flattens: false) {
        asked += 1
        return [CommandAction(id: "iina", title: "IINA", symbol: "") {}]
    })
    let found = CommandBarModel.sections(query: "iina", pageTitle: nil, actions: [apps], continueWatching: [], goTo: goTo, titles: [])
    #expect(asked == 0 && found.flatMap(\.rows) == [.showAll("iina")])
}

/// On a page, ⌘K offers the page's menu: the movie's, and for a show its next episode's Play and Mark as Watched first.
@MainActor @Test func aPagesMenuIsInTheBar() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    let movie = try #require(library.home?.recentMovies.first { $0.title == "The Long Voyage" })
    await library.detail(movie).load()
    library.open(movie)
    let moviePage = CommandBarModel(library: library).sections[0]
    #expect(moviePage.title == "The Long Voyage")
    #expect(moviePage.rows.compactMap { if case .action(let a) = $0 { a.title } else { nil } }.prefix(3) == ["Play", "Play From", "Watch Trailer"])

    let show = try #require(library.home?.recentShows.first { $0.title == "Harbour Lights" })
    await library.detail(show).load()
    library.open(show)
    let showRows = CommandBarModel(library: library).here.shown
    #expect(showRows.prefix(2).map(\.title) == ["Resume", "Mark S4, E7 as Watched"] && showRows[0].detail == "S4, E7")
    #expect(showRows.contains { $0.title == "Play from Beginning" })
    #expect(showRows.contains { $0.title == TouchItemMenu.removeFromContinueWatchingTitle })
    #expect(showRows.contains { $0.title == "Mark as Watched" && $0.detail == nil })
}

/// Minimised to Picture in Picture, the window shows the library: on a title's page, ⌘K offers that page's menu, as
/// the Title menu does, and the player's rows after it, found by typing.
@MainActor @Test func minimisedOnAPageOffersThePage() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (library, model) = playerBar(folder)
    defer { withExtendedLifetime(model) {} }
    library.path = [.item(title("m2", "Ronin"))]
    #expect(CommandBarModel(library: library).here.shown.first?.id == "toggle")
    library.playerMinimized = true
    let bar = CommandBarModel(library: library)
    #expect(bar.sections.first?.title == "Ronin")
    #expect(bar.here.shown.first?.title == "Play")
    bar.query = "pause"
    guard case .action(let pause)? = bar.rows.first else { Issue.record("no Pause"); return }
    #expect(pause.id == "toggle")
}

/// A row's title, for comparing a section's rows.
private func titles(_ rows: [CommandRow]) -> [String] {
    rows.compactMap { if case .action(let a) = $0 { a.title } else { nil } }
}

/// Every Settings pane from ⌘K, typed by what is on it: Settings opens on that pane (owner, 2026-12-06: "should be able
/// to do everything in the app with just command bar"). With nothing typed, only Go To's Settings.
@MainActor @Test func everySettingsPaneFromTheBar() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    let asked: [(String, SettingsPane)] = [
        ("spoilers", .general), ("server address", .servers), ("hide watched", .home), ("hide library", .libraries), ("default quality", .playback), ("night audio", .playback), ("remove watched", .downloads),
        ("sdh", .languages), ("caption style", .subtitles), ("seerr", .integrations),
    ]
    for (query, pane) in asked {
        app.toggleCommandBar()
        let bar = try #require(library.commandBar)
        bar.query = query
        let row = try #require(bar.rows.first)
        #expect(row.id == "action/settings-\(pane.rawValue)", "\(query)")
        var opened = 0
        bar.run(row, play: false) { opened += 1 }
        #expect(app.settingsPane == pane && opened == 1 && library.commandBar == nil, "\(query)")
    }
    #expect(Set(SettingsPane.allCases.map(\.title)).count == 9)
    app.toggleCommandBar()
    let bar = try #require(library.commandBar)
    #expect(!bar.rows.contains { $0.id.hasPrefix("action/settings-") })
    bar.query = "settings"
    #expect(bar.rows.filter { $0.id.hasPrefix("action/settings-") }.count == 9 && !bar.rows.contains(.openSettings))
}

/// Switch User opens the people in the bar, the one in use checked; Add User and Add Server open their sheets.
@MainActor @Test func peopleAndServersFromTheBar() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    func first(_ query: String) -> CommandAction? {
        let bar = CommandBarModel(library: library, app: app)
        bar.query = query
        guard case .action(let action)? = bar.rows.first else { return nil }
        return action
    }
    // Alone, there is nobody to switch to.
    #expect(first("switch user")?.id != "switch-user")
    await app.accounts.add(
        Account(
            serverID: "s1", serverName: "home", baseURL: URL(string: "https://jellyfin.example.com")!, userID: "u2", userName: "sam",
            primaryImageTag: nil), token: "T2")
    await library.loadAccounts()
    let switchUser = try #require(first("switch"))
    #expect(switchUser.title == "Switch User" && switchUser.detail == "alex")
    #expect(switchUser.list?.rows().map(\.title) == ["alex", "sam"] && switchUser.list?.rows().first?.checked == true)
    #expect(first("sam")?.title == "Switch User" && first("sam")?.detail == "sam")
    #expect(first("add user")?.title == "Add User…")
    let addServer = try #require(first("add server"))
    #expect(addServer.title == "Add Server…")
    addServer.run()
    await waitUntil { app.sheet != nil }
    // A sheet up, neither is offered again.
    #expect(first("add server")?.id != "add-server")
}

/// Movies' own controls are in the bar under its name: the filter, the sort, Show Folders and Poster Size, each the
/// grid's own. Poster Size is offered once, though it is also one of the rows for anywhere.
@MainActor @Test func aGridsControlsAreInTheBar() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    // Kept in a defaults of its own: the shared one outlives the test.
    library.remembers = Preferences(defaults: try #require(testDefaults(suiteName: "bar-grid-\(UUID().uuidString)")))
    library.sidebar = .movies
    let grid = library.grid(.movies)
    let bar = CommandBarModel(library: library, app: app)
    let section = try #require(bar.sections.first)
    #expect(section.title == "Movies")
    #expect(titles(section.rows) == ["Filter", "Sort By", "Order", "Show Folders", "Poster Size"])
    let rows = bar.here.shown
    #expect(rows.prefix(3).map(\.detail) == ["All", "Date Added", "Descending"])
    rows[0].list?.rows().first { $0.title == "Unwatched" }?.run()
    rows[1].list?.rows().first { $0.title == "Title" }?.run()
    rows[2].list?.rows().first { $0.title == "Ascending" }?.run()
    #expect(grid.choice.filter == .unwatched && grid.choice.sort == .title && grid.choice.ascending)
    grid.choice.availableOn = "previous-server"
    let availableOn = try #require(bar.here.shown.first { $0.id == "available-on" })
    availableOn.list?.rows().first { $0.title == "All Servers" }?.run()
    #expect(grid.choice.availableOn == nil)
    #expect(!bar.here.shown.contains { $0.id == "available-on" })
    // Genre is there once the grid's titles have some, or while one is picked.
    grid.choice.genre = "Drama"
    let genre = try #require(bar.here.shown.first { $0.id == "genre" })
    #expect(genre.title == "Genre" && genre.detail == "Drama")
    genre.list?.rows().first { $0.title == "All Genres" }?.run()
    #expect(grid.choice.genre == nil)
    #expect(rows[4].list?.rows().map(\.title) == ["Small", "Medium", "Large"])
    bar.query = "poster"
    #expect(bar.rows.filter { $0.id == "action/poster-size" }.count == 1)
    rows[3].run()
    #expect(library.showsFolders && bar.here.shown.first { $0.id == "folders" }?.checked == true)
    // Elsewhere Poster Size is still found by typing.
    library.sidebar = .home
    bar.query = "poster"
    #expect(bar.rows.first?.id == "action/poster-size")
}

/// The Downloads page's own: Pause or Resume All, Show in Finder, stopping a show's keep rule, and Remove
/// All, which asks first.
@MainActor @Test func theDownloadsPageIsInTheBar() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    library.sidebar = .downloads
    #expect(CommandBarModel(library: library, app: app).here.shown.isEmpty)
    library.downloads.downloads = [
        Download(manifest: DownloadManifest(itemID: "m1", serverID: "s1", sourceID: "m1", container: "mkv", total: 10), bytes: 4, state: .paused)
    ]
    library.rules = [DownloadRule(serverID: "s1", show: BaseItem(id: "sh1", name: "Harbour Lights", serverID: "s1", type: "Series"))]
    let bar = CommandBarModel(library: library, app: app)
    #expect(bar.sections.first?.title == "Downloads")
    let rows = bar.here.shown
    #expect(rows.map(\.title) == ["Resume All", "Show in Finder", "Stop Keeping Episodes", "Remove All Downloads…"])
    #expect(rows[2].list?.rows().map(\.title) == ["Harbour Lights"])
    #expect(rows[3].list?.isQuestion == true)
}

/// Explore's Library and Discover, and Requests' filter, from the bar.
@MainActor @Test func theOtherPagesControlsAreInTheBar() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    await library.useSeerr(SeerrClient(
        baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("K"), transport: FakeTransport { _ in (404, Data()) }))
    library.sidebar = .explore
    let explore = try #require(CommandBarModel(library: library, app: app).here.shown.first)
    #expect(explore.title == "Show Discover")
    explore.run()
    #expect(library.explore.mode == .discover && CommandBarModel(library: library, app: app).here.shown.first?.title == "Show Library")
    library.openRequests()
    let show = try #require(CommandBarModel(library: library, app: app).here.shown.first)
    #expect(show.title == "Show" && show.list?.rows().map(\.title) == ["All", "Movies", "TV Shows"])
    show.list?.rows().last?.run()
    #expect(library.seerr.requestsFilter == .shows)
}

/// View's window rows by typing, as its menu has them: Full Screen named for what it will do, and the sidebar. In the
/// player on screen, its own Full Screen is the one offered.
@MainActor @Test func theWindowFromTheBar() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    let bar = CommandBarModel(library: library, app: app)
    bar.query = "full screen"
    guard case .action(let full)? = bar.rows.first else { Issue.record("no Full Screen"); return }
    #expect(full.title == "Enter Full Screen" && full.shortcut == "⌃⌘F")
    bar.query = "sidebar"
    guard case .action(let sidebar)? = bar.rows.first else { Issue.record("no sidebar"); return }
    #expect(sidebar.title == "Toggle Sidebar" && sidebar.shortcut == "⌃⌘S")
}

/// A collection's page: its Title menu, Play first, as on a title's page, then its grid's controls.
@MainActor @Test func aCollectionsPageHasItsMenuAndItsGrid() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    let box = MergedItem(id: "box", copies: [ItemCopy(serverID: "s1", item: BaseItem(id: "box1", name: "Lighthouse Films", serverID: "s1", type: "BoxSet"))])
    library.path = [.grid(.collection(box))]
    let bar = CommandBarModel(library: library, app: app)
    #expect(bar.sections.first?.title == "Lighthouse Films")
    let rows = bar.here.shown
    #expect(rows.prefix(2).map(\.title) == ["Play", "Shuffle"])
    #expect(rows.contains { $0.title == "Get Info" } && rows.contains { $0.id == "sort" })
}

/// View › Show Folders answers anywhere under Movies or TV Shows, a page pushed over the grid too: typed, so does the bar.
@MainActor @Test func showFoldersIsFoundUnderMovies() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    let movie = try #require(library.home?.recentMovies.first)
    library.sidebar = .movies
    library.open(movie)
    let bar = CommandBarModel(library: library, app: app)
    bar.query = "show folders"
    #expect(bar.rows.first?.id == "action/folders")
    library.sidebar = .home
    bar.query = "show folder"
    #expect(!bar.rows.contains { $0.id == "action/folders" })
}

/// What a fake Seerr was asked to request, each body as sent.
private final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var bodies: [[String: Any]] = []
    func add(_ body: Data?) {
        let json = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        lock.withLock { bodies.append(json) }
    }
    var all: [[String: Any]] { lock.withLock { bodies } }
}

/// Seerr's page of a movie the person has asked for.
private let glassHarbour = """
    {"id": 604, "title": "The Glass Harbour",
     "mediaInfo": {"status": 2, "requests": [{"id": 7, "status": 2, "requestedBy": {"id": 9}}]}}
    """

/// A Seerr that finds the search fixture's titles, knows Signal Hill's two seasons and takes every request and cancel.
@MainActor private func withSeerr(_ library: LibraryModel) async -> Asked {
    let asked = Asked()
    let transport = FakeTransport { request in
        let path = request.url?.path ?? ""
        switch request.httpMethod {
        case "POST": asked.add(request.httpBody); return (201, Data("{}".utf8))
        case "DELETE": return (204, Data())
        default: break
        }
        if path.hasSuffix("/auth/me") { return (200, Data(#"{"id":9,"permissions":2}"#.utf8)) }
        if path.hasSuffix("/search") { return (200, Fixture.data("seerr-search.json")) }
        if path.hasSuffix("/tv/1399") {
            return (200, Data(#"{"id":1399,"name":"Signal Hill","seasons":[{"seasonNumber":0},{"seasonNumber":1},{"seasonNumber":2}]}"#.utf8))
        }
        if path.hasSuffix("/movie/604") { return (200, Data(glassHarbour.utf8)) }
        return (404, Data())
    }
    let address = URL(string: "https://seerr.example.com")!
    await library.useSeerr(SeerrClient(baseURL: address, credential: .apiKey("K"), transport: transport))
    return asked
}

private func seerrTitle(_ id: Int, _ name: String, _ status: SeerrStatus, type: SeerrMediaType = .movie) -> SeerrTitle {
    SeerrTitle(tmdbID: id, mediaType: type, title: name, year: 2021, posterPath: nil, backdropPath: "/\(id).jpg", overview: nil, status: status, download: nil)
}

/// Typed, what isn't in the library comes from Seerr under its own heading, after the library's titles; Return opens
/// its choices, and 4K asks Seerr for it at once (owner, 2026-12-06: "should be able to do everything in the app with
/// just command bar ... requests"). What is asked for already only opens its page, and says how far along it is.
@MainActor @Test func seerrTitlesAreRequestedFromTheBar() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    let asked = await withSeerr(library)
    let bar = CommandBarModel(library: library, app: app)
    bar.query = "fleet"
    await bar.search.settled()
    // Seerr's group joins when Seerr answers, which the library's results don't wait for.
    await waitUntil { bar.sections.contains { $0.title == "Not in Your Library" } }
    let section = try #require(bar.sections.first { $0.title == "Not in Your Library" })
    #expect(bar.sections.last?.rows == [.showAll("fleet")])
    let found = section.rows.compactMap { if case .action(let a) = $0 { a } else { nil } }
    let fleet = try #require(found.first)
    #expect(fleet.title == "The Paper Fleet" && fleet.detail == "2019" && fleet.art != nil)
    #expect(fleet.list?.rows().map(\.title) == ["Request in 1080p", "Request in 4K", "Request in 1080p and 4K", "Open Page"])
    let lowTide = try #require(found.first { $0.title == "Low Tide" })
    #expect(lowTide.list == nil && lowTide.detail == "Downloading")

    bar.run(.action(fleet), play: false) {}
    #expect(bar.opened?.id == fleet.id && bar.rows.count == 4 && bar.placeholder == "Search")
    bar.run(bar.rows[1], play: false) {}
    await waitUntil { asked.all.count == 1 }
    #expect(asked.all.first?["is4k"] as? Bool == true && asked.all.first?["mediaId"] as? Int == 603)
    #expect(library.seerr.shown(seerrTitle(603, "The Paper Fleet", .notRequested)).status == .requested)

    // A show opens its page to choose the seasons, the quality chosen.
    let signalHill = seerrTitle(1399, "Signal Hill", .notRequested, type: .tv)
    CommandBarModel.seerrRow(signalHill, library: library).list?.rows()[2].run()
    guard case .request(let opened)? = library.path.last else { Issue.record("no request page"); return }
    await waitUntil { library.requestSeasons != nil }
    #expect(opened.tmdbID == 1399 && library.requestSeasons?.quality == .both && asked.all.count == 1)
    CommandBarModel.seerrRow(seerrTitle(812, "Low Tide", .downloading), library: library).run()
    guard case .request(let low)? = library.path.last else { Issue.record("no request page"); return }
    #expect(low.tmdbID == 812)
}

/// None of the bar's rows is a person, and every pause in the typing asked each server for some all the same. Show All Results
/// has them, from the toolbar's own search.
@MainActor @Test func theBarAsksForNoPeople() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = FakeTransport { try homeServer.handle($0) }
    let (app, library) = try await signedIn(folder, server: server)
    func people() -> Int { server.requests.count { $0.url?.path.hasSuffix("/Persons") == true } }
    let bar = CommandBarModel(library: library, app: app)
    for typed in ["h", "ha", "har"] {
        bar.query = typed
        await bar.search.settled()
    }
    #expect(bar.search.results?.answered == true && bar.search.results?.complete == true && people() == 0)
    bar.run(.showAll("har"), play: false) {}
    await library.search.settled()
    #expect(people() == 1)
}

/// A request page's own from ⌘K: Request with its quality, the trailer, Seerr's page, and Cancel Request, which asks
/// first.
@MainActor @Test func aRequestPageIsInTheBar() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    _ = await withSeerr(library)
    var fresh = seerrTitle(603, "The Paper Fleet", .notRequested)
    fresh.trailerURL = URL(string: "https://example.com/trailer")
    library.path = [.request(fresh)]
    let bar = CommandBarModel(library: library, app: app)
    #expect(bar.sections.first?.title == "The Paper Fleet")
    let rows = bar.here.shown
    #expect(rows.map(\.title) == ["Request", "Watch Trailer", "Open in Seerr"])
    #expect(rows[0].detail == "1080p" && rows[0].list?.rows().map(\.title) == ["1080p", "4K", "1080p and 4K"])
    bar.query = "4k"
    guard case .action(let fourK)? = bar.rows.first else { Issue.record("no 4K"); return }
    #expect(fourK.title == "Request" && fourK.detail == "4K")

    await library.seerr.loadRequestOptions()
    let requested = seerrTitle(604, "The Glass Harbour", .requested)
    library.path = [.request(requested)]
    await library.seerr.page(requested).load()
    let asked = CommandBarModel(library: library, app: app).here.shown
    #expect(asked.map(\.title) == ["Open in Seerr", "Cancel Request…"])
    let answer = try #require(asked.last?.list?.rows().first)
    #expect(asked.last?.list?.isQuestion == true && answer.destructive)
    answer.run()
    let page = library.seerr.page(requested)
    await waitUntil { page.title.status == .notRequested }
}

/// Arrived while its request page was open: the way to its own page comes first, as under the page's status.
@MainActor @Test func anArrivedTitleOpensFromItsRequestPagesRows() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    _ = await withSeerr(library)
    library.path = [.request(seerrTitle(1001, "The Long Voyage", .available))]
    let rows = CommandBarModel(library: library, app: app).here.shown
    #expect(rows.first?.title == "Go to Movie")
    rows.first?.run()
    await waitUntil { library.path.count == 2 }
    guard case .item(let item)? = library.path.last else {
        Issue.record("no library page")
        return
    }
    #expect(item.title == "The Long Voyage")
}

/// Every item in the menu bar's File, View, Go and Help menus and on a request page has a row in ⌘K, found by typing
/// its name (owner, 2026-12-06: "should be able to do everything in the app with just command bar"). Read from the
/// sources, so a menu item added without a row fails here. The Playback and Title menus are tables, checked entry by
/// entry above; the Command Bar item is the bar.
@MainActor @Test func everyMenuItemHasABarRow() async throws {
    let sources = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources/KinofinUI").standardized
    var names: Set<String> = []
    for file in ["Commands.swift", "Requests/RequestPage.swift"] {
        let text = try String(contentsOf: sources.appending(path: file), encoding: .utf8)
        for match in text.matches(of: /\b(?:Button|Toggle|Picker|Menu|Link)\("([^"]+)"/) { names.insert(String(match.1)) }
        let definitions = Dictionary(uniqueKeysWithValues: text.matches(of: /static let (\w+) = Self\("([^"]+)"/).map { ($0.1, $0.2) })
        for reference in text.matches(of: /\bMenuCommand\.(\w+)\.title\b/) {
            let title = try #require(definitions[reference.1], "Missing menu command \(reference.1)")
            names.insert(String(title))
        }
    }
    names.subtract(["Command Bar", "Try Again"])
    #expect(names.count > 12, "the menus were not read")

    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    _ = await withSeerr(library)
    await app.accounts.add(
        Account(
            serverID: "s1", serverName: "home", baseURL: URL(string: "https://jellyfin.example.com")!, userID: "u2", userName: "sam",
            primaryImageTag: nil), token: "T2")
    await library.loadAccounts()
    let (playing, player) = playerBar(folder, engine: .mpv)
    defer { withExtendedLifetime(player) {} }
    var trailer = seerrTitle(603, "The Paper Fleet", .notRequested)
    trailer.trailerURL = URL(string: "https://example.com/trailer")
    await library.seerr.loadRequestOptions()
    let requested = seerrTitle(604, "The Glass Harbour", .requested)
    await library.seerr.page(requested).load()
    let movie = try #require(library.home?.recentMovies.first)
    // Where each item answers: a title's page under Movies (Back, Get Info, Show Folders), the player, two request pages.
    let places: [(LibraryModel, [LibraryModel.Route]?)] = [
        (library, [.item(movie)]), (playing, nil), (library, [.request(trailer)]), (library, [.request(requested)]),
    ]
    library.sidebar = .movies
    library.downloads.downloads = [DownloadState.paused, .downloading].enumerated().map { n, state in
        Download(manifest: DownloadManifest(itemID: "d\(n)", serverID: "s1", sourceID: "d\(n)", container: "mkv", total: 10), bytes: 4, state: state)
    }
    var found: Set<String> = []
    for (where_, path) in places {
        if let path { where_.path = path }
        let bar = CommandBarModel(library: where_, app: where_ === library ? app : nil)
        for name in names where !found.contains(name) {
            let typed = name.replacingOccurrences(of: "…", with: "")
            bar.query = typed
            if bar.rows.contains(where: { if case .action(let a) = $0 { a.title.contains(typed) } else { false } }) { found.insert(name) }
        }
    }
    #expect(names.subtracting(found).isEmpty, "no ⌘K row: \(names.subtracting(found).sorted())")
}
