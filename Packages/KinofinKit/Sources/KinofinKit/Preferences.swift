import Foundation
import MediaAccessibility

/// Every setting, kept in UserDefaults under the keys Settings binds with `@AppStorage`. Defaults are the owner's
/// Plezy export.
public final class Preferences: @unchecked Sendable {
    public static let shared = Preferences(defaults: .standard)

    public enum Key: String, CaseIterable {
        /// Ask, on the launch after a crash, whether to mail its report. On by default (owner, 2026-12-14).
        case askCrashReports = "askCrashReports"
        case audioLanguage = "audioLanguage", subtitleLanguage = "subtitleLanguage", subtitleTitle = "subtitleTitle"
        case preferAudioDescription = "preferAudioDescription"
        case subtitlesOn = "subtitlesOn", showSDH = "showSDH", onlyForeignAudio = "onlyForeignAudio"
        case skipIntros = "skipIntros", skipCredits = "skipCredits", skipRecaps = "skipRecaps"
        case autoplayNext = "autoplayNext", countdown = "countdown"
        case resumeRewind = "resumeRewind", seekStep = "seekStep", bigSeekStep = "bigSeekStep"
        case hideSpoilers = "hideSpoilers", posterSize = "posterSize", showTitles = "showTitles"
        case showSpotlight = "showSpotlight"
        case maxBitrate = "maxBitrate", floatOnTop = "floatOnTop", videoFill = "videoFill"
        case cellularMaxBitrate = "cellularMaxBitrate"
        case copyRule = "copyRule"
        case playFrom = "playFrom"
        /// Not "subtitleOffsets": those were saved before the server's 10 s subtitle lag was corrected, made up for
        /// it, and stacked on the correction (owner, 2026-12-06: still out of sync).
        case subtitleOffsets = "subtitleDelays", speeds = "speeds", sorts = "sorts"
        case subtitleStyle = "subtitleStyle"
        case showTracks = "showTracks"
        case folderViews = "folderViews"
        case remoteControl = "remoteControl", deviceName = "deviceName"
        case sidebarOrder = "sidebarOrder"
        case engine = "engine", engines = "engines", audioOffsets = "audioOffsets"
        case reduceLoudSounds = "reduceLoudSounds"
        case removeWatchedDownloads = "removeWatchedDownloads"
        case declinedStartOffers = "declinedStartOffers"
        case playerMemory = "touchPlayerMemory"
        case nightAudio = "nightAudio", volumeBoost = "volumeBoost"
        case subtitlePosition = "phoneSubtitlePosition"
        case downloadQuality = "phoneDownloadQuality", keepDownloads = "phoneKeepDownloads"
        case downloadWiFi = "phoneDownloadsWiFi", legacyRemoveWatchedDownloads = "phoneRemoveWatched"
        case downloadLimit = "downloadLimit"
        case downloadsFilter = "phoneDownloadsFilter", downloadsSort = "phoneDownloadsSort"
        case padAllowsRemoteControl = "padAllowsRemoteControl", padAskedRemoteControl = "padAskedRemoteControl"
        case gridChoices = "touchGridChoices"
        /// `BrowsePreferences` before 0.1.0 (16), all in one value: `TouchBrowsePreferences.splitSaved` takes it apart.
        case browsePrefix = "touchBrowsePreferences/"
        /// One key for each part, each followed by the person's name. Synced as one value, a change to any part on one
        /// device put the others back on the next.
        case browseHome = "touchBrowseHome/", browseHidden = "touchBrowseHidden/"
        case browseHideWatched = "touchBrowseHideWatched/", browseArtwork = "touchBrowseArtwork/"
        // The fallback for opening Now Playing without a device in the link.
        case awayLastTarget = "awayLastTarget"
        // Servers' hosts, and whether each was last reached through a VPN (`VPNRule`).
        case hostsBehindVPN = "hostsBehindVPN"
        // What each server's speed test last read, by network (`ServerSpeed`).
        case testedRates = "testedRates"

