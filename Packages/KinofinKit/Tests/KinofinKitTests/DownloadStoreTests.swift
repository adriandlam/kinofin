import Foundation
@testable import KinofinKit
import KinofinTestSupport
import Synchronization
import Testing

private func store() -> DownloadStore {
    DownloadStore(
        root: FileManager.default.temporaryDirectory.appending(path: "kinofin-downloads-\(UUID().uuidString)"),
        freeSpace: { .max })
}

private func manifest(_ item: String = "dune", total: Int64 = 10) -> DownloadManifest {
    DownloadManifest(itemID: item, serverID: "s1", sourceID: "\(item)-src", container: "mkv", total: total)
}

@Test func oldKeepRulesStillLoadWithAConvertedBitrateKey() throws {
    let s = store()
    defer { try? FileManager.default.removeItem(at: s.root) }
    let show = BaseItem(id: "show", name: "Harbour Lights", serverID: "s1", type: .series)
    let rule = DownloadRule(serverID: "s1", show: show, count: 3)
    let url = s.root.appending(path: "rules.json")
    s.saveRules([rule])
    let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
    var legacy = try #require(saved as? [[String: Any]])
    legacy[0]["convertedBitrate"] = 2_000_000
    try JSONSerialization.data(withJSONObject: legacy).write(to: url)
    #expect(s.rules() == [rule])
}

@Test func scanFindsDone() throws {
    let s = store()
    let m = manifest()
    try s.create(m)
    try Data(count: 10).write(to: s.partURL(m))
    try s.finish(m)
    #expect(FileManager.default.fileExists(atPath: try s.fileURL(m).path))
    #expect(try s.fileURL(m).lastPathComponent == "dune-src.mkv")
    #expect(s.scan() == [StoredDownload(manifest: m, bytes: 10, done: true)])
}

/// A part file is picked up where it stopped, at its size: a crash loses nothing.
@Test func scanResumesPart() throws {
    let s = store()
    let m = manifest()
    try s.create(m)
    try Data(count: 4).write(to: s.partURL(m))
    #expect(s.scan() == [StoredDownload(manifest: m, bytes: 4, done: false)])
}

/// A finished transfer reads its one manifest and leaves every folder be: one still being made has no manifest yet.
@Test func manifestReadsOneDownloadWithoutTidying() throws {
    let s = store()
    let m = manifest()
    try s.create(m)
    #expect(s.manifest(serverID: "s1", itemID: "dune") == m)
    let making = s.root.appending(path: "s1").appending(path: "arrival")
    try FileManager.default.createDirectory(at: making, withIntermediateDirectories: true)
    #expect(s.manifest(serverID: "s1", itemID: "arrival") == nil)
    #expect(s.manifest(serverID: "..", itemID: "dune") == nil)
    #expect(FileManager.default.fileExists(atPath: making.path))
}

/// The folders are the index: one without its manifest is nothing Kinofin can resume, and goes.
@Test func folderWithoutManifestDeleted() throws {
    let s = store()
    let m = manifest()
    try s.create(m)
    try FileManager.default.removeItem(at: s.folder(m).appending(path: "download.json"))
    #expect(s.scan().isEmpty)
    #expect(!FileManager.default.fileExists(atPath: try s.folder(m).path))
}

@Test func folderWithoutMediaDeleted() throws {
    let s = store()
    let m = manifest()
    try s.create(m)
    try FileManager.default.removeItem(at: s.partURL(m))
    #expect(s.scan().isEmpty)
    #expect(!FileManager.default.fileExists(atPath: try s.folder(m).path))
}

/// Downloads are copies of what the servers hold: Time Machine leaves them out.
@Test func excludedFromBackup() throws {
    let s = store()
    try s.create(manifest())
    #expect(try s.root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
}

@Test func removeDeletesFolder() throws {
    let s = store()
    let m = manifest()
    try s.create(m)
    s.remove(m)
    #expect(!FileManager.default.fileExists(atPath: try s.folder(m).path))
    #expect(s.scan().isEmpty)
}

