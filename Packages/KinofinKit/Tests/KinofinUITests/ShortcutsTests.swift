import Foundation
@testable import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

@testable import KinofinUI

/// Shortcuts finds a title by its name, the exact one first, as a link Play and Open follow; and knows it again by
/// that link.
@MainActor @Test func shortcutsFindTitlesByName() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    // A search for "quiet harbour" that finds both harbours, the show first: the exact name still leads.
    let server = FakeTransport { request in
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard request.url?.path == "/Items", query.contains(where: { $0.name == "searchTerm" }) else {
            return try homeServer.handle(request)
        }
        let hits = (shows + movies).filter { $0.name.contains("Harbour") }
        return (200, Data(#"{"Items":"#.utf8) + json(hits) + Data(#","TotalRecordCount":\#(hits.count)}"#.utf8))
    }
    let (app, _) = try await signedIn(folder, server: server)
    let found = await app.findTitles(named: "quiet harbour")
    let first = try #require(found.first)
    #expect(first == TitleMatch(link: KinofinLink(action: .open, serverID: "s1", itemID: "m2"), name: "Quiet Harbour", detail: "Movie, 2025"))
    #expect(found.contains { $0.name == "Harbour Lights" && $0.detail == "TV Show, 2024" })
    #expect(await app.title(first.link) == first)
    #expect(await app.title(KinofinLink(action: .open, serverID: "s9", itemID: "m2")) == nil)
}

/// Resume Watching plays the first title in Continue Watching, from where it was left, and says which.
@MainActor @Test func resumeWatchingPlaysTheFirstStarted() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    // Continue Watching's first is an episode: the server holds its file too.
    let server = FakeTransport { request in
        guard request.url?.path == "/Items/e1" else { return try homeServer.handle(request) }
        var e = episode("e1", show: "Harbour Lights", season: 4, number: 7, minutes: 54, watched: 33)
        e.seriesID = "t1"
        e.mediaSources = [MediaSource(id: "ms-e1", container: "mkv", supportsDirectPlay: true, mediaStreams: [MediaStream(type: "Video", index: 0, width: 1920, height: 1080)])]
        return (200, json(e))
    }
    let (app, library) = try await signedIn(folder, server: server)
    #expect(await app.resumeWatching() == "Playing Harbour Lights.")
    #expect(library.playing?.item.id == "e1" && library.playing?.start == .resume(33 * minute))
}