        // Sign-ins, device identity, and remembered destinations survive a reset.
        /// Whose face is blue: the first person signed in on this Mac.
        case ownerName = "ownerName"
        case activeUsers = "activeUsers", currentPerson = "touchCurrentPerson"
        case deviceID = "KinofinDeviceID", seerrAddress = "seerrAddress", seerrID = "seerrID"
        case rememberedTargets = "rememberedTargets", lastRemoteDestination = "lastRemoteDestination"
        case streamRates = "streamRates", traktPluginCheckPrefix = "traktPluginCheck/"
        case watchlistRequestsPrefix = "watchlist-requests."
        case recentSearches = "touchRecentSearches"
        // Keep rules, and the episodes they skip, belong to downloads.
        case phoneKeepShows = "phoneKeepShows", phoneKeepDeclined = "phoneKeepDeclined"
        case watchedElsewhere = "watchedElsewhere"
        // Only the per-person keys are used and reset.
        case sidebarHidden = "sidebarHidden"
        // How the last title played, for the crash report put together on the next launch (`DiagnosticsReport`).
        case lastPlayback = "lastPlayback"
        // When each server last answered (`ServerHealth`).
        case serversLastReached = "serversLastReached"
        // Whether this device has answered the age range question some places' law has every app ask.
        case askedAgeRange = "askedAgeRange"

        var survivesReset: Bool {
            switch self {
            case .ownerName, .activeUsers, .currentPerson, .deviceID, .seerrAddress, .seerrID, .rememberedTargets,
                .lastRemoteDestination, .streamRates, .traktPluginCheckPrefix, .watchlistRequestsPrefix,
                .recentSearches, .phoneKeepShows, .phoneKeepDeclined, .watchedElsewhere, .sidebarHidden,
                .lastPlayback, .serversLastReached, .askedAgeRange:
                true
            default:
                false
            }
        }

        static let resetPrefixes = [
            browsePrefix.rawValue, browseHome.rawValue, browseHidden.rawValue, browseHideWatched.rawValue,
            browseArtwork.rawValue, sidebarOrder.rawValue + "/", sidebarHidden.rawValue + "/",
        ]
    }

    public enum Default {
        public static let audioLanguage = ""
        public static let subtitleLanguage = ""
        public static let subtitlesOn = false
        public static let onlyForeignAudio = false
        public static let nightAudio = false
        public static let volumeBoost = VolumeBoost.off
        public static let subtitlePosition = 0.05
        public static let engine = EngineSetting.automatic
        public static let maxBitrate = Quality.original.stored
        public static let skipIntros = true
        public static let skipCredits = true
        public static let skipRecaps = true
        public static let autoplayNext = true
        public static let countdown = 8
        public static let resumeRewind = 5
        public static let seekStep = 5
        public static let touchSeekStep = 10
        public static let bigSeekStep = 20
        public static let hideSpoilers = true
        public static let posterSize = 148.0
        public static let showTitles = true
        public static let remoteControl = true
        public static let removeWatchedDownloads = false
        public static let deviceName = ""
        public static let ownerName = ""
        public static let askCrashReports = true
        public static let showSpotlight = true
        public static let floatOnTop = false
        public static let videoFill = false
        public static let reduceLoudSounds = false
        public static let padAllowsRemoteControl = false
        public static let padAskedRemoteControl = false
        public static let keepDownloads = 3
        public static let downloadWiFi = true
        public static let downloadLimit = 0
        public static let copyRule = "best"
        public static let playFrom = "automatic"
        /// Same as Wi-Fi, since zero explicitly means Original.
        public static let cellularMaxBitrate = -1
    }

    public let defaults: UserDefaults

    public init(defaults: UserDefaults) { self.defaults = defaults }

    private func bool(_ key: Key, _ fallback: Bool) -> Bool { defaults.object(forKey: key.rawValue) as? Bool ?? fallback }
    private func int(_ key: Key, _ fallback: Int) -> Int { defaults.object(forKey: key.rawValue) as? Int ?? fallback }

    public var keepDownloads: Int {
        get { int(.keepDownloads, Default.keepDownloads) }
        set { defaults.set(newValue, forKey: Key.keepDownloads.rawValue) }
    }
    public var storedDownloadQuality: String? {
        get { defaults.string(forKey: Key.downloadQuality.rawValue) }
        set { defaults.set(newValue, forKey: Key.downloadQuality.rawValue) }
    }

