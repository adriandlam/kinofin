import Foundation
import KinofinKit

/// A finished download as a player opens it, on the Mac, iPhone and iPad.
public struct SavedFile: Sendable {
    let store: DownloadStore
    public let manifest: DownloadManifest
    /// The show's episodes downloaded from the same server, in order: what follows until the server lists them all.
    package private(set) var episodes: [BaseItem] = []

    public init(store: DownloadStore, manifest: DownloadManifest) { (self.store, self.manifest) = (store, manifest) }

    /// `finished`: every finished download, among which the show's other episodes are.
    public init(store: DownloadStore, manifest: DownloadManifest, among finished: [Download]) {
        self.init(store: store, manifest: manifest)
        guard let seriesID = manifest.seriesID else { return }
        episodes = DownloadRules.ordered(finished.filter {
            $0.manifest.serverID == manifest.serverID && $0.manifest.seriesID == seriesID
        }.compactMap { store.item(for: $0.manifest) })
    }

    package var url: URL { get throws { try store.fileURL(manifest) } }
    /// The Mac's downloads are in Finder, where anyone can delete one.
    public var isThere: Bool { (try? url).map { FileManager.default.fileExists(atPath: $0.path) } ?? false }
    package var segments: [MediaSegment]? { store.segments(for: manifest) }

    /// The download `copy` means: the title's own file, and a smaller one only for the smaller copy.
    package func matches(_ copy: PlayableCopy) -> Bool {
        manifest.serverID == copy.serverID && manifest.itemID == copy.itemID && manifest.sourceID == (copy.source.id ?? copy.itemID)
            && (manifest.convertedBitrate == nil || (copy.source.container == "mp4" && copy.source.bitrate == manifest.convertedBitrate && !copy.isHDR))
    }

    /// The title as its file is: one source, the subtitles saved beside it as files of their own.
    /// To show and play only: it lists the tracks that are here. What is saved again starts from the store's, with all.
    public var item: BaseItem? {
        guard var item = store.item(for: manifest) else { return nil }
        if var source = item.mediaSources?.first(where: { $0.id == manifest.sourceID }) ?? item.mediaSources?.first {
            let subs = subtitleFiles
            for index in source.mediaStreams.indices where source.mediaStreams[index].type == .subtitle {
                if subs.contains(where: { $0.lastPathComponent.hasPrefix("\(source.mediaStreams[index].index).") }) { source.mediaStreams[index].isExternal = true }
            }
            if manifest.convertedBitrate != nil {
                let audio = PlayerPolicy.track(manifest.audioIndex, type: .audio, in: source.mediaStreams)
                    ?? source.mediaStreams.first { $0.type == .audio }
                source.container = "mp4"; source.bitrate = manifest.convertedBitrate
                source.mediaStreams = source.mediaStreams.filter { $0.type == .subtitle && $0.isExternal == true } + [
                    MediaStream(type: .video, index: 0, codec: "h264", width: 1280, height: 720),
                    MediaStream(type: .audio, index: 1, codec: "aac", language: audio?.language, channels: 2)]
            }
            item.mediaSources = [source]
        }
        return item
    }

    /// The copy with the tracks it was saved with, when the server lists others by now: the subtitles beside the file go
    /// by the numbers they had.
    public func asSaved(_ copy: PlayableCopy) -> PlayableCopy {
        guard store.item(for: manifest)?.mediaSources?.contains(where: { $0.mediaStreams == copy.source.mediaStreams }) == false,
            let source = item?.mediaSources?.first else { return copy }
        return PlayableCopy(serverID: copy.serverID, serverName: copy.serverName, itemID: copy.itemID, source: source)
    }

    // MARK: Playing it

    package func needsMPV(_ streams: [MediaStream], audio: Int?) -> Bool {
        TouchEngineChoice.needsMPV(container: manifest.container, streams: streams, audio: audio, av1: VTCapabilities.av1)
    }

