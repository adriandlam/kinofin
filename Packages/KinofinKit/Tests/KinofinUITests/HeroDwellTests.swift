import AppKit
import Foundation
import KinofinKit
import KinofinTestSupport
import SwiftUI
import Testing

@testable import KinofinUI

/// The hero's bar pauses where it is while held and runs on for the time left; a new title starts it from nothing.
@Test func heroBarPausesAndResumes() {
    let t0 = Date(timeIntervalSinceReferenceDate: 0)
    var dwell = HeroDwell()
    dwell.run(0, at: t0)
    #expect(dwell.fraction(at: t0.addingTimeInterval(2)) == 0.25)
    dwell.hold(0, at: t0.addingTimeInterval(3))
    #expect(dwell.fraction(at: t0.addingTimeInterval(60)) == 3.0 / 8)
    dwell.run(0, at: t0.addingTimeInterval(60))
    #expect(dwell.remaining == 5)
    #expect(dwell.fraction(at: t0.addingTimeInterval(61)) == 0.5)
    dwell.run(1, at: t0.addingTimeInterval(62))
    #expect(dwell.remaining == 8 && dwell.fraction(at: t0.addingTimeInterval(62)) == 0)
}

/// A sideways drag on the hero turns the page: left for the next, right for the one before, round the ends.
@MainActor @Test func draggingTheHeroTurnsThePage() {
    #expect(HeroView.page(after: 0, of: 5, dragged: CGSize(width: -120, height: 10)) == 1)
    #expect(HeroView.page(after: 0, of: 5, dragged: CGSize(width: 120, height: -8)) == 4)
    #expect(HeroView.page(after: 4, of: 5, dragged: CGSize(width: -60, height: 0)) == 0)
    // Too short, mostly up and down, or nothing to turn to.
    #expect(HeroView.page(after: 2, of: 5, dragged: CGSize(width: -30, height: 0)) == nil)
    #expect(HeroView.page(after: 2, of: 5, dragged: CGSize(width: -60, height: 90)) == nil)
    #expect(HeroView.page(after: 0, of: 1, dragged: CGSize(width: -200, height: 0)) == nil)
}

/// Two fingers swept sideways turn one page, however far they go on; up and down is the page's own scrolling.
@Test func aSweepTurnsOnePage() {
    var sweep = HeroSweep()
    #expect(sweep.read(began: true, momentum: false, dx: -20, dy: 0) == nil)
    #expect(sweep.read(began: false, momentum: false, dx: -25, dy: 2) == 1)
    #expect(sweep.read(began: false, momentum: false, dx: -200, dy: 0) == nil)
    // What's left when the fingers lift turns nothing, and the next sweep starts from nothing.
    #expect(sweep.read(began: false, ended: true, momentum: false, dx: 0, dy: 0) == nil)
    #expect(sweep.read(began: false, momentum: true, dx: -300, dy: 0) == nil)
    // To the right brings the one before.
    #expect(sweep.read(began: true, momentum: false, dx: 60, dy: 0) == -1)
    // Askew, as a page scrolled with a loose hand is, turns nothing.
    #expect(sweep.read(began: true, momentum: false, dx: 50, dy: 40) == nil)
    #expect(sweep.read(began: false, momentum: false, dx: 10, dy: 200) == nil)
}

