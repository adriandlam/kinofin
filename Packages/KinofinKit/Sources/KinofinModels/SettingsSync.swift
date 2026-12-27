import CryptoKit
import Foundation
import KinofinKit

/// The part of iCloud's key-value store `SettingsSync` uses, so tests can stand in for it.
@MainActor public protocol SettingsStore: AnyObject {
    /// Everything the store holds. Asked key by key, each answer crosses to iCloud's own process: 27 at every launch.
    var dictionaryRepresentation: [String: Any] { get }
    func set(_ value: Any?, forKey key: String)
    /// false when the store can't be used: a build without the iCloud entitlement (the IPA on GitHub, ad-hoc Mac builds).
    func synchronize() -> Bool
}

extension NSUbiquitousKeyValueStore: SettingsStore {}

/// One person's iPhone, iPad and Mac share their settings through iCloud (owner, 2026-12-19). UserDefaults stays what the
/// app reads; this copies the settings listed here, and no others, both ways.
///
/// iCloud holds each setting in an array: `[value]`, or `[]` once it was put back to its default. So a missing key means
/// iCloud never heard of the setting, and an empty or signed-out store can't erase a device's settings.
///
/// Where the two differ when they meet (a launch, a new device, another iCloud account), iCloud wins, and the device
/// fills in what iCloud has no word on. A setting carries no date, so the newer one can't be told.
@MainActor public final class SettingsSync {
    private typealias Key = Preferences.Key
    private typealias Check = (Any) -> Bool

    /// What may leave this device, each with what a value must be to be taken from iCloud: another version of the app may
    /// have written it. Apple stores these unencrypted: never a token or an address. Home's
    /// rows do carry the names of the libraries and lists in them.
    private static let settings: [Key: Check] = [
        Key.audioLanguage: { $0 is String }, Key.subtitleLanguage: { $0 is String },
        Key.subtitleTitle: { $0 is String },
        Key.subtitlesOn: { $0 is Bool }, Key.showSDH: { $0 is Bool }, Key.onlyForeignAudio: { $0 is Bool },
        Key.preferAudioDescription: { $0 is Bool },
        Key.subtitleStyle: { SubtitleStyle(data: $0 as? Data) != nil },
        Key.subtitlePosition: { ($0 as? Double).map((0...1).contains) == true },
        Key.skipIntros: { $0 is Bool }, Key.skipCredits: { $0 is Bool }, Key.skipRecaps: { $0 is Bool },
        Key.autoplayNext: { $0 is Bool },
        Key.countdown: { ($0 as? Int).map(SettingsChoices.countdowns.contains) == true },
        Key.resumeRewind: { ($0 as? Int).map(SettingsChoices.resumeRewinds.contains) == true },
        Key.seekStep: { ($0 as? Int).map(SettingsChoices.seekSteps.contains) == true },
        Key.bigSeekStep: { ($0 as? Int).map(SettingsChoices.bigSeekSteps.contains) == true },
        Key.hideSpoilers: { $0 is Bool }, Key.showSpotlight: { $0 is Bool }, Key.showTitles: { $0 is Bool },
        Key.nightAudio: { $0 is Bool }, Key.volumeBoost: { ($0 as? Int).flatMap(VolumeBoost.init) != nil },
    ]
    /// The same, for settings kept under a prefix and the person's name.
    private static let personal: [String: Check] = [
        Key.browseHome.rawValue: {
            ($0 as? Data).flatMap { try? JSONDecoder().decode(HomeRows.self, from: $0) } != nil
        },
        Key.browseHidden.rawValue: {
            ($0 as? Data).flatMap { try? JSONDecoder().decode(Set<LibraryID>.self, from: $0) } != nil
        },
        Key.browseHideWatched.rawValue: { $0 is Bool },
        Key.browseArtwork.rawValue: { ($0 as? String).flatMap(EpisodeArtwork.init) != nil },
        Key.sidebarOrder.rawValue + "/": { $0 is [String] }, Key.sidebarHidden.rawValue + "/": { $0 is [String] },
    ]

    private let store: any SettingsStore
    private let defaults: UserDefaults
    /// `defaults`' own name. Read by it, a default the app registers (the phone's 10 s skip) doesn't pass for a choice.
    private let domain: String
    /// The shared settings as this device last had them: what differs from it was changed here.
    private var known: [String: NSObject] = [:]
    private var people: Set<String> = []
    private var started = false
    /// Settings came from iCloud: whatever holds them in memory reads them again. `@AppStorage` does so by itself.
    public var onChange: @MainActor () -> Void = {}

