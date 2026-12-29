import Foundation
import KinofinKit

public enum EpisodeLabels {
    /// "2 hr 53 min", "47 min", as the TV app writes them.
    public static func runtime(ticks: Int64) -> String {
        let minutes = max(1, Int((Double(ticks) / 600_000_000).rounded()))
        let (hours, rest) = (minutes / 60, minutes % 60)
        if hours == 0 { return "\(rest) min" }
        return rest == 0 ? "\(hours) hr" : "\(hours) hr \(rest) min"
    }

    /// "47 min", or "12 min left" of one begun: that is where Play goes on.
    public static func length(_ item: BaseItem) -> String? {
        let begun = item.userData?.played == true ? nil : EpisodesPresentation.itemToPlay(item, playingID: nil)
        return PageRules.watchBar(started: begun, isShow: false)?.timeLeft ?? item.runTimeTicks.map(runtime)
    }
}

public struct EpisodeRow: Equatable, Identifiable, Sendable {
    public let item: BaseItem
    public let title: String
    public let detail: String
    public let accessibilityLabel: String
    public let picture: URLRequest?
    public let playing: Bool
    public let watched: Bool
    /// Hide Spoilers: the still is blurred. A poster gives nothing away and isn't.
    public let hidden: Bool
    /// "" keeps the synopsis off the card over its menu, whatever its picture; with nil the card takes the episode's own.
    public let menuSynopsis: String?
    public let progress: Double
    public var id: String { item.id }

    public init(item: BaseItem, current: BaseItem?, position: Int64?, hideSpoilers: Bool, client: JellyfinClient?, episodeArtwork: EpisodeArtwork = .still) {
        self.item = item
        playing = item.id == current?.id
        watched = item.userData?.played == true
        hidden = episodeArtwork.hidesSpoilers(item, next: current, on: hideSpoilers)
        menuSynopsis = Spoilers.hidden(item, next: current, on: hideSpoilers) ? "" : nil
        title = item.indexNumber.map { "\($0). \(item.name)" } ?? item.name
        // Started and left: how far, and what is left of it, as the show's own page says.
        let left = playing || watched ? nil : PageRules.watchBar(started: EpisodesPresentation.itemToPlay(item, playingID: nil), isShow: false)
        detail = playing ? "Now Playing" : left?.timeLeft ?? item.runTimeTicks.map(EpisodeLabels.runtime) ?? ""
        progress = playing ? ScrubPosition.fraction(ticks: position, duration: item.runTimeTicks) : left?.fraction ?? 0
        let minutes = item.runTimeTicks.map { max(1, Int((Double($0) / 600_000_000).rounded())) }
        let spoken = [item.indexNumber.map { "Episode \($0)" }, item.name,
            left?.timeLeft ?? minutes.map { "\($0) \($0 == 1 ? "minute" : "minutes")" }, playing ? "Now Playing" : nil,
            watched ? "Watched" : nil, hidden ? "Hidden to avoid spoilers" : nil]
        accessibilityLabel = spoken.compactMap { $0 }.joined(separator: ", ")
        if let client, let ref = episodeArtwork.reference(for: item, width: 640) {
            var request = URLRequest(url: ref.url(baseURL: client.baseURL))
            request.setValue(client.identity.authorization(token: client.token), forHTTPHeaderField: "Authorization")
            picture = request
        } else { picture = nil }
    }
}

/// Where a show's row of episodes stands: at the one that opened the page, else at the one Play starts.
public struct EpisodeStand: Equatable, Sendable {
    /// nil for a page opened by its show, and while the row hasn't got it: a kept one can be older than the episode.
    public let opened: String?
    let next: String?
    /// The servers have answered. What changes with their answer nobody watched.
    let answered: Bool

    public init(opened: String?, next: String?, answered: Bool) {
        self.opened = opened
        self.next = next
        self.answered = answered
    }

    public var start: String? { opened ?? next }

    /// Where the row goes as it comes to stand at `now`: to the episode that opened the page as it joins, and along with
    /// Play once one is watched. nil, it stays.
    public func moves(to now: EpisodeStand) -> String? {
        if now.opened != opened, let joined = now.opened { return joined }
        return now.next == next || now.opened != nil && !answered ? nil : now.next
    }
}

public struct EpisodesPresentation: Equatable, Sendable {
    public enum State: Equatable, Sendable { case loading, ready, failed }
    public let seasons: [Int]
    public let season: Int
    public let rows: [EpisodeRow]
    public let state: State
    public let scrollID: String?
    public let animateScroll: Bool
    public var title: String { Self.seasonLabel(season) }
    /// The player's Episodes panel's words, so the sheet and the panel say one thing.
    public var failure: String { "Couldn’t Load Episodes" }

    public init(seasons: [Int], season: Int, rows: [EpisodeRow], state: State, scrollID: String?, animateScroll: Bool = false) {
        self.seasons = seasons; self.season = season; self.rows = rows; self.state = state
        self.scrollID = scrollID; self.animateScroll = animateScroll
    }

    /// Stands for the season of episodes the server couldn't number.
    public static let unknownSeason = -1
    public static func seasonLabel(_ number: Int) -> String {
        number == 0 ? "Specials" : number == unknownSeason ? "Unknown Season" : "Season \(number)"
    }
    public static func season(_ episode: BaseItem) -> Int { episode.parentIndexNumber ?? unknownSeason }
    /// What the players' Episodes panels list: the seasons, the one picked or else the playing episode's, its episodes.
    public static func panel(
        _ episodes: [BaseItem], playing: BaseItem?, picked: Int?
    ) -> (seasons: [Int], shown: Int, episodes: [BaseItem]) {
        let seasons = orderedSeasons(episodes.map(season))
        let shown = picked ?? playing.map(season) ?? seasons.first ?? 1
        return (seasons, shown, episodes.filter { season($0) == shown }.sorted { ($0.indexNumber ?? 0) < ($1.indexNumber ?? 0) })
    }
    /// Specials after the last season, then what has no number.
    public static func orderedSeasons(_ numbers: [Int]) -> [Int] {
        let numbers = Set(numbers)
        return numbers.filter { $0 > 0 }.sorted() + numbers.filter { $0 <= 0 }.sorted(by: >)
    }
    public static func scrollTarget(episodes: [BaseItem], playingID: String?, initial: Bool) -> String? {
        let target: Int?
        if initial, let playingID, let index = episodes.firstIndex(where: { $0.id == playingID }) { target = index }
        else { target = episodes.firstIndex { $0.userData?.played != true } }
        guard let index = target else { return episodes.first?.id }
        return episodes[max(0, index - 1)].id
    }
    public static func itemToPlay(_ episode: BaseItem, playingID: String?) -> MergedItem? {
        guard episode.id != playingID else { return nil }
        return MergedItem(id: LibraryMerger.key(for: episode) ?? "\(episode.serverID)/\(episode.id)",
            copies: [ItemCopy(serverID: episode.serverID, item: episode)])
    }
}