/// Home in a whole window (owner, 2026-12-02: "dragging thumbnail should transition to different spotlighted movie").
/// A drag turns the hero before the button is let go; a sweep of two fingers turns it either way; a sweep up and
/// down, or one along a shelf, leaves it.
@MainActor @Test func theHeroTurnsOnADragAndASweep() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let app = makeApp(homeServer, folder: folder)
    await app.accounts.add(
        Account(
            serverID: "s1", serverName: "home", baseURL: URL(string: "https://jellyfin.example.com")!, userID: "u1",
            userName: "alex", primaryImageTag: nil), token: "T1")
    await app.start()
    await app.library?.refreshHome()
    let window = farWindow(RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900))
    defer { window.orderOut(nil) }
    // A block of backdrop clear of the words, the dots and the scrim's dark corner.
    let block = CGRect(x: 800, y: 150, width: 400, height: 150)
    func shown() -> [Int] { tint(of: window, in: block) }
    // The hero's reader of sweeps: looked for each time, as the first is made again once the window has its size.
    func reader() -> SweepReader.Reader? {
        descendants(of: window.contentView?.superview ?? NSView()).compactMap { $0 as? SweepReader.Reader }.first
    }
    await waitUntil {
        // The hero has its place beside the sidebar, and the first backdrop has arrived: the plain fill is grey.
        guard let reader = reader(), reader.convert(reader.bounds, to: nil).width == 1220 else { return false }
        let now = shown()
        return now.count == 3 && abs(now[0] - now[2]) > 20
    }
    let first = shown()
    // In the hero, under the toolbar and over nothing that takes a click.
    let point = NSPoint(x: 900, y: 600)

    func send(_ type: NSEvent.EventType, _ dragged: Int = 0) throws {
        window.sendEvent(try mouse(type, at: NSPoint(x: point.x - CGFloat(dragged) * 15, y: point.y), in: window))
    }
    try await gesture(until: shown() != first) {
        try send(.leftMouseUp, 6)
        try send(.leftMouseDown)
        for step in 1...6 {
            try await Task.sleep(for: .milliseconds(12))
            try send(.leftMouseDragged, step)
        }
    }
    await waitUntil { shown() != first }
    try await Task.sleep(for: .milliseconds(450))
    let second = shown()
    #expect(second != first)
    try send(.leftMouseUp, 6)

    func sweep(at point: NSPoint, dx: CGFloat, dy: CGFloat = 0) throws {
        let sweeps = try #require(reader())
        for step in 0..<6 { sweeps.scrolled(at: point, began: step == 0, momentum: false, dx: dx, dy: dy) }
        sweeps.scrolled(at: point, began: false, ended: true, momentum: false, dx: 0, dy: 0)
        for _ in 0..<6 { sweeps.scrolled(at: point, began: false, momentum: true, dx: dx * 3, dy: dy) }
    }
    try sweep(at: point, dx: -20)
    await waitUntil { shown() != second }
    try await Task.sleep(for: .milliseconds(450))
    let third = shown()
    #expect(third != second && third != first, "first \(first) second \(second) third \(third)")
    try sweep(at: point, dx: 20)
    await waitUntil { shown() == second }

    try sweep(at: point, dx: -6, dy: -30)
    try sweep(at: NSPoint(x: 900, y: 60), dx: -20)
    try await Task.sleep(for: .milliseconds(450))
    #expect(shown() == second)
}

/// A film that joins before the title that shows leaves it where it is: by its number alone another one came to stand
/// under the pointer, with its Play. So does one that leaves, also after a click on the dot of the title that shows,
/// which forgot its name. The title that shows, once gone, gives its place to the next.
@MainActor @Test func aFilmThatJoinsLeavesTheHeroStanding() async throws {
    #expect(HeroView.page(of: "B", at: 1, in: ["new", "A", "B"]) == 2)
    #expect(HeroView.page(of: "B", at: 1, in: ["A", "C"]) == 1)
    #expect(HeroView.page(of: "B", at: 1, in: ["A"]) == 0)
    #expect(HeroView.page(of: nil, at: 0, in: []) == 0)

    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    let heroes = try #require(library.home?.hero)
    let titles = RowTitles()
    titles.items = Array(heroes.dropFirst())
    let size = CGSize(width: 1000, height: 600)
    let window = farWindow(
        Heroes(titles: titles).environment(library).environment(\.images, library.images)
            .frame(width: size.width, height: size.height).ignoresSafeArea(), size: size)
    defer { window.orderOut(nil) }
    func shown() -> [Int] { tint(of: window, in: CGRect(x: 500, y: 100, width: 300, height: 150)) }
    // The backdrop has arrived: the plain fill is grey.
    await waitUntil {
        let now = shown()
        return now.count == 3 && abs(now[0] - now[2]) > 20
    }
    // And has faded in.
    try await Task.sleep(for: .milliseconds(450))
    let first = shown()
    titles.items.insert(heroes[0], at: 0)
    try await Task.sleep(for: .milliseconds(500))
    #expect(shown() == first)

    // To the third of five by its dot: the margin, two dots of 12 pt and half its own. And once more.
    let dot = NSPoint(x: size.width - 37 - 2 * 12 - 6, y: 42 + 11)
    func click() async throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try mouse(type, at: dot, in: window))
            try await Task.sleep(for: .milliseconds(30))
        }
    }
    try await gesture(until: shown() != first) { try await click() }
    try await Task.sleep(for: .milliseconds(450))
    let third = shown()
    for _ in 0..<2 { try await click() }
    titles.items.removeFirst()
    try await Task.sleep(for: .milliseconds(500))
    #expect(shown() == third && third != first && library.path.isEmpty)
}

