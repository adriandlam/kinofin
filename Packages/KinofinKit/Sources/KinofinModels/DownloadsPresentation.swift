import Foundation
import KinofinKit

public struct DownloadGroup: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let item: BaseItem
    public private(set) var downloads: [Download]
    /// Another server's downloads of the same title are a group of their own: each says whose it is.
    public var namesServer = false
    public var bytes: Int64 { downloads.reduce(0) { $0 + $1.bytes } }
    public var isShow: Bool { item.type == .episode }
    /// Still on their way.
    public var coming: [Download] { downloads.filter { $0.state != .done } }
    /// One short line, no sizes: "3 Episodes" for a show, the runtime for a movie.
    public var detail: String {
        let count = downloads.count
        if isShow { return "\(count) \(count == 1 ? "Episode" : "Episodes")" }
        return item.runTimeTicks.map(EpisodeLabels.runtime) ?? item.productionYear.map(String.init) ?? ""
    }
    /// The entire group's progress, including finished episodes.
    public var progress: Double? {
        guard !coming.isEmpty else { return nil }
        return Self.progress(downloads)
    }
    public var stopped: Bool { !coming.isEmpty && coming.allSatisfy(\.state.isResumable) }

    static func progress(_ downloads: [Download]) -> Double {
        guard downloads.allSatisfy({ $0.manifest.total > 0 }) else { return 0 }
        let received = downloads.map { $0.state == .done ? max($0.bytes, $0.manifest.total) : $0.bytes }.sizeSum()
        let total = downloads.map { max($0.bytes, $0.manifest.total) }.sizeSum()
        return DownloadRules.fraction(bytes: received, total: total)
    }

    static func status(_ downloads: [Download], isShow: Bool, server: String, rates: [String: Double]) -> CaptionFacts? {
        let pending = downloads.filter { $0.state != .done }
        guard let first = pending.first else { return nil }
        if let short = pending.first(where: \.state.isOutOfSpace) {
            return DownloadRules.statusFacts(short, server: server)
        }
        if isShow {
            let count = downloads.count
            let episodes = "\(count - pending.count) of \(count) \(count == 1 ? "Episode" : "Episodes")"
            guard downloads.allSatisfy({ $0.manifest.total > 0 }) else { return CaptionFacts([episodes]) }
            // Moving: the time left for them all, once a speed is known. Still: why (Paused, Waiting for Wi-Fi), or how
            // far they got while they only wait their turn.
            guard pending.contains(where: { $0.state == .downloading }) else {
                let why = pending.first { $0.state != .queued }.flatMap { DownloadRules.statusFacts($0, server: server)?.leading }
                return CaptionFacts([episodes, why ?? DownloadRules.percentage(progress(downloads))])
            }
            let speed = pending.compactMap { rates[$0.id] }.reduce(0, +)
            let left = pending.map(\.remainingBytes).sizeSum()
            return CaptionFacts([episodes, speed > 0 ? DownloadRules.timeLeft(seconds: Double(left) / speed) : nil])
        }
        return DownloadRules.statusFacts(first, server: server, rate: rates[first.id])
    }

    public func line(server: String, rates: [String: Double] = [:]) -> String {
        Self.status(downloads, isShow: isShow, server: server, rates: rates)?.text ?? detail
    }

    public static func episodeLine(_ download: Download, item: BaseItem?, server: String, rate: Double? = nil) -> String {
        episodeCaption(download, item: item, server: server, rate: rate).text
    }

    public static func episodeCaption(_ download: Download, item: BaseItem?, server: String, rate: Double? = nil) -> CaptionFacts {
        // The episode's number stays first while it comes in, so it can be told from its siblings.
        // While it runs, only the time left fits after that; the ring shows how far it got.
        if let status = DownloadRules.statusFacts(download, server: server, rate: rate) {
            return CaptionFacts([item.map(Spoilers.number)] + (download.state == .downloading ? status.parts.suffix(1) : status.parts))
        }
        let lead = [item.map(Spoilers.number), item?.runTimeTicks.map(EpisodeLabels.runtime)]
        return DownloadRules.finishedFacts(lead: lead, source: item?.mediaSources?.first, bytes: download.bytes)
    }

    public func rowLine(server: String, rates: [String: Double] = [:]) -> String {
        rowCaption(server: server, rates: rates).text
    }

    public func rowCaption(server: String, rates: [String: Double] = [:]) -> CaptionFacts {
        let name = namesServer ? server : nil
        if let status = Self.status(downloads, isShow: isShow, server: server, rates: rates) { return CaptionFacts([name] + status.parts) }
        if isShow || !coming.isEmpty { return CaptionFacts([name, detail], size: bytes > 0 ? DownloadManifest.size(bytes) : nil) }
        return DownloadRules.finishedFacts(lead: [name, detail], source: item.mediaSources?.first, bytes: bytes)
    }

    /// A show's episodes in Downloads: the one coming in on top, then the rest still to come, then the finished ones,
    /// each in aired order (the Downloads tab's rule). What was put next stands over the rest to come.
    public static func episodeOrder(_ downloads: [Download], item: (Download) -> BaseItem?) -> [Download] {
        // By ID, not looked for in the list: the page asks at every progress beat, and a long show has hundreds.
        let order = Dictionary(
            DownloadRules.ordered(downloads.compactMap(item)).enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        func place(_ d: Download) -> (Int, Int, Int) {
            let aired = order[d.manifest.itemID] ?? .max
            return d.state == .done ? (2, 0, aired) : (d.state == .downloading ? 0 : 1, d.manifest.turn ?? 0, aired)
        }
        return downloads.sorted { place($0) < place($1) }
    }

    /// `coming`: in-progress downloads join their title's row too, as the Downloads tab shows them.
    public static func groups(_ downloads: [Download], item: (Download) -> BaseItem?, coming: Bool = false) -> [Self] {
        var groups: [Self] = []
        var places: [String: Int] = [:]
        // What is here is in the order it was asked for, whichever came first.
        let here = { downloads.filter { $0.state == .done }.sorted { $0.manifest.addedAt < $1.manifest.addedAt } }
        for d in coming ? downloads : here() {
            guard let base = item(d) else { continue }
            let key = Download.id(serverID: d.manifest.serverID, itemID: base.seriesID ?? base.id)
            if let at = places[key] { groups[at].downloads.append(d) } else {
                places[key] = groups.count
                groups.append(Self(id: key, title: base.seriesName ?? base.name, item: base, downloads: [d]))
            }
        }
        let same = Dictionary(grouping: groups) { [$0.title, $0.isShow ? "show" : "movie"] }
        for at in groups.indices { groups[at].namesServer = same[[groups[at].title, groups[at].isShow ? "show" : "movie"], default: []].count > 1 }
        return groups
    }

    /// What Play means for a show here: the episode its page would go on with, of those finished.
    public static func next(_ downloads: [Download], merged: (Download) -> MergedItem?) -> (download: Download, title: MergedItem)? {
        let done = downloads.filter { $0.state == .done }.compactMap { d in merged(d).map { (download: d, title: $0) } }
        guard let next = PageRules.next(in: done.map(\.title)) else { return nil }
        return done.first { $0.title.id == next.id }
    }
}

