import AVFoundation
import AppKit
import KinofinKit
import KinofinModels
import KinofinTestSupport
import SwiftUI
import Testing

@testable import KinofinUI

private let address = URL(string: "https://jellyfin.example.com")!

@MainActor private func play(_ id: String, in library: LibraryModel) {
    let copy = PlayableCopy(
        serverID: "s1", serverName: "home", itemID: id, source: MediaSource(id: id, container: "mkv"))
    library.play(fullItem(id), copy: copy, from: .resume(nil), copies: [copy])
}

/// The player of what plays gives up, as its view tells the library. The card that says so.
@MainActor private func fail(in library: LibraryModel) throws -> CornerCard {
    let request = try #require(library.playing)
    let client = JellyfinClient(
        baseURL: address, identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"), transport: homeServer)
    library.playerFailed(
        PlayerModel(
            copy: request.copy, client: client, start: request.start, title: request.item.name,
            makePlayer: { _ in AVPlayer() }),
        "Can’t reach home.")
    library.closePlayer()
    return try #require(library.cards.cards.last)
}

/// The Mac's side of `ShareDiagnosticsTests`: the card that says a title can't play has Share Diagnostics beside Try
/// Again once the same title has failed again, and goes when a title opens.
@MainActor @Test func theCardOffersDiagnosticsOnceTryingAgainFailedToo() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    play("m1", in: library)
    let first = try fail(in: library)
    #expect(first.action?.label == "Try Again" && !first.sharesDiagnostics)
    first.action?.run()
    let second = try fail(in: library)
    #expect(second.action?.label == "Try Again" && second.sharesDiagnostics)

    // Another title opens: the card about this one goes, and its own first failure has one thing to do.
    play("m2", in: library)
    #expect(!library.cards.cards.contains(second))
    #expect(try !fail(in: library).sharesDiagnostics)

    // Something played in between.
    library.failures.worked()
    play("m2", in: library)
    #expect(try !fail(in: library).sharesDiagnostics)
}

/// Somebody else uses the Mac now: the card goes, as its Try Again would play the last person's film on, and save its
/// place, as the new one. What failed for one of them is no second failure for the other.
@MainActor @Test func theNextPersonFindsNoCardOfTheLastOnes() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "next-person-\(UUID().uuidString)")))
    let app = makeApp(homeServer, folder: folder, prefs: prefs)
    for (id, name) in [("u1", "alex"), ("u2", "Robin")] {
        await app.accounts.add(
            Account(
                serverID: "s1", serverName: "home", baseURL: address, userID: id, userName: name, primaryImageTag: nil),
            token: "T-\(id)")
    }
    await app.start()
    let library = try #require(app.library)
    await library.loadAccounts()
    try #require(library.currentPerson == "alex")
    play("m1", in: library)
    try fail(in: library).action?.run()
    #expect(try fail(in: library).sharesDiagnostics)
    await library.switchUser(to: "Robin")
    #expect(library.currentPerson == "Robin" && library.cards.cards.isEmpty)
    play("m1", in: library)
    #expect(try !fail(in: library).sharesDiagnostics)
}

/// The card can outlast the sleep timer it kept: one that has run out would pause the film as it opens.
@MainActor @Test(arguments: [-1.0, 900]) func tryAgainKeepsOnlyATimerThatStillRuns(left: Double) async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    play("m1", in: library)
    library.sleepTimer = SleepTimer(choice: .minutes(15), until: .now + left)
    try fail(in: library).action?.run()
    #expect(library.playing != nil && (library.sleepTimer != nil) == (left > 0))
}

/// No copy to play, so no player says why: the report has it all the same, not how the film before it played. A film
/// without IDs is known by its name, which stays out of the report, the log's lines too.
@MainActor @Test func aFilmWithNoCopyIsInTheReportAndItsNameIsNot() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let away = Locked(false)
    let server = FakeTransport { request in
        if away.value { throw JellyfinError.unreachable }
        switch request.url?.path {
        case "/System/Info/Public": return (200, Fixture.data("public-info.json"))
        case "/Items": return (200, Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8))
        default: return try homeServer.handle(request)
        }
    }
    let (_, library) = try await signedIn(folder, server: server)
    let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "no-copy-\(UUID().uuidString)")))
    library.remembers = prefs
    func note() -> LastPlayback? { DiagnosticsReport.lastPlay(in: prefs.defaults) }
    let before = LastPlayback(engine: .mpv, method: .directPlay, reasons: [], video: "av1", minute: 12)
    DiagnosticsReport.note(before, in: prefs.defaults)

    // Nothing is wrong with a collection that has nothing in it.
    let collection = BaseItem(id: "c1", name: "Harbours", serverID: "s1", type: "BoxSet")
    await library.play(MergedItem(serverID: "s1", item: collection))
    #expect(library.cards.cards.last?.detail == "There’s nothing in it to play.")
    #expect(note() == before)

    away.value = true
    let name = "Alex’s Wedding \(UUID().uuidString)"
    var film = BaseItem(id: "w1", name: name, serverID: "s1", type: "Movie")
    film.productionYear = 2019
    let title = MergedItem(serverID: "s1", item: film)
    try #require(title.id.contains(name.lowercased()))
    // One still playing, in Picture in Picture, keeps its note.
    play("m1", in: library)
    await library.play(title)
    #expect(library.cards.cards.last?.title == "Can’t Play \(name)" && note() == before)
    library.closePlayer()
    await library.play(title)
    #expect(note()?.summary == "Starting, from minute 0" && note()?.failure == "no copy to play")
    let log = DiagnosticsReport.recentErrors(limit: .max)
    #expect(log.contains { $0.contains("library: Nothing to play") })
    #expect(!log.contains { $0.localizedCaseInsensitiveContains(name) })
}