    public var downloadWiFi: Bool {
        get { bool(.downloadWiFi, Default.downloadWiFi) }
        set { defaults.set(newValue, forKey: Key.downloadWiFi.rawValue) }
    }
    /// The most this device's downloads may take, in GB; 0 for no limit. Never synced: a phone and a Mac differ.
    public var downloadLimit: Int {
        get { int(.downloadLimit, Default.downloadLimit) }
        set { defaults.set(newValue, forKey: Key.downloadLimit.rawValue) }
    }
    public var keepShowCounts: [String: Int] {
        get { defaults.dictionary(forKey: Key.phoneKeepShows.rawValue) as? [String: Int] ?? [:] }
        set { defaults.set(newValue, forKey: Key.phoneKeepShows.rawValue) }
    }
    public var declinedKeepEpisodes: Set<String> {
        get { Set(defaults.stringArray(forKey: Key.phoneKeepDeclined.rawValue) ?? []) }
        set { defaults.set(Array(newValue), forKey: Key.phoneKeepDeclined.rawValue) }
    }
    /// The Mac's downloaded episodes watched through another server's copy, by download ID, each with its show's ID.
    /// The server they are from was never told, so it has them as unwatched.
    public var watchedElsewhere: [String: String] {
        get { defaults.dictionary(forKey: Key.watchedElsewhere.rawValue) as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: Key.watchedElsewhere.rawValue) }
    }
    package var hostsBehindVPN: [String: Bool] {
        get { defaults.dictionary(forKey: Key.hostsBehindVPN.rawValue) as? [String: Bool] ?? [:] }
        set { defaults.set(newValue, forKey: Key.hostsBehindVPN.rawValue) }
    }

    var testedRates: [String: Int] { defaults.dictionary(forKey: Key.testedRates.rawValue) as? [String: Int] ?? [:] }

    /// nil forgets it.
    func noteTestedRate(_ rate: Int?, for name: String) {
        // ponytail: a phone that has seen fifty networks starts anew; drop the oldest if that is ever felt.
        var all = testedRates.count < 50 ? testedRates : [:]
        all[name] = rate
        defaults.set(all, forKey: Key.testedRates.rawValue)
    }
    public var padAllowsRemoteControl: Bool { storedBool(.padAllowsRemoteControl, Default.padAllowsRemoteControl) }
    public var padAskedRemoteControl: Bool { storedBool(.padAskedRemoteControl, Default.padAskedRemoteControl) }

    private func storedBool(_ key: Key, _ fallback: Bool) -> Bool {
        defaults.object(forKey: key.rawValue) == nil ? fallback : defaults.bool(forKey: key.rawValue)
    }

    public var nightAudio: Bool { bool(.nightAudio, Default.nightAudio) }
    public var volumeBoost: VolumeBoost {
        VolumeBoost(rawValue: int(.volumeBoost, Default.volumeBoost.rawValue)) ?? Default.volumeBoost
    }
    public var subtitlePosition: Double {
        defaults.object(forKey: Key.subtitlePosition.rawValue) as? Double ?? Default.subtitlePosition
    }

    public var playerMemoryData: Data? {
        get { defaults.data(forKey: Key.playerMemory.rawValue) }
        set { defaults.set(newValue, forKey: Key.playerMemory.rawValue) }
    }

    /// The old per-title maps had no timestamps.
    public var legacyPlayerMemoryKeys: [String] {
        Set([Key.speeds.rawValue, Key.subtitleOffsets.rawValue, Key.audioOffsets.rawValue].flatMap {
            (defaults.dictionary(forKey: $0) ?? [:]).keys
        }).sorted()
    }

    public func resetTouchSettings() {
        for key in Key.allCases where !key.survivesReset {
            defaults.removeObject(forKey: key.rawValue)
        }
        for key in defaults.dictionaryRepresentation().keys where Key.resetPrefixes.contains(where: key.hasPrefix) {
            defaults.removeObject(forKey: key)
        }
    }

    /// Nobody is signed in any more: who was, what they played last, and the servers and devices they had. Settings stay.
    package func forgetPeople() {
        let theirs: [Key] = [
            .ownerName, .activeUsers, .currentPerson, .lastPlayback, .watchedElsewhere,
            .serversLastReached, .streamRates, .rememberedTargets, .lastRemoteDestination, .hostsBehindVPN,
            .testedRates,
        ]
        for key in theirs { defaults.removeObject(forKey: key.rawValue) }
    }

    public var ownerName: String? {
        get { (defaults.string(forKey: Key.ownerName.rawValue) ?? Default.ownerName).nilIfEmpty }
        set { defaults.set(newValue, forKey: Key.ownerName.rawValue) }
    }
    public var audioLanguage: String? {
        get { (defaults.string(forKey: Key.audioLanguage.rawValue) ?? Default.audioLanguage).nilIfEmpty }
        set { defaults.set(newValue, forKey: Key.audioLanguage.rawValue) }
    }
    public var subtitleLanguage: String? {
        get { (defaults.string(forKey: Key.subtitleLanguage.rawValue) ?? Default.subtitleLanguage).nilIfEmpty }
        set { defaults.set(newValue, forKey: Key.subtitleLanguage.rawValue) }
    }
    /// `TrackPrefs.subtitleTitle`. Kept behind the language it was picked in ("eng/Signs"), so another one set in
    /// Settings, or by an older Kinofin on another device, leaves it behind.
    var subtitleTitle: String? {
        get {
            let language = (subtitleLanguage ?? "") + "/"
            let saved = defaults.string(forKey: Key.subtitleTitle.rawValue)
            return saved.flatMap { $0.hasPrefix(language) ? String($0.dropFirst(language.count)) : nil }
        }
        set { defaults.set(newValue.map { (subtitleLanguage ?? "") + "/" + $0 }, forKey: Key.subtitleTitle.rawValue) }
    }
    public static var systemAudioDescription: Bool {
        let characteristics = MAAudibleMediaCopyPreferredCharacteristics().takeRetainedValue() as? [String]
        return characteristics?.contains(MAMediaCharacteristicDescribesVideoForAccessibility as String) == true
    }

    public var preferAudioDescription: Bool {
        defaults.object(forKey: Key.preferAudioDescription.rawValue) as? Bool ?? Self.systemAudioDescription
    }

    public static var systemSDH: Bool {
        let characteristics = MACaptionAppearanceCopyPreferredCaptioningMediaCharacteristics(.user).takeRetainedValue() as? [String]
        return characteristics?.contains {
            $0 == MAMediaCharacteristicDescribesMusicAndSoundForAccessibility as String ||
                $0 == MAMediaCharacteristicTranscribesSpokenDialogForAccessibility as String
        } == true
    }

    public var subtitlesOn: Bool {
        get { bool(.subtitlesOn, Default.subtitlesOn) }
        set { defaults.set(newValue, forKey: Key.subtitlesOn.rawValue) }
    }
    public var showSDH: Bool {
        get { defaults.object(forKey: Key.showSDH.rawValue) as? Bool ?? Self.systemSDH }
        set { defaults.set(newValue, forKey: Key.showSDH.rawValue) }
    }
    public var onlyForeignAudio: Bool {
        get { bool(.onlyForeignAudio, Default.onlyForeignAudio) }
        set { defaults.set(newValue, forKey: Key.onlyForeignAudio.rawValue) }
    }
    /// nil follows the system's caption style.
    public var subtitleStyle: SubtitleStyle? {
        get { SubtitleStyle(data: defaults.data(forKey: Key.subtitleStyle.rawValue)) }
        set { defaults.set(newValue?.data, forKey: Key.subtitleStyle.rawValue) }
    }
    /// Seconds a show's (or a film's) subtitles are shown late, early when negative; `key` is `SubtitleSync.key`.
    public func subtitleOffset(for key: String) -> Double {
        defaults.dictionary(forKey: Key.subtitleOffsets.rawValue)?[key] as? Double ?? 0
    }

    public func setSubtitleOffset(_ offset: Double, for key: String) {
        var all = defaults.dictionary(forKey: Key.subtitleOffsets.rawValue) ?? [:]
        all[key] = offset == 0 ? nil : offset
        defaults.set(all, forKey: Key.subtitleOffsets.rawValue)
    }

    /// How a library ("movies", "shows") was sorted where the Mac used to keep it, taken out as it is read: a grid's
    /// choices (`GridChoiceMemory`) are where it goes.
    public func takeSort(for library: String) -> (field: SortField, ascending: Bool)? {
        guard var all = defaults.dictionary(forKey: Key.sorts.rawValue), let saved = all.removeValue(forKey: library) else { return nil }
        if all.isEmpty { defaults.removeObject(forKey: Key.sorts.rawValue) } else { defaults.set(all, forKey: Key.sorts.rawValue) }
        guard let saved = saved as? String, let field = SortField(rawValue: String(saved.dropLast())) else { return nil }
        return (field, saved.hasSuffix("+"))
    }

    /// The libraries shown by their folders.
    public var folderViews: Set<CollectionKind> {
        get { Set((defaults.stringArray(forKey: Key.folderViews.rawValue) ?? []).map(CollectionKind.init(rawValue:))) }
        set { defaults.set(newValue.map(\.rawValue).sorted(), forKey: Key.folderViews.rawValue) }
    }

    /// The sidebar's rows in the order the person dragged them into, by their keys ("movies", "favorites").
    public var sidebarOrder: [String] {
        get { defaults.stringArray(forKey: Key.sidebarOrder.rawValue) ?? [] }
        set { defaults.set(newValue, forKey: Key.sidebarOrder.rawValue) }
    }

    // Earlier builds kept one order per device. Use it until a person saves their own.
    public func sidebarOrder(for person: String) -> [String] {
        defaults.stringArray(forKey: Key.sidebarOrder.rawValue + "/" + person) ?? sidebarOrder
    }

    public func setSidebarOrder(_ order: [String], for person: String) {
        defaults.set(order, forKey: Key.sidebarOrder.rawValue + "/" + person)
    }

    public func hiddenSidebarRows(for person: String) -> Set<String> {
        Set(defaults.stringArray(forKey: Key.sidebarHidden.rawValue + "/" + person) ?? [])
    }

    public func setHiddenSidebarRows(_ hidden: Set<String>, for person: String) {
        defaults.set(hidden.sorted(), forKey: Key.sidebarHidden.rawValue + "/" + person)
    }

    /// Builds up to 23: who was in use on each server with more than one person signed in, server ID → user ID.
    public var activeUsers: [String: String] { defaults.dictionary(forKey: Key.activeUsers.rawValue) as? [String: String] ?? [:] }

    /// The person last chosen in Switch User, or signed in since.
    public var currentPerson: String? {
        get { defaults.string(forKey: Key.currentPerson.rawValue) }
        set { defaults.set(newValue, forKey: Key.currentPerson.rawValue) }
    }

    /// How fast a show (or a film) plays, 1 unless it was changed; `key` is `SubtitleSync.key`.
    public func speed(for key: String) -> Double { defaults.dictionary(forKey: Key.speeds.rawValue)?[key] as? Double ?? 1 }

    public func setSpeed(_ speed: Double, for key: String) {
        var all = defaults.dictionary(forKey: Key.speeds.rawValue) ?? [:]
        all[key] = speed == 1 ? nil : speed
        defaults.set(all, forKey: Key.speeds.rawValue)
    }

    /// Bits per second a server was seen to stream at, by server ID; nil until a title has played from it a while.
    public func streamRate(for server: String) -> Int? { defaults.dictionary(forKey: Key.streamRates.rawValue)?[server] as? Int }

    public func rememberStreamRate(_ sample: Int, for server: String) {
        var all = defaults.dictionary(forKey: Key.streamRates.rawValue) ?? [:]
        all[server] = LinkSpeed.remember(streamRate(for: server), sample)
        defaults.set(all, forKey: Key.streamRates.rawValue)
    }

    /// The start's lighter stream was closed for this show (or film); `key` is `SubtitleSync.key`.
    public func declinedStartOffer(_ key: String) -> Bool {
        defaults.stringArray(forKey: Key.declinedStartOffers.rawValue)?.contains(key) ?? false
    }

    /// The newest 200 are kept: a show not played since would be offered once more.
    public func declineStartOffer(_ key: String) {
        let all = (defaults.stringArray(forKey: Key.declinedStartOffers.rawValue) ?? []).filter { $0 != key } + [key]
        defaults.set(Array(all.suffix(200)), forKey: Key.declinedStartOffers.rawValue)
    }

    /// Playback › Reduce Loud Sounds: one setting for every title, under mpv.
    public var reduceLoudSounds: Bool {
        get { bool(.reduceLoudSounds, Default.reduceLoudSounds) }
        set { defaults.set(newValue, forKey: Key.reduceLoudSounds.rawValue) }
    }

    /// Settings › Playback › Player.
    public var engineSetting: EngineSetting {
        get { defaults.string(forKey: Key.engine.rawValue).flatMap(EngineSetting.init(rawValue:)) ?? Default.engine }
        set { defaults.set(newValue.rawValue, forKey: Key.engine.rawValue) }
    }

    /// The engine a show (or a film) was switched to with Play with mpv or AVPlayer; `key` is `SubtitleSync.key`.
    public func engine(for key: String) -> Engine? {
        (defaults.dictionary(forKey: Key.engines.rawValue)?[key] as? String).flatMap(Engine.init(rawValue:))
    }

    public func setEngine(_ engine: Engine?, for key: String) {
        var all = defaults.dictionary(forKey: Key.engines.rawValue) ?? [:]
        all[key] = engine?.rawValue
        defaults.set(all, forKey: Key.engines.rawValue)
    }

    /// Seconds a show's (or a film's) audio is played late, early when negative, under mpv; `key` is `SubtitleSync.key`.
    public func audioOffset(for key: String) -> Double {
        defaults.dictionary(forKey: Key.audioOffsets.rawValue)?[key] as? Double ?? 0
    }

    public func setAudioOffset(_ offset: Double, for key: String) {
        var all = defaults.dictionary(forKey: Key.audioOffsets.rawValue) ?? [:]
        all[key] = offset == 0 ? nil : offset
        defaults.set(all, forKey: Key.audioOffsets.rawValue)
    }

    /// The tracks a show starts with: what was picked in its episodes over the defaults, each part (the audio, the
    /// subtitles) only once picked there. Without a show, or with nothing picked, the defaults. `show` is
    /// `SubtitleSync.key`. A film's is good too: it keeps only which it was of several subtitles that read the same.
    public func tracks(forShow show: String?) -> TrackPrefs {
        var tracks = tracks
        guard let show, let saved = defaults.dictionary(forKey: Key.showTracks.rawValue)?[show] as? [String: Any] else { return tracks }
        if let audio = saved["audio"] as? String { tracks.audioLanguage = audio.isEmpty ? nil : audio }
        // Subtitles picked on or off in the show are what it starts with, whatever language it is in.
        if let on = saved["on"] as? Bool { (tracks.subtitlesOn, tracks.ownLanguage) = (on, nil) }
        if let subtitle = saved["subtitle"] as? String {
            (tracks.subtitleLanguage, tracks.subtitleTitle) = (subtitle.nilIfEmpty, saved["title"] as? String)
        }
        if let sdh = saved["sdh"] as? Bool { tracks.showSDH = sdh }
        tracks.subtitlePlace = saved["place"] as? Int ?? 0
        return tracks
    }

    /// Adds to what a show remembers: "audio" and "subtitle" are languages ("" for none), "title" the subtitles' name,
    /// "place" which of that name, "on" and "sdh" flags.
    func rememberTracks(_ choice: [String: Any], forShow show: String) {
        var all = defaults.dictionary(forKey: Key.showTracks.rawValue) ?? [:]
        all[show] = (all[show] as? [String: Any] ?? [:]).merging(choice) { _, new in new }
        defaults.set(all, forKey: Key.showTracks.rawValue)
    }

    public func remembersTracks(forShows shows: [String]) -> Bool {
        let all = defaults.dictionary(forKey: Key.showTracks.rawValue) ?? [:]
        return shows.contains { all[$0] != nil }
    }

    public func forgetTracks(forShows shows: [String]) {
        var all = defaults.dictionary(forKey: Key.showTracks.rawValue) ?? [:]
        for show in shows { all[show] = nil }
        defaults.set(all, forKey: Key.showTracks.rawValue)
    }

    public var skipIntros: Bool { bool(.skipIntros, Default.skipIntros) }
    public var skipCredits: Bool { bool(.skipCredits, Default.skipCredits) }
    /// A recap's Skip button counts down, then skips it.
    public var skipRecaps: Bool { bool(.skipRecaps, Default.skipRecaps) }
    public var autoplayNext: Bool { bool(.autoplayNext, Default.autoplayNext) }
    /// Seconds Up Next counts down.
    public var countdown: Int { int(.countdown, Default.countdown) }
    /// Seconds a resume starts before the saved point.
    public var resumeRewind: Int { int(.resumeRewind, Default.resumeRewind) }
    public var seekStep: Int { int(.seekStep, Default.seekStep) }
    public var bigSeekStep: Int { int(.bigSeekStep, Default.bigSeekStep) }
    public var hideSpoilers: Bool { bool(.hideSpoilers, Default.hideSpoilers) }
    /// Other devices can play and control titles here through the servers.
    public var remoteControl: Bool { bool(.remoteControl, Default.remoteControl) }
    /// Settings › Downloads: a watched download may go by itself. Off until the person turns it on (owner, 2026-12-06).
    public var removeWatchedDownloads: Bool {
        get {
            bool(.removeWatchedDownloads, storedBool(.legacyRemoveWatchedDownloads, Default.removeWatchedDownloads))
        }
        set { defaults.set(newValue, forKey: Key.removeWatchedDownloads.rawValue) }
    }
    /// This Mac's name to the servers and to the devices that control it; nil is the system's.
    public var deviceName: String? {
        (defaults.string(forKey: Key.deviceName.rawValue) ?? Default.deviceName).trimmingCharacters(in: .whitespaces).nilIfEmpty
    }
    /// The player crops the picture to fill the window instead of letterboxing it.
    public var videoFill: Bool {
        get { bool(.videoFill, Default.videoFill) }
        set { defaults.set(newValue, forKey: Key.videoFill.rawValue) }
    }
    /// Seerr's address, once set up in Settings › Integrations; its API key is in the Keychain.
    public var seerrAddress: URL? {
        get { defaults.string(forKey: Key.seerrAddress.rawValue).flatMap(URL.init(string:)) }
        set { defaults.set(newValue?.absoluteString, forKey: Key.seerrAddress.rawValue) }
    }
    /// Which Seerr that is, at a plain http address (`SeerrClient.id`).
    public var seerrID: String? {
        get { defaults.string(forKey: Key.seerrID.rawValue) }
        set { defaults.set(newValue, forKey: Key.seerrID.rawValue) }
    }

    public struct TraktPluginCheck: Codable, Sendable {
        public let checkedAt: Date
        public let linked: Bool?
        public let lastKnown: Bool?
    }

    public func traktPluginCheck(serverID: String, userID: String) -> TraktPluginCheck? {
        let key = traktPluginKey(serverID: serverID, userID: userID)
        return defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(TraktPluginCheck.self, from: $0) }
    }

    public func recordTraktPluginCheck(serverID: String, userID: String, linked: Bool?, checkedAt: Date) {
        let lastKnown = linked ?? traktPluginCheck(serverID: serverID, userID: userID)?.lastKnown
        let check = TraktPluginCheck(checkedAt: checkedAt, linked: linked, lastKnown: lastKnown)
        let key = traktPluginKey(serverID: serverID, userID: userID)
        defaults.set(try? JSONEncoder().encode(check), forKey: key)
    }

    private func traktPluginKey(serverID: String, userID: String) -> String {
        "\(Key.traktPluginCheckPrefix.rawValue)\(serverID)/\(JellyfinClient.normalizedTraktUserID(userID))"
    }

    /// Poster width in points: 124, 148 or 172.
    public var posterSize: Double { defaults.object(forKey: Key.posterSize.rawValue) as? Double ?? Default.posterSize }
    /// Never set, or the Auto saved before it went, it is Original.
    public var quality: Quality { Quality(stored: int(.maxBitrate, Default.maxBitrate)) }
    public var cellularQuality: Quality? {
        let stored = int(.cellularMaxBitrate, Default.cellularMaxBitrate)
        return stored < 0 ? nil : Quality(stored: stored)
    }
    /// "best", or the ID of the server whose copy plays first.
    public var copyRule: String { defaults.string(forKey: Key.copyRule.rawValue) ?? Default.copyRule }
    public var savedPlayFrom: String {
        Self.savedPlayFrom(defaults.string(forKey: Key.playFrom.rawValue), previousCopyRule: defaults.string(forKey: Key.copyRule.rawValue))
    }

    public static func savedPlayFrom(_ value: String?, previousCopyRule: String?) -> String {
        value ?? previousCopyRule ?? Default.playFrom
    }

    public var tracks: TrackPrefs {
        TrackPrefs(
            audioLanguage: audioLanguage, subtitleLanguage: subtitleLanguage, subtitlesOn: subtitlesOn, showSDH: showSDH,
            ownLanguage: onlyForeignAudio ? audioLanguage : nil, subtitleTitle: subtitleTitle)
    }
}

public enum VolumeBoost: Int, CaseIterable, Sendable {
    case off = 100, oneFifty = 150, twoHundred = 200

    public var title: String { self == .off ? "Off" : "\(rawValue)%" }
}

extension String {
    /// Settings fields and track labels: an empty string means "none", not a value of its own.
    public var nilIfEmpty: String? { isEmpty ? nil : self }
}
