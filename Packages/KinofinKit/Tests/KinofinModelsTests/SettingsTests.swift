import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

private func settingsAccount(_ id: String) -> Account {
    Account(serverID: id, serverName: id == "s1" ? "Bristol" : "Edinburgh", baseURL: URL(string: "https://\(id).example.com")!,
        userID: "alex", userName: "Alex", primaryImageTag: nil)
}

@MainActor private final class SettingsHarness {
    let folder: URL
    let suite = "settings-tests-\(UUID().uuidString)"
    let defaults: UserDefaults
    let store: AccountStore
    let accounts: SignedInAccounts
    let sockets = FakeSockets()
    let remote: RemoteModel
    let settings: SettingsModel

    init(count: Int = 2, transport: FakeTransport? = nil) async throws {
        folder = try scratchFolder()
        defaults = try #require(testDefaults(suiteName: suite))
        store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain()))
        for number in 1...count { await store.add(settingsAccount("s\(number)"), token: "token") }
        let identity = ClientIdentity.load(defaults: defaults)
        accounts = SignedInAccounts(accounts: store, identity: identity, transport: transport ?? FakeTransport { _ in
            (200, Data(#"{"Id":"s1","ServerName":"Bristol","Version":"12.4.0"}"#.utf8))
        }, prefs: Preferences(defaults: defaults), discover: nil, sleep: { _ in })
        await accounts.start()
        remote = RemoteModel(servers: accounts.servers, open: sockets.open, defaults: defaults)
        settings = SettingsModel(accounts: accounts, remote: remote, defaults: defaults)
    }

    func finish() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }
}

@MainActor private final class SettingsSignInPage: SignInPage {
    var isOpen = true
    func close() { isOpen = false }
}

