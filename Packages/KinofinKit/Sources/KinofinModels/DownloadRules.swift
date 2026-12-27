import Foundation
import KinofinKit

/// Download selection and sizes shared by phone screens and the Mac's download presentation.
public enum DownloadRules {
    public enum Copy: String, CaseIterable, Codable, Sendable { case original = "Original", smaller = "Smaller" }
    public static let smallerBitrate = 2_000_000
    /// What Smaller makes of any copy (`JellyfinClient.convertedDownloadRequest`: 1280×720 H.264, one stereo AAC track
    /// in the person's audio language), for its menu item's subtitle.
    public static let smallerSummary = "720p, stereo, one audio language"

    /// Download Seasons' reasons nothing started, under "Couldn’t Start Download".
    public static let checkConnection = "Check the connection and try again."
    public static let nothingToDownload = String(localized: "There are no episodes left to download.")
    /// No word of what Kinofin keeps free, here or in the alert (`Storage.tooLittle`): a number too many (owner, 2026-12-23).
    public static let notEnoughStorage = CaptionFacts(["Not Enough Storage"])
    /// The disk has room, but not within what Settings lets downloads take.
    public static let storageLimitReached = String(localized: "Storage Limit Reached")
    /// The limits Settings › Downloads offers, in GB; 0 for none.
    public static let limits = [0, 10, 25, 50, 100, 250, 500]
    public static func limitTitle(_ limit: Int) -> String { limit == 0 ? String(localized: "No Limit") : "\(limit) GB" }

    public static func seasonTitle(_ season: Int) -> String { "Download \(EpisodesPresentation.seasonLabel(season))" }
    /// A season whose every episode is downloaded or on its way.
    public static func seasonInDownloads(_ season: Int) -> String {
        "\(EpisodesPresentation.seasonLabel(season)) in Downloads"
    }

    public static func seasonDisabled(episodeIDs: [String], existingIDs: Set<String>) -> Bool {
        episodeIDs.allSatisfy(existingIDs.contains)
    }

    /// Every server copy of an episode that is already in Downloads on any server.
    public static func coveredEpisodeIDs(_ episodes: [MergedItem], existingIDs: Set<String>) -> Set<String> {
        Set(episodes.flatMap { episode -> [String] in
            let ids = episode.copies.map { Download.id(serverID: $0.serverID, itemID: $0.item.id) }
            return ids.contains(where: existingIDs.contains) ? ids : []
        })
    }

    /// Episodes stamped with their show when a server's episode items leave `seriesID` out: Downloads groups by it.
    public static func stamped(_ episodes: [BaseItem], seriesID: String) -> [BaseItem] {
        episodes.map { var episode = $0; episode.seriesID = episode.seriesID ?? seriesID; return episode }
    }

    public static func nextCount(_ setting: Int) -> Int { setting > 0 ? setting : Preferences.Default.keepDownloads }

    /// A season in Download Seasons: its episodes on the server, and whether every one is already downloaded.
    public struct SeasonPick: Identifiable, Equatable, Sendable {
        public let number: Int
        public let episodes: Int
        public let downloaded: Bool
        public var id: Int { number }
        public var title: String { EpisodesPresentation.seasonLabel(number) }
        /// "Downloaded" for a season there's nothing left to fetch, else its episode count.
        public var detail: String { downloaded ? "Downloaded" : episodes == 1 ? "1 Episode" : "\(episodes) Episodes" }

        public init(number: Int, episodes: Int, downloaded: Bool) {
            (self.number, self.episodes, self.downloaded) = (number, episodes, downloaded)
        }
    }

    /// A show's seasons on one server, in order, for Download Seasons; `covered` from `coveredEpisodeIDs`. An episode
    /// that two of the server's entries hold is one, as it is fetched once (`PageBuilder.files`).
    public static func seasonPicks(_ episodes: [MergedItem], serverID: String, covered: Set<String>) -> [SeasonPick] {
        var bySeason: [Int: [String]] = [:]
        for copy in episodes.compactMap({ $0.copies.first { $0.serverID == serverID } }) {
            guard let season = copy.item.parentIndexNumber else { continue }
            bySeason[season, default: []].append(Download.id(serverID: serverID, itemID: copy.item.id))
        }
        return bySeason.keys.sorted { specialsLast($0) < specialsLast($1) }.map { season in
            let ids = bySeason[season] ?? []
            return SeasonPick(number: season, episodes: ids.count, downloaded: seasonDisabled(episodeIDs: ids, existingIDs: covered))
        }
    }