private struct Heroes: View {
    let titles: RowTitles
    var body: some View { HeroView(items: titles.items) }
}

/// A page with the hero at its top, scrolled from outside.
private struct HeroPage: View {
    @Observable final class Place { var at = ScrollPosition() }
    @Bindable var place: Place
    let heroes: [MergedItem]

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                HeroView(items: heroes).frame(height: HeroView.height)
                Color.clear.frame(height: 2000)
            }
        }
        .scrollPosition($place.at)
    }
}

/// Scrolled away, or under a page opened from Home, the hero went on turning, and each title it came to had its page asked for.
/// It waits there, and goes on once it is back.
@MainActor @Test(arguments: [true, false]) func aHeroOutOfSightWaits(scrolled: Bool) async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = FakeTransport { try homeServer.handle($0) }
    let (_, library) = try await signedIn(folder, server: server)
    let heroes = try #require(library.home?.hero)
    let next = Set(heroes[1].copies.map { "/Items/\($0.item.id)" })
    func asked() -> Bool { server.requests.contains { next.contains($0.url?.path ?? "") } }
    let place = HeroPage.Place()
    let (_, window) = offscreen(
        HeroPage(place: place, heroes: heroes).environment(library).environment(\.images, library.images)
            .environment(\.appearsActive, true), size: CGSize(width: 1000, height: 640))
    defer { window.contentView = nil }
    func watch(for seconds: Double, until done: () -> Bool = { false }) async throws {
        let end = Date.now + seconds
        while !done(), Date.now < end {
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
    }
    try await watch(for: 0.5)
    if scrolled { place.at.scrollTo(edge: .bottom) } else { library.open(heroes[2]) }
    try await watch(for: HeroDwell.length + 1.5)
    #expect(!asked())
    if scrolled { place.at.scrollTo(edge: .top) } else { library.path = [] }
    try await watch(for: HeroDwell.length + 4, until: asked)
    #expect(asked())
}

/// Every featured title's backdrop is fetched while the first shows. One fetched when its page came left the hero
/// on the plain fill until it arrived: a turn went to grey and the picture popped in after it.
@MainActor @Test func everyFeaturedBackdropIsFetchedAtOnce() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = FakeTransport { try homeServer.handle($0) }
    let app = makeApp(server, folder: folder)
    await app.accounts.add(
        Account(
            serverID: "s1", serverName: "home", baseURL: URL(string: "https://jellyfin.example.com")!, userID: "u1",
            userName: "alex", primaryImageTag: nil), token: "T1")
    await app.start()
    let library = try #require(app.library)
    await library.refreshHome()
    let heroes = try #require(library.home?.hero)
    #expect(heroes.count == 5)
    let (host, window) = offscreen(
        HeroView(items: heroes).environment(library).environment(\.images, library.images).frame(width: 1000, height: 600))
    _ = window
    host.layoutSubtreeIfNeeded()
    func fetched() -> Set<String> {
        Set(server.requests.compactMap(\.url?.path).filter { $0.contains("/Images/Backdrop") })
    }
    await waitUntil { fetched().count == 5 }
    #expect(fetched().count == 5, "\(fetched().sorted())")
}