/// IDs come from a server and from manifests on disk: one that isn't a plain name, in any of them, never becomes a
/// path, and nothing is written, read or deleted for it, inside the folder or outside.
@Test(arguments: ["../x", "a/b", "..", ".", "", ".hidden", "a\0b", "../../evil", String(repeating: "a", count: 129)])
func refusesAnUnsafeID(_ id: String) throws {
    let top = FileManager.default.temporaryDirectory.appending(path: "kinofin-downloads-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: top) }
    let s = DownloadStore(root: top.appending(path: "Downloads"))
    let kept = manifest()
    try s.create(kept)
    let unsafe = [
        DownloadManifest(itemID: id, serverID: "s1", sourceID: "x", container: "mkv", total: 1),
        DownloadManifest(itemID: "dune", serverID: id, sourceID: "x", container: "mkv", total: 1),
        DownloadManifest(itemID: "dune", serverID: "s1", sourceID: id, container: "mkv", total: 1),
        DownloadManifest(itemID: "dune", serverID: "s1", sourceID: "x", container: id, total: 1),
    ]
    for m in unsafe {
        #expect(throws: (any Error).self) { try s.folder(m) }
        #expect(throws: (any Error).self) { try s.create(m) }
        #expect(throws: (any Error).self) { try s.save(m) }
        s.saveItem(BaseItem(id: "dune", name: "Dune", serverID: "s1", type: "Movie"), for: m)
        #expect(s.item(for: m) == nil)
        s.remove(m)
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: top.path) == ["Downloads"])
    #expect(s.scan().map(\.manifest) == [kept])
    #expect(s.item(for: kept) == nil)
}

/// A manifest this build can't read (a newer format, a damaged write) leaves its folder alone: a finished file is
/// never deleted for it.
@Test func unreadableManifestKeepsTheFolder() throws {
    let s = store()
    let m = manifest()
    try s.create(m)
    try Data(count: 10).write(to: s.partURL(m))
    try s.finish(m)
    try Data(#"{"itemID":"dune"}"#.utf8).write(to: s.folder(m).appending(path: "download.json"))
    #expect(s.scan().isEmpty)
    #expect(FileManager.default.fileExists(atPath: try s.fileURL(m).path))
}

/// The title travels with its file, so the Downloads page can name it without asking a server. The server's JSON never
/// says which server it is: the folder does.
@Test func itemTravelsWithTheDownload() throws {
    let s = store()
    let m = manifest()
    try s.create(m)
    var item = BaseItem(id: "dune", name: "Dune", serverID: "elsewhere", type: "Movie")
    item.productionYear = 2021
    s.saveItem(item, for: m)
    let saved = try #require(s.item(for: m))
    #expect(saved.name == "Dune" && saved.productionYear == 2021 && saved.serverID == "s1")
    #expect(s.item(for: manifest("other")) == nil)
}

/// Removing watched downloads is the owner's to opt into (2026-12-06): off until Settings turns it on.
@Test func removingWatchedDownloadsIsOptIn() throws {
    let defaults = try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)"))
    let prefs = Preferences(defaults: defaults)
    #expect(!prefs.removeWatchedDownloads)
    defaults.set(true, forKey: Preferences.Key.legacyRemoveWatchedDownloads.rawValue)
    #expect(prefs.removeWatchedDownloads)
    prefs.removeWatchedDownloads = false
    #expect(!prefs.removeWatchedDownloads)
    #expect(defaults.bool(forKey: Preferences.Key.legacyRemoveWatchedDownloads.rawValue))
}