    /// A show of several seasons gets "Download Seasons…" in place of the season's own download, which is in it (owner,
    /// 2026-12-23: the two were redundant). `lists`: its seasons on each server.
    public static func offersSeasonPicks(_ lists: [[SeasonPick]]) -> Bool { Set(lists.joined().map(\.number)).count > 1 }

    /// What Download Seasons starts with chosen: the season on the page, or every one left when that is downloaded.
    public static func startingSeasons(_ picks: [SeasonPick], page: Int?) -> Set<Int> {
        let open = picks.filter { !$0.downloaded }.map(\.number)
        return page.flatMap { open.contains($0) ? [$0] : nil } ?? Set(open)
    }

    /// What Download fetches of the chosen seasons: their episodes with a file, in order, none already downloaded.
    public static func episodes(_ episodes: [BaseItem], seasons: Set<Int>, serverID: String, covered: Set<String>) -> [BaseItem] {
        ordered(episodes).filter {
            $0.parentIndexNumber.map(seasons.contains) == true && $0.mediaSources?.isEmpty == false
                && !covered.contains(Download.id(serverID: serverID, itemID: $0.id))
        }
    }

    public struct Storage: Equatable, Sendable {
        public let original: Int64?
        public let smaller: Int64?
        /// Below zero once what is kept free is in use.
        public let available: Int64
        /// It is the person's own limit that is in the way.
        public let limited: Bool

        public init(original: Int64?, smaller: Int64?, available: Int64, limited: Bool = false) {
            self.original = original
            self.smaller = smaller
            self.available = available
            self.limited = limited
        }

        /// What an offer that doesn't fit says, and the alert's title.
        public var short: String { limited ? storageLimitReached : notEnoughStorage.text }

        public func bytes(_ copy: Copy) -> Int64? { copy == .original ? original : smaller }
        /// Nothing left to fetch always fits.
        public func fits(_ copy: Copy) -> Bool { bytes(copy).map { $0 <= max(available, 0) } ?? true }
        /// The one number to act on. The size, what is left and what Kinofin keeps free read as random facts (owner,
        /// 2026-12-23). Rounded up to 0.1 GB, so freeing that much is enough; capped, as a server can send any size.
        public func tooLittle(for copy: Copy) -> String {
            if limited { return String(localized: "Raise it in Settings › Downloads.") }
            let short = (Double(bytes(copy) ?? 0) - Double(available)) / 1e8
            return "Free up \(DownloadManifest.size(Int64(min(short, 1e9).rounded(.up) * 1e8))) to download this."
        }
        /// Whether converting saves anything: a file already under Smaller's bitrate would come out larger.
        public var hasSmaller: Bool { smaller.map { small in original.map { small < $0 } ?? true } ?? false }
        public var offersSmaller: Bool { hasSmaller && !fits(.original) && fits(.smaller) }
    }

    /// Aired order, Specials after the last season as on the show's page.
    public static func ordered(_ items: [BaseItem]) -> [BaseItem] {
        items.sorted {
            (specialsLast($0.parentIndexNumber ?? 0), $0.indexNumber ?? 0, $0.id) < (specialsLast($1.parentIndexNumber ?? 0), $1.indexNumber ?? 0, $1.id)
        }
    }
    static func specialsLast(_ season: Int) -> Int { season == 0 ? .max : season }

    /// Watched here, which `serverID` hasn't heard yet: `waiting` holds what is still to be sent.
    public static func watched(_ waiting: [StateChange], on serverID: String) -> Set<Download.ID> {
        Set(waiting.filter { $0.serverID == serverID }.compactMap { change in
            switch change.kind {
            case .played(true), .progress(_, _, true): Download.id(serverID: serverID, itemID: change.itemID)
            default: nil
            }
        })
    }

