import Foundation
import KinofinKit
import Observation

public struct EpisodesSource: Sendable {
    public struct Key: Hashable, Sendable {
        public let serverID: String
        public let itemID: String
    }
    public let key: Key
    public let client: JellyfinClient
    public let item: BaseItem?
    public let season: Int
    public init(serverID: String, itemID: String, season: Int, client: JellyfinClient, item: BaseItem? = nil) {
        key = Key(serverID: serverID, itemID: itemID); self.client = client; self.item = item; self.season = season
    }
}

@MainActor @Observable public final class EpisodesModel {
    public private(set) var current: BaseItem?
    private var seasons: [BaseItem] = []
    private var episodes: [Int: [BaseItem]] = [:]
    private var failed: Set<Int> = []
    private var loading: Set<Int> = []
    private var selected = 1
    private var changedSeason = false
    private var seasonsLoaded = false
    private var preparing = false
    private var show: String?
    private var server: String?
    @ObservationIgnored private var client: JellyfinClient?
    @ObservationIgnored private var generation = UUID()

    public init() {}

    public func prepare(_ source: EpisodesSource) async {
        let request = UUID()
        generation = request
        loading.removeAll()
        preparing = true
        selected = source.season
        defer { if generation == request { preparing = false } }
        do {
            let full: BaseItem
            if let item = source.item, item.seriesID != nil {
                full = item
            } else if let current, current.id == source.key.itemID, current.serverID == source.key.serverID {
                full = current
            } else {
                full = try await source.client.item(id: source.key.itemID)
            }
            guard !Task.isCancelled, generation == request else { return }
            guard let series = full.seriesID else { throw JellyfinError.decoding }
            if server != source.key.serverID || show != series {
                seasons = []; episodes = [:]; failed = []; loading = []; seasonsLoaded = false
                server = source.key.serverID; show = series
            }
            current = ItemCopy(serverID: source.key.serverID, item: full).item
            client = source.client
            selected = EpisodesPresentation.season(full)
            changedSeason = false
            if !seasonsLoaded {
                let found = try await source.client.seasons(seriesID: series)
                guard !Task.isCancelled, generation == request else { return }
                seasons = found
                seasonsLoaded = true
            }
            preparing = false
            await loadSeason(selected)
        } catch {
            guard !Task.isCancelled, generation == request else { return }
            selected = source.season
            if current?.id != source.key.itemID {
                current = nil; seasons = []; episodes = [:]; seasonsLoaded = false; show = nil; server = nil
            }
            failed.insert(selected)
        }
    }

    public func selectSeason(_ number: Int) async {
        selected = number
        changedSeason = true
        await loadSeason(number)
    }

    public func retry(_ source: EpisodesSource) async {
        if !seasonsLoaded || show == nil { await prepare(source) }
        else { await loadSeason(selected) }
    }

    private static func number(_ season: BaseItem) -> Int { season.indexNumber ?? EpisodesPresentation.unknownSeason }

    private func loadSeason(_ number: Int) async {
        guard let client, let show, let server, !loading.contains(number) else { return }
        let request = generation
        loading.insert(number)
        failed.remove(number)
        defer { if generation == request { loading.remove(number) } }
        do {
            let seasonID = seasons.first { Self.number($0) == number }?.id
            // Other players need a source ID; Kinofin still chooses its own copy.
            let items = try await client.episodes(seriesID: show, seasonID: seasonID, files: true)
            guard !Task.isCancelled, generation == request else { return }
            episodes[number] = items.filter { EpisodesPresentation.season($0) == number }
                .map { ItemCopy(serverID: server, item: $0).item }.sorted { ($0.indexNumber ?? 0) < ($1.indexNumber ?? 0) }
        } catch {
            if !Task.isCancelled, generation == request { failed.insert(number) }
        }
    }

    public func presentation(position: Int64?, hideSpoilers: Bool, episodeArtwork: EpisodeArtwork = .still, project: (BaseItem) -> BaseItem = { $0 }) -> EpisodesPresentation {
        let items = (episodes[selected] ?? []).map(project)
        let numbers = EpisodesPresentation.orderedSeasons(seasons.map(Self.number) + [selected])
        let state: EpisodesPresentation.State
        if preparing { state = .loading }
        else if episodes[selected] != nil { state = .ready }
        else if loading.contains(selected) { state = .loading }
        else { state = failed.contains(selected) ? .failed : .ready }
        return EpisodesPresentation(seasons: numbers, season: selected,
            rows: items.map { EpisodeRow(item: $0, current: current, position: position, hideSpoilers: hideSpoilers, client: client, episodeArtwork: episodeArtwork) }, state: state,
            scrollID: EpisodesPresentation.scrollTarget(episodes: items, playingID: current?.id, initial: !changedSeason), animateScroll: changedSeason)
    }
}
