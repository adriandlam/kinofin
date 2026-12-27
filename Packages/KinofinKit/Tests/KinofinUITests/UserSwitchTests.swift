import AVFoundation
import AppKit
import Foundation
@testable import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

@testable import KinofinUI

private func account(_ server: String, _ user: String, _ name: String, tag: String? = nil) -> Account {
    Account(
        serverID: server, serverName: server == "s1" ? "home" : "edinburgh",
        baseURL: URL(string: server == "s1" ? "https://a.example.com" : "https://b.example.com")!, userID: user, userName: name,
        primaryImageTag: tag)
}

/// Home's server has two people on it, the other server one of them.
private let family = [account("s1", "u1", "alex"), account("s1", "u2", "Robin", tag: "r1"), account("s2", "u9", "alex")]

@MainActor private func library(_ transport: any HTTPTransport, folder: URL, prefs: Preferences) async -> LibraryModel {
    let store = AccountStore(
        file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain(), service: "t"))
    for account in family { await store.add(account, token: "T-\(account.userID)") }
    let identity = ClientIdentity(deviceID: "D1", deviceName: "Mac")
    let library = makeLibrary(
        accounts: store, identity: identity, transport: transport,
        cache: HomeCache(file: folder.appending(path: "home.json")),
        imageCache: DiskImageCache(directory: folder.appending(path: "images")),
        session: SignedInAccounts(
            accounts: store, identity: identity, transport: transport, prefs: prefs, discover: nil, sleep: { _ in await Task.yield() }))
    library.remembers = prefs
    await library.loadAccounts()
    return library
}

private func prefs() throws -> Preferences {
    Preferences(defaults: try #require(testDefaults(suiteName: "users-\(UUID().uuidString)")))
}

private func userID(_ request: URLRequest) -> String? {
    URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "userId" }?.value
}

/// One person at a time, on their own servers: the first signed in, until another is picked. Each person is listed once
/// however many servers they are on.
@MainActor @Test func onePersonAtATime() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = await library(FakeTransport { _ in (404, Data()) }, folder: folder, prefs: try prefs())
    #expect(library.accounts.map(\.id) == ["s1/u1", "s2/u9"] && library.allAccounts.count == 3)
    #expect(library.people == ["alex", "Robin"] && library.currentPerson == "alex")
    #expect(library.client(for: "s1")?.userID == "u1")
}

/// Switching to Robin: home's server answers as Robin, and the other, which Robin isn't on, is asked nothing and is
/// nowhere in the app. Home, the grids and the playlists ask again as Robin, nobody is signed out, and Robin is who the
/// app opens as next time.
@MainActor @Test func switchingUser() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = FakeTransport { _ in (404, Data()) }
    let saved = try prefs()
    let model = await library(transport, folder: folder, prefs: saved)
    let movies = model.grid(.movies)
    await model.load(movies)
    model.path = [.grid(.genre("Drama"))]

    let asAlex = transport.requests.count
    await model.switchUser(to: "robin")
    #expect(model.accounts.map(\.id) == ["s1/u2"] && model.currentPerson == "Robin" && model.allAccounts.count == 3)
    #expect(model.client(for: "s2") == nil && model.remoteClients.map(\.serverID) == ["s1"])
    #expect(model.path.isEmpty && model.needsSignIn.isEmpty)
    #expect(!transport.requests.dropFirst(asAlex).contains { $0.url?.host() == "b.example.com" })
    let home = transport.requests.filter { $0.url?.host() == "a.example.com" && $0.url?.path == "/UserViews" }
    #expect(home.last.flatMap(userID) == "u2")
    #expect(home.last?.value(forHTTPHeaderField: "Authorization")?.contains("T-u2") == true)
    let before = transport.requests.count
    #expect(model.grid(.movies) !== movies)
    await model.load(model.grid(.movies))
    #expect(transport.requests.dropFirst(before).contains { $0.url?.host() == "a.example.com" && userID($0) == "u2" })

    let next = await library(transport, folder: folder, prefs: saved)
    #expect(next.accounts.map(\.id) == ["s1/u2"])
}