/// What plays on after Try Again and stops later has failed once again, not twice in a row: the player on screen says
/// so.
@MainActor @Test func aTitleThatPlaysForgetsItsFailure() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    let copy = PlayableCopy(
        serverID: "s1", serverName: "home", itemID: "m1", source: MediaSource(id: "m1", container: "mkv"))
    _ = library.failures.failed(["s1/m1"])
    library.play(fullItem("m1"), copy: copy, from: .resume(nil), copies: [copy])
    let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "plays-on-\(UUID().uuidString)")))
    prefs.engineSetting = .mpv
    let engine = FakeEngine(answers: true)
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!,
        identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"), token: "T",
        userID: "u1", transport: Fixture.playbackServer(.direct))
    let player = PlayerModel(
        copy: copy, client: client, start: .resume(nil), title: "Signal Hill", prefs: prefs,
        sleep: { _ in try await Task.sleep(for: .seconds(3600)) }, makePlayer: { _ in AVPlayer() }, mpv: { _ in engine }
    )
    let (host, window) = offscreen(
        PlayerView(model: player, close: { library.closePlayer() }).environment(library),
        size: CGSize(width: 640, height: 360))
    host.layoutSubtreeIfNeeded()
    await waitUntil { library.activePlayer === player && player.isPlaying }
    for tenth in 0...110 { engine.send(.time(Double(tenth) / 10, duration: 3_000, buffered: 60)) }
    player.error = "Lost the connection to home."
    await waitUntil {
        host.layoutSubtreeIfNeeded()
        return !library.cards.cards.isEmpty
    }
    #expect(library.cards.cards.last?.sharesDiagnostics == false)
    window.contentView = nil
    await player.stop()
}

/// Both buttons under the words, and nothing moves when the report is made: the spinner stands where the words will.
@MainActor @Test func theCardWithDiagnosticsRenders() async throws {
    let cards = CornerCards()
    cards.show(
        CornerCard(
            symbol: "exclamationmark.triangle.fill", symbolColor: Palette.red, title: "Can’t Play The Long Voyage",
            detail: "Bristol couldn’t send this video.", action: .init(label: "Try Again", run: {}),
            sharesDiagnostics: true))
    var making: CheckedContinuation<Void, Never>?
    let view = CornerCardsView(cards: cards) {
        await withCheckedContinuation { making = $0 }
        return "Kinofin 1.0"
    }
    let (host, window) = offscreen(
        view.frame(width: 360, height: 130).background(Color(nsColor: .windowBackgroundColor)), appearance: .darkAqua)
    func picture(_ name: String) throws -> NSBitmapImageRep {
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        _ = try write(rep, name)
        return rep
    }
    func spins() -> Bool { descendants(of: host).contains { $0 is NSProgressIndicator } }
    await waitUntil {
        host.layoutSubtreeIfNeeded()
        return making != nil && spins()
    }
    // The symbol draws itself on as the card arrives.
    try await Task.sleep(for: .seconds(1))
    let spinning = try picture("corner-card-diagnostics-making")
    making?.resume()
    await waitUntil {
        host.layoutSubtreeIfNeeded()
        return !spins()
    }
    let made = try picture("corner-card-diagnostics")
    #expect(hasContent(spinning) && hasContent(made) && differ(spinning, made))
    // Close stands out from the card's corner with no pointer on it: this card doesn't leave by itself, and VoiceOver
    // finds no hidden button.
    let points = made.pixelsWide / 360
    let outside = (19 * points..<23 * points).flatMap { x in (0..<made.pixelsHigh).map { made.colorAt(x: x, y: $0) } }
    #expect(Set(outside).count > 1)
    window.contentView = nil
}
