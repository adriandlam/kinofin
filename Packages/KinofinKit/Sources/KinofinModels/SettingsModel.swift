import Foundation
import KinofinKit
import Observation

@MainActor @Observable public final class SettingsModel {
    public private(set) var identity: ClientIdentity
    public private(set) var pendingSignOut: String?
    private var preferenceRevision = 0
    private var versions: [String: String] = [:]
    public private(set) var loadingVersions: Set<String> = []
    private let accounts: SignedInAccounts
    private let remote: RemoteModel
    private let defaults: UserDefaults

    public init(accounts: SignedInAccounts, remote: RemoteModel, defaults: UserDefaults) {
        self.accounts = accounts
        self.remote = remote
        self.defaults = defaults
        identity = ClientIdentity.load(defaults: defaults)
    }

    /// Counts the sign-outs that leave nobody signed in, as they start. Settings closes then, over the pages still
    /// under it: taken away together with them, its sheet jumped back to its first page before it slid down.
    public private(set) var lastSignOuts = 0
    /// What Settings last showed, which its sheet keeps as it slides away. It showed a person without a name.
    @ObservationIgnored private var last: (people: [SwitchUserPerson], accounts: [Account]) = ([], [])
    private var shown: (people: [SwitchUserPerson], accounts: [Account]) {
        let people = accounts.people
        if !people.isEmpty { last = (people, accounts.savedAccounts) }
        return last
    }

    /// Switch User's rows.
    public var people: [SwitchUserPerson] { shown.people }

    /// Home's face and Settings' first row are the person Switch User ticks.
    public func presentation(version: String) -> SettingsPresentation {
        let person = people.first(where: \.current)
        return SettingsPresentation(person: person?.face ?? FirstRunPerson(id: "", name: ""), servers: person?.servers ?? "", version: version)
    }

    public func general(idiom: DeviceIdiom) -> GeneralSettingsPresentation {
        _ = preferenceRevision
        let prefs = Preferences(defaults: defaults)
        return GeneralSettingsPresentation(customName: prefs.deviceName ?? "",
            identity: identity, defaultName: ClientIdentity.systemName, idiom: idiom)
    }

    public var seekStep: Int {
        _ = preferenceRevision
        return Preferences(defaults: defaults).seekStep
    }

    public var serverRows: [SettingsServerPresentation] { serverRows(signedOut: []) }

    /// The servers as Home last found them: which refused the session, let the account have nothing, or didn't answer.
    public func serverRows(home: HomeModel) -> [SettingsServerPresentation] {
        serverRows(signedOut: home.signedOutIDs, disconnected: home.unreachableIDs, refusing: home.refusedIDs)
    }

    private func serverRows(signedOut: Set<String>, disconnected: Set<String>? = nil, refusing: Set<String> = [])
        -> [SettingsServerPresentation] {
        // How many headers each has isn't in its account, and is read again whenever the servers are.
        _ = accounts.serversRevision
        return SettingsServerPresentation.rows(accounts: shown.accounts, disconnected: disconnected ?? remote.disconnectedServerIDs,
            versions: versions, signedOut: signedOut, refusing: refusing, trouble: accounts.trouble.mapValues(\.what))
    }

    public func setSeekStep(_ value: Int) {
        guard SettingsChoices.seekSteps.contains(value) else { return }
        defaults.set(value, forKey: Preferences.Key.seekStep.rawValue)
        preferenceRevision += 1
    }

    /// Another device changed a setting this page reads through the model.
    public func reload() { preferenceRevision += 1 }

    public func setDeviceName(_ value: String) async {
        defaults.set(value, forKey: Preferences.Key.deviceName.rawValue)
        identity = ClientIdentity.load(defaults: defaults)
        preferenceRevision += 1
        await accounts.applyIdentity(identity)
    }

    public func resetTouchSettings(browse: TouchBrowsePreferences? = nil, downloads: TouchDownloads? = nil) async {
        browse?.restoreSettingDefaults()
        Preferences(defaults: defaults).resetTouchSettings()
        downloads?.restoreSettingDefaults()
        identity = ClientIdentity.load(defaults: defaults)
        preferenceRevision += 1
        await accounts.applyIdentity(identity)
    }

    public func loadVersion(serverID: String) async {
        guard versions[serverID] == nil, let client = accounts.servers.first(where: { $0.id == serverID })?.client,
            loadingVersions.insert(serverID).inserted else { return }
        defer { loadingVersions.remove(serverID) }
        if let info = try? await client.publicInfo(), !info.version.isEmpty,
            accounts.servers.contains(where: { $0.id == serverID && $0.client.baseURL == client.baseURL }) {
            versions[serverID] = info.version
        }
    }

    public func rename(server: String, to name: String) async { await accounts.rename(server: server, to: name) }

    public func requestSignOut(accountID: String) {
        guard accounts.savedAccounts.contains(where: { $0.id == accountID }) else { return }
        pendingSignOut = accountID
    }

    public func cancelSignOut() { pendingSignOut = nil }

    /// A TV channel's Close comes after its last report, and one that is refused keeps the tuner taken.
    private var patience: Duration { remote.channelServers().isEmpty ? .seconds(2) : .seconds(10) }

    /// `closing`: a title the server plays, closing with it. Its last report needs the sign-in, and is waited for as
    /// long as on the Mac.
    @discardableResult public func confirmSignOut(after closing: Task<Void, Never>? = nil) -> Task<Void, Never>? {
        guard let id = pendingSignOut else { return nil }
        pendingSignOut = nil
        if Set(accounts.allAccounts.map(\.serverID)).count == 1 { lastSignOuts += 1 }
        remote.signingOut += 1
        return Task { [patience] in
            defer { remote.signingOut -= 1 }
            _ = await closing?.value(within: patience)
            await accounts.signOut(accountID: id)
        }
    }

    /// Switch User's Sign Out: one person, on every server they are on, and what they downloaded, which can't play
    /// without them. `closing`: as above.
    public func signOut(_ person: SwitchUserPerson, downloads: TouchDownloads?, after closing: Task<Void, Never>? = nil) async {
        remote.signingOut += 1
        defer { remote.signingOut -= 1 }
        _ = await closing?.value(within: patience)
        let theirs = accounts.allAccounts.filter { $0.belongs(to: person.name) }
        for account in theirs { downloads?.signedOut(serverID: account.serverID, userID: account.userID) }
        if theirs.count == accounts.allAccounts.count { lastSignOuts += 1 }
        await accounts.signOut(theirs)
    }

    /// Its question.
    public func signOutWords(
        _ person: SwitchUserPerson, downloads: TouchDownloads?, device: String, trakt: TraktModel? = nil,
        seerr: SeerrModel? = nil
    ) -> DestructiveWords {
        let theirs = accounts.allAccounts.filter { $0.belongs(to: person.name) }
        let saved = downloads?.downloads.contains { d in
            theirs.contains { $0.serverID == d.manifest.serverID && $0.userID == d.manifest.ownerUserID }
        }
        return .signOut(
            person.name, of: person.servers, deletingDownloadsOn: saved == true ? device : nil,
            also: accounts.alsoSignedOut(with: theirs, trakt: trakt, seerr: seerr))
    }
}