/// A film playing as the person changes was the last one's: it closes, with its place told to its server as theirs.
/// Up Next would have played on as somebody else, or, on a server they aren't on, unseen.
@MainActor @Test func switchingUserEndsTheFilmPlaying() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = await library(FakeTransport { _ in (404, Data()) }, folder: folder, prefs: try prefs())
    let film = BaseItem(id: "m1", name: "Low Tide", serverID: "s2", type: "Movie")
    let copy = PlayableCopy(serverID: "s2", serverName: "edinburgh", itemID: "m1", source: MediaSource(id: "m1", container: "mkv"))
    model.play(film, copy: copy, from: .resume(nil), copies: [copy])
    model.queue = [MergedItem(serverID: "s2", item: film)]
    #expect(model.playing != nil)
    await model.switchUser(to: "alex")
    #expect(model.playing != nil)
    await model.switchUser(to: "Robin")
    #expect(model.playing == nil && model.queue == nil)
}

/// A film the switch closed whose server is away: where alex got to waits for him, also on a server Robin isn't on. It is
/// never Robin's, and neither is the watched mark on the film's other copy.
@MainActor @Test func aPlaceThatWaitsIsNeverTheNextPersons() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = await library(FakeTransport { _ in throw JellyfinError.unreachable }, folder: folder, prefs: try prefs())
    let film = BaseItem(id: "m1", name: "Low Tide", serverID: "s1", type: "Movie")
    let copies = ["s1", "s2"].map { PlayableCopy(serverID: $0, serverName: $0, itemID: "m1", source: MediaSource(id: "m1", container: "mkv")) }
    let alexs = model.detailServers
    await model.switchUser(to: "Robin")
    await model.reportWaits(.progress(ticks: 9_000_000_000, at: Date(), finished: false), item: film, copy: copies[0], copies: copies, servers: alexs)
    await model.reportWaits(.progress(ticks: 0, at: Date(), finished: true), item: film, copy: copies[1], copies: copies, servers: alexs)
    #expect(model.waiting.isEmpty)
    await model.switchUser(to: "alex")
    #expect(model.waiting.map(\.serverID) == ["s1", "s2"])
}

/// Downloads from a server Robin isn't on are out of sight and out of reach of Remove All while Robin uses the Mac:
/// the files and the keep rules are alex's, and are there again for him.
@MainActor @Test func aSwitchKeepsTheDownloadsOfTheLastPersonsServers() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = await library(FakeTransport { _ in (404, Data()) }, folder: folder, prefs: try prefs())
    model.downloads = Downloader(store: model.downloadStore, configuration: StubServer.configuration) { [weak model] in model?.client(for: $0) }
    func download(_ server: String) -> Download {
        Download(manifest: DownloadManifest(itemID: "e1", serverID: server, sourceID: "e1", container: "mkv", total: 10), bytes: 4, state: .paused)
    }
    model.downloads.downloads = [download("s1"), download("s2")]
    model.rules = ["s1", "s2"].map { DownloadRule(serverID: $0, show: BaseItem(id: "t1", name: "Harbour Lights", serverID: $0, type: "Series"), count: 3) }
    #expect(model.shownDownloads.count == 2 && model.keptShows.count == 2)

    await model.switchUser(to: "Robin")
    #expect(model.shownDownloads.map(\.id) == ["s1/e1"] && model.keptShows.map(\.serverID) == ["s1"])
    model.removeAllDownloads()
    #expect(!model.canResumeAll && model.keptShows.isEmpty)
    await model.switchUser(to: "alex")
    #expect(model.shownDownloads.map(\.id) == ["s2/e1"] && model.canResumeAll)
    #expect(model.keptShows.map(\.serverID) == ["s2"] && model.downloadStore.rules().map(\.serverID) == ["s2"])
    // Nobody signed in to it any more: still listed, or nothing could remove it.
    await model.session.signOut(model.allAccounts.filter { $0.serverID == "s2" })
    #expect(model.shownDownloads.map(\.id) == ["s2/e1"])
}

private let harbourLights = MergedItem(
    serverID: "s1", item: BaseItem(id: "t1", name: "Harbour Lights", serverID: "s1", type: .series))