    /// Whether Play opens the file, or streams what it was made from. HDR may look wrong in mpv, so an HDR file only mpv
    /// can open streams while its server answers (`answering`), unless its link is known to be too slow (`rate`) or the
    /// person has said Play Anyway to it. `audio`: the track picked for it, whose format can be what needs mpv.
    @MainActor public func plays(_ copy: PlayableCopy, audio: Int? = nil, answering: Bool, rate: Int?, display: DisplayCapabilities, prefs: Preferences = .shared) -> Bool {
        guard answering, copy.isHDR, !EngineChoice.showsHDR(copy, display: display, verified: false),
            CopyChoice.streamsSmoothly(copy, speed: rate) != false else { return true }
        let show = SubtitleSync.key(serverID: copy.serverID, seriesID: manifest.seriesID, itemID: copy.itemID)
        guard PlayerMemory(preferences: prefs).changes(for: show).playsHDRInMPV != true else { return true }
        let streams = copy.source.mediaStreams
        let audio = PlayerPolicy.tracks(streams, prefs: prefs.tracks(forShow: manifest.seriesID == nil ? nil : show),
            audioDescription: prefs.preferAudioDescription, requested: (audio, nil)).audio
        return !needsMPV(streams, audio: audio)
    }

    private var subtitleFiles: [URL] {
        (try? store.folder(manifest).appending(path: "subs"))
            .flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) } ?? []
    }

    /// The subtitle files mpv is made with, by their track. A picture track is in the film: MPVKit's FFmpeg opens no .sup,
    /// and one listed here was looked for nowhere else.
    package var sidecars: [Int: URL] {
        var files: [Int: URL] = [:]
        for url in subtitleFiles where url.pathExtension != "sup" {
            if let index = url.lastPathComponent.split(separator: ".").first.flatMap({ Int($0) }) { files[index] = files[index] ?? url }
        }
        return files
    }

    /// The track is a file of its own beside the downloaded one, which the app draws over AVPlayer.
    package static func isFile(_ index: Int?, in streams: [MediaStream]) -> Bool {
        PlayerPolicy.track(index, type: .subtitle, in: streams)?.isExternal == true
    }

    /// What the app draws of track `index` over AVPlayer: its lines (nil when it isn't a file of its own), or its pictures.
    package func subtitle(_ index: Int?, in streams: [MediaStream]) -> (lines: [OfflineSubtitle]?, pictures: [PGSDisplaySet]) {
        let isFile = Self.isFile(index, in: streams)
        let none: [OfflineSubtitle]? = isFile ? [] : nil
        guard let index, let file = subtitleFiles.first(where: { $0.lastPathComponent.hasPrefix("\(index).") }),
            let data = try? Data(contentsOf: file) else { return (none, []) }
        if file.pathExtension == "sup" { return (none, (try? PGS.parse(data)) ?? []) }
        guard isFile, let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else { return (none, []) }
        return (OfflineSubtitle.parse(text, format: file.pathExtension), [])
    }

    // MARK: What was watched

    /// Marked watched or not, put back by Undo, or made a favourite or not: written into the saved details, unless they
    /// hold something newer. True when it was.
    @discardableResult public func saveChange(_ kind: StateChange.Kind, at: Date) -> Bool {
        guard var item = store.item(for: manifest) else { return false }
        let now = item.userData ?? UserData()
        let playedSince = (now.lastPlayedDate ?? .distantPast) > at
        // Which says nothing about a favourite.
        guard !playedSince || [.favorite(true), .favorite(false)].contains(kind) else { return false }
        item.userData = kind.applied(to: now)
        if kind == .played(true) { item.userData?.lastPlayedDate = at }
        store.saveItem(item, for: manifest)
        return true
    }

    /// Where it stopped, written into the saved details. True when it was watched through; nil with no details to write in.
    @discardableResult public func saveStop(at ticks: Int64, runtime: Int64, credits: Int64?) -> Bool? {
        guard var item = store.item(for: manifest) else { return nil }
        let left = StateChange.Kind.afterPlaying(ticks: ticks, runtime: runtime, credits: credits, at: .now)
        let watched = DownloadRules.finishedPlaying(left)
        var data = item.userData ?? UserData()
        // As its server would have it: no place in the first moments, and a tick stays.
        data.playbackPositionTicks = if case .progress(let place, _, _)? = left { place } else { 0 }
        if watched { data.played = true }
        // Downloads' Recently Watched and offline Home's Continue Watching sort by it.
        data.lastPlayedDate = .now
        item.userData = data
        store.saveItem(item, for: manifest)
        return watched
    }

    /// Watched, place and favourite as each download's server has them now, wherever that was done; for a title another
    /// server has too, the newest play. Kept with the download, for when no server answers. `held`: a download's saved
    /// details as the app holds them, as the files of all of them took too long at every launch and refresh; `titles`:
    /// what the library holds, with every server's copy; `shown`: the downloads still here by then, for the person who
    /// asked. Returns those whose saved details changed.
    @MainActor public static func learnStates(
        of downloads: [Download], store: DownloadStore, held: @MainActor (Download) -> BaseItem?,
        waiting: [StateChange], client: @MainActor (String) -> JellyfinClient?,
        titles: @MainActor () -> [MergedItem], project: @MainActor (BaseItem, String) -> BaseItem,
        shown: @MainActor () -> Set<Download.ID>
    ) async -> [Download.ID] {
        // What waits for the server is newer than its answer.
        let asked = downloads.filter { d in
            !waiting.contains { $0.serverID == d.manifest.serverID && $0.itemID == d.manifest.itemID }
        }.compactMap { d in held(d).map { (manifest: d.manifest, item: $0) } }
        let states = await withTaskGroup(of: (String, [String: UserData]).self) { group in
            for (server, theirs) in Dictionary(grouping: asked, by: \.manifest.serverID) {
                guard let client = client(server), client.token != nil else { continue }
                let ids = theirs.map(\.manifest.itemID)
                group.addTask { (server, (try? await client.userData(itemIDs: ids)) ?? [:]) }
            }
            var states: [String: [String: UserData]] = [:]
            for await (server, theirs) in group { states[server] = theirs }
            return states
        }
        guard !states.isEmpty else { return [] }
        var learned: [Download.ID] = []
        let (ids, shown) = (Set(asked.map(\.manifest.itemID)), shown())
        let elsewhere = Dictionary(titles().filter { $0.copies.count > 1 }.flatMap { title in
            title.copies.filter { ids.contains($0.item.id) }.map {
                (Download.id(serverID: $0.serverID, itemID: $0.item.id), title)
            }
        }, uniquingKeysWith: { first, _ in first })
        for (manifest, before) in asked {
            let id = Download.id(manifest)
            guard var state = states[manifest.serverID]?[manifest.itemID], shown.contains(id) else { continue }
            if let title = elsewhere[id] {
                var own = before
                own.userData = state
                let all = MergedItem(id: title.id, copies: title.copies.map { copy in
                    let isOwn = Download.id(serverID: copy.serverID, itemID: copy.item.id) == id
                    return ItemCopy(serverID: copy.serverID, item: isOwn ? own : project(copy.item, copy.serverID))
                })
                (state.playbackPositionTicks, state.lastPlayedDate) = (all.resumeTicks ?? 0, all.lastPlayed)
                if all.resumeTicks == nil { state.played = all.isPlayed }
            }
            // Played or marked here meanwhile, or another person's by now: the answer is from before.
            guard state != before.userData, var item = store.item(for: manifest), item.userData == before.userData
            else { continue }
            item.userData = state
            store.saveItem(item, for: manifest)
            learned.append(id)
        }
        return learned
    }

    /// Continue Watching with no server: the downloads part way through, the last one watched first. One seen before and
    /// started again too: a place is only kept in a title that isn't finished. One episode of a show, as with a server.
    public static func underWay(_ downloads: [Download], item: (Download) -> BaseItem?) -> [Download] {
        var shows = Set<String>()
        return downloads.compactMap { download in item(download)?.userData.map { (download, $0) } }
            .filter { $0.1.playbackPositionTicks > 0 }
            .sorted { ($0.1.lastPlayedDate ?? .distantPast) > ($1.1.lastPlayedDate ?? .distantPast) }.map(\.0)
            .filter { d in d.manifest.seriesID.map { shows.insert("\(d.manifest.serverID)/\($0)").inserted } ?? true }
    }
}
