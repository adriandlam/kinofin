import KinofinKit

/// Hide Spoilers: episodes after the one you're on, not yet watched, keep their stills blurred and their
/// synopses back.
public enum Spoilers {
    public static func hidden(_ episode: BaseItem, next: BaseItem?, on: Bool) -> Bool {
        // One already begun has nothing left to hide either.
        guard on, let next, episode.userData?.played != true, episode.userData?.playbackPositionTicks ?? 0 == 0 else { return false }
        return order(episode) > order(next)
    }

    /// On a show's page: what to watch before an episode shows, nil when nothing holds it back. It is the one before
    /// it, for a special the last of the seasons. The one Play is on was named instead, and watching it showed nothing.
    /// The show is put in order once for all of them: searched for each, one with hundreds of episodes froze its page.
    public static func gates(next: MergedItem?, in show: [MergedItem]) -> (MergedItem) -> BaseItem? {
        guard let next else { return { _ in nil } }
        let regular = PageRules.regularEpisodes(show)
        let ordered = (regular.isEmpty ? show : regular).map { (at: order($0.representative), item: $0) }.sorted { $0.at < $1.at }
        return { episode in
            guard !episode.isPlayed, hidden(episode.representative, next: next.representative, on: true) else { return nil }
            let at = order(episode.representative)
            // How many come before it.
            var (low, high) = (0, ordered.count)
            while low < high {
                let middle = (low + high) / 2
                if ordered[middle].at < at { low = middle + 1 } else { high = middle }
            }
            let before = low == 0 ? next : ordered[low - 1].item
            return before.isPlayed ? nil : before.representative
        }
    }

    /// A loose list's episode (Search's, a playlist's) has no show page to say where you are: the earliest unwatched
    /// episode of its show that's known, in the list or on Home, stands in, as Downloads takes the first it holds.
    /// Each show's is found once for the whole list.
    public static func next(among known: [MergedItem]) -> (MergedItem) -> BaseItem? {
        func shows(_ item: MergedItem) -> [String] {
            item.copies.compactMap { copy in copy.item.seriesID.map { "\(copy.serverID)/\($0)" } }
        }
        var earliest: [String: BaseItem] = [:]
        for item in known where item.representative.type == .episode && !item.isPlayed {
            let episode = item.representative
            for show in shows(item) where earliest[show].map({ order(episode) < order($0) }) ?? true { earliest[show] = episode }
        }
        return { episode in shows(episode).compactMap { earliest[$0] }.min { order($0) < order($1) } }
    }

    /// "Synopsis hidden until you watch E7"; the season too when it differs.
    public static func synopsis(for episode: BaseItem, next: BaseItem) -> String {
        let number = episode.parentIndexNumber == next.parentIndexNumber
            ? next.indexNumber.map { "E\($0)" } ?? number(next) : number(next)
        return "Synopsis hidden until you watch \(number)"
    }

    /// iOS's line: as `synopsis`, but an episode with no number is named, so the line never ends in nothing.
    public static func touchSynopsis(for episode: BaseItem, next: BaseItem) -> String {
        next.indexNumber == nil ? "Synopsis hidden until you watch “\(next.name)”" : synopsis(for: episode, next: next)
    }

    static func number(season: Int, episode: Int) -> String { season == 0 ? "Special \(episode)" : "S\(season), E\(episode)" }

    /// "S4, E7", or "Special 1".
    public static func number(_ item: BaseItem) -> String {
        switch (item.parentIndexNumber, item.indexNumber) {
        case let (season?, episode?): number(season: season, episode: episode)
        case let (nil, episode?): "E\(episode)"
        default: ""
        }
    }

    private static func order(_ item: BaseItem) -> (Int, Int) {
        // Specials come after every season, as the show page lists them.
        let season = item.parentIndexNumber ?? 0
        return (season == 0 ? Int.max : season, item.indexNumber ?? 0)
    }
}

