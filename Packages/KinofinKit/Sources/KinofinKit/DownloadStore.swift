import Foundation
import Synchronization

/// What one download is, kept in its own folder as `download.json`.
public struct DownloadManifest: Codable, Hashable, Sendable {
    /// One decimal at most, none from 100 up: "10.2 GB", "1.9 GB", "112 GB".
    public static func size(_ bytes: Int64) -> String {
        let units: [(Double, String)] = [(1e12, "TB"), (1e9, "GB"), (1e6, "MB")]
        let value = Double(max(bytes, 0))
        let (scale, unit) = units.first { value >= $0.0 } ?? (1e3, "KB")
        let amount = value / scale
        return "\(amount.formatted(.number.precision(.fractionLength(amount >= 100 ? 0...0 : 0...1)))) \(unit)"
    }

    public var itemID: String
    public var serverID: String
    public var sourceID: String
    /// The file's extension: mkv, mp4.
    public var container: String
    public var seriesID: String?
    public var ruleID: String?
    /// The file's size: the source's to begin with, then what the server's answer says.
    public var total: Int64
    /// The server's Last-Modified for the file, sent back as If-Range on a resume.
    public var lastModified: String?
    public var convertedBitrate: Int?
    /// The one audio track a conversion keeps, by its number in the file. Nil, as in older downloads: the first.
    public var audioIndex: Int?
    /// Background URLSession owns its partial file; keep its paused byte count beside the resume data.
    public var receivedBytes: Int64?
    /// What a transfer under way had when the phone last looked. At a launch with its server away the system says none.
    public var seenBytes: Int64?
    /// Where the iPhone asked for the file: what is left of it goes on only there. Nil as builds up to 27 saved it.
    public var requestURL: URL?
    public var ownerUserID: String?
    public var notificationBatch: NotificationBatch?
    /// When everything kept beside the file was last asked for and came.
    public var detailsAt: Date?
    /// The phone's: it comes through the second pair of background sessions, which has to be there again at launch.
    public var guarded: Bool?
    /// How many custom headers the phone asked with, to tell when one was taken away since. Not their names: only the
    /// Keychain has any of them.
    public var headerCount: Int?
    /// The phone's: the app carried it last, not the system (`VPNRule`). Its part can be older than its partial file.
    public var byApp: Bool?
    /// Download Now: it may use any network until all of it is here. Forgotten, what came in over cellular waited for Wi-Fi
    /// again once iOS had closed the app.
    public var anyNetwork: Bool?
    /// What is kept beside the file didn't all come, or came more than a day ago: asked for at launch and when a server
    /// returns.
    public var wantsDetails: Bool { detailsAt.map { abs($0.timeIntervalSinceNow) < 86_400 } != true }

    public struct NotificationBatch: Codable, Hashable, Sendable {
        public let id: UUID
        public let title: String
        public let seasons: [Int]
        public let episodeCount: Int

        public init(title: String, seasons: [Int], episodeCount: Int) {
            id = UUID(); self.title = title; self.seasons = seasons; self.episodeCount = episodeCount
        }
    }

    /// When it was asked for, and what tells it from the same title downloaded again: never changed.
    public var addedAt: Date
    /// Download Next's: below zero, the lowest first, before all that has none. A count, not a time, so that a clock set
    /// back changes nothing. Zero: a kept show put it in line, and the person asked for it since.
    public var turn: Int?
    /// Paused by the person; anything else unfinished resumes at launch.
    public var paused: Bool

    /// The order a server's downloads come in: what was put next, then what the person asked for before what a kept
    /// show added by itself, each first asked, first served.
    public func comesBefore(_ other: DownloadManifest) -> Bool {
        func place(_ m: DownloadManifest) -> (Int, Int, Date) {
            (m.turn ?? 0, m.turn == nil && m.ruleID != nil ? 1 : 0, m.addedAt)
        }
        return place(self) < place(other)
    }

    public init(
        itemID: String, serverID: String, sourceID: String, container: String, total: Int64, seriesID: String? = nil,
        ruleID: String? = nil, lastModified: String? = nil, addedAt: Date = .now, paused: Bool = false, convertedBitrate: Int? = nil
    ) {
        self.convertedBitrate = convertedBitrate
        self.itemID = itemID
        self.serverID = serverID
        self.sourceID = sourceID
        self.container = container
        self.total = total
        self.seriesID = seriesID
        self.ruleID = ruleID
        self.lastModified = lastModified
        self.addedAt = addedAt
        self.paused = paused
    }
}