/// Beside the file: the full item (chapters and all), its show's, its segments, the pictures its pages draw, and its
/// external subtitles in their own format. Embedded tracks come with the file and are not asked for.
@Test func sidecarsSavedBeside() async throws {
    let s = store()
    var m = manifest("e1")
    m.seriesID = "t1"
    try s.create(m)
    var episode = BaseItem(id: "e1", name: "The Lamp Room", serverID: "s1", type: "Episode")
    episode.seriesID = "t1"
    episode.chapters = [Chapter(startPositionTicks: 0, name: "Opening")]
    var external = MediaStream(type: "Subtitle", index: 3, codec: "subrip", language: "eng")
    external.isExternal = true
    episode.mediaSources = [
        MediaSource(id: "e1-src", container: "mkv", mediaStreams: [MediaStream(type: "Subtitle", index: 2, codec: "ass"), external])
    ]
    var show = BaseItem(id: "t1", name: "Harbour Lights", serverID: "s1", type: "Series")
    show.backdropImageTags = ["b1"]
    let backdrop = try #require(show.image(.backdrop, maxWidth: 2560))
    let (episodeJSON, showJSON) = (try JellyfinJSON.encoder.encode(episode), try JellyfinJSON.encoder.encode(show))
    let transport = FakeTransport { request in
        switch request.url?.path {
        case "/Items/e1": (200, episodeJSON)
        case "/Items/t1": (200, showJSON)
        case "/MediaSegments/e1": (200, Data(#"{"Items":[{"Type":"Intro","StartTicks":0,"EndTicks":900000000}]}"#.utf8))
        case "/Items/t1/Images/Backdrop": (200, Data("jpeg".utf8))
        case "/Videos/e1/e1-src/Subtitles/3/Stream.srt": (200, Data("1\n".utf8))
        default: (404, Data())
        }
    }
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: transport)
    await s.saveSidecars(m, client: client) { _, series in [series?.image(.backdrop, maxWidth: 2560)].compactMap { $0 } }
    #expect(s.item(for: m)?.chapters?.count == 1)
    #expect(s.series(for: m)?.name == "Harbour Lights")
    #expect(s.segments(for: m) == [MediaSegment(kind: .intro, start: 0, end: 90)])
    #expect(s.image(backdrop) == Data("jpeg".utf8))
    #expect(s.image(try #require(show.image(.backdrop, maxWidth: 400))) == nil)
    #expect(try quarantined(s.folder(m).appending(path: "subs/3.eng.srt")))
    #expect(!transport.requests.contains { $0.url?.path.contains("/Subtitles/2/") == true })
    // A download removed meanwhile is not made again by what arrives for it.
    s.remove(m)
    await s.saveSidecars(m, client: client) { _, series in [series?.image(.backdrop, maxWidth: 2560)].compactMap { $0 } }
    #expect(!FileManager.default.fileExists(atPath: try s.folder(m).path))
}

/// Answers after a moment, and knows how many questions were ever under way at once.
private final class BusyServer: HTTPTransport {
    let seen = Mutex<(now: Int, most: Int, paths: [String])>((0, 0, []))
    let answer: @Sendable (String) -> Data?
    init(_ answer: @escaping @Sendable (String) -> Data?) { self.answer = answer }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let path = request.url?.path ?? ""
        seen.withLock { ($0.now, $0.most) = ($0.now + 1, max($0.most, $0.now + 1)); $0.paths.append(path) }
        defer { seen.withLock { $0.now -= 1 } }
        try await Task.sleep(for: .milliseconds(2))
        let data = answer(path)
        return (data ?? Data(), HTTPURLResponse(url: request.url!, statusCode: data == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!)
    }
}

/// A season added in one go leaves room for the page opened meanwhile, and its episodes ask for their show and its
/// pictures together. The two under way at the start can both ask.
@Test func aSeasonsDetailsComeTwoAtATimeAndWhatItSharesOnce() async throws {
    let s = store()
    defer { try? FileManager.default.removeItem(at: s.root) }
    var show = BaseItem(id: "t1", name: "Harbour Lights", serverID: "s1", type: "Series")
    show.backdropImageTags = ["b1"]
    let backdrop = try #require(show.image(.backdrop, maxWidth: 600))
    let showJSON = try JellyfinJSON.encoder.encode(show)
    let server = BusyServer { path in
        if path == "/Items/t1" { return showJSON }
        if path.hasSuffix("/Images/Backdrop") { return Data("jpeg".utf8) }
        if path.hasPrefix("/MediaSegments/") { return Data(#"{"Items":[{"Type":"Intro","StartTicks":0,"EndTicks":900000000}]}"#.utf8) }
        var episode = BaseItem(id: String(path.dropFirst("/Items/".count)), name: "Episode", serverID: "s1", type: "Episode")
        episode.seriesID = "t1"
        return try? JellyfinJSON.encoder.encode(episode)
    }
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Phone"),
        token: "T", userID: "u1", transport: server)
    let season = (1...12).map { manifest("e\($0)") }, batch = DownloadStore.Batch()
    for m in season { try s.create(m) }
    let whole = await withTaskGroup(of: Bool.self) { group in
        for m in season {
            group.addTask { await s.saveSidecars(m, client: client, batch: batch) { _, series in [series?.image(.backdrop, maxWidth: 600)].compactMap { $0 } } }
        }
        return await group.reduce(true) { $0 && $1 }
    }
    #expect(whole)
    for m in season {
        #expect(s.item(for: m)?.id == m.itemID && s.series(for: m)?.name == "Harbour Lights")
        #expect(s.segments(for: m) == [MediaSegment(kind: .intro, start: 0, end: 90)])
        #expect(FileManager.default.fileExists(atPath: try s.folder(m).appending(path: "images/\(backdrop.cacheName)").path))
    }
    let (_, most, paths) = server.seen.withLock { $0 }
    #expect(most == 2)
    #expect(paths.count { $0 == "/Items/t1" } <= 2 && paths.count { $0.hasSuffix("/Images/Backdrop") } <= 2)
    #expect(paths.count <= 12 + 12 + 2 + 2)
}

/// Stopped as it began, a season was still asked for to its last episode, and those already under way for their pictures
/// and subtitles, which a server reads a whole file for.
@Test func aStoppedSeasonIsAskedForNoFurther() async throws {
    let s = store()
    let season = (1...12).map { manifest("e\($0)") }
    let batch = DownloadStore.Batch()
    for m in season { try s.create(m) }
    let transport = FakeTransport { _ in
        season.forEach(s.remove)
        return (200, Data(#"{"Id":"e","Name":"Episode","Type":"Episode","SeriesId":"t1"}"#.utf8))
    }
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!,
        identity: ClientIdentity(deviceID: "D", deviceName: "Phone"), token: "T", userID: "u1", transport: transport)
    await withTaskGroup(of: Void.self) { group in
        for m in season { group.addTask { _ = await s.saveSidecars(m, client: client, batch: batch) { _, _ in [] } } }
    }
    // Two at a time: the second was on its way.
    #expect((1...2).contains(transport.requests.count))
}

/// The server numbers every track anew once it gains a subtitle file. The saved subtitles are named by the numbers they
/// had, so a later pass keeps those, and fetches none by a number that means another track by now.
@Test func aSubtitleAddedOnTheServerRenamesNoneOfTheSaved() async throws {
    let s = store()
    let m = manifest("e1")
    try s.create(m)
    func track(_ index: Int, _ title: String, _ language: String) -> MediaStream {
        var track = MediaStream(type: "Subtitle", index: index, codec: "subrip", language: language)
        track.title = title
        return track
    }
    func film(_ tracks: [MediaStream]) throws -> Data {
        var film = BaseItem(id: "e1", name: "The Lamp Room", serverID: "s1", type: "Movie")
        film.mediaSources = [MediaSource(id: "e1-src", container: "mkv", mediaStreams: tracks)]
        return try JellyfinJSON.encoder.encode(film)
    }
    let before = try film([track(2, "Full", "eng"), track(3, "SDH", "eng"), track(4, "Full", "spa")])
    let served = Locked(before), spanishIsReady = Locked(false)
    let listComes = Locked(true)
    let transport = FakeTransport { request in
        let path = request.url?.path ?? ""
        if path == "/Items/e1" { return listComes.value ? (200, served.value) : (503, Data()) }
        guard path.contains("/Subtitles/"), spanishIsReady.value || !path.contains("/Subtitles/4/") else { return (404, Data()) }
        return (200, Data("1\n".utf8))
    }
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Phone"),
        token: "T", userID: "u1", transport: transport)
    func pass(keepSaved: Bool = true) async {
        await s.saveSidecars(m, client: client, includeEmbeddedSubtitles: true, keepSaved: keepSaved) { _, _ in [] }
    }
    func saved() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: s.folder(m).appending(path: "subs").path).sorted() }
    func numbers() -> [String]? { s.item(for: m)?.mediaSources?.first?.mediaStreams.map { "\($0.index) \($0.title ?? "") \($0.language ?? "")" } }
    await pass(keepSaved: false)
    #expect(try saved() == ["2.eng.srt", "3.eng.srt"])

    served.value = try film([track(0, "Added", "fre"), track(3, "Full", "eng"), track(4, "SDH", "eng"), track(5, "Full", "spa")])
    spanishIsReady.value = true
    await pass()
    #expect(numbers() == ["2 Full eng", "3 SDH eng", "4 Full spa"])
    #expect(try saved() == ["2.eng.srt", "3.eng.srt"])
    // Nor when the new list doesn't come: English was fetched as number 4 and shown as Spanish.
    listComes.value = false
    await pass()
    #expect(try saved() == ["2.eng.srt", "3.eng.srt"])
    listComes.value = true

    // Numbered as before, the one still missing is fetched.
    served.value = before
    await pass()
    #expect(try saved() == ["2.eng.srt", "3.eng.srt", "4.spa.srt"])
}

