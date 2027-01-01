#if os(iOS)
import ActivityKit
import Foundation
import KinofinKit
import KinofinModels
import KinofinWidgetsKit
import Observation
import UIKit

@MainActor @Observable public final class TouchAway {
    // What a link opens takes the place of the alert that a title can't play. Its problem stood on, the shell took the
    // alert for still open, and Play on the new page did nothing.
    public var nowPlayingID: String? { didSet { if nowPlayingID != nil { playback.problem = nil } } }
    public var item: MergedItem? { didSet { if item != nil { playback.problem = nil } } }
    public var issue: String?
    private let accounts: SignedInAccounts
    private let home: HomeModel
    private let library: LibraryBrowseModel
    private let playback: TouchPlayback
    // The app reads this during construction, when the Live Activity callback can already capture this owner weakly.
    @ObservationIgnored public private(set) lazy var remote = RemoteModel(
        servers: [], open: URLSessionSocket.open, defaults: .standard,
        // Play with This iPhone chosen opens the phone's own player.
        playHere: { [playback, accounts, weak home] remote, item, copy, start, picks, playFrom in
            playback.open(item) {
                // Home shows before its servers have said who they are: a title tapped in that moment waits for its own.
                await accounts.start(
                    for: item.copies.map(\.serverID),
                    preferring: copy?.serverID ?? playFrom ?? CopyRule.playFromServer())
                return accounts.servers
            } play: { servers, _ in
                let down = home?.failingIDs ?? remote.disconnectedServerIDs
                await playback.play(
                    item, explicit: copy, start: .resume(start), servers: servers, down: down, display: .current(),
                    picks: picks, playFrom: playFrom)
            }
        },
        didSendPlay: { [weak self] id, item in self?.didSendPlay(id, item: item) },
        moveToPhone: { [playback] remote, source in
            Task { await playback.pull(from: source, remote: remote, display: .current()) }
        })
    private var preparation: Task<Void, Never>?
    private var watched: Set<String> = []
    private var artwork: [String: Data] = [:]
    private var updateVersions: [String: UUID] = [:]
    private var playRequests: [String: UUID] = [:]
    @ObservationIgnored private let sessions = AwaySessions()
    private var updating = false
    private var needsUpdate = false

    public init(accounts: SignedInAccounts, home: HomeModel, library: LibraryBrowseModel, playback: TouchPlayback) {
        self.accounts = accounts; self.home = home; self.playback = playback
        self.library = library
        playback.known = { [weak self] in self?.home.answersForPlay($0, down: $1, remote: self?.remote) }
        remote.pendingChanges = { [weak home] in home?.pendingTitleChanges() ?? [] }
        remote.command = { [weak self] command, server in
            switch command {
            case .titlesChanged(let titles, let folders): self?.titlesChanged(titles, folders: folders, from: server)
            case .libraryChanged: self?.libraryChanged(on: server)
            default: self?.targetCommand?(command, server)
            }
        }
        remote.capabilities = {
            guard UIDevice.current.userInterfaceIdiom == .pad else { return nil }
            let prefs = Preferences.shared
            // Behind the app's back a connection serves the Lock Screen and Siri alone.
            return prefs.padAllowsRemoteControl && prefs.padAskedRemoteControl
                && UIApplication.shared.applicationState != .background ? .mac : .controller
        }
        AwayIntentRuntime.command = { [weak self] command, id in
            guard let self else { throw AwayError.unavailable }
            let there = accounts.servers.filter { !accounts.unverified.contains($0.id) }
            let step = self.remote.seekStep
            let target = try await AwayRemote.perform(command, deviceID: id, servers: there, step: step) {
                await self.ready()
                return accounts.servers
            }
            await self.update(target, deviceID: id, mayStart: false)
        }
        AwayIntentRuntime.open = { [weak self] url in guard let self else { throw AwayError.unavailable }; try await self.open(url, trusted: true) }
        AwayIntentRuntime.titles = { [weak self] term in await self?.titles(term) ?? [] }
        AwayIntentRuntime.resolve = { [weak self] ids in
            guard let self else { return [] }; await self.ready()
            var matches: [TitleMatch] = []
            for id in ids {
                guard let url = URL(string: id), let link = KinofinLink(url: url),
                    let server = accounts.servers.first(where: { $0.id == link.serverID }),
                    let copy = try? await self.title(link, on: server).copies.first(where: link.names)
                else { continue }
                matches.append(TitleMatch(copy))
            }
            return matches
        }
        AwayIntentRuntime.devices = { [weak self] in
            guard let self else { return [] }; await self.ready()
            return SessionClient.merge(await self.sessions.sessions(accounts.servers), deviceID: ClientIdentity.load().deviceID)
                .map { RemoteDeviceEntity(id: $0.id, name: $0.name) }
        }
        AwayIntentRuntime.resume = { [weak self] in
            guard let self else { throw AwayError.unavailable }; await self.ready()
            let downloads = TouchDownloads.shared
            // Siri can be sooner than the window, which sets these: without them no download plays.
            (playback.downloads, downloads.servers) = (downloads, accounts.servers)
            await self.syncHome(); await home.refresh()
            guard let title = await home.resumed(
                underWay: SavedFile.underWay(downloads.finished, item: downloads.item).compactMap(downloads.merged),
                isHere: { downloads.held($0).contains { $0.state == .done } })
            else { issue = await home.whyNothingResumes(); return }
            // Only the file is left: it plays here, as on Home with no server.
            if home.awayNote(title.copies.map(\.serverID)) != nil {
                await playback.play(
                    title, explicit: nil, start: .resume(nil), servers: accounts.servers, down: home.failingIDs,
                    display: .current(), preferDownload: true)
            } else {
                await self.play(title)
            }
        }
    }