/// Keeps the chosen number of a show's next unwatched episodes downloaded from one server.
public struct DownloadRule: Codable, Hashable, Identifiable, Sendable {
    public var serverID: String
    public var ownerUserID: String?
    /// The show as that server has it: its ID, and its name and poster for the Downloads page.
    public var show: BaseItem
    /// 0 while Settings' count is Off. How many episodes it keeps is the setting's to say (`DownloadRules.nextCount`).
    public var count: Int
    /// "server/show", also each of its downloads' `ruleID`.
    public var id: String { Download.id(serverID: serverID, itemID: show.id) }

    public init(
        serverID: String, show: BaseItem, count: Int = Preferences.Default.keepDownloads
    ) {
        self.serverID = serverID
        self.show = show
        self.count = count
    }

    /// The episodes it keeps, from the show's list in aired order: the first `count` unwatched with a file, the
    /// specials left out.
    public static func wanted(_ episodes: [BaseItem], count: Int) -> [BaseItem] {
        Array(
            episodes.filter { ($0.parentIndexNumber ?? 0) > 0 && $0.userData?.played != true && $0.mediaSources?.isEmpty == false }
                .prefix(count))
    }
}

public struct StoredDownload: Equatable, Sendable {
    public var manifest: DownloadManifest
    /// Bytes on disk: the whole file, or the part so far.
    public var bytes: Int64
    public var done: Bool

    public init(manifest: DownloadManifest, bytes: Int64, done: Bool) {
        self.manifest = manifest
        self.bytes = bytes
        self.done = done
    }
}

/// What downloads may still take: what is left of the disk, or of the person's own limit when that is less.
public struct DownloadRoom: Equatable, Sendable {
    /// Below zero once more is in use than may be.
    public internal(set) var bytes: Int64
    /// The limit runs out before the disk does.
    public let limited: Bool

    /// `used`: what the downloads take now; `limit`: in GB, as Settings has it, 0 for none.
    public init(free: Int64, reserved: Int64 = 0, used: Int64, limit: Int) {
        let disk = DownloadStore.availableSpace(free: free, reserved: reserved)
        // As decimals: a server can send any size, and whole numbers would overflow.
        let allowed = Double(limit) * 1e9 - Double(used) - Double(reserved)
        limited = limit > 0 && allowed < Double(disk)
        bytes = limited ? Int64(max(allowed, -9e18)) : disk
    }

    /// Why a download with this much still to come waits; nil when it fits.
    public func wait(for needed: Int64) -> DownloadWait? {
        guard needed > bytes else { return nil }
        return limited ? .limit : .space(needed: needed, free: max(bytes, 0))
    }
}

/// `Downloads/<serverID>/<itemID>/`, one folder per download. The folders are the index: there is no list file whose
/// loss could read as "nothing is downloaded" and take every download with it.
public struct DownloadStore: Sendable {
    /// What always stays free. Made for a Mac's disk, 20 GB was all many an iPhone had left, and nothing could be downloaded.
    #if os(macOS)
    public static let keepFree: Int64 = 20_000_000_000
    #else
    public static let keepFree: Int64 = 2_000_000_000
    #endif

    /// Bytes beyond the reserve and outstanding downloads. A negative result means the reserve is already in use.
    public static func availableSpace(free: Int64, reserved: Int64 = 0) -> Int64 {
        let (afterReserve, underflow) = free.subtractingReportingOverflow(keepFree)
        let (room, overflow) = afterReserve.subtractingReportingOverflow(reserved)
        return underflow || overflow ? .min : room
    }

    public static var defaultRoot: URL { ApplicationData.directory.appending(path: "Downloads") }

    public let root: URL
    private let freeSpace: (@Sendable () -> Int64)?

    /// `freeSpace`: what the volume can give, for tests; the system's own measure otherwise.
    public init(root: URL = DownloadStore.defaultRoot, freeSpace: (@Sendable () -> Int64)? = nil) {
        self.root = root
        self.freeSpace = freeSpace
    }

    struct UnsafeName: Error {}