/// A Mac that removes watched downloads, their files going nowhere. `watched`: which of the show's six episodes each person
/// has seen, by their ID on the server.
@MainActor private func keepingMac(
    _ folder: URL, watched: Locked<[String: Set<Int>]>
) async throws -> (LibraryModel, GatedTransport) {
    let shows = FakeTransport { request in
        guard request.url?.path == "/Shows/t1/Episodes" else { return (404, Data()) }
        let theirs = userID(request).flatMap { watched.value[$0] } ?? []
        let list = (1...6).map { number in
            var item = episode("e\(number)", show: "Harbour Lights", season: 1, number: number, minutes: 50)
            item.mediaSources = [MediaSource(id: item.id, container: "mkv", size: 2_000_000_000)]
            item.userData = UserData(played: theirs.contains(number))
            return item
        }
        return (200, Data("{\"Items\":".utf8) + json(list) + Data(",\"TotalRecordCount\":\(list.count)}".utf8))
    }
    let gate = GatedTransport(shows)
    let saved = try prefs()
    saved.removeWatchedDownloads = true
    let model = await library(gate, folder: folder, prefs: saved)
    model.downloads = Downloader(
        store: model.downloadStore, configuration: StubServer.configuration, freeSpace: { 1_000_000_000_000 },
        client: { _ in nil })
    return (model, gate)
}

/// alex keeps the next episodes of a show Robin has seen. With Robin here they stay, nothing of Robin's comes beside them,
/// and nothing says that the show is kept for Robin; alex's own watching counts again once he is back.
@MainActor @Test func aKeptShowGoesByWhoKeepsIt() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let watched = Locked<[String: Set<Int>]>(["u2": [1, 2, 3]])
    let (model, gate) = try await keepingMac(folder, watched: watched)
    func kept() -> [String] { model.downloads.downloads.map(\.manifest.itemID) }
    await model.keepNext(harbourLights, serverID: "s1")
    #expect(kept() == ["e1", "e2", "e3"] && model.keptShows.count == 1)

    await model.switchUser(to: "Robin")
    await model.evaluateRules()
    #expect(kept() == ["e1", "e2", "e3"] && !model.cards.cards.contains { $0.title.hasPrefix("Removed") })
    #expect(model.rule(for: harbourLights) == nil && model.keptShows.isEmpty)

    await model.switchUser(to: "alex")
    watched.value["u1"] = [1]
    await model.evaluateRules()
    #expect(kept() == ["e2", "e3", "e4"])

    // Robin is chosen while the server still answers for alex: nothing goes, and none comes with Robin's sign-in.
    watched.value["u1"] = [1, 2]
    gate.hold { $0.url?.path == "/Shows/t1/Episodes" }
    let asking = Task { await model.evaluateRules() }
    await gate.untilHeld()
    await model.switchUser(to: "Robin")
    gate.open()
    await asking.value
    #expect(kept() == ["e2", "e3", "e4"])

    // One an older build made names nobody, and goes on for whoever is on its server.
    model.rules[0].ownerUserID = nil
    #expect(model.rule(for: harbourLights) != nil && model.keptShows.count == 1)
    await model.switchUser(to: "alex")
    await model.evaluateRules()
    #expect(kept() == ["e3", "e4", "e5"])
}

/// Both keep the show: what came for one goes by what that one has watched, and neither ends it for the other.
@MainActor @Test func twoPeopleKeepOneShow() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let watched = Locked<[String: Set<Int>]>(["u2": [1, 2, 3]])
    let (model, _) = try await keepingMac(folder, watched: watched)
    func kept() -> Set<String> { Set(model.downloads.downloads.map(\.manifest.itemID)) }
    func keepers() -> [String?] { model.downloadStore.rules().map(\.ownerUserID) }
    await model.keepNext(harbourLights, serverID: "s1")
    await model.switchUser(to: "Robin")
    await model.keepNext(harbourLights, serverID: "s1")
    #expect(kept() == ["e1", "e2", "e3", "e4", "e5", "e6"])
    #expect(keepers() == ["u1", "u2"] && model.keptShows.map(\.ownerUserID) == ["u2"])

    // Each has seen one that came for themselves, and one or more that came for the other.
    watched.value = ["u1": [1, 4], "u2": [1, 2, 3, 5]]
    await model.evaluateRules()
    #expect(kept() == ["e1", "e2", "e3", "e4", "e6"])
    await model.switchUser(to: "alex")
    await model.evaluateRules()
    #expect(kept() == ["e2", "e3", "e4", "e5", "e6"])

    // alex ends his, then Robin. What alex deleted from the show stays away from him until nobody keeps it.
    model.removeDownload("s1/e6")
    await model.keepNext(harbourLights, serverID: nil)
    #expect(keepers() == ["u2"] && model.keptShows.isEmpty)
    model.removeAllDownloads()
    #expect(keepers() == ["u2"] && model.remembers?.declinedKeepEpisodes == ["u1/s1/t1/e6"])
    await model.switchUser(to: "Robin")
    model.removeAllDownloads()
    #expect(keepers().isEmpty && model.remembers?.declinedKeepEpisodes == [])
}