/// Downloads' segmented filter: All, Movies or TV Shows.
public enum DownloadsFilter: String, CaseIterable, Sendable {
    case all, movies, shows
    public var title: String {
        switch self { case .all: "All"; case .movies: "Movies"; case .shows: "TV Shows" }
    }
}

/// Downloads' sort menu, newest download first unless chosen otherwise.
public enum DownloadsSort: String, CaseIterable, Sendable {
    case downloaded, title, size, watched
    public var title: String {
        switch self { case .downloaded: "Recently Downloaded"; case .title: "Title"; case .size: "Size"; case .watched: "Recently Watched" }
    }
}

/// The Downloads tab's order: what's still coming in on top, then the rest as chosen.
public enum DownloadsOrder {
    /// The filter is a choice only while both movies and shows are downloaded.
    public static func offersFilter(_ groups: [DownloadGroup]) -> Bool {
        groups.contains(where: \.isShow) && groups.contains { !$0.isShow }
    }

    /// The rows shown. A filter kept from when both kinds were here shows everything once only one is, so the list is
    /// never empty behind a hidden choice. `item` reads each download's saved details, for when it was last watched.
    public static func arranged(_ groups: [DownloadGroup], filter: DownloadsFilter, sort: DownloadsSort,
        item: (Download) -> BaseItem?) -> [DownloadGroup] {
        let kept = filter == .all || !offersFilter(groups) ? groups : groups.filter { $0.isShow == (filter == .shows) }
        // Saved details are read from disk: only for the sort that needs them.
        let keyed = kept.enumerated().map {
            (offset: $0.offset, group: $0.element, watched: sort == .watched ? watched($0.element, item: item) : nil)
        }
        let sorted = keyed.sorted { a, b in
            let coming = (!a.group.coming.isEmpty, !b.group.coming.isEmpty)
            if coming.0 != coming.1 { return coming.0 }
            // The owner's: among those still coming, the one downloading is on top and the queue follows in the
            // order it will run (`DownloadManifest.comesBefore`), whatever the sort of the finished ones.
            if coming.0 {
                let running = (a.group.coming.contains { $0.state == .downloading }, b.group.coming.contains { $0.state == .downloading })
                if running.0 != running.1 { return running.0 }
                let (left, right) = (next(a.group), next(b.group))
                if let left, let right {
                    if left.comesBefore(right) != right.comesBefore(left) { return left.comesBefore(right) }
                } else if (left == nil) != (right == nil) { return right == nil }
                return a.offset < b.offset
            }
            switch sort {
            case .downloaded: if added(a.group) != added(b.group) { return added(a.group) > added(b.group) }
            case .title:
                let names = (GridRules.sortName(a.group.title), GridRules.sortName(b.group.title))
                if names.0 != names.1 { return names.0.localizedStandardCompare(names.1) == .orderedAscending }
            case .size: if size(a.group) != size(b.group) { return size(a.group) > size(b.group) }
            case .watched:
                // Never watched goes last, newest download first among them.
                if a.watched != b.watched { return (a.watched ?? .distantPast) > (b.watched ?? .distantPast) }
                if added(a.group) != added(b.group) { return added(a.group) > added(b.group) }
            }
            return a.offset < b.offset
        }
        return sorted.map(\.group)
    }

    private static func added(_ group: DownloadGroup) -> Date { group.downloads.map(\.manifest.addedAt).max() ?? .distantPast }
    /// The group's next download to run; nil when all of them are paused or stopped, which go last.
    private static func next(_ group: DownloadGroup) -> DownloadManifest? {
        group.coming.filter { !$0.state.isResumable }.map(\.manifest).min { $0.comesBefore($1) }
    }
    /// The whole file's size, so something half here sorts by what it will take.
    private static func size(_ group: DownloadGroup) -> Int64 { group.downloads.map(\.manifest.total).sizeSum() }
    private static func watched(_ group: DownloadGroup, item: (Download) -> BaseItem?) -> Date? {
        group.downloads.compactMap { item($0)?.userData?.lastPlayedDate }.max()
    }
}