    /// `held`, `blocked` and `watchedPending` use download IDs (server/item). A held or declined episode still
    /// takes its place in the next `count` unwatched episodes. `episode`: a held download of this show as it was saved.
    public static func keepPlan(
        _ rule: DownloadRule, count: Int, episodes: [BaseItem],
        held: [(id: Download.ID, ruleID: String?, episode: BaseItem?)],
        blocked: Set<Download.ID>, watchedPending: Set<Download.ID>, removeWatched: Bool
    ) -> (add: [BaseItem], remove: [Download.ID]) {
        guard count > 0 else { return ([], []) }
        func id(_ episode: BaseItem) -> Download.ID { Download.id(serverID: rule.serverID, itemID: episode.id) }
        let watched = watchedPending.union(episodes.filter { $0.userData?.played == true }.map(id))
        func isWatched(_ episode: BaseItem) -> Bool { watched.contains(id(episode)) }
        func next(_ episodes: some Sequence<BaseItem>) -> [BaseItem] {
            DownloadRule.wanted(episodes.filter { !isWatched($0) }, count: count)
        }
        // What Play goes on with (`PageRules.next`), one after another: the episode it resumes, then those after the last one
        // watched or resumed. With earlier seasons seen elsewhere and never marked, season 1 came down and not the next
        // episode of season 3. What was skipped comes once nothing is left there, and unlike Play this goes back no
        // further than the first one watched: season 1 came down all the same for somebody up to date with season 3.
        // Play's rule sees the specials too, which `next` leaves out: one watched since ends an older place in the show. One
        // part way through doesn't. Play goes on with it, but what is kept follows the older place: season 1 came down.
        let all = ordered(episodes.filter { ($0.parentIndexNumber ?? 0) > 0 })
        let merged = episodes.map { MergedItem(id: $0.id, copies: [ItemCopy(serverID: rule.serverID, item: $0)]) }
            .filter { ($0.representative.parentIndexNumber ?? 0) > 0 || $0.resumeTicks == nil }
        let resuming = PageRules.resuming(in: merged)?.representative
        let last = all.lastIndex { isWatched($0) || $0.id == resuming?.id } ?? -1
        let goesOn = next([resuming].compactMap(\.self) + all[(last + 1)...])
        let wanted = goesOn.isEmpty ? next(all[(all.firstIndex(where: isWatched) ?? 0)...]) : goesOn
        let unavailable = blocked.union(held.map(\.id))
        // A better file put in an episode's place is a new item on the server, and comes as one: the pages, Play and what is
        // reported go by that alone. What is here of the old one goes as well once the episode is watched, and every other
        // one in the same file with it: in place of E1 and E2 together there can be E1 alone.
        let listed = Set(episodes.map(id))
        let remove = held.filter { old in
            guard removeWatched, old.ruleID == rule.id else { return false }
            if watched.contains(old.id) { return true }
            guard !listed.contains(old.id), let gone = old.episode, let number = gone.indexNumber else { return false }
            return all.contains {
                isWatched($0) && $0.parentIndexNumber == gone.parentIndexNumber && $0.indexNumber == number
                    && ($0.indexNumberEnd ?? number) >= (gone.indexNumberEnd ?? number)
            }
        }
        return (wanted.filter { !unavailable.contains(id($0)) }, remove.map(\.id))
    }

    public static func finishedPlaying(_ progress: StateChange.Kind?) -> Bool {
        if case .progress(_, _, true)? = progress { return true }
        return false
    }

    /// "Downloading Dune", or for an episode "Downloading Severance S1, E3".
    public static func name(_ item: BaseItem) -> String {
        guard item.type == .episode, let show = item.seriesName else { return item.name }
        let number = Spoilers.number(item)
        return number.isEmpty ? show : "\(show) \(number)"
    }
    public static func removesAfterPlaying(finished: Bool, removeWatched: Bool) -> Bool { finished && removeWatched }