    /// Set by an iPad: what the devices that may control it ask.
    @ObservationIgnored var targetCommand: (@MainActor (RemoteCommand, String) -> Void)?

    /// Home follows what is watched on other devices. Not under the player: it asks again as that closes, or as Picture in
    /// Picture begins.
    func titlesChanged(_ titles: Set<String>, folders: Set<String>, from server: String) {
        guard playback.player?.pictureInPicture != false else { return home.titlePages.played(titles, on: server) }
        guard !home.titles.isOwn(titles, folders: folders, from: server) else { return }
        Task { await home.titlesChanged([server: .init(titles: titles, folders: folders)]) }
    }

    /// A film that arrived while Kinofin was open stood on Home only after the next return to it. Not under the player,
    /// nor with nobody looking: Home asks after both.
    func libraryChanged(on server: String) {
        guard playback.player?.pictureInPicture != false, home.health.foreground else {
            return home.note([server: .all])
        }
        Task { await home.titlesChanged([server: .all]) }
    }

    private func didSendPlay(_ id: String, item: MergedItem) {
        let token = UUID(); playRequests[id] = token
        UserDefaults.standard.set(id, forKey: Preferences.Key.awayLastTarget.rawValue)
        Task {
            guard playRequests[id] == token else { return }
            let confirmed = await remote.waitForPlayback(deviceID: id, item: item) { self.playRequests[id] == token }
            guard playRequests[id] == token else { return }
            playRequests[id] = nil
            if confirmed { await begin(id) }
        }
    }
    /// `server`: the only one a title's link waits for, unless it is away.
    private func ready(for server: String? = nil) async {
        if let server {
            await accounts.start(for: [server])
            if !accounts.unverified.contains(server) { return }
        }
        if let preparation { await preparation.value; return }
        let task = Task {
            // In the background nothing asks a server that was away again: a Lock Screen button or Siri does.
            let asksAgain = accounts.phase != .launching && UIApplication.shared.applicationState == .background
            await accounts.start()
            if asksAgain { await accounts.checkUnverified() }
        }
        preparation = task; await task.value; preparation = nil
    }
    private func titles(_ term: String?) async -> [TitleMatch] {
        await ready()
        guard let term else {
            await syncHome(); await home.refresh(unlessFresh: true)
            return (home.continueWatching ?? []).compactMap { reachable($0).map(TitleMatch.init) }
        }
        let copies = await TitleMatch.copies(named: term, on: accounts.servers.map { ($0.id, $0.client) })
        // As every list shows them: without what a hidden library holds.
        let merged = remote.shown(LibraryMerger.merge(copies))
        let exact = { (item: MergedItem) in item.title.caseInsensitiveCompare(term) == .orderedSame }
        return (merged.filter(exact) + merged.filter { !exact($0) }).compactMap { reachable($0).map(TitleMatch.init) }
    }
    private func reachable(_ item: MergedItem) -> ItemCopy? {
        CopyRule.reachable(item, down: home.failingIDs.union(remote.disconnectedServerIDs))
    }
    /// `trusted`: run by the person through Shortcuts or Siri (`KinofinLink.allowed`).
    public func open(_ url: URL, trusted: Bool = false) async throws {
        await ready(for: KinofinLink(url: url)?.serverID)
        if NowPlayingLink.matches(url) {
            let selected: String? = if case .target(let id) = remote.destination { id } else { nil }
            let id = NowPlayingLink.deviceID(url) ?? UserDefaults.standard.string(forKey: Preferences.Key.awayLastTarget.rawValue) ?? selected
            guard let id else { issue = "Choose a device to open Now Playing."; return }
            await syncRemote(); await remote.setActive(true)
            // As the app starts, its own call can begin the connection anew: the list waited for here never came, a TV
            // that played was said to be gone, and the card on the Lock Screen went away.
            if remote.targets.first(where: { $0.id == id })?.target.sessions.isEmpty != false {
                await remote.refreshSessions()
            }
            guard remote.targets.contains(where: { $0.id == id }) else { issue = "That device isn’t available. Open Kinofin on it and try again."; return }
            nowPlayingID = id
            await begin(id)
            return
        }
        guard let link = KinofinLink(url: url)?.allowed(trusted: trusted) else { throw AwayError.unavailable }
        // Not the connection's fault: said as what it is.
        guard !accounts.servers.isEmpty else { issue = "Sign in to a server to open this title."; return }
        guard let server = accounts.servers.first(where: { $0.id == link.serverID }) else {
            issue = accounts.elsewhere(link.serverID) ?? "This title is on a server this \(DeviceIdiom.current.name) isn’t signed in to."; return
        }
        let merged: MergedItem
        do { merged = try await title(link, on: server) }
        catch {
            guard link.action == .open, let saved = downloadedTitle(link) else { throw error }
            merged = MergedItem(id: saved.id, copies: [ItemCopy(serverID: server.id, item: saved)])
        }
        if link.action == .open { item = merged } else { await play(merged) }
    }
    private func play(_ title: MergedItem) async {
        // Another device plays it once its server has said that it is there; here it plays as a tile's Play does. It waited
        // for every server's word and then for the title's page: ten seconds with one asleep (measured).
        if remote.destination != .phone { await syncRemote(); await remote.setActive(true) }
        await remote.playFromLibrary(title, home: home.snapshot, mayBeOld: true)
    }
    /// The signed-in servers, given to the remote and Home only when they differ: given again, each starts over
    /// (a move in progress abandoned, Now Playing's artwork and Home's reachability forgotten).
    private func syncRemote() async {
        if differ(remote.servers) { await remote.replaceServers(accounts.servers) }
    }
    private func syncHome() async {
        if differ(home.servers) { await home.replaceServers(accounts.servers) }
    }
    /// Other people or servers, or one given its sign-in since.
    private func differ(_ servers: [SignedInServer]) -> Bool {
        GridRules.accountIDs(servers) != GridRules.accountIDs(accounts.servers)
            || servers.map(\.client.token) != accounts.servers.map(\.client.token)
    }
    /// What a link names. While Kinofin runs, the lists in memory hold what system search found, and one of theirs opens
    /// as its tile does: at once, its copies on the other servers along. Asked for first, it came an answer later (0.4 s
    /// at 400 ms, measured on the Mac), and with its server asleep not at all, though another had the film.
    private func title(_ link: KinofinLink, on server: SignedInServer) async throws -> MergedItem {
        if !differ(library.servers), !differ(home.servers),
            let held = link.title(in: library.spotlightLists + (home.snapshot?.shelves ?? [])) { return held }
        let item = try await server.client.item(id: link.itemID)
        return MergedItem(id: item.id, copies: [ItemCopy(serverID: server.id, item: item)])
    }
    private func downloadedTitle(_ link: KinofinLink) -> BaseItem? {
        let downloads = TouchDownloads.shared
        let rows = downloads.finished.filter { $0.manifest.serverID == link.serverID }
        if let row = rows.first(where: { $0.manifest.itemID == link.itemID }) { return downloads.item(row) }
        return rows.lazy.filter { $0.manifest.seriesID == link.itemID }
            .compactMap { downloads.store.series(for: $0.manifest) }.first
    }