/// alex signs out of the server he keeps the show from: it isn't kept for Robin, who never asked for it, so nothing says so
/// and nothing comes. Signed in again, alex has it as it was, as he has his downloads.
@MainActor @Test func aKeptShowWaitsForWhoKeepsIt() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let watched = Locked<[String: Set<Int>]>(["u2": [1, 2, 3]])
    let (model, _) = try await keepingMac(folder, watched: watched)
    func kept() -> [String] { model.downloads.downloads.map(\.manifest.itemID) }
    await model.keepNext(harbourLights, serverID: "s1")
    await model.session.signOut(model.allAccounts.filter { $0.userID == "u1" })
    for person in ["alex", "Robin"] {
        await model.switchUser(to: person)
        await model.evaluateRules()
        #expect(model.rule(for: harbourLights) == nil && model.keptShows.isEmpty && kept() == ["e1", "e2", "e3"])
    }

    var alex = family[0]
    alex.person = "alex"
    await model.store.add(alex, token: "T-u1")
    await model.loadAccounts()
    await model.switchUser(to: "alex")
    watched.value["u1"] = [1]
    await model.evaluateRules()
    #expect(model.keptShows.count == 1 && kept() == ["e2", "e3", "e4"])
}

/// Each person's picture where the server has one, else their eyes.
@MainActor @Test func peopleFaces() async throws {
    let rep = try #require(NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    let face = try #require(rep.representation(using: .png, properties: [:]))
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = FakeTransport { request in
        request.url?.path == "/UserImage" ? (200, face) : (404, Data())
    }
    let library = await library(transport, folder: folder, prefs: try prefs())
    await library.loadFaces()
    #expect(library.face(of: "Robin") != nil && library.face(of: "alex") == nil)
    #expect(transport.requests.first { $0.url?.path == "/UserImage" }.flatMap(userID) == "u2")
    // A menu item's image: the face drawn at the menu's 16 pt, the picture or the eyes.
    for name in library.people {
        let image = ProfileFace.menuImage(name: name, image: library.face(of: name))
        #expect(image.size == CGSize(width: 16, height: 16) && image.representations.first?.pixelsWide == 32)
    }
}

/// Add User… on a server already added: the sign-in sheet opens on that server's sign-in, and the person who signs
/// in is switched to, with everyone else still signed in.
@MainActor @Test func addingAUser() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let robin = #"{"User":{"Name":"Robin","ServerId":"s1","Id":"u2"},"AccessToken":"T2","ServerId":"s1"}"#
    let transport = FakeTransport { request in
        switch request.url?.path {
        case "/System/Info/Public": (200, Fixture.data("public-info.json"))
        case "/Users/Public": (200, Data("[]".utf8))
        case "/QuickConnect/Enabled": (200, Data("true".utf8))
        case "/Users/AuthenticateByName": (200, Data(robin.utf8))
        default: (404, Data())
        }
    }
    // Its own preferences: who is in use is kept in them.
    let app = makeApp(transport, folder: folder, prefs: try prefs())
    await app.accounts.add(account("s1", "u1", "alex"), token: "T1")
    await app.start()
    let library = try #require(app.library)
    await app.addUser(to: "s1")
    let sheet = try #require(app.sheet)
    #expect(sheet.path == [.username] && sheet.serverURL?.absoluteString == "https://a.example.com")
    sheet.username = "Robin"
    sheet.password = "pw"
    await sheet.submitCredentials()
    #expect(sheet.step == .signedIn && app.session.currentPerson == "Robin")
    await sheet.next()
    await waitUntil { library.currentPerson == "Robin" }
    #expect(app.sheet == nil && library.allAccounts.map(\.id) == ["s1/u1", "s1/u2"])
}

