import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinModels

/// Each test's devices have UserDefaults suites of their own, and share iCloud as `FakeCloud`.
@MainActor @Suite struct SettingsSyncTests {
    private typealias Key = Preferences.Key

    @Test func onlyTheListedSettingsLeaveTheDevice() throws {
        let cloud = FakeCloud()
        let phone = Device(cloud)
        defer { phone.erase() }
        let listed: [String: Any] = [
            Key.audioLanguage.rawValue: "jpn", Key.subtitleLanguage.rawValue: "eng", Key.subtitlesOn.rawValue: true,
            Key.showSDH.rawValue: true, Key.subtitleTitle.rawValue: "eng/Signs",
            Key.onlyForeignAudio.rawValue: true, Key.preferAudioDescription.rawValue: false,
            Key.subtitleStyle.rawValue: try #require(SubtitleStyle().data),
            Key.subtitlePosition.rawValue: 0.15, Key.skipIntros.rawValue: false, Key.skipCredits.rawValue: false,
            Key.skipRecaps.rawValue: false,
            Key.autoplayNext.rawValue: false, Key.countdown.rawValue: 5, Key.resumeRewind.rawValue: 0,
            Key.seekStep.rawValue: 30, Key.bigSeekStep.rawValue: 60,
            Key.hideSpoilers.rawValue: false, Key.showSpotlight.rawValue: false, Key.showTitles.rawValue: false,
            Key.nightAudio.rawValue: true,
            Key.volumeBoost.rawValue: 150,
            Key.browseHome.rawValue + "Alex": try JSONEncoder().encode(HomeRows()),
            Key.browseHidden.rawValue + "Alex": try JSONEncoder().encode(
                Set([LibraryID(server: "north", item: "kids")])),
            Key.browseHideWatched.rawValue + "Alex": true,
            Key.browseArtwork.rawValue + "Alex": EpisodeArtwork.show.rawValue,
            Key.sidebarOrder.rawValue + "/Alex": ["shows"], Key.sidebarHidden.rawValue + "/Alex": ["genres"],
        ]
        let kept = [
            Key.askCrashReports.rawValue, Key.lastPlayback.rawValue, Key.seerrAddress.rawValue, Key.posterSize.rawValue,
            Key.maxBitrate.rawValue,
            Key.cellularMaxBitrate.rawValue,
            Key.floatOnTop.rawValue, Key.videoFill.rawValue, Key.copyRule.rawValue, Key.playFrom.rawValue,
            Key.subtitleOffsets.rawValue, Key.speeds.rawValue, Key.sorts.rawValue,
            Key.ownerName.rawValue,
            Key.showTracks.rawValue, Key.folderViews.rawValue, Key.activeUsers.rawValue, Key.currentPerson.rawValue,
            Key.remoteControl.rawValue, Key.deviceName.rawValue,
            Key.sidebarOrder.rawValue, Key.engine.rawValue, Key.engines.rawValue, Key.audioOffsets.rawValue,
            Key.reduceLoudSounds.rawValue,
            Key.removeWatchedDownloads.rawValue,
            Key.streamRates.rawValue, Key.declinedStartOffers.rawValue, Key.playerMemory.rawValue,
            Key.downloadQuality.rawValue, Key.keepDownloads.rawValue,
            Key.downloadWiFi.rawValue, Key.legacyRemoveWatchedDownloads.rawValue, Key.downloadsFilter.rawValue,
            Key.downloadsSort.rawValue, Key.downloadLimit.rawValue,
            Key.padAllowsRemoteControl.rawValue,
            Key.padAskedRemoteControl.rawValue, Key.gridChoices.rawValue, "touchBrowseLibraries/Alex",
            "a setting added later",
        ]
        for (key, value) in listed { phone.defaults.set(value, forKey: key) }
        for key in kept { phone.defaults.set("Alex at https://north.invalid", forKey: key) }
        phone.sync.refresh()

        #expect(cloud.values.count == listed.count)
        for key in listed.keys where !key.contains("/") { #expect(cloud.values[key] != nil, "\(key)") }
        #expect(cloud.values.keys.allSatisfy { $0.utf8.count <= 64 && !$0.lowercased().contains("alex") })
        #expect(!"\(cloud.values)".contains("north.invalid"))

        // Another device takes every one of them: each passes its own check.
        let pad = Device(cloud)
        defer { pad.erase() }
        pad.sync.include("alex")
        pad.sync.refresh()
        for (key, value) in listed where !key.contains("/") {
            #expect(pad.defaults.object(forKey: key) as? NSObject == value as? NSObject, "\(key)")
        }
        #expect(Preferences(defaults: pad.defaults).sidebarOrder(for: "alex") == ["shows"])
    }

    @Test func aChangeCrossesOverAndIsNotSentBack() async throws {
        let cloud = FakeCloud()
        let (phone, pad) = (Device(cloud), Device(cloud))
        defer {
            phone.erase()
            pad.erase()
        }
        phone.sync.refresh()
        pad.sync.refresh()
        var told = 0
        pad.sync.onChange = { told += 1 }

        // Noticed by itself, as a switch in Settings writes it.
        phone.defaults.set(false, forKey: Key.skipIntros.rawValue)
        for _ in 0..<1_000 where cloud.values.isEmpty { await Task.yield() }
        #expect(cloud.values[Key.skipIntros.rawValue] as? [Bool] == [false])

        let writes = cloud.writes
        pad.sync.storeChanged(NSUbiquitousKeyValueStoreServerChange)
        #expect(!Preferences(defaults: pad.defaults).skipIntros && told == 1)
        for _ in 0..<100 { await Task.yield() }
        pad.sync.push()
        phone.sync.storeChanged(NSUbiquitousKeyValueStoreServerChange)
        #expect(cloud.writes == writes && told == 1)

        // A change made just before iCloud's older value is read isn't undone by it.
        pad.defaults.set(true, forKey: Key.skipIntros.rawValue)
        pad.sync.storeChanged(NSUbiquitousKeyValueStoreServerChange)
        #expect(
            Preferences(defaults: pad.defaults).skipIntros && cloud.values[Key.skipIntros.rawValue] as? [Bool] == [true]
        )
    }

