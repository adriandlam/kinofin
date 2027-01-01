import Foundation
@testable import KinofinKit
import KinofinTestSupport
import Testing

/// Quality caps the bitrate the server converts to; Original leaves the profile's own.
@Test func bitrateInProfile() {
    #expect(DeviceProfile.standard(av1: false, maxBitrate: 20_000_000).maxStreamingBitrate == 20_000_000)
    #expect(DeviceProfile.standard(av1: false, maxBitrate: nil).maxStreamingBitrate == 120_000_000)
    #expect(DeviceProfile.standard(av1: false, maxBitrate: 20_000_000).maxStaticBitrate == 120_000_000)
}

private func copy(_ server: String, height: Int) -> PlayableCopy {
    PlayableCopy(
        serverID: server, serverName: server, itemID: "i-\(server)",
        source: MediaSource(id: "ms-\(server)", container: "mkv", supportsDirectPlay: true, mediaStreams: [MediaStream(type: "Video", index: 0, width: height * 16 / 9, height: height)]))
}

/// Play: a server named in Settings plays first when it has the title and answers; otherwise the best copy.
@Test func copyRulePrefersServer() {
    let display = DisplayCapabilities(supportsHDR: false, maxHeight: 2160)
    let copies = [copy("s1", height: 1080), copy("s2", height: 2160)]
    #expect(CopyChoice.defaultCopy(copies, display: display, unreachable: [])?.serverID == "s2")
    #expect(CopyChoice.defaultCopy(copies, display: display, unreachable: [], prefer: "s1")?.serverID == "s1")
    #expect(CopyChoice.defaultCopy(copies, display: display, unreachable: ["s1"], prefer: "s1")?.serverID == "s2")
    #expect(CopyChoice.defaultCopy(copies, display: display, unreachable: [], prefer: "s9")?.serverID == "s2")
}

/// A name given in Kinofin stays Kinofin's: it's never sent to the server, and signing in again keeps it.
@Test func renameIsLocal() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "kinofin-rename-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain(), service: "t"))
    let account = Account(
        serverID: "s2", serverName: "edinburgh", baseURL: URL(string: "https://b.example.com")!, userID: "u9", userName: "alex",
        primaryImageTag: nil)
    await store.add(account, token: "T")
    await store.rename(server: "s2", to: "Edinburgh")
    #expect(await store.accounts().map(\.serverName) == ["Edinburgh"])
    await store.add(account, token: "T2")
    #expect(await store.accounts().map(\.serverName) == ["Edinburgh"])
    let reloaded = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain(), service: "t"))
    #expect(await reloaded.accounts().map(\.serverName) == ["Edinburgh"])
}

@Test func settingsResetRemovesEveryKeyExceptSavedState() throws {
    let suite = "kinofin-reset-\(UUID().uuidString)"
    let defaults = try #require(testDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let retained: [Preferences.Key] = [
        .ownerName, .activeUsers, .currentPerson, .deviceID, .seerrAddress, .seerrID, .rememberedTargets,
        .lastRemoteDestination, .streamRates, .traktPluginCheckPrefix, .watchlistRequestsPrefix,
        .recentSearches, .phoneKeepShows, .phoneKeepDeclined, .watchedElsewhere, .sidebarHidden,
        .lastPlayback, .serversLastReached, .askedAgeRange,
    ]
    let perPerson = [
        Preferences.Key.browsePrefix.rawValue + "alex",
        Preferences.Key.browseHome.rawValue + "alex",
        Preferences.Key.browseHidden.rawValue + "alex",
        Preferences.Key.browseHideWatched.rawValue + "alex",
        Preferences.Key.browseArtwork.rawValue + "alex",
        Preferences.Key.sidebarOrder.rawValue + "/alex",
        Preferences.Key.sidebarHidden.rawValue + "/alex",
    ]
    for key in Preferences.Key.allCases.map(\.rawValue) + perPerson {
        defaults.set("saved", forKey: key)
    }

    Preferences(defaults: defaults).resetTouchSettings()

    let remaining = defaults.persistentDomain(forName: suite) ?? [:]
    #expect(Set(remaining.keys) == Set(retained.map(\.rawValue)))
}