    public func begin(_ id: String) async {
        UserDefaults.standard.set(id, forKey: Preferences.Key.awayLastTarget.rawValue)
        watched.insert(id)
        let target = remote.targets.first { $0.id == id }?.target
        let position = target.flatMap { remote.position(for: $0, at: .now) }
        await update(target, deviceID: id, mayStart: true, position: position)
        // What was reported while the card waited for its picture.
        await sync()
    }
    /// Somebody else uses the app now, or nobody: what plays on the Lock Screen was sent or opened by the last person.
    public func forget() async {
        watched = []; playRequests = [:]; artwork = [:]; updateVersions = [:]
        sessions.forget()
        for activity in Activity<RemoteActivityAttributes>.activities { await activity.end(nil, dismissalPolicy: .immediate) }
    }
    public func sync() async {
        if accounts.phase == .firstRun { return await forget() }
        if updating { needsUpdate = true; return }
        updating = true
        repeat {
            needsUpdate = false
            let ids = watched.union(Activity<RemoteActivityAttributes>.activities.map { $0.attributes.deviceID })
            for id in ids {
                guard let target = remote.targets.first(where: { $0.id == id })?.target, !target.sessions.isEmpty else { continue }
                await update(remote.isPlaying(target) ? target : nil, deviceID: id, mayStart: false, position: remote.position(for: target, at: .now))
            }
        } while needsUpdate
        updating = false
    }
    private func update(_ target: RemoteTarget?, deviceID: String, mayStart: Bool, position: Int64? = nil) async {
        var activities = Activity<RemoteActivityAttributes>.activities.filter { $0.attributes.deviceID == deviceID }
        guard let target, AwayPlayback.permitsActivity(kind: target.kind), var state = AwayPlayback(target, at: .now, position: position) else {
            updateVersions[deviceID] = nil
            for activity in Activity<RemoteActivityAttributes>.activities where activity.attributes.deviceID == deviceID { await activity.end(nil, dismissalPolicy: .immediate) }
            watched.remove(deviceID); return
        }
        // Without a card there is nobody to load its picture for. Nor does this look overtake `begin`, which waits for that
        // picture for up to two seconds: a report that came meanwhile left the Lock Screen without the card.
        guard !activities.isEmpty || mayStart && ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let version = UUID()
        updateVersions[deviceID] = version
        let artKey = deviceID + "/" + (target.nowPlayingItem?.id ?? "")
        state.step = remote.seekStep
        // While another title is on its way there, Now Playing's picture is that one's.
        let shown = remote.presentation(for: target, at: .now)
        // Nor a channel's logo, which the small frame would stretch.
        var picture = shown.starting || shown.isLive ? nil : shown.picture
        picture?.timeoutInterval = 2
        if artwork[artKey] == nil, let request = picture.flatMap(TouchPictures.artwork)?.request,
            // Never `URLSession.shared`: its cache keeps the request, sign-in and all, in a file.
            let (data, _) = try? await TouchPictures.transport.send(request), updateVersions[deviceID] == version,
            let image = UIImage(data: data)
        {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: 48, height: 32), format: format)
            let thumbnail = renderer.image { _ in image.draw(in: CGRect(x: 0, y: 0, width: 48, height: 32)) }
            if let jpeg = thumbnail.jpegData(compressionQuality: 0.3), jpeg.count < 1800 { artwork[artKey] = jpeg }
        }
        guard updateVersions[deviceID] == version else { return }
        activities = Activity<RemoteActivityAttributes>.activities.filter { $0.attributes.deviceID == deviceID }
        state.artwork = artwork[artKey] ?? activities.first(where: { $0.content.state.title == state.title })?.content.state.artwork
        let content = ActivityContent(state: state, staleDate: state.expectedEnd)
        if activities.isEmpty, mayStart, ActivityAuthorizationInfo().areActivitiesEnabled {
            do { _ = try Activity.request(attributes: RemoteActivityAttributes(deviceID: deviceID), content: content, pushType: nil) }
            catch { issue = "Couldn’t show Now Playing on the Lock Screen." }
        } else {
            for activity in Activity<RemoteActivityAttributes>.activities where activity.attributes.deviceID == deviceID { await activity.update(content) }
        }
    }
}
#endif