    public static func bytes(_ item: BaseItem, source: MediaSource?, copy: Copy) -> Int64? {
        if copy == .original || !converts(item, source: source) { return source?.size }
        return convertedBytes(item, source: source)
    }
    private static func convertedBytes(_ item: BaseItem, source: MediaSource?) -> Int64? {
        guard let ticks = item.runTimeTicks ?? source?.runTimeTicks, ticks > 0 else { return nil }
        let bytes = Double(ticks) / Double(PlaybackClock.tick) * Double(smallerBitrate) / 8
        return bytes < Double(Int64.max) ? Int64(bytes) : nil
    }
    /// Whether Smaller converts this file. One that is already smaller than what comes out is taken as it is.
    static func converts(_ item: BaseItem, source: MediaSource?) -> Bool {
        guard let size = source?.size, size > 0, let converted = convertedBytes(item, source: source) else { return true }
        return converted < size
    }
    /// Whether pausing any of these loses what it has (`DestructiveWords.pauseConverted`).
    public static func pauseLosesPart(_ downloads: [Download]) -> Bool {
        downloads.contains { $0.state.isPausable && $0.manifest.convertedBitrate != nil && $0.bytes > 0 }
    }
    public static func manifest(
        item: BaseItem, serverID: String, source: MediaSource, quality: Copy, ruleID: String? = nil,
        prefs: Preferences = .shared
    ) -> DownloadManifest {
        let converted = quality == .smaller && converts(item, source: source)
        var manifest = DownloadManifest(itemID: item.id, serverID: serverID, sourceID: source.id ?? item.id,
            container: converted ? "mp4" : fileExtension(source),
            total: bytes(item, source: source, copy: quality) ?? 0, seriesID: item.seriesID, ruleID: ruleID,
            convertedBitrate: converted ? smallerBitrate : nil)
        if converted { manifest.audioIndex = audioIndex(of: source, item: item, serverID: serverID, prefs: prefs) }
        return manifest
    }
    /// The one audio track a converted copy keeps is the one Play would start with.
    private static func audioIndex(of source: MediaSource, item: BaseItem, serverID: String, prefs: Preferences) -> Int? {
        let show = item.seriesID.map { SubtitleSync.key(serverID: serverID, seriesID: $0, itemID: item.id) }
        return PlayerPolicy.tracks(source.mediaStreams, prefs: prefs.tracks(forShow: show),
            audioDescription: prefs.preferAudioDescription, requested: (nil, nil)).audio
    }
    /// Those of `waiting` to be converted, by what their server says of the files now. One added with no server in reach
    /// goes by a page that may be weeks old, and a server numbers a file's tracks anew once it gains a subtitle: the old
    /// number was another language's.
    @MainActor public static func renewed(
        _ waiting: [DownloadManifest], client: JellyfinClient, prefs: Preferences = .shared
    ) async -> [DownloadManifest] {
        var renewed: [DownloadManifest] = []
        for var manifest in waiting where manifest.convertedBitrate != nil {
            guard let item = try? await client.item(id: manifest.itemID),
                let source = item.mediaSources?.first(where: { ($0.id ?? item.id) == manifest.sourceID }) else { continue }
            manifest.audioIndex = audioIndex(of: source, item: item, serverID: manifest.serverID, prefs: prefs)
            manifest.total = convertedBytes(item, source: source) ?? manifest.total
            renewed.append(manifest)
        }
        return renewed
    }

    public static func fileExtension(_ source: MediaSource) -> String {
        let allowed: Set<String> = ["mkv", "mp4", "m4v", "mov", "avi", "webm", "ts", "m2ts", "wmv", "mpg", "mpeg", "ogv", "flv"]
        let path = source.path.map { ($0 as NSString).pathExtension.lowercased() } ?? ""
        if allowed.contains(path) { return path }
        let container = source.container?.split(separator: ",").first.map { String($0).lowercased() } ?? ""
        return allowed.contains(container) ? container : "mkv"
    }
    public static func fraction(bytes: Int64, total: Int64) -> Double {
        total > 0 ? min(max(Double(bytes) / Double(total), 0), 1) : 0
    }
    public static func status(_ download: Download, server: String, rate: Double? = nil, tapRetries: Bool = true) -> String? {
        statusFacts(download, server: server, rate: rate, tapRetries: tapRetries)?.text
    }