/// Switched to Robin while home's server is away: Home never shows alex's Continue Watching as if it were Robin's, from
/// that server or the other one. Back as alex, his is there again.
@MainActor @Test func switchingWhileAServerIsAway() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = FakeTransport { request in
        if request.url?.host() == "a.example.com", request.value(forHTTPHeaderField: "Authorization")?.contains("T-u2") == true {
            throw URLError(.notConnectedToInternet)
        }
        switch request.url?.path {
        case "/UserViews": return (200, Fixture.data("views.json"))
        case "/UserItems/Resume": return (200, Fixture.data("resume.json"))
        case "/Shows/NextUp": return (200, Fixture.data("nextup.json"))
        case "/Items/Latest": return (200, Data("[]".utf8))
        default: return (404, Data())
        }
    }
    let model = await library(transport, folder: folder, prefs: try prefs())
    await model.refreshHome()
    #expect(model.home?.continueWatching.contains { $0.copies.contains { $0.serverID == "s1" } } == true)

    let alexs = model.home?.continueWatching
    await model.switchUser(to: "Robin")
    #expect(model.home?.continueWatching.isEmpty != false)
    await model.switchUser(to: "alex")
    #expect(model.home?.continueWatching == alexs)
}

/// With a server off or busy, a refresh of Home is under way for as long as ten seconds. Robin has their own Home, search
/// and marks at once all the same: until it ended they were alex's, and a film marked there was marked for him.
@MainActor @Test func aSwitchDoesNotWaitForTheLastPersonsHome() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = FakeTransport { request in
        switch request.url?.path {
        case "/UserViews": (200, Fixture.data("views.json"))
        case "/UserItems/Resume": (200, Fixture.data("resume.json"))
        case "/Shows/NextUp": (200, Fixture.data("nextup.json"))
        case "/Items/Latest": (200, Data("[]".utf8))
        default: (404, Data())
        }
    }
    let gate = GatedTransport(server)
    let model = await library(gate, folder: folder, prefs: try prefs())
    gate.hold { userID($0) == "u1" }
    let refreshing = Task { await model.refreshHome() }
    await gate.untilHeld()
    let switching = Task { await model.switchUser(to: "Robin") }
    await waitUntil { model.homeModel.snapshot?.spotlightAccounts == ["s1/u2"] }
    #expect(gate.held > 0 && model.titles.servers.map(\.client.userID) == ["u2"])
    // alex's answers, once they come, don't take its place.
    gate.open()
    await refreshing.value
    await switching.value
    #expect(model.homeModel.snapshot?.spotlightAccounts == ["s1/u2"])
}