@MainActor @Suite struct SettingsTests {
    @Test func thePersonRowListsOneTwoAndThreeServersAndOnlyTheAvailablePages() {
        let names = ["Bristol", "Edinburgh", "Leeds"]
        let labels = ["Bristol", "Bristol and Edinburgh", "Bristol, Edinburgh and Leeds"]
        for count in 1...3 {
            let values = SettingsPresentation(person: FirstRunPerson(id: "alex", name: "Alex"), serverNames: Array(names.prefix(count)), version: "1.0")
            #expect(values.person.name == "Alex" && values.servers == labels[count - 1])
            #expect(SettingsPresentation.pageGroups == [
                [.general, .appearance], [.servers, .integrations], [.home, .library], [.playback, .audioSubtitles, .downloads]
            ])
            let grouped = SettingsPresentation.pageGroups.flatMap { $0 }
            #expect(grouped.map(\.rawValue) == ["General", "Appearance", "Servers", "Integrations", "Home", "Libraries",
                "Playback", "Audio & Subtitles", "Downloads"])
            #expect(grouped.map(\.symbol) == ["gearshape", "paintbrush", "server.rack", "puzzlepiece.extension", "house",
                "rectangle.stack", "play.circle", "captions.bubble", "arrow.down.circle"])
            #if os(iOS)
            #expect(values.pages.map(\.rawValue) == ["General", "Appearance", "Servers", "Integrations", "Home", "Libraries",
                "Playback", "Audio & Subtitles", "Downloads"])
            #expect(values.pages.map(\.symbol) == ["gearshape", "paintbrush", "server.rack", "puzzlepiece.extension", "house",
                "rectangle.stack", "play.circle", "captions.bubble", "arrow.down.circle"])
            #else
            #expect(values.pages == [.general, .servers, .playback, .downloads, .audioSubtitles, .integrations])
            #expect(values.pages.map(\.symbol) == ["gearshape", "server.rack", "play.circle", "arrow.down.circle", "captions.bubble", "puzzlepiece.extension"])
            #endif
            #expect(SettingsPresentation.Page.audioSubtitles.rawValue == "Audio & Subtitles")
            #expect(values.version == "1.0")
        }
    }

    @Test func cellularQualityOverridesWiFiOnlyWhenAnOptionIsSetAndThePathIsCellular() {
        let wifi = Quality.limit(20_000_000)
        let cellular = Quality.limit(4_000_000)
        #expect(PlaybackSettingsPresentation.quality(wifi: wifi, cellular: nil, onCellular: true) == wifi)
        #expect(PlaybackSettingsPresentation.quality(wifi: wifi, cellular: cellular, onCellular: false) == wifi)
        #expect(PlaybackSettingsPresentation.quality(wifi: wifi, cellular: cellular, onCellular: true) == cellular)
        #expect(PlaybackSettingsPresentation.quality(wifi: wifi, cellular: .original, onCellular: true) == .original)
    }

    @Test func deviceNamesUseTheSameIdentityRuleAndEmptyReturnsToTheSystemName() async throws {
        let h = try await SettingsHarness()
        defer { h.finish() }
        #expect(h.settings.general(idiom: .phone).deviceName == ClientIdentity.load(defaults: h.defaults).deviceName)
        await h.settings.setDeviceName("Alex's Remote")
        #expect(h.settings.general(idiom: .phone).deviceName == "Alex's Remote")
        #expect(h.accounts.servers.allSatisfy { $0.client.identity.deviceName == "Alex's Remote" })
        await h.settings.setDeviceName("")
        #expect(h.settings.general(idiom: .phone).deviceName == ClientIdentity.systemName)
        #expect(h.settings.general(idiom: .phone).customName == "")
        #expect(h.settings.general(idiom: .phone).nameLabel == "Device Name" && h.settings.general(idiom: .pad).nameLabel == "Device Name")
        #expect(h.settings.general(idiom: .pad).nameFooter.contains("iPad"))
    }

    @Test func testResetRestoresPreferencesAndKeepsAccountsAndDownloadState() async throws {
        let h = try await SettingsHarness()
        defer { h.finish() }
        let prefs = Preferences(defaults: h.defaults)
        let identity = h.settings.identity.deviceID
        let accounts = h.accounts.savedAccounts
        await h.settings.setDeviceName("Custom Name")
        h.defaults.set(false, forKey: Preferences.Key.hideSpoilers.rawValue)
        h.settings.setSeekStep(30)
        prefs.setSpeed(1.5, for: "legacy")
        prefs.playerMemoryData = Data("[]".utf8)
        let defaultOn = [
            Preferences.Key.downloadWiFi.rawValue, Preferences.Key.showSpotlight.rawValue,
            Preferences.Key.showTitles.rawValue,
        ]
        for key in defaultOn { h.defaults.set(false, forKey: key) }
        h.defaults.set(true, forKey: Preferences.Key.nightAudio.rawValue)
        h.defaults.set(200, forKey: Preferences.Key.volumeBoost.rawValue)
        h.defaults.set(Data(), forKey: Preferences.Key.browsePrefix.rawValue + "another-person")
        let retained = [
            Preferences.Key.currentPerson.rawValue, Preferences.Key.seerrAddress.rawValue,
            Preferences.Key.phoneKeepDeclined.rawValue, "touchBrowseLibraries/alex", "unrelated",
        ]
        for key in retained { h.defaults.set("kept", forKey: key) }
        let browse = TouchBrowsePreferences(defaults: h.defaults)
        browse.select("alex")
        browse.setLibrary(LibraryID(server: "s1", item: "movies"), shown: false)
        let downloadStore = DownloadStore(root: h.folder.appending(path: "downloads"))
        let rule = DownloadRule(serverID: "s1", show: BaseItem(id: "show", name: "Show", serverID: "s1", type: "Series"), count: 5)
        downloadStore.saveRules([rule])
        let manifest = DownloadManifest(itemID: "episode", serverID: "s1", sourceID: "file", container: "mp4",
            total: 1, seriesID: "show", ruleID: rule.id)
        try FileManager.default.createDirectory(at: downloadStore.folder(manifest), withIntermediateDirectories: true)
        try downloadStore.save(manifest)
        let file = try downloadStore.fileURL(manifest)
        let downloadedBytes = Data([42])
        try downloadedBytes.write(to: file)
        let downloads = TouchDownloads(store: downloadStore, defaults: h.defaults, configuration: .ephemeral)

        await h.settings.resetTouchSettings(browse: browse, downloads: downloads)

        #expect(h.settings.identity.deviceID == identity && h.settings.identity.deviceName == ClientIdentity.systemName)
        #expect(h.accounts.savedAccounts == accounts)
        for account in accounts { #expect(await h.store.token(for: account) == "token") }
        #expect(prefs.hideSpoilers)
        let stored = h.defaults.persistentDomain(forName: h.suite) ?? [:]
        #expect(defaultOn.allSatisfy { stored[$0] == nil })
        #expect(!prefs.nightAudio && prefs.volumeBoost == .off)
        #expect(prefs.playerMemoryData == nil && prefs.speed(for: "legacy") == 1)
        #expect(h.defaults.object(forKey: Preferences.Key.browsePrefix.rawValue + "another-person") == nil)
        #expect(browse.values.hiddenLibraries.isEmpty && downloads.wifiOnly)
        #expect(downloadStore.rules() == [rule])
        #expect(try Data(contentsOf: file) == downloadedBytes)
        #expect(retained.allSatisfy { h.defaults.string(forKey: $0) == "kept" })
    }

    @Test func theRemoteAndPlaybackPageReadThePhonesRegisteredStepUntilItIsChanged() async throws {
        let h = try await SettingsHarness()
        defer { h.finish() }
        h.defaults.register(defaults: [Preferences.Key.seekStep.rawValue: 10])
        #expect(h.remote.seekStep == 10 && h.settings.seekStep == 10)
        h.settings.setSeekStep(15)
        h.defaults.register(defaults: [Preferences.Key.seekStep.rawValue: 10])
        #expect(h.remote.seekStep == 15 && h.settings.seekStep == 15)
    }

    @Test func playbackAndSpoilerChangesUseTheKitsKeysAndTheRemoteReadsTheNewStep() async throws {
        let h = try await SettingsHarness()
        defer { h.finish() }
        for step in SettingsChoices.seekSteps {
            h.settings.setSeekStep(step)
            #expect(h.defaults.integer(forKey: Preferences.Key.seekStep.rawValue) == step)
            #expect(h.remote.seekStep == step)
            #expect(NowPlayingPresentation.stepSymbol(forward: false, seconds: step) == "gobackward.\(step)")
            #expect(NowPlayingPresentation.stepSymbol(forward: true, seconds: step) == "goforward.\(step)")
        }
        h.defaults.set(false, forKey: Preferences.Key.hideSpoilers.rawValue)
        #expect(!Preferences(defaults: h.defaults).hideSpoilers && !h.remote.hideSpoilers)
    }

    @Test func serverRowsKeepTheAddressAndOneUnreachableServerIsNotConnected() {
        let values = SettingsServerPresentation.rows(accounts: [settingsAccount("s1"), settingsAccount("s2")], disconnected: ["s2"])
        #expect(values.map(\.status) == [.connected, .notReachable])
        #expect(values[0].address == "s1.example.com")
    }

    @Test func aServerPageShowsAddressesUserAndOnlyAKnownVersion() {
        var account = settingsAccount("s1")
        account.addresses.append(URL(string: "http://bristol.local:8096/jellyfin")!)
        let values = SettingsServerPresentation(account: account, connected: true, version: "12.4.0")
        #expect(values.name == "Bristol" && values.user == "Alex" && values.version == "12.4.0")
        #expect(values.addresses.map(\.inUse) == [true, false])
        #expect(values.addresses[1].label == "bristol.local:8096/jellyfin")
        #expect(values.signOutQuestion == "Sign Out of Bristol?")
        #expect(SettingsServerPresentation(account: account, connected: true).version == nil)
    }

    @Test func renameIsSavedAndThePublishedServerUsesIt() async throws {
        let h = try await SettingsHarness()
        defer { h.finish() }
        await h.settings.rename(server: "s1", to: "  Studio  ")
        #expect(await h.store.accounts().first?.serverName == "Studio")
        #expect(h.settings.serverRows[0].name == "Studio" && h.accounts.servers[0].name == "Studio")
        await h.settings.loadVersion(serverID: "s1")
        #expect(h.settings.serverRows[0].version == "12.4.0")
    }

    @Test(arguments: [true, false])
    func signOutRequiresConfirmationAndRemovingOneOfTwoKeepsTheOtherSignedIn(logoutSucceeds: Bool) async throws {
        let transport = FakeTransport { _ in
            if !logoutSucceeds { throw JellyfinError.unreachable }
            return (204, Data())
        }
        let h = try await SettingsHarness(transport: transport)
        defer { h.finish() }
        #expect(h.settings.confirmSignOut() == nil)
        #expect(h.accounts.servers.count == 2)
        h.settings.requestSignOut(accountID: settingsAccount("s1").id)
        h.settings.cancelSignOut()
        #expect(h.settings.confirmSignOut() == nil)
        // A second person on Bristol goes too: "Sign out of Bristol?" means the server, not one of its people.
        let sam = Account(serverID: "s1", serverName: "Bristol", baseURL: URL(string: "https://s1.example.com")!,
            userID: "sam", userName: "Sam", primaryImageTag: nil)
        await h.store.add(sam, token: "sam-token")
        h.settings.requestSignOut(accountID: settingsAccount("s1").id)
        await h.settings.confirmSignOut()?.value
        #expect(h.accounts.phase == .signedIn && h.accounts.servers.map(\.id) == ["s2"] && h.settings.lastSignOuts == 0)
        #expect(await h.store.token(for: settingsAccount("s1")) == nil)
        #expect(await h.store.token(for: sam) == nil)
        #expect(await h.store.accounts().map(\.id) == [settingsAccount("s2").id])
        await waitUntil { transport.requests.count >= 2 }
        let requests = transport.requests
        let logoutURL = sam.baseURL.appending(path: "Sessions/Logout")
        #expect(requests.count == 2)
        #expect(requests.allSatisfy { $0.httpMethod == "POST" && $0.url == logoutURL })
        #expect(Set(requests.compactMap { $0.value(forHTTPHeaderField: "Authorization") }) ==
            Set(["token", "sam-token"].map { h.settings.identity.authorization(token: $0) }))
    }

    /// A title in Picture in Picture closes with its server. Side by side, the sign-in could end before the server had
    /// heard where the title stopped, and it refused that report.
    @Test func signOutWaitsForATitlesLastReport() async throws {
        let h = try await SettingsHarness()
        defer { h.finish() }
        let (reporting, reported) = AsyncStream.makeStream(of: Void.self)
        let report = Task { for await _ in reporting {} }
        h.settings.requestSignOut(accountID: settingsAccount("s1").id)
        let began = ContinuousClock.now
        let signingOut = h.settings.confirmSignOut(after: report)
        for _ in 0..<50 { await Task.yield() }
        // Behind the rest of the suite fifty turns can take the two seconds it waits. Then it has called the report off.
        #expect(h.accounts.servers.count == 2 || report.isCancelled && .now - began >= .seconds(2))
        reported.finish()
        await signingOut?.value
        #expect(h.accounts.servers.map(\.id) == ["s2"])
    }

    @Test func signingOutOfTheLastServerReturnsToWelcomeAndStopsItsSocketWhenAccountsSynchronize() async throws {
        let h = try await SettingsHarness(count: 1)
        defer { h.finish() }
        await h.remote.setActive(true)
        await waitUntil { !h.sockets.opened.isEmpty }
        #expect(!h.sockets.opened.isEmpty)
        h.settings.requestSignOut(accountID: settingsAccount("s1").id)
        await h.settings.confirmSignOut()?.value
        #expect(h.accounts.phase == .firstRun && h.accounts.servers.isEmpty && h.settings.lastSignOuts == 1)
        let flow = h.accounts.makeFirstRun(from: .welcome, openSignInPage: { _ in SettingsSignInPage() }, finish: {})
        #expect(flow.step == .welcome)
        await h.remote.replaceServers(h.accounts.servers)
        #expect(h.remote.servers.isEmpty && h.sockets.opened.allSatisfy { $0.isClosed })
    }

    @Test func settingsSeedsTheExistingAwayAddressFlowWithTheSavedServer() async throws {
        let h = try await SettingsHarness(count: 1)
        defer { h.finish() }
        let flow = h.accounts.makeFirstRun(from: .signedIn, openSignInPage: { _ in SettingsSignInPage() }, finish: {})
        flow.addAwayAddress(for: settingsAccount("s1"))
        #expect(flow.path == [.awayAddress] && !flow.canGoBack && flow.address.isEmpty)
        #expect(flow.serverInfo?.id == "s1" && flow.serverURL == settingsAccount("s1").baseURL)
        flow.address = "https://away.example.com"
        await flow.next()
        #expect(flow.awayAdded)
        #expect(h.accounts.savedAccounts.first?.addresses.contains(URL(string: "https://away.example.com")!) == true)
        #expect(h.accounts.phase == .signedIn)
    }
}