    /// A name a server's ID may become in a path: letters, digits, - and _, at most 128 of them.
    static func plain(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 128 && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    /// Every path of a download comes from here. IDs come from a server (and from a manifest on disk): anything but
    /// plain names, or a folder that would land outside `root`, is refused.
    public func folder(_ m: DownloadManifest) throws -> URL {
        guard [m.itemID, m.serverID, m.sourceID, m.container].allSatisfy(Self.plain) else { throw UnsafeName() }
        let folder = root.appending(path: m.serverID).appending(path: m.itemID)
        guard folder.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/") else { throw UnsafeName() }
        // A symlink planted in the folder never takes a write or a delete out of it.
        guard !Self.isLink(root.appending(path: m.serverID)), !Self.isLink(folder) else { throw UnsafeName() }
        return folder
    }
    static func isLink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
    }
    public func fileURL(_ m: DownloadManifest) throws -> URL {
        try folder(m).appending(path: "\(m.sourceID).\(m.container)")
    }
    public func partURL(_ m: DownloadManifest) throws -> URL {
        try folder(m).appending(path: "\(m.sourceID).\(m.container).part")
    }

    /// The folder, its manifest and an empty part file.
    public func create(_ m: DownloadManifest) throws {
        try FileManager.default.createDirectory(at: folder(m), withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var root = root
        try root.setResourceValues(values)
        try save(m)
        // Never through a symlink left where the part goes: one that points nowhere fails here.
        if try !FileManager.default.fileExists(atPath: partURL(m).path) {
            try Data().write(to: partURL(m), options: .withoutOverwriting)
        }
    }

    public func save(_ m: DownloadManifest) throws {
        try JSONEncoder().encode(m).write(to: folder(m).appending(path: "download.json"), options: .atomic)
    }

    /// The title as the server described it, beside its file: the Downloads page names it without asking anyone.
    public func saveItem(_ item: BaseItem, for m: DownloadManifest) {
        guard let folder = try? self.folder(m) else { return }
        try? JellyfinJSON.encoder.encode(item).write(to: folder.appending(path: "item.json"), options: .atomic)
        Self.quarantine(folder.appending(path: "item.json"))
    }

    /// Which server it is comes from the folder, never from the JSON.
    public func item(for m: DownloadManifest) -> BaseItem? { item("item.json", for: m) }

    /// An episode's show, for its page with the server down.
    public func series(for m: DownloadManifest) -> BaseItem? { item("series.json", for: m) }

    private func item(_ file: String, for m: DownloadManifest) -> BaseItem? {
        guard let data = try? Data(contentsOf: folder(m).appending(path: file)),
            var item = try? JellyfinJSON.decoder.decode(BaseItem.self, from: data)
        else { return nil }
        item.serverID = m.serverID
        return item
    }

    /// Intros and credits as the server found them, for auto-skip without it.
    public func segments(for m: DownloadManifest) -> [MediaSegment]? {
        guard let data = try? Data(contentsOf: folder(m).appending(path: "segments.json")) else { return nil }
        return try? JellyfinJSON.decoder.decode(JellyfinClient.SegmentPage.self, from: data).items
    }

    /// A picture saved beside some download of its server, under the image cache's own name. A few dozen folders
    /// are looked in, and only when the image cache doesn't have it.
    public func image(_ ref: ImageRef) -> Data? {
        let fm = FileManager.default
        guard Self.plain(ref.serverID) else { return nil }
        let server = root.appending(path: ref.serverID)
        let items = (try? fm.contentsOfDirectory(at: server, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        for item in items {
            if let data = try? Data(contentsOf: item.appending(path: "images").appending(path: ref.cacheName)) { return data }
        }
        return nil
    }

    /// The same by the address a view asks its server for, at the largest width it was saved at: a page's backdrop and the
    /// player's stills are asked for wider than what a download keeps.
    public func image(at url: URL) -> Data? {
        let path = url.pathComponents
        guard let items = path.lastIndex(of: "Items"), path.count == items + 4, path[items + 2] == "Images",
            let kind = ImageKind(rawValue: path[items + 3]) else { return nil }
        let tag = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "tag" }?.value ?? ""
        // Everything of `cacheName` between the server before it and the width after it.
        let name = String(ImageRef(serverID: "", itemID: path[items + 1], kind: kind, tag: tag, maxWidth: 0).cacheName.dropLast())
        let fm = FileManager.default
        func children(_ url: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []).filter { !Self.isLink($0) }
        }
        return children(root).flatMap(children).flatMap { children($0.appending(path: "images")) }
            .compactMap { file in
                file.lastPathComponent.range(of: name).flatMap { Int(file.lastPathComponent[$0.upperBound...]) }.map { (file, $0) }
            }
            .max { $0.1 < $1.1 }.flatMap { try? Data(contentsOf: $0.0) }
    }

    /// A subtitle's file extension from Jellyfin's codec name: the format it is in, so the server sends it as it is.
    /// Subtitle formats only; any other is not saved.
    public static func subtitleExtension(_ codec: String?) -> String? {
        guard let codec = codec?.lowercased() else { return nil }
        let ext = ["subrip": "srt", "webvtt": "vtt", "pgssub": "sup"][codec] ?? codec
        return ["srt", "vtt", "ass", "ssa", "sup", "sub"].contains(ext) ? ext : nil
    }

    /// Opened with another app, a file from a server goes through Gatekeeper as one from a browser would.
    static func quarantine(_ url: URL) {
        #if os(macOS)
        var url = url
        var values = URLResourceValues()
        values.quarantineProperties = [
            "LSQuarantineAgentName": "Kinofin", "LSQuarantineType": "LSQuarantineTypeWebDownload",
        ]
        try? url.setResourceValues(values)
        #endif
    }

    /// The episodes added in one go, asking for what lies beside them: two questions at a time, in the order they come. All
    /// at once, a season's took the phone's four connections to the server for as long as they lasted, and a page opened
    /// meanwhile stood empty. What they share, their show and its pictures, is asked for once and kept until the last is in.
    public final class Batch: Sendable {
        private let turns = Mutex<(free: Int, waiting: [CheckedContinuation<Void, Never>])>((2, []))
        private let shared = Mutex<[String: any Sendable]>([:])

        public init() {}

        fileprivate func begin() async {
            await withCheckedContinuation { go in
                let isFree = turns.withLock { turns in
                    guard turns.free > 0 else {
                        turns.waiting.append(go)
                        return false
                    }
                    turns.free -= 1
                    return true
                }
                if isFree { go.resume() }
            }
        }

        fileprivate func end() {
            let next = turns.withLock { turns -> CheckedContinuation<Void, Never>? in
                guard turns.waiting.isEmpty else { return turns.waiting.removeFirst() }
                turns.free += 1
                return nil
            }
            next?.resume()
        }

        fileprivate subscript(name: String) -> (any Sendable)? {
            get { shared.withLock { $0[name] } }
            set { shared.withLock { $0[name] = newValue } }
        }
    }

    /// Asks for one track. `onlyWiFi`: the system holds it to Wi-Fi (`JellyfinClient.onlyWiFi`).
    public typealias SubtitleFetch = @Sendable (_ onlyWiFi: Bool) async throws -> Data

    /// What the title's pages and player need without its server: the full item, an episode's show, the
    /// segments, the pictures `images` names, and the external subtitles in their own format. Embedded tracks come
    /// with the file. Each is saved as it arrives and none is needed: what fails, or would leave under `keepFree` of the
    /// disk free, is left out. Nothing is asked for or written once the folder has gone (Stop while this ran).
    /// `pictureSubtitles`: fetches a track of those, which are 20 to 60 MB, or gives nil and it is left out.
    /// False when some of it is worth asking for again soon.
    @discardableResult public func saveSidecars(
        _ m: DownloadManifest, client: JellyfinClient, preserveUserData: Bool = false, includeEmbeddedSubtitles: Bool = false,
        keepSaved: Bool = false, batch: Batch? = nil,
        pictureSubtitles: @MainActor (@escaping SubtitleFetch) async throws -> Data? = { try await $0(false) },
        images: @MainActor (BaseItem, BaseItem?) -> [ImageRef]
    ) async -> Bool {
        let fm = FileManager.default
        guard let folder = try? self.folder(m) else { return false }
        var complete = true
        func write(_ data: Data, _ path: String) {
            let url = folder.appending(path: path)
            let parent = url.deletingLastPathComponent()
            // Into the folder only while it is there: a missing download folder is never made again.
            guard fm.fileExists(atPath: folder.path), !Self.isLink(parent),
                Self.availableSpace(free: volumeFree(), reserved: Int64(data.count)) >= 0
            else {
                complete = false
                return
            }
            try? fm.createDirectory(at: parent, withIntermediateDirectories: false)
            try? data.write(to: url, options: .atomic)
            Self.quarantine(url)
        }
        /// nil for what didn't come. What the server doesn't have, or fails to make, it won't have a moment later either.
        func ask<T>(_ request: () async throws -> T) async -> T? {
            guard fm.fileExists(atPath: folder.path) else { return nil }
            do {
                return try await request()
            } catch {
                if case JellyfinError.server(let status) = error, status == 500 || !HTTPStatus.isTemporary(status) { return nil }
                complete = false
                return nil
            }
        }
        /// `ask`, once it is its turn. `shared`: its name, where the other episodes ask for the same. Not for subtitles:
        /// their server can work on one for minutes, and they have connections of their own.
        func inTurn<T: Sendable>(shared: String? = nil, _ request: () async throws -> T) async -> T? {
            guard let batch else { return await ask(request) }
            await batch.begin()
            defer { batch.end() }
            if let shared, let had = batch[shared] as? T { return had }
            let answer = await ask(request)
            if let shared, let answer { batch[shared] = answer }
            return answer
        }
        // On a disk too full to keep any of it, nothing is asked for.
        guard fm.fileExists(atPath: folder.path), Self.availableSpace(free: volumeFree()) >= 0 else { return false }
        // Subtitles already here are named by their track's number. The server numbers all of them anew once it gains a
        // subtitle file, so the list saved with them stays.
        let savedSubs = keepSaved ? (try? fm.contentsOfDirectory(atPath: folder.appending(path: "subs").path)) ?? [] : []
        func file(_ item: BaseItem?) -> MediaSource? {
            item?.mediaSources?.first { $0.id == m.sourceID } ?? item?.mediaSources?.first
        }
        // Renewed without the server's list, nothing says which track a number means by now.
        var (served, keepsList) = ([MediaStream](), keepSaved)
        if var full = await inTurn({ try await client.item(id: m.itemID) }) {
            served = file(full)?.mediaStreams ?? []
            // So does the list of a film the server has replaced since (another size): what is here is the old file.
            let size = keepSaved ? file(item(for: m))?.size : nil
            keepsList = !savedSubs.isEmpty || size != nil && size != file(full)?.size
            if keepsList { full.mediaSources = item(for: m)?.mediaSources ?? full.mediaSources }
            if preserveUserData { full.userData = item(for: m)?.userData ?? full.userData }
            if let data = try? JellyfinJSON.encoder.encode(full) { write(data, "item.json") }
        }
        guard let item = item(for: m) else { return false }
        var series: BaseItem?
        if let id = item.seriesID ?? m.seriesID, var show = await inTurn(shared: id, { try await client.item(id: id) }),
            let data = try? JellyfinJSON.encoder.encode(show)
        {
            write(data, "series.json")
            show.serverID = m.serverID
            series = show
        }
        if let data = await inTurn({ try await client.segmentsData(itemID: m.itemID) }),
            (try? JellyfinJSON.decoder.decode(JellyfinClient.SegmentPage.self, from: data)) != nil
        {
            write(data, "segments.json")
        }
        for ref in await images(item, series) {
            // `keepSaved`: a picture already here isn't fetched again.
            if keepSaved, fm.fileExists(atPath: folder.appending(path: "images/\(ref.cacheName)").path) { continue }
            guard let data = await inTurn(shared: ref.cacheName, { try await client.pictureData(ref) }) else { continue }
            write(data, "images/\(ref.cacheName)")
        }
        let isForMPV = m.convertedBitrate == nil && !DeviceProfile.containers.contains(m.container.lowercased())
        let tracks = file(item)?.mediaStreams ?? []
        for track in tracks where track.type == .subtitle && (track.isExternal == true || includeEmbeddedSubtitles) {
            // Nor a subtitle the server already extracted for it, nor one by a number that means another track by now.
            if savedSubs.contains(where: { $0.hasPrefix("\(track.index).") }) { continue }
            if keepsList, !served.contains(track) { continue }
            guard let ext = Self.subtitleExtension(track.codec) else { continue }
            // mpv shows the picture tracks inside a film and opens no .sup beside it: each was 20 to 60 MB that nobody
            // read, and the server went through the whole film for it.
            if isForMPV, ext == "sup", track.isExternal == false { continue }
            let fetch: SubtitleFetch = { onlyWiFi in
                var client = client
                client.onlyWiFi = onlyWiFi
                return try await client.subtitleData(
                    itemID: m.itemID, sourceID: m.sourceID, index: track.index, fileExtension: ext)
            }
            let isPicture = ["sup", "sub"].contains(ext)
            guard
                let data = await ask({
                    isPicture ? try await pictureSubtitles(fetch) : try await fetch(false)
                }) ?? nil
            else { continue }
            let language = (track.language ?? "und").filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
            write(data, "subs/\(track.index).\(language.isEmpty ? "und" : language).\(ext)")
        }
        return complete
    }

    /// Beside the server folders, which the scan leaves alone.
    private var rulesFile: JSONFile<[DownloadRule]> {
        JSONFile(root.appending(path: "rules.json"), encoder: JellyfinJSON.encoder, decoder: JellyfinJSON.decoder)
    }

    public func rules() -> [DownloadRule] {
        guard let rules = rulesFile.load() else { return [] }
        return rules.map { rule in
            var rule = rule
            rule.show.serverID = rule.serverID
            return rule
        }
    }

    public func saveRules(_ rules: [DownloadRule]) {
        rulesFile.save(rules)
    }

    /// Who may download nothing, "server/user", as their servers last said (`Download.refusals`): a launch with those away
    /// would offer it.
    private var refusalsFile: JSONFile<Set<String>> { JSONFile(root.appending(path: "refusals.json")) }
    public func refusals() -> Set<String> { refusalsFile.load() ?? [] }
    public func saveRefusals(_ refusals: Set<String>) { refusalsFile.save(refusals) }

    public func finish(_ m: DownloadManifest) throws {
        try FileManager.default.moveItem(at: partURL(m), to: fileURL(m))
        forgetRequest(try folder(m))
        try Self.quarantine(fileURL(m))
    }

    /// Where the phone keeps what a paused transfer goes on from.
    public static let resumeFile = "resume.data"

    /// iOS writes the transfer's request in there too, with the sign-in, which a finished download has no use for.
    private func forgetRequest(_ folder: URL) {
        try? FileManager.default.removeItem(at: folder.appending(path: Self.resumeFile))
    }

    public func remove(_ m: DownloadManifest) {
        guard let folder = try? self.folder(m) else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// By path, not URL: a listed folder's URL ends in a slash and one built by hand doesn't, so as URLs the two are
    /// never equal in Application Support and every relaunch skipped every download (2026-12-15).
    private func isFolder(_ url: URL, of m: DownloadManifest) -> Bool {
        (try? folder(m))?.standardizedFileURL.path == url.standardizedFileURL.path
    }

    /// Every download on disk. A folder without a manifest, or without its file or part, is deleted. One whose manifest
    /// this build can't read (a newer format, a damaged write) is left alone, never deleted for it.
    /// `tidy: false` deletes nothing: once transfers run, a finished file is between its part and its name for a moment
    /// (the delegate's remove and move), and a folder `create` is filling has no manifest yet. Only a scan at launch,
    /// before any transfer resumes, tidies.
    public func scan(tidy: Bool = true) -> [StoredDownload] {
        let fm = FileManager.default
        // A symlink is never looked into or deleted: what it points at may be anywhere.
        func children(_ url: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [])
                .filter { !Self.isLink($0) }
        }
        func size(_ url: URL) -> Int64? {
            (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
        }
        var found: [StoredDownload] = []
        for server in children(root) {
            for item in children(server) {
                let json = item.appending(path: "download.json")
                guard fm.fileExists(atPath: json.path) else {
                    if tidy { try? fm.removeItem(at: item) }
                    continue
                }
                guard let data = try? Data(contentsOf: json),
                    let m = try? JSONDecoder().decode(DownloadManifest.self, from: data),
                    isFolder(item, of: m)
                else { continue }
                if let bytes = try? size(fileURL(m)) {
                    if tidy { forgetRequest(item) }
                    found.append(StoredDownload(manifest: m, bytes: bytes, done: true))
                } else if let bytes = try? size(partURL(m)) {
                    found.append(StoredDownload(manifest: m, bytes: bytes, done: false))
                } else if tidy {
                    try? fm.removeItem(at: item)
                }
            }
        }
        return found.sorted { $0.manifest.comesBefore($1.manifest) }
    }

    /// One download's manifest, read without `scan`'s tidying, which would delete a folder `create` is still filling.
    public func manifest(serverID: String, itemID: String) -> DownloadManifest? {
        guard Self.plain(serverID), Self.plain(itemID), !Self.isLink(root.appending(path: serverID)) else { return nil }
        let item = root.appending(path: serverID).appending(path: itemID)
        guard !Self.isLink(item), let data = try? Data(contentsOf: item.appending(path: "download.json")),
            let m = try? JSONDecoder().decode(DownloadManifest.self, from: data),
            isFolder(item, of: m)
        else { return nil }
        return m
    }

    /// What the volume can give, by the system's own measure for things the person asked for.
    public func volumeFree() -> Int64 {
        if let freeSpace { return freeSpace() }
        let probe = FileManager.default.fileExists(atPath: root.path) ? root : URL.applicationSupportDirectory
        let values = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }
}