/// A playlist's server can answer once somebody else uses the Mac. What it says is for the person who asked: its card
/// named their playlist to the next one, and Play put their titles on for them.
@MainActor @Test(arguments: ["add", "create", "rename", "delete", "remove", "play"])
func whatAPlaylistsServerSaysLateIsNotForTheNextPerson(_ change: String) async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let film = BaseItem(id: "m1", name: "Arrival", serverID: "s1", type: .movie)
    let server = FakeTransport { request in
        guard request.httpMethod == "GET", request.url?.host() == "a.example.com" else { return (403, Data()) }
        switch request.url?.path {
        case "/Items":
            let friday = BaseItem(id: "friday", name: "Friday Films", serverID: "s1", type: .playlist)
            return (200, Data(#"{"TotalRecordCount":1,"Items":"#.utf8) + json([friday]) + Data("}".utf8))
        case "/Playlists/friday/Items":
            var entry = film
            entry.playlistItemID = "entry"
            return (200, Data(#"{"TotalRecordCount":1,"Items":"#.utf8) + json([entry]) + Data("}".utf8))
        case "/Items/m1":
            var whole = film
            whole.mediaSources = [MediaSource(id: "m1", container: "mkv")]
            return (200, try JellyfinJSON.encoder.encode(whole))
        default: return (404, Data())
        }
    }
    let gate = GatedTransport(server)
    let model = await library(gate, folder: folder, prefs: try prefs())
    await model.loadPlaylists()
    let friday = try #require(model.playlists.first)
    let title = MergedItem(serverID: "s1", item: film)
    let row = try #require(model.playlists(for: title).first)
    let page = try #require(model.playlist(LibraryModel.key(friday)))
    if change != "play" { await page.load(servers: model.detailServers) }
    let entry = page.entries.first
    gate.hold { $0.httpMethod != "GET" || $0.url?.path.hasPrefix("/Playlists/") == true }
    let asking = Task {
        switch change {
        case "add": await model.add(title, to: row)
        case "create": await model.createPlaylist(named: "Rainy Sunday", with: title)
        case "rename": await model.renamePlaylist(friday, to: "Saturday Films")
        case "delete": await model.deletePlaylist(friday)
        case "remove": if let entry { await model.remove(entry, from: page) }
        default: await model.playPlaylist(LibraryModel.key(friday))
        }
    }
    await gate.untilHeld()
    await model.switchUser(to: "Robin")
    gate.open()
    await asking.value
    #expect(model.cards.cards.map(\.title) == [] && model.playing == nil)
}

/// A Seerr title found in the library was found as the last person: after a switch it is looked up again, so its page
/// opens with the new person's watched marks, and only if they can see it at all.
@MainActor @Test func aSeerrTitleIsFoundAgainAfterASwitch() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = FakeTransport { request in
        // Home's server answers everything, so it is not counted down after the switch's refresh.
        guard request.url?.host() == "a.example.com" else { return (404, Data()) }
        guard request.url?.query()?.contains("searchTerm") == true else { return (200, Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8)) }
        var item = BaseItem(id: "v1", name: "The Long Voyage", serverID: "s1", type: "Movie")
        item.providerIDs = ["Tmdb": "1001"]
        item.userData = UserData(played: userID(request) == "u1")
        let items = String(decoding: try JellyfinJSON.encoder.encode([item]), as: UTF8.self)
        return (200, Data(#"{"Items":\#(items),"TotalRecordCount":1}"#.utf8))
    }
    let model = await library(transport, folder: folder, prefs: try prefs())
    let voyage = SeerrTitle(tmdbID: 1001, mediaType: .movie, title: "The Long Voyage", year: 2026, posterPath: nil, backdropPath: nil, overview: nil, status: .available, download: nil)
    #expect(await model.libraryItem(for: voyage)?.isPlayed == true)
    await model.switchUser(to: "robin")
    #expect(await model.libraryItem(for: voyage)?.isPlayed == false, "the last person's copy was opened")
}

/// Switching person never shows the last one's Favorites or "Because You Watched" while the new person's are on
/// their way: alex's stayed up as Robin's.
@MainActor @Test func switchingUserForgetsFavoritesAndBecause() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    var film = BaseItem(id: "m1", name: "Arrival", serverID: "s1", type: "Movie")
    film.providerIDs = ["Tmdb": "1"]
    film.userData = UserData(isFavorite: true)
    let films = try JSONSerialization.jsonObject(with: json([film]))
    let row: [String: Any] = ["BaselineItemName": "Arrival", "RecommendationType": "SimilarToRecentlyPlayed", "Items": films]
    let rows = try JSONSerialization.data(withJSONObject: [row])
    let listed = try JSONSerialization.data(withJSONObject: ["Items": films, "TotalRecordCount": 1])
    let none = Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8)
    let genres = try JSONSerialization.data(withJSONObject: [
        "Items": try JSONSerialization.jsonObject(with: json([BaseItem(id: "g1", name: "Drama", serverID: "s1", type: "Genre")])),
        "TotalRecordCount": 1,
    ])
    let server = FakeTransport { request in
        switch request.url?.path {
        case "/Genres": return (200, genres)
        case "/Movies/Recommendations": return (200, userID(request) == "u1" ? rows : Data("[]".utf8))
        case "/Items":
            // Only alex has a favourite.
            let favourites = request.url?.query?.contains("IsFavorite") == true
            return (200, !favourites || userID(request) == "u1" ? listed : none)
        default: return (404, Data())
        }
    }
    let gate = GatedTransport(server)
    let model = await library(gate, folder: folder, prefs: try prefs())
    await model.loadExplore()
    let favorites = model.grid(.favorites)
    await model.load(favorites)
    #expect(model.explore.becauseYouWatched.count == 1 && model.items(in: favorites).count == 1)
    gate.hold { userID($0) == "u2" && ($0.url?.path == "/Movies/Recommendations" || $0.url?.query?.contains("IsFavorite") == true) }
    await model.switchUser(to: "robin")
    #expect(model.explore.becauseYouWatched.isEmpty, "alex's Because rows stayed up as Robin's")
    #expect(model.grid(.favorites) !== favorites, "alex's Favorites stayed up as Robin's")
    #expect(model.items(in: model.grid(.favorites)).isEmpty && !model.grid(.favorites).loaded)
    gate.open()
}

/// Switch User leaves nothing made for the last person: no page of theirs pushed (a title's, a request's, the
/// results), and every grid, title's page, Explore and the search are made again for whoever it is now. Made in one
/// place, so nothing has to remember to clear them.
@MainActor @Test func switchingUserLeavesNothingOfTheLastPersons() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let film = BaseItem(id: "m1", name: "Arrival", serverID: "s1", type: "Movie")
    let listed = try JSONSerialization.data(withJSONObject: [
        "Items": try JSONSerialization.jsonObject(with: json([film])), "TotalRecordCount": 1,
    ])
    let transport = FakeTransport { request in
        request.url?.host() == "a.example.com" && request.url?.path == "/Items" ? (200, listed) : (404, Data())
    }
    let model = await library(transport, folder: folder, prefs: try prefs())
    let kinds: [GridKind] = [.movies, .shows, .collections, .favorites, .genre("Drama")]
    for kind in kinds { await model.load(model.grid(kind)) }
    let (grids, explore, search) = (kinds.map(model.grid), model.explore, model.search)
    let arrival = try #require(model.items(in: model.grid(.movies)).first)
    await model.detail(arrival).load()
    search.text = "arrival"
    await search.settled()
    #expect(search.results?.isEmpty == false && model.loadedDetail(arrival) != nil)
    let request = SeerrTitle(tmdbID: 1001, mediaType: .movie, title: "The Long Voyage", year: 2026, posterPath: nil, backdropPath: nil, overview: nil, status: .notRequested, download: nil)
    model.path = [.item(arrival), .request(request), .search]

    await model.switchUser(to: "robin")
    #expect(model.path.isEmpty)
    for (kind, old) in zip(kinds, grids) {
        #expect(model.grid(kind) !== old && model.items(in: model.grid(kind)).isEmpty, "alex's \(kind) stayed up as Robin's")
    }
    #expect(model.search !== search && model.search.results == nil && model.search.text.isEmpty)
    #expect(model.explore !== explore && model.loadedDetail(arrival) == nil)
    // The same person chosen again changes nothing: what is theirs stays.
    let movies = model.grid(.movies)
    await model.switchUser(to: "Robin")
    #expect(model.grid(.movies) === movies)
    // Somebody whose only server nobody else is on starts with none of it either.
    await model.store.add(account("s3", "u3", "Sam"), token: "T-u3")
    await model.loadAccounts()
    #expect(model.grid(.movies) === movies)
    await model.switchUser(to: "Sam")
    #expect(model.accounts.map(\.id) == ["s3/u3"] && model.grid(.movies) !== movies)
}