    /// `tapRetries`: the row itself tries again when touched, and says so. The Mac's row has a menu for that.
    public static func statusFacts(_ download: Download, server: String, rate: Double? = nil, tapRetries: Bool = true) -> CaptionFacts? {
        let retry = tapRetries ? "Tap to Try Again" : nil
        let total = download.manifest.total
        let percent = total > 0 ? percentage(fraction(bytes: download.bytes, total: total)) : nil
        switch download.state {
        case .done: return nil
        case .queued: return CaptionFacts(["Queued"])
        case .paused: return CaptionFacts(["Paused", percent])
        // A retry can work for a file that failed or is offline for now; not for a refused account.
        // The server had no file to give, or not all of it: nothing is wrong with this device or its storage.
        case .stopped(.cantDownload): return CaptionFacts(["\(server) Didn’t Send It", retry])
        case .stopped(.cantSave): return CaptionFacts(["Couldn’t Save It", retry])
        case .stopped(.gone): return CaptionFacts([goneTitle(server: server), retry])
        case .stopped(.signIn): return CaptionFacts(["Sign In to \(server) Again"])
        case .stopped(.forbidden): return CaptionFacts(["Downloads Not Allowed"])
        case .downloading:
            // shortcut: Use the first received byte as the conversion boundary until Jellyfin supplies a conversion state.
            if download.manifest.convertedBitrate != nil && download.bytes == 0 { return CaptionFacts(["Preparing on Server…"]) }
            // The ring or bar beside it shows the fraction; the words stay calm, as Finder's do.
            let eta = rate.flatMap { speed in speed > 0 ? timeLeft(seconds: (Double(total) - Double(download.bytes)) / speed) : nil }
            // How far it got ("1.2 of 4.4 GB", steady to a tenth of a GB) and, once a speed is known, the time left at
            // the line's other end (owner, 2026-12-12: the size alone didn't show progress).
            guard total > download.bytes, let eta else { return CaptionFacts([progressSize(download.bytes, of: total)]) }
            return CaptionFacts([progressSize(download.bytes, of: total), eta])
        case .startingOver: return CaptionFacts(["Starting Over"])
        case .waiting(.space): return notEnoughStorage
        case .waiting(let wait): return CaptionFacts([waitingLine(wait, server: server)])
        }
    }

    public static func waitingLine(_ wait: DownloadWait, server: String) -> String {
        switch wait {
        case .unreachable: "Can’t Reach \(server)"
        case .wifi: "Waiting for Wi-Fi"
        case .streaming: "Waiting While You Stream"
        case .space: notEnoughStorage.text
        case .limit: storageLimitReached
        }
    }

    public static func goneTitle(server: String) -> String { "No Longer on \(server)" }