    @Test func onFirstMeetingICloudWinsAndTheDeviceFillsInTheRest() {
        let cloud = FakeCloud()
        let (phone, pad) = (Device(cloud), Device(cloud))
        defer {
            phone.erase()
            pad.erase()
        }
        phone.defaults.set(15, forKey: Key.seekStep.rawValue)
        phone.sync.refresh()
        #expect(phone.defaults.integer(forKey: Key.seekStep.rawValue) == 15, "an empty iCloud erased a setting")

        pad.defaults.set(30, forKey: Key.seekStep.rawValue)
        pad.defaults.set("jpn", forKey: Key.audioLanguage.rawValue)
        pad.sync.refresh()
        #expect(pad.defaults.integer(forKey: Key.seekStep.rawValue) == 15)
        #expect(
            cloud.values[Key.seekStep.rawValue] as? [Int] == [15]
                && cloud.values[Key.audioLanguage.rawValue] as? [String] == ["jpn"])

        // Signed out of iCloud, or in to an account with nothing in it: the settings stay, and go up there.
        cloud.values = [:]
        pad.sync.storeChanged(NSUbiquitousKeyValueStoreAccountChange)
        #expect(
            pad.defaults.integer(forKey: Key.seekStep.rawValue) == 15
                && cloud.values[Key.seekStep.rawValue] as? [Int] == [15])

        // iCloud is still loading: nothing is written until it has.
        cloud.values = [:]
        pad.sync.storeChanged(NSUbiquitousKeyValueStoreInitialSyncChange)
        pad.sync.storeChanged(NSUbiquitousKeyValueStoreQuotaViolationChange)
        #expect(cloud.values.isEmpty && pad.defaults.integer(forKey: Key.seekStep.rawValue) == 15)
    }

    @Test func aRegisteredDefaultIsNotAChoice() {
        let cloud = FakeCloud()
        let phone = Device(cloud)
        defer { phone.erase() }
        phone.defaults.register(defaults: [Key.seekStep.rawValue: 10])
        phone.sync.refresh()
        #expect(cloud.values.isEmpty)
        phone.defaults.set(10, forKey: Key.seekStep.rawValue)
        phone.sync.push()
        #expect(cloud.values[Key.seekStep.rawValue] as? [Int] == [10])
    }

    @Test func aResetReachesTheOtherDevicesButOnlyForWhatIsShared() {
        let cloud = FakeCloud()
        let (phone, pad) = (Device(cloud), Device(cloud))
        defer {
            phone.erase()
            pad.erase()
        }
        for device in [phone, pad] {
            device.defaults.set(172.0, forKey: Key.posterSize.rawValue)
            device.defaults.set(false, forKey: Key.hideSpoilers.rawValue)
            Preferences(defaults: device.defaults).setSidebarOrder(["shows"], for: "Alex")
            device.sync.refresh()
        }
        Preferences(defaults: phone.defaults).resetTouchSettings()
        phone.sync.push()
        pad.sync.storeChanged(NSUbiquitousKeyValueStoreServerChange)
        #expect(pad.defaults.object(forKey: Key.hideSpoilers.rawValue) == nil)
        #expect(Preferences(defaults: pad.defaults).sidebarOrder(for: "Alex").isEmpty)
        #expect(pad.defaults.double(forKey: Key.posterSize.rawValue) == 172)

        // A device that was away for it comes back to it too.
        let mac = Device(cloud)
        defer { mac.erase() }
        mac.defaults.set(false, forKey: Key.hideSpoilers.rawValue)
        mac.sync.refresh()
        #expect(mac.defaults.object(forKey: Key.hideSpoilers.rawValue) == nil)
    }

    @Test func valuesThisVersionCannotReadAreIgnored() {
        let cloud = FakeCloud()
        let pad = Device(cloud)
        defer { pad.erase() }
        pad.sync.include("Alex")
        pad.defaults.set(15, forKey: Key.seekStep.rawValue)
        let wrong: [String: Any] = [
            Key.seekStep.rawValue: [7], Key.countdown.rawValue: ["eight"], Key.skipIntros.rawValue: ["no"],
            Key.audioLanguage.rawValue: [3],
            Key.subtitleStyle.rawValue: [Data("{}".utf8)], Key.volumeBoost.rawValue: [999],
            Key.hideSpoilers.rawValue: false,
            Key.skipRecaps.rawValue: [true, true],
            Key.subtitlePosition.rawValue: [4.0], "unheard of": [1],
        ]
        cloud.values = wrong
        // The person's own, under the keys another device would use.
        let other = Device(cloud)
        defer { other.erase() }
        other.defaults.set(Data("[]".utf8), forKey: Key.browseHome.rawValue + "Alex")
        other.defaults.set("shows", forKey: Key.sidebarOrder.rawValue + "/Alex")
        other.sync.refresh()
        #expect(cloud.values.count == wrong.count + 2)

        pad.sync.refresh()
        #expect((pad.defaults.persistentDomain(forName: pad.suite) ?? [:]).keys.sorted() == [Key.seekStep.rawValue])
        #expect(pad.defaults.integer(forKey: Key.seekStep.rawValue) == 15)
        // Nor is it written over, until it is changed here.
        #expect(cloud.values[Key.seekStep.rawValue] as? [Int] == [7])
        pad.defaults.set(30, forKey: Key.seekStep.rawValue)
        pad.sync.push()
        #expect(cloud.values[Key.seekStep.rawValue] as? [Int] == [30])
    }

    @Test func twoPeopleKeepTheirOwnAndTheModelInMemoryFollows() {
        let cloud = FakeCloud()
        let (phone, pad) = (Device(cloud), Device(cloud))
        defer {
            phone.erase()
            pad.erase()
        }
        phone.sync.refresh()
        pad.sync.refresh()
        let onPhone = TouchBrowsePreferences(defaults: phone.defaults, sync: phone.sync)
        let onPad = TouchBrowsePreferences(defaults: pad.defaults, sync: pad.sync)
        pad.sync.onChange = { onPad.reload() }
        let library = LibraryID(server: "north", item: "kids")

        onPhone.select("Robin")
        onPhone.values.episodeArtwork = .show
        onPhone.select("Alex")
        onPhone.setLibrary(library, shown: false)
        onPhone.setSidebarOrder(["genres", "movies"])
        phone.sync.push()

        // Another server writes the same name another way.
        onPad.select("alex")
        #expect(onPad.values.hiddenLibraries == [library] && onPad.visibility.hidden == [library])
        #expect(
            onPad.sidebarOrder == ["genres", "movies"]
                && onPad.values.episodeArtwork == BrowsePreferences().episodeArtwork)

        // On screen as it changes elsewhere, and not written over with what it held.
        onPhone.setLibrary(library, shown: true)
        onPhone.setHiddenSidebarRows(["favorites"])
        phone.sync.push()
        let writes = cloud.writes
        pad.sync.storeChanged(NSUbiquitousKeyValueStoreServerChange)
        #expect(onPad.person == "alex" && onPad.hiddenSidebarRows == ["favorites"])
        #expect(onPad.values.hiddenLibraries.isEmpty && onPad.visibility.hidden.isEmpty)
        pad.sync.push()
        #expect(cloud.writes == writes)

        onPad.select("Robin")
        #expect(onPad.values.episodeArtwork == .show && onPad.sidebarOrder.isEmpty)
        // Going to someone with nothing saved saves nothing for them, so their other devices keep theirs.
        onPad.select("Sam")
        #expect(!(pad.defaults.persistentDomain(forName: pad.suite) ?? [:]).keys.contains { $0.hasSuffix("Sam") })
    }

    /// As one value, the iPad's change of artwork put back the rows and the library the iPhone had just changed.
    @Test func twoDevicesChangingDifferentPartsKeepBoth() {
        let cloud = FakeCloud()
        let (phone, pad) = (Device(cloud), Device(cloud))
        defer {
            phone.erase()
            pad.erase()
        }
        phone.sync.refresh()
        pad.sync.refresh()
        let onPhone = TouchBrowsePreferences(defaults: phone.defaults, sync: phone.sync)
        let onPad = TouchBrowsePreferences(defaults: pad.defaults, sync: pad.sync)
        onPhone.select("Alex")
        onPad.select("Alex")
        let library = LibraryID(server: "north", item: "kids")
        onPhone.setLibrary(library, shown: false)
        onPhone.values.home.entries[0].enabled = false
        phone.sync.push()
        // Before the iPad hears of it.
        onPad.values.episodeArtwork = .show
        pad.sync.storeChanged(NSUbiquitousKeyValueStoreServerChange)
        onPad.reload()
        phone.sync.storeChanged(NSUbiquitousKeyValueStoreServerChange)
        onPhone.reload()
        for device in [onPhone, onPad] {
            #expect(device.values.hiddenLibraries == [library] && !device.values.home.entries[0].enabled)
            #expect(device.values.episodeArtwork == .show)
        }
    }

    @Test func whatOlderVersionsSavedAsOneValueIsTakenApart() throws {
        let cloud = FakeCloud()
        let phone = Device(cloud)
        defer { phone.erase() }
        var old = BrowsePreferences()
        old.hiddenLibraries = [LibraryID(server: "north", item: "kids")]
        old.home.entries[1].enabled = false
        phone.defaults.set(try JSONEncoder().encode(old), forKey: Key.browsePrefix.rawValue + "Alex")
        phone.defaults.set(Data("{}".utf8), forKey: Key.browsePrefix.rawValue + "Sam")
        TouchBrowsePreferences.splitSaved(in: phone.defaults)
        // What was never changed isn't saved as a choice, which would go to the other devices.
        #expect(
            (phone.defaults.persistentDomain(forName: phone.suite) ?? [:]).keys.sorted()
                == [Key.browseHidden.rawValue + "Alex", Key.browseHome.rawValue + "Alex"])
        let preferences = TouchBrowsePreferences(defaults: phone.defaults)
        preferences.select("Alex")
        #expect(preferences.values == old)
    }

    /// Before Home shows, and each time the app comes forward.
    @Test func iCloudIsReadOnceNotSettingBySetting() {
        let cloud = FakeCloud()
        cloud.values = [Key.seekStep.rawValue: [30]]
        let phone = Device(cloud)
        defer { phone.erase() }
        phone.sync.refresh()
        #expect(phone.defaults.integer(forKey: Key.seekStep.rawValue) == 30 && cloud.reads == 1)
        phone.sync.refresh()
        #expect(cloud.reads == 2)
    }

    @Test func withoutICloudNothingChanges() {
        let cloud = FakeCloud()
        cloud.usable = false
        cloud.values = [Key.seekStep.rawValue: [30]]
        let mac = Device(cloud)
        defer { mac.erase() }
        mac.defaults.set(15, forKey: Key.seekStep.rawValue)
        mac.sync.include("Alex")
        mac.sync.refresh()
        mac.sync.refresh()
        #expect(mac.defaults.integer(forKey: Key.seekStep.rawValue) == 15 && cloud.writes == 0)
    }
}

@MainActor private final class FakeCloud: SettingsStore {
    var values: [String: Any] = [:]
    var usable = true
    private(set) var writes = 0
    private(set) var reads = 0

    var dictionaryRepresentation: [String: Any] {
        reads += 1
        return values
    }
    func set(_ value: Any?, forKey key: String) {
        #expect(key.utf8.count <= 64)
        writes += 1
        values[key] = value
    }
    func synchronize() -> Bool { usable }
}

@MainActor private struct Device {
    let suite = "kinofin-tests-sync-\(UUID().uuidString)"
    let defaults: UserDefaults
    let sync: SettingsSync

    init(_ cloud: FakeCloud) {
        defaults = testDefaults(suiteName: suite)!
        sync = SettingsSync(store: cloud, defaults: defaults, domain: suite)
    }

    func erase() { defaults.removePersistentDomain(forName: suite) }
}