/// A film that only mpv plays has its picture subtitles inside, where mpv reads them. A copy that AVPlayer opens needs
/// each as a file, as does one that is a file of its own on the server.
@Test(arguments: [("mkv", nil), ("mp4", nil), ("mp4", 4_000_000)] as [(String, Int?)])
func pictureSubtitlesInsideAnMKVAreNotFetchedToo(container: String, convertedBitrate: Int?) async throws {
    let s = store()
    defer { try? FileManager.default.removeItem(at: s.root) }
    var m = DownloadManifest(itemID: "e1", serverID: "s1", sourceID: "e1-src", container: container, total: 10)
    m.convertedBitrate = convertedBitrate
    try s.create(m)
    var film = BaseItem(id: "e1", name: "The Lamp Room", serverID: "s1", type: "Movie")
    let tracks = [(0, "PGSSUB", true), (3, "PGSSUB", false), (4, "PGSSUB", false), (5, "subrip", false)]
    film.mediaSources = [
        MediaSource(
            id: "e1-src", container: "mkv",
            mediaStreams: tracks.map { index, codec, isExternal in
                var track = MediaStream(type: .subtitle, index: index, codec: codec, language: "eng")
                track.isExternal = isExternal
                return track
            })
    ]
    let page = try JellyfinJSON.encoder.encode(film)
    let transport = FakeTransport { request in
        let path = request.url?.path ?? ""
        if path == "/Items/e1" { return (200, page) }
        return path.contains("/Subtitles/") ? (200, Data("1\n".utf8)) : (404, Data())
    }
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!,
        identity: ClientIdentity(deviceID: "D", deviceName: "Phone"), token: "T", userID: "u1", transport: transport)
    #expect(await s.saveSidecars(m, client: client, includeEmbeddedSubtitles: true) { _, _ in [] })
    let asked = transport.requests.compactMap(\.url).filter { $0.path.contains("/Subtitles/") }
    #expect(asked.count { $0.pathExtension == "sup" } == (container == "mkv" ? 1 : 3))
    let saved = try FileManager.default.contentsOfDirectory(atPath: s.folder(m).appending(path: "subs").path).sorted()
    let inside = container == "mkv" ? [] : ["3.eng.sup", "4.eng.sup"]
    #expect(saved == ["0.eng.sup"] + inside + ["5.eng.srt"])
}