    /// "1.4 of 2.1 GB": one decimal in GB, whole MB, so it changes slowly.
    public static func progressSize(_ bytes: Int64, of total: Int64) -> String {
        let received = steadySize(bytes)
        guard total > 0 else { return received }
        let expected = steadySize(total)
        let unit = expected.split(separator: " ").last.map { " \($0)" } ?? ""
        let amount = !unit.isEmpty && received.hasSuffix(unit) ? String(received.dropLast(unit.count)) : received
        return "\(amount) of \(expected)"
    }
    static func steadySize(_ bytes: Int64) -> String {
        let units: [(Double, String, Int)] = [(1e12, "TB", 1), (1e9, "GB", 1), (1e6, "MB", 0)]
        let value = Double(max(bytes, 0))
        let (scale, unit, decimals) = units.first { value >= $0.0 } ?? (1e3, "KB", 0)
        return "\((value / scale).formatted(.number.precision(.fractionLength(decimals)))) \(unit)"
    }
    /// Coarse and short, to fit a row beside its ring: "1 min left" for anything under two, "2 min left", "1 hr 20 min left".
    public static func timeLeft(seconds: Double) -> String? {
        guard seconds.isFinite, seconds >= 0, seconds < 100 * 86_400 else { return nil }
        if seconds < 60 { return "1 min left" }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "\(minutes) min left" }
        let (hours, rest) = minutes.quotientAndRemainder(dividingBy: 60)
        return rest == 0 ? "\(hours) hr left" : "\(hours) hr \(rest) min left"
    }

    static func percentage(_ fraction: Double) -> String {
        fraction.formatted(.percent.precision(.fractionLength(0)))
    }

    /// What a downloaded copy is, as the app words a copy ("4K HDR", "1080p"); a Smaller one's saved details already
    /// carry what it was converted to. None for a download saved without its picture's size.
    public static func quality(_ source: MediaSource?) -> String? {
        guard let source, source.mediaStreams.contains(where: { $0.type == .video && ($0.width ?? 0) > 0 }) else { return nil }
        return source.touchQuality
    }
    /// A finished download's runtime or episode details, quality, and size on disk.
    static func finishedFacts(lead: [String?], source: MediaSource?, bytes: Int64) -> CaptionFacts {
        CaptionFacts(lead + [quality(source)], size: bytes > 0 ? DownloadManifest.size(bytes) : nil)
    }

    public static func finishedLine(lead: String?, source: MediaSource?, bytes: Int64) -> String {
        finishedFacts(lead: [lead], source: source, bytes: bytes).text
    }
    /// The title page's finished download menu, with the copy's quality and size.
    public static func downloadedHeader(source: MediaSource?, bytes: Int64) -> String {
        finishedLine(lead: "Downloaded", source: source, bytes: bytes)
    }

    /// One row of Download From, with the server name and the selected download quality and size.
    public struct ServerChoice: Identifiable, Equatable, Sendable {
        public let serverID: String
        public let itemID: String
        public let name: String
        public let caption: CaptionFacts
        public var detail: String { caption.text }
        public var id: String { Download.id(serverID: serverID, itemID: itemID) }
    }
    /// Download From, for a movie or an episode with several copies: one row per copy on an answering server (a
    /// server holding a 4K and a 1080p version lists both), the best picture first. Empty for one copy, where
    /// Download starts with a tap as before. `picked`: the version chosen on the page, which its row downloads.
    public static func serverChoices(_ copies: [ItemCopy], names: [String: String], excluding: Set<String>, copy: Copy,
        picked: PlayableCopy? = nil) -> [ServerChoice] {
        var seen: Set<String> = []
        let usable = copies.filter {
            !excluding.contains($0.serverID) && seen.insert(Download.id(serverID: $0.serverID, itemID: $0.item.id)).inserted
        }
        guard usable.count > 1 else { return [] }
        func source(_ choice: ItemCopy) -> MediaSource? {
            picked.flatMap { $0.serverID == choice.serverID && $0.itemID == choice.item.id ? $0.source : nil }
                ?? choice.item.mediaSources?.first
        }
        // A copy already smaller than a conversion is the Smaller one.
        if copy == .smaller, !usable.allSatisfy({ converts($0.item, source: source($0)) }) { return [] }
        let rows = usable.enumerated().map { offset, choice -> (width: Int, offset: Int, row: ServerChoice) in
            let source = source(choice)
            // A Smaller download is converted to 720p whatever the copy is.
            let quality = copy == .smaller ? smallerSummary : quality(source)
            let caption = CaptionFacts([quality, bytes(choice.item, source: source, copy: copy).map(DownloadManifest.size)])
            let width = source?.mediaStreams.first { $0.type == .video }?.width ?? 0
            return (width, offset, ServerChoice(serverID: choice.serverID, itemID: choice.item.id, name: names[choice.serverID] ?? choice.serverID, caption: caption))
        }
        return rows.sorted { $0.width != $1.width ? $0.width > $1.width : $0.offset < $1.offset }.map(\.row)
    }

    /// Download Now lets a Wi-Fi wait continue over the current network.
    public static func offersDownloadNow(_ state: DownloadState) -> Bool { state == .waiting(.wifi) }

    /// A file the account can fetch, or the actions for the download it already has. `rests`: `Downloader.rests`.
    public static func offer(
        _ item: MergedItem, downloads: [Download], forbiddenServers: Set<String>,
        rests: (Download) -> Bool = { _ in false }
    ) -> DownloadOffer? {
        guard ItemKind.playable.contains(item.representative.type) else { return nil }
        let ids = Set(item.copies.map { Download.id(serverID: $0.serverID, itemID: $0.item.id) })
        if let found = downloads.first(where: { ids.contains($0.id) }) {
            // Asked for, it would come with this person's sign-in, which its server refuses.
            let refused = rests(found) && forbiddenServers.contains(found.manifest.serverID)
            return .existing(
                found.state, next: !refused && offersDownloadNext([found.id], in: downloads, rests: rests))
        }
        return item.copies.contains { !forbiddenServers.contains($0.serverID) } ? .available : nil
    }

    /// Whether Download Next does something for `ids`, a title's or a show's: one of them is in line behind another of
    /// its server's, or `rests` until somebody else is back, and then comes now for whoever asks. What rests holds nothing
    /// else up. `downloads`: as the queue has them (`sortQueue`).
    public static func offersDownloadNext(
        _ ids: Set<Download.ID>, in downloads: [Download], rests: (Download) -> Bool = { _ in false }
    ) -> Bool {
        var ahead: Set<String> = []
        for download in downloads where download.state.isInLine {
            let rests = rests(download)
            if ids.contains(download.id) {
                if rests || ahead.contains(download.manifest.serverID) { return true }
            } else if !rests {
                ahead.insert(download.manifest.serverID)
            }
        }
        return false
    }

    /// The counts a show can keep, as Settings › Downloads offers them; 0 is Off.
    public static let keepCounts = [0, 3, 5, 10]
    public static func keepMenuTitle(_ count: Int) -> String { "Keep Next \(count) Episodes" }
    public static func stopKeepingTitle(_ count: Int) -> String { "Stop Keeping Next \(count) Episodes" }
    public static func keepTitle(_ count: Int) -> String { count == 0 ? "Off" : "Next \(count)" }
    /// One show's Keep choice: its rule from `serverID` replaced, or with 0 taken out. Its downloads stay.
    public static func keeping(_ rules: [DownloadRule], show: BaseItem, serverID: String, count: Int) -> [DownloadRule] {
        let old = rules.first { $0.serverID == serverID && $0.show.id == show.id }
        var kept = rules.filter { $0.serverID != serverID || $0.show.id != show.id }
        if count > 0 { kept.append(DownloadRule(serverID: serverID, show: old?.show ?? show, count: count)) }
        return kept
    }
    /// Each rule keeps its show's own count when one was picked there, else the setting's.
    public static func keepCount(for ruleID: String, shows: [String: Int], fallback: Int) -> Int {
        max(shows[ruleID] ?? fallback, 0)
    }

    public static func counts(_ rules: [DownloadRule], shows: [String: Int], default count: Int) -> [DownloadRule] {
        rules.map { rule in
            var rule = rule
            rule.count = keepCount(for: rule.id, shows: shows, fallback: count)
            return rule
        }
    }
    /// Delete All's question includes the download count and size.
    public static func removeAllMessage(count: Int, bytes: Int64, device: String) -> String {
        let size = DownloadManifest.size(bytes)
        return count == 1 ? "\(size) in 1 download is removed from this \(device) and stays in your library."
            : "\(size) in \(count) downloads are removed from this \(device) and stay in your library."
    }
}

extension Preferences.Default {
    public static let downloadQuality = DownloadRules.Copy.original
    public static let downloadsFilter = DownloadsFilter.all
    public static let downloadsSort = DownloadsSort.downloaded
}

extension Preferences {
    public var downloadQuality: DownloadRules.Copy {
        get { Self.downloadQuality(stored: storedDownloadQuality) }
        set { storedDownloadQuality = newValue.rawValue }
    }

    public var downloadsFilter: DownloadsFilter {
        get { defaults.string(forKey: Key.downloadsFilter.rawValue).flatMap(DownloadsFilter.init) ?? Default.downloadsFilter }
        set { defaults.set(newValue.rawValue, forKey: Key.downloadsFilter.rawValue) }
    }

    public var downloadsSort: DownloadsSort {
        get { defaults.string(forKey: Key.downloadsSort.rawValue).flatMap(DownloadsSort.init) ?? Default.downloadsSort }
        set { defaults.set(newValue.rawValue, forKey: Key.downloadsSort.rawValue) }
    }

    public static func downloadQuality(stored: String?) -> DownloadRules.Copy {
        stored.flatMap(DownloadRules.Copy.init(rawValue:)) ?? Default.downloadQuality
    }
}
