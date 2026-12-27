import Foundation
import KinofinKit

public struct SettingsPresentation: Equatable, Sendable {
    public enum Page: String, CaseIterable, Identifiable, Sendable {
        case general = "General", servers = "Servers", playback = "Playback", downloads = "Downloads", audioSubtitles = "Audio & Subtitles"
        case integrations = "Integrations"
        /// The iPhone's and iPad's only: the Mac's settings window has its own panes.
        case appearance = "Appearance", home = "Home", library = "Libraries"
        public var id: String { rawValue }
        public var symbol: String {
            switch self {
            case .general: "gearshape"
            case .servers: "server.rack"
            case .playback: "play.circle"
            case .downloads: "arrow.down.circle"
            case .audioSubtitles: "captions.bubble"
            case .integrations: "puzzlepiece.extension"
            case .appearance: "paintbrush"
            case .home: "house"
            case .library: "rectangle.stack"
            }
        }
    }
    public let person: FirstRunPerson
    public let servers: String
    public let version: String
    /// The iPhone's and iPad's Settings list, group by group.
    public static let pageGroups: [[Page]] = [
        [.general, .appearance],
        [.servers, .integrations],
        [.home, .library],
        [.playback, .audioSubtitles, .downloads]
    ]
    public var pages: [Page] {
        #if os(iOS)
        Self.pageGroups.flatMap { $0 }
        #else
        [.general, .servers, .playback, .downloads, .audioSubtitles, .integrations]
        #endif
    }

    public init(person: FirstRunPerson, serverNames: [String], version: String) {
        self.init(person: person, servers: FirstRunPresentation.serverNames(serverNames), version: version)
    }

    init(person: FirstRunPerson, servers: String, version: String) {
        (self.person, self.servers, self.version) = (person, servers, version)
    }
}

public struct GeneralSettingsPresentation: Equatable, Sendable {
    public let customName: String
    public let deviceName: String
    public let defaultName: String
    public let idiom: DeviceIdiom
    /// The row's label and its page's title.
    public var nameLabel: String { "Device Name" }
    public var nameFooter: String { "The name other devices see for \(FirstRunPresentation.devicePhrase(idiom))." }

    public init(customName: String, identity: ClientIdentity, defaultName: String, idiom: DeviceIdiom) {
        self.customName = customName
        deviceName = identity.deviceName
        self.defaultName = defaultName
        self.idiom = idiom
    }
}

public enum PlaybackSettingsPresentation {
    /// The Shift step of the iPad's Playback menu: iOS has no setting for it, so never smaller than twice the plain step.
    public static func bigStep(_ big: Int, step: Int) -> Int { max(big, step * 2) }

    /// A nil cellular choice means Same as Wi-Fi.
    public static func quality(wifi: Quality, cellular: Quality?, onCellular: Bool) -> Quality {
        onCellular ? cellular ?? wifi : wifi
    }
}

public struct SettingsServerPresentation: Equatable, Identifiable, Sendable {
    public struct Address: Equatable, Identifiable, Sendable {
        public let url: URL
        public let label: String
        public let inUse: Bool
        public var id: URL { url }
    }
    public let id: String
    public let accountID: String
    public let name: String
    public let address: String
    public let addresses: [Address]
    public let user: String
    public let version: String?
    public let connected: Bool
    /// The server refused the session: the row says so and offers Sign In…, as the Mac's Servers pane does.
    public let signedOut: Bool
    public let refused: Bool
    /// What stands between Kinofin and the server, when it is there: it goes before a refused session, which a login
    /// proxy's answer reads as too.
    public let trouble: ServerTrouble?
    /// How many custom headers it has; nil with no https address to send them to.
    public let headers: Int?
    /// The address in use in full, as Copy gives it.
    public let baseURL: URL
    public var status: ConnectionState {
        trouble.map(ConnectionState.init)
            ?? (signedOut ? .signedOut : refused ? .refused : connected ? .connected : .notReachable)
    }
    public var signOutQuestion: String { "Sign Out of \(name)?" }
    /// What Sign Out takes with it: everyone signed in to the server (`SignedInAccounts.signOut`), its downloads, and
    /// `also` (`SignedInAccounts.alsoSignedOut`).
    public func signOutMessage(people: Int, hasDownloads: Bool, device: String, also: String? = nil) -> String? {
        let parts = [
            people > 1 ? "This signs out everyone signed in to \(name)." : nil,
            hasDownloads ? "Downloads from \(name) on this \(device) will be deleted." : nil, also,
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    public init(
        account: Account, connected: Bool, version: String? = nil, signedOut: Bool = false, refused: Bool = false,
        trouble: ServerTrouble? = nil
    ) {
        (self.signedOut, self.refused, self.trouble) = (signedOut, refused, trouble)
        headers = account.httpsAddresses.isEmpty ? nil : account.headers.count
        baseURL = account.baseURL
        id = account.serverID
        accountID = account.id
        name = account.serverName
        address = Self.address(account.baseURL)
        // Only one that answers is in use: signed out or refused, it did.
        addresses = account.addresses.map { Address(url: $0, label: Self.address($0), inUse: $0 == account.baseURL && (connected || signedOut || refused)) }
        user = account.userName
        self.version = version.flatMap { $0.isEmpty ? nil : $0 }
        self.connected = connected
    }

    public static func address(_ url: URL) -> String {
        let host = FirstRunPresentation.serverLabel(url)
        let path = url.path()
        return host + (path == "/" ? "" : path)
    }

    public static func rows(accounts: [Account], disconnected: Set<String>, versions: [String: String] = [:],
        signedOut: Set<String> = [], refusing: Set<String> = [], trouble: [String: ServerTrouble] = [:]) -> [Self] {
        var seen = Set<String>()
        return accounts.compactMap { account in
            guard seen.insert(account.serverID).inserted else { return nil }
            return Self(account: account, connected: !disconnected.contains(account.serverID) && !signedOut.contains(account.serverID),
                version: versions[account.serverID], signedOut: signedOut.contains(account.serverID),
                refused: refusing.contains(account.serverID), trouble: trouble[account.serverID])
        }
    }
}