/// An Explore load asked as the last person and landing after the switch is dropped: alex's Because rows stayed up
/// as Robin's, held as fresh for five minutes.
@MainActor @Test func anExploreLoadFromBeforeASwitchNeverLands() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    var film = BaseItem(id: "m1", name: "Arrival", serverID: "s1", type: "Movie")
    film.providerIDs = ["Tmdb": "1"]
    let films = try JSONSerialization.jsonObject(with: json([film]))
    let row: [String: Any] = ["BaselineItemName": "Arrival", "RecommendationType": "SimilarToRecentlyPlayed", "Items": films]
    let rows = try JSONSerialization.data(withJSONObject: [row])
    let listed = try JSONSerialization.data(withJSONObject: ["Items": films, "TotalRecordCount": 1])
    let server = FakeTransport { request in
        switch request.url?.path {
        case "/Genres": return (200, Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8))
        case "/Movies/Recommendations": return (200, userID(request) == "u1" ? rows : Data("[]".utf8))
        case "/Items": return (200, listed)
        default: return (404, Data())
        }
    }
    let gate = GatedTransport(server)
    let model = await library(gate, folder: folder, prefs: try prefs())
    gate.hold { userID($0) == "u1" && $0.url?.path == "/Movies/Recommendations" }
    let alex = Task { await model.loadExplore() }
    await waitUntil { gate.held > 0 }
    await model.switchUser(to: "robin")
    gate.open()
    await alex.value
    await model.loadExplore()
    #expect(model.explore.becauseYouWatched.isEmpty, "alex's Because rows landed as Robin's")
}