/// Left inside the film, they are still found by their number when the server counts all tracks anew for a subtitle file
/// it has gained, which comes to the download as well.
@Test func aPictureSubtitleInsideTheFilmIsFoundOnceTheServerNumbersAnew() async throws {
    let s = store()
    defer { try? FileManager.default.removeItem(at: s.root) }
    let m = manifest("e1")
    try s.create(m)
    func film(_ added: [MediaStream]) throws -> Data {
        var film = BaseItem(id: "e1", name: "The Lamp Room", serverID: "s1", type: "Movie")
        let inside = [("Video", "hevc"), ("Audio", "dts"), ("Subtitle", "PGSSUB"), ("Subtitle", "PGSSUB")]
        let tracks = inside.enumerated().map { place, track in
            var stream = MediaStream(
                type: .init(rawValue: track.0), index: added.count + place, codec: track.1, language: "eng")
            stream.isExternal = false
            return stream
        }
        film.mediaSources = [MediaSource(id: "e1-src", container: "mkv", mediaStreams: added + tracks)]
        return try JellyfinJSON.encoder.encode(film)
    }
    let served = Locked(try film([]))
    let transport = FakeTransport { request in
        let path = request.url?.path ?? ""
        if path == "/Items/e1" { return (200, served.value) }
        return path.contains("/Subtitles/") ? (200, Data("1\n".utf8)) : (404, Data())
    }
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!,
        identity: ClientIdentity(deviceID: "D", deviceName: "Phone"), token: "T", userID: "u1", transport: transport)
    func found(_ index: Int) throws -> Int? {
        let inFile = #"""
            [{"id":1,"type":"sub","lang":"eng","ff-index":2}, {"id":2,"type":"sub","lang":"eng","ff-index":3}]
            """#
        return MPVTrack.subtitleID(
            for: index, streams: try #require(s.item(for: m)?.mediaSources?.first?.mediaStreams), sidecars: [:],
            in: try JSONDecoder().decode([MPVTrack].self, from: Data(inFile.utf8)))
    }
    await s.saveSidecars(m, client: client, includeEmbeddedSubtitles: true) { _, _ in [] }
    #expect(try found(2) == 1 && found(3) == 2)

    var added = MediaStream(type: .subtitle, index: 0, codec: "subrip", language: "fre")
    added.isExternal = true
    served.value = try film([added])
    await s.saveSidecars(m, client: client, includeEmbeddedSubtitles: true, keepSaved: true) { _, _ in [] }
    #expect(try found(3) == 1 && found(4) == 2)
    let saved = try FileManager.default.contentsOfDirectory(atPath: s.folder(m).appending(path: "subs").path)
    #expect(saved == ["0.fre.srt"])
}

/// The server's file replaced by one with its two sounds the other way round: the download is still the old file. The same
/// file read anew is told by its size, and what the server calls its tracks by now is taken over.
@Test func aFilmReplacedOnTheServerKeepsItsOwnTracksHere() async throws {
    let s = store()
    defer { try? FileManager.default.removeItem(at: s.root) }
    let m = manifest("e1")
    try s.create(m)
    func film(_ titles: [String], size: Int64) throws -> Data {
        var film = BaseItem(id: "e1", name: "The Lamp Room", serverID: "s1", type: "Movie")
        let tracks = titles.enumerated().map { index, title in
            var track = MediaStream(type: .audio, index: index, codec: "aac", language: "eng")
            track.title = title
            return track
        }
        film.mediaSources = [MediaSource(id: "e1-src", container: "mkv", mediaStreams: tracks, size: size)]
        return try JellyfinJSON.encoder.encode(film)
    }
    let served = Locked(try film(["Main", "Commentary"], size: 10))
    let transport = FakeTransport { $0.url?.path == "/Items/e1" ? (200, served.value) : (404, Data()) }
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!,
        identity: ClientIdentity(deviceID: "D", deviceName: "Phone"), token: "T", userID: "u1", transport: transport)
    func titles() -> [String?] { s.item(for: m)?.mediaSources?.first?.mediaStreams.map(\.title) ?? [] }
    await s.saveSidecars(m, client: client, includeEmbeddedSubtitles: true) { _, _ in [] }
    served.value = try film(["Commentary", "Main"], size: 12)
    await s.saveSidecars(m, client: client, includeEmbeddedSubtitles: true, keepSaved: true) { _, _ in [] }
    #expect(titles() == ["Main", "Commentary"])
    served.value = try film(["Surround", "Commentary"], size: 10)
    await s.saveSidecars(m, client: client, includeEmbeddedSubtitles: true, keepSaved: true) { _, _ in [] }
    #expect(titles() == ["Surround", "Commentary"])
}

/// A subtitle keeps its own format: Jellyfin's codec names become the file's extension.
@Test func subtitleKeepsItsFormat() {
    #expect(DownloadStore.subtitleExtension("subrip") == "srt")
    #expect(DownloadStore.subtitleExtension("webvtt") == "vtt")
    #expect(DownloadStore.subtitleExtension("PGSSUB") == "sup")
    #expect(DownloadStore.subtitleExtension("ass") == "ass")
    #expect(DownloadStore.subtitleExtension("../x") == nil && DownloadStore.subtitleExtension(nil) == nil)
    // Subtitle formats only: a server's codec name never makes a file another app would run.
    #expect(DownloadStore.subtitleExtension("ssa") == "ssa" && DownloadStore.subtitleExtension("command") == nil)
}

private func quarantined(_ url: URL) throws -> Bool {
    let values = try url.resourceValues(forKeys: [.quarantinePropertiesKey])
    return values.quarantineProperties?["LSQuarantineAgentName"] as? String == "Kinofin"
}

/// Opened with another app, a finished download goes through Gatekeeper as one from a browser would.
@Test func finishedFileIsQuarantined() throws {
    let s = store()
    let m = manifest()
    try s.create(m)
    try Data(count: 10).write(to: s.partURL(m))
    try s.finish(m)
    #expect(try quarantined(s.fileURL(m)))
}

/// A symlink planted in the folder never takes the scan, a write or a remove out of it: a server's folder or a
/// download's that is a link is not one.
@Test func symlinksInTheFolderAreNotFollowed() throws {
    let fm = FileManager.default
    let s = store()
    let outside = fm.temporaryDirectory.appending(path: "kinofin-outside-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: outside) }
    for name in ["dune", "keep", "x"] { try fm.createDirectory(at: outside.appending(path: name), withIntermediateDirectories: true) }
    try fm.createDirectory(at: s.root.appending(path: "s2"), withIntermediateDirectories: true)
    try fm.createSymbolicLink(at: s.root.appending(path: "s1"), withDestinationURL: outside)
    try fm.createSymbolicLink(at: s.root.appending(path: "s2/x"), withDestinationURL: outside.appending(path: "x"))
    _ = s.scan()
    #expect(fm.fileExists(atPath: outside.appending(path: "keep").path))
    let m = manifest()
    #expect(throws: (any Error).self) { try s.folder(m) }
    #expect(throws: (any Error).self) { try s.create(m) }
    s.remove(m)
    #expect(fm.fileExists(atPath: outside.appending(path: "dune").path))
    let x = DownloadManifest(itemID: "x", serverID: "s2", sourceID: "x", container: "mkv", total: 1)
    #expect(throws: (any Error).self) { try s.folder(x) }
    s.remove(x)
    #expect(fm.fileExists(atPath: outside.appending(path: "x").path))
}

/// What is fetched beside a download keeps 20 GB of the disk free too: a server listing a thousand huge subtitles
/// can't fill it.
@Test func sidecarsKeepTwentyGBFree() async throws {
    let s = DownloadStore(
        root: FileManager.default.temporaryDirectory.appending(path: "kinofin-downloads-\(UUID().uuidString)"),
        freeSpace: { 20_000_000_005 })
    let m = manifest("e1")
    try s.create(m)
    var external = MediaStream(type: "Subtitle", index: 3, codec: "subrip", language: "eng")
    external.isExternal = true
    var episode = BaseItem(id: "e1", name: "The Lamp Room", serverID: "s1", type: "Episode")
    episode.mediaSources = [MediaSource(id: "e1-src", container: "mkv", mediaStreams: [external])]
    try JellyfinJSON.encoder.encode(episode).write(to: s.folder(m).appending(path: "item.json"))
    let transport = FakeTransport { request in
        request.url?.path == "/Videos/e1/e1-src/Subtitles/3/Stream.srt" ? (200, Data("0123456789".utf8)) : (404, Data())
    }
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: transport)
    await s.saveSidecars(m, client: client) { _, _ in [] }
    #expect(transport.requests.contains { $0.url?.path.contains("/Subtitles/3/") == true })
    #expect(!FileManager.default.fileExists(atPath: try s.folder(m).appending(path: "subs/3.eng.srt").path))

    // With less than that free none of it could be kept, so nothing is asked for, however often the app is opened.
    let asked = transport.requests.count
    await DownloadStore(root: s.root, freeSpace: { 19_999_999_999 }).saveSidecars(m, client: client) { _, _ in [] }
    #expect(transport.requests.count == asked)
}

/// A page's backdrop and the player's stills are asked for wider than a download saves them: the saved one stands in, the
/// widest there is, and never another picture of the title.
@Test func aSavedPictureIsFoundByItsAddress() throws {
    let s = store()
    let m = manifest()
    try s.create(m)
    let images = try s.folder(m).appending(path: "images")
    try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
    func ref(_ kind: ImageKind, _ tag: String, _ width: Int) -> ImageRef { ImageRef(serverID: m.serverID, itemID: "e1", kind: kind, tag: tag, maxWidth: width) }
    for (picture, data) in [(ref(.backdrop, "t", 360), "narrow"), (ref(.backdrop, "t", 600), "wide"), (ref(.backdrop, "old", 900), "old")] {
        try Data(data.utf8).write(to: images.appending(path: picture.cacheName))
    }
    let base = try #require(URL(string: "https://home.invalid/jellyfin"))
    #expect(s.image(at: ref(.backdrop, "t", 1_600).url(baseURL: base)) == Data("wide".utf8))
    #expect(s.image(at: ref(.logo, "t", 720).url(baseURL: base)) == nil)
    #expect(s.image(at: base) == nil)
}

/// Once transfers run, a finished file is between its part and its name for a moment, and a new download's folder has
/// no manifest yet: a scan then reads without deleting either. Launch's scan still tidies.
@Test func anUntidiedScanLeavesAFolderMidMove() throws {
    let s = store()
    let m = manifest()
    try s.create(m)
    try FileManager.default.removeItem(at: s.partURL(m))
    let filling = try s.folder(m).deletingLastPathComponent().appending(path: "filling")
    try FileManager.default.createDirectory(at: filling, withIntermediateDirectories: true)
    #expect(s.scan(tidy: false).isEmpty)
    #expect(FileManager.default.fileExists(atPath: try s.folder(m).path) && FileManager.default.fileExists(atPath: filling.path))
    _ = s.scan()
    #expect(!FileManager.default.fileExists(atPath: try s.folder(m).path) && !FileManager.default.fileExists(atPath: filling.path))
}

/// Where the app really keeps them (a path with no symlink in it), folders are listed with a trailing slash that a
/// path built by hand lacks. Compared as URLs, every download was skipped at the next launch: finished files missing
/// from Downloads, the rest never resumed (the owner's phone, 2026-12-15).
@Test func aRelaunchFindsDownloadsOutsideTheTemporaryFolder() throws {
    let root = URL.cachesDirectory.appending(path: "kinofin-downloads-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = DownloadStore(root: root)
    let done = DownloadManifest(itemID: "done", serverID: "s", sourceID: "a", container: "mkv", total: 4)
    let coming = DownloadManifest(itemID: "coming", serverID: "s", sourceID: "b", container: "mkv", total: 4)
    for manifest in [done, coming] { try store.create(manifest) }
    try store.finish(done)
    let found = DownloadStore(root: store.root).scan()
    #expect(Dictionary(uniqueKeysWithValues: found.map { ($0.manifest.itemID, $0.done) }) == ["done": true, "coming": false])
}