    public init(store: any SettingsStore, defaults: UserDefaults, domain: String) {
        self.store = store
        self.defaults = defaults
        self.domain = domain
    }

    public static func live() -> SettingsSync {
        SettingsSync(
            store: NSUbiquitousKeyValueStore.default, defaults: .standard, domain: Bundle.main.bundleIdentifier ?? "")
    }

    /// At launch, before a setting is read, and each time the app comes forward. Does nothing while the store can't be
    /// used.
    public func refresh() {
        guard store.synchronize() else { return }
        if !started {
            started = true
            known = saved()
            observe()
        }
        merge(allKeys)
    }

    /// `person`'s settings join in: iCloud knows them by a hash, which keeps the name out of plain sight. Called before they are
    /// read.
    public func include(_ person: String) {
        guard people.insert(person).inserted, started else { return }
        merge(Self.personal.keys.map { $0 + person }, tells: false)
    }

    private func observe() {
        // Both can be posted off the main thread.
        _ = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: nil
        ) {
            [weak self] _ in Task { @MainActor [weak self] in self?.push() }
        }
        _ = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: store, queue: nil
        ) { [weak self] note in
            let reason = note.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
            Task { @MainActor [weak self] in self?.storeChanged(reason) }
        }
    }

    func storeChanged(_ reason: Int?) {
        switch reason {
        // iCloud took nothing. The settings stay as they are here; a few KB of them never come near the 1 MB allowed.
        case NSUbiquitousKeyValueStoreQuotaViolationChange: return
        // iCloud's values are still coming down and it refuses writes until then: the next change or launch fills in the
        // rest.
        case NSUbiquitousKeyValueStoreInitialSyncChange: merge(allKeys, fills: false)
        default: merge(allKeys)
        }
    }

    /// Sends what was changed here since `known`. A value that came from iCloud is in `known` already, so it isn't sent back.
    func push() {
        let now = saved()
        let changed = Set(known.keys).union(now.keys).filter { known[$0] != now[$0] }
        known = now
        guard !changed.isEmpty else { return }
        for key in changed {
            if let rule = Self.rule(key) { store.set(now[key].map { [$0] } ?? [], forKey: rule.cloudKey) }
        }
        // Written out now: the app quit a moment later must not find iCloud's older value at the next launch, and take it.
        _ = store.synchronize()
    }

    private func merge(_ keys: some Sequence<String>, fills: Bool = true, tells: Bool = true) {
        // A change made here a moment ago goes first, or iCloud's older value would undo it.
        push()
        let cloud = store.dictionaryRepresentation
        var (applied, filled) = (false, false)
        for key in keys {
            guard let rule = Self.rule(key) else { continue }
            let mine = known[key]
            guard let held = cloud[rule.cloudKey] else {
                if fills, let mine {
                    store.set([mine], forKey: rule.cloudKey)
                    filled = true
                }
                continue
            }
            guard let held = held as? [Any], held.count <= 1 else { continue }
            if let value = held.first {
                guard rule.accepts(value), mine != value as? NSObject else { continue }
                defaults.set(value, forKey: key)
            } else {
                guard mine != nil else { continue }
                defaults.removeObject(forKey: key)
            }
            applied = true
        }
        if filled { _ = store.synchronize() }
        guard applied else { return }
        known = saved()
        if tells { onChange() }
    }

    private var allKeys: Set<String> {
        Set(Self.settings.keys.map(\.rawValue)).union(known.keys).union(
            people.flatMap { person in Self.personal.keys.map { $0 + person } })
    }

    private func saved() -> [String: NSObject] {
        (defaults.persistentDomain(forName: domain) ?? [:]).filter { Self.rule($0.key) != nil }
            .compactMapValues { $0 as? NSObject }
    }

    /// nil for a setting that never leaves this device. A person's name goes in as a hash, the same on each device
    /// whatever the name's case (`SwitchUserPerson`), which also keeps the key under Apple's 64 bytes.
    private static func rule(_ key: String) -> (cloudKey: String, accepts: Check)? {
        if let accepts = Key(rawValue: key).flatMap({ settings[$0] }) { return (key, accepts) }
        guard let (prefix, accepts) = personal.first(where: { key.hasPrefix($0.key) }) else { return nil }
        let hash = SHA256.hash(data: Data(key.dropFirst(prefix.count).lowercased().utf8))
        return (prefix + hash.prefix(16).map { String(format: "%02x", $0) }.joined(), accepts)
    }
}