/// A film alex started ends once Robin is in use, and its server can't take the last report: his place waits for him,
/// and the film's other copy is marked as his. Both were Robin's.
@MainActor @Test func aFilmsLastReportIsForWhoStartedIt() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = FakeTransport { request in
        if request.url?.host() == "a.example.com" { throw JellyfinError.unreachable }
        return request.url?.path.hasPrefix("/UserPlayedItems/") == true ? (200, Data("{}".utf8)) : (404, Data())
    }
    let model = await library(transport, folder: folder, prefs: try prefs())
    await model.store.add(account("s2", "u8", "Robin"), token: "T-u8")
    await model.loadAccounts()
    let started = model.detailServers
    await model.switchUser(to: "Robin")
    #expect(model.accounts.map(\.id) == ["s1/u2", "s2/u8"])

    let copies = ["s1", "s2"].map { PlayableCopy(serverID: $0, serverName: $0, itemID: "m-\($0)", source: MediaSource(id: "m", container: "mkv")) }
    let film = BaseItem(id: "m-s1", name: "Arrival", serverID: "s1", type: "Movie")
    await model.reportWaits(.progress(ticks: 0, at: .now, finished: true), item: film, copy: copies[0], copies: copies, servers: started)
    #expect(model.waiting.isEmpty, "alex's place waits as Robin's")
    let marked = transport.requests.filter { $0.httpMethod == "POST" && $0.url?.path == "/UserPlayedItems/m-s2" }
    #expect(marked.compactMap(userID) == ["u9"])
    await model.switchUser(to: "alex")
    #expect(model.waiting.map(\.itemID) == ["m-s1"])
}

/// Signing out closes the title that plays with that sign-in, and its server hears where it stopped first. The player
/// went by itself and left the window behind it dead, or played on as nobody. Somebody else's sign-out on that server
/// leaves it alone.
@MainActor @Test func signingOutClosesWhatPlaysWithIt() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (server, prefs) = (Fixture.playbackServer(.direct), try prefs())
    let app = makeApp(server, folder: folder, prefs: prefs)
    for account in family { await app.accounts.add(account, token: "T-\(account.userID)") }
    await app.start()
    let library = try #require(app.library)
    let copy = PlayableCopy(serverID: "s1", serverName: "home", itemID: "m1", source: MediaSource(id: "m1", container: "mkv"))
    let player = PlayerModel(
        copy: copy, client: try #require(library.client(for: "s1")), start: .resume(nil), prefs: prefs,
        sleep: { _ in try await Task.sleep(for: .seconds(3600)) }, makePlayer: { _ in AVPlayer() }, mpv: nil)
    await player.start()
    library.play(BaseItem(id: "m1", name: "Arrival", serverID: "s1", type: "Movie"), copy: copy, from: .resume(nil))
    library.activePlayer = player

    await app.signOut(family[1])
    #expect(library.playing != nil && player.player != nil)
    await app.signOut(family[0])
    #expect(library.playing == nil && player.player == nil)
    func ended(_ request: URLRequest) -> Bool { request.url?.path == "/Sessions/Logout" }
    await waitUntil { server.requests.filter(ended).count == 2 }
    let stopped = try #require(server.requests.firstIndex { $0.url?.path == "/Sessions/Playing/Stopped" })
    #expect(stopped < (server.requests.lastIndex(where: ended) ?? 0))

    // Its copy picked after that (⌘K’s Play From, a card’s Try Again) says so, rather than leave the window dead.
    library.play(BaseItem(id: "m1", name: "Arrival", serverID: "s1", type: "Movie"), copy: copy, from: .resume(nil))
    #expect(library.playing == nil)
    await waitUntil { library.cards.cards.last?.title == "Can’t Play Arrival" }
    #expect(library.playing == nil && library.cards.cards.last?.title == "Can’t Play Arrival")
}
