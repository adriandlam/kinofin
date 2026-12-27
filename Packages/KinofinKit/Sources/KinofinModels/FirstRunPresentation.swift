import Foundation
import KinofinKit

public struct FirstRunPerson: Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public var picture: URLRequest?

    public init(id: String, name: String, picture: URLRequest? = nil) {
        self.id = id
        self.name = name
        self.picture = picture
    }
}

public struct FirstRunServer: Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let url: URL
    public var address: String { FirstRunPresentation.serverLabel(url) }

    public init(id: String, name: String, url: URL) {
        self.id = id
        self.name = name
        self.url = url
    }
}

public struct FirstRunFeature: Equatable, Sendable {
    public let symbol: String
    public let title: String
    public let detail: String
}

/// Values shown by the platform views during first run.
public struct FirstRunPresentation: Equatable, Sendable {
    public var step: FirstRunModel.Step
    public var forward = true
    public var canGoBack = false
    public var canContinue = true
    public var checking = false
    public var signingIn = false
    /// Sign In with SSO was pressed: the spinner is in that button, not in the page's own.
    public var signingInWithSSO = false
    public var address = ""
    public var username = ""
    public var password = ""
    public var serverURL: URL?
    public var serverLabel: String { Self.serverLabel(serverURL) }
    public var serverName: String?
    public var needsAwayAddress = false
    public var users: [FirstRunPerson] = []
    public var person = FirstRunPerson(id: "", name: "")
    public var servers: [FirstRunServer] = []
    /// Choose a Server's list, whether Kinofin still looks for more, and the one just tapped, while it is asked.
    public var found: [FirstRunServer] = []
    public var searching = false
    public var asked: String?
    public var code: String?
    public var quickConnectAvailable = false
    public var provider: String?
    public var error: String?
    /// Share Diagnostics is under the error, as it isn't the first.
    public var offersDiagnostics = false
    /// The Custom Headers form, while the address asks for it, and where its headers go.
    public var headers: HeaderForm?
    public var headerAddresses: [URL] = []
    public var owner: String?
    public var idiom: DeviceIdiom

    public init(step: FirstRunModel.Step, idiom: DeviceIdiom) {
        self.step = step
        self.idiom = idiom
    }

    public var providerAction: String? { provider.map { "Sign In with \($0)" } }

    public var title: String {
        switch step {
        case .welcome: "Welcome to Kinofin"
        case .chooseServer: String(localized: "Choose a Server")
        case .enterAddress: "Enter an Address"
        case .username: "Sign In"
        case .password: person.name
        case .quickConnect: sheetTitle
        case .signedIn: "Signed In as \(person.name)"
        case .awayAddress: "Away from Home"
        }
    }

    public var lede: String? {
        switch step {
        case .username, .password: serverLabel
        case .enterAddress: "The address of your Jellyfin server."
        case .quickConnect where viaSSO: Self.ssoLede
        // The iPad and the Mac show the code as a QR code too.
        case .quickConnect where idiom != .phone: Self.scanLede
        case .quickConnect: "Enter this code on another device, or authorize it in the browser."
        case .awayAddress: Self.awayLede(serverName)
        case .signedIn: needsAwayAddress ? Self.homeOnly(serverLabel) : Self.signedInLede(servers.map(\.name))
        default: nil
        }
    }

    /// Said where the password is typed, so nobody sends one over plain http unaware.
    public var plainConnection: String? {
        serverURL?.scheme == "http"
            ? String(localized: "This connection isn’t encrypted: your password crosses the network as typed.") : nil
    }

    public var addressPlaceholder: String { step == .awayAddress ? "jellyfin.example.com" : "192.168.1.20:8096" }

    /// The error is the local network refused: the page offers Settings, where it is allowed.
    public var needsLocalNetwork: Bool { error == FirstRunModel.localNetworkRefused }
    /// The search for servers was refused, which no finger brought about: it is said, without a tap for an error.
    public var searchRefused: Bool { step == .chooseServer && needsLocalNetwork }
    /// Something other than the field is asked for: Settings, headers, or whether to trust a certificate. The cursor
    /// stays out of the field then: the keyboard would cover it, and headers pasted at once would replace the address.
    public var asksElsewhere: Bool {
        needsLocalNetwork || headers != nil || error == ServerAccessWords.untrustedAddress
    }

    // MARK: The Add Server sheet

    // The Mac's sheet and the iPhone's take the same three pages (choose a server, sign in, signed in) with the same
    // words; each draws them as its own platform's form. First run's own screens keep their titles above.

    public var sheetTitle: String { Self.sheetTitle(step, provider: viaSSO ? provider : nil) }
    public var sheetConfirm: String? { Self.sheetConfirm(step) }
    /// Signed In's page offers the away-from-home address while the server answers only on this network.
    public var offersAwayAddress: Bool { step == .signedIn && needsAwayAddress }
    /// Quick Connect reached through Sign In with SSO.
    public var viaSSO = false

    /// The sheet's title for a step. Sign In with SSO's code page is named after its provider.
    public static func sheetTitle(_ step: FirstRunModel.Step, provider: String? = nil) -> String {
        switch step {
        case .welcome, .chooseServer, .enterAddress: "Add Server"
        case .username, .password: "Sign In"
        case .quickConnect: provider.map { "Sign In with \($0)" } ?? "Quick Connect"
        case .signedIn: "Signed In"
        case .awayAddress: "Away from Home"
        }
    }

    /// The sheet's default button; Quick Connect moves on by itself and has none.
    public static func sheetConfirm(_ step: FirstRunModel.Step) -> String? {
        switch step {
        case .welcome, .chooseServer, .enterAddress: "Continue"
        case .username, .password: "Sign In"
        case .quickConnect: nil
        case .signedIn: "Done"
        case .awayAddress: "Add"
        }
    }

    public static let onThisNetwork = String(localized: "On This Network")
    public static let enterAddressAction = "Enter an Address"
    public static let enterAddressInsteadAction = String(localized: "Enter an Address Instead")
    public static let quickConnectAction = "Use Quick Connect"
    public static let awayAddressAction = "Add an Address for Away from Home"
    public static let addAnotherServerAction = "Add Another Server"
    public static let quickConnectInsteadAction = "Use Quick Connect Instead"
    public static let authorizeAction = "Authorize in Browser"
    /// Sign In with SSO through Quick Connect: the two pages that open by themselves, and what each asks for.
    public static let ssoLede = "Sign in on the first page, then close it. On the second, choose Authorize."
    public static let scanLede = "Scan with your phone’s camera, or enter the code in Quick Connect on another device."
    public static let copyCodeAction = "Copy Code"
    public static let copied = "Copied"
    public static let waitingForApproval = "Waiting for Approval"
    public static let qrCodeLabel = "QR code for Quick Connect"
    public static let notYou = "Not you?"
    public static let switchAccountAction = "Switch Account"
    public static func homeOnly(_ serverLabel: String) -> String { "\(serverLabel) only works on this network." }
    public static func awayLede(_ serverName: String?) -> String {
        "The address that reaches \(serverName ?? "this server") from anywhere."
    }
    public static func signedInAs(_ name: String) -> String { "Signed in as \(name)" }

    public static func serverLabel(_ url: URL?) -> String {
        guard let url, let host = url.host() else { return "" }
        return url.port.map { "\(host):\($0)" } ?? host
    }

    public static func devicePhrase(_ idiom: DeviceIdiom) -> String { "this \(idiom.name)" }

    public static func welcomeFeatures(_ idiom: DeviceIdiom) -> [FirstRunFeature] {
        [FirstRunFeature(symbol: "square.stack", title: "One Library",
            detail: "Every movie and show on your Jellyfin servers, together. Where a title is on more than one, the best copy plays."),
         FirstRunFeature(symbol: "play.circle", title: "Plays the Original",
            detail: "Files play as they are whenever \(devicePhrase(idiom)) can, so they start fast and look their best."),
         FirstRunFeature(symbol: "clock.arrow.circlepath", title: "Picks Up Where You Left Off",
            detail: "What you’ve watched, and where you stopped, stay in step with Jellyfin on every device.")]
    }

    public static func serverNames(_ names: [String]) -> String {
        guard let last = names.last else { return "" }
        return names.count == 1 ? last : names.dropLast().joined(separator: ", ") + " and " + last
    }

    /// The Keychain refused the new sign-in: it holds until Kinofin quits.
    public static let signInNotSaved = "Kinofin couldn’t save your sign-in, so you’ll need to sign in again next time."
    /// Add User ended as a person who is here: with the provider's page still signed in as them, nothing asked who it was.
    static func alreadyHere(_ person: String) -> String {
        String(localized: "\(person) was already signed in, so no user was added.")
    }
    /// A saved sign-in was there at launch but couldn't be read.
    public static let lostSignIn = "Kinofin couldn’t read your saved sign-in. Sign in again to continue."

    public static func signedInLede(_ names: [String]) -> String {
        switch names.count {
        case 0...1: "Add another Jellyfin server and both appear as one library."
        case 2: "\(serverNames(names)) appear as one library."
        default: "Your \(names.count) servers appear as one library."
        }
    }

    public static func groupedCode(_ code: String) -> String {
        code.count == 6 ? "\(code.prefix(3)) \(code.suffix(3))" : code
    }

    public static func spokenCode(_ code: String) -> String { code.map(String.init).joined(separator: " ") }
}

extension FirstRunPresentation {
    @MainActor public init(model: FirstRunModel, servers: [SignedInServer], idiom: DeviceIdiom) {
        self.init(step: model.step, idiom: idiom)
        forward = model.forward
        canGoBack = model.canGoBack
        canContinue = model.canContinue
        checking = model.addressState == .checking
        signingIn = model.signingIn
        signingInWithSSO = model.signingInWithSSO
        address = model.address
        username = model.username
        password = model.password
        serverURL = model.serverURL
        serverName = model.serverInfo?.serverName
        needsAwayAddress = model.needsAwayAddress
        code = model.quickConnectCode
        quickConnectAvailable = model.quickConnectAvailable
        provider = model.sso?.label
        viaSSO = model.viaSSO
        owner = model.ownerName
        (error, offersDiagnostics) = (model.refusal, model.offersDiagnostics)
        found = model.discovered.map { FirstRunServer(id: $0.id, name: $0.name, url: $0.address) }
        // Refused, the search goes on, but the page says what to allow and not that it is looking.
        searching = model.searching && !searchRefused
        asked = step == .chooseServer && checking ? model.selectedServer?.id : nil
        (headers, headerAddresses) = (model.needsHeaders ? model.headers : nil, model.headerAddresses)
        func person(_ id: String, _ name: String, _ tag: String?) -> FirstRunPerson {
            var picture: URLRequest?
            if let tag, let url = model.serverURL, let serverID = model.serverInfo?.id {
                picture = URLRequest(url: ImageRef(serverID: serverID, itemID: id, kind: .user, tag: tag, maxWidth: 320).url(baseURL: url))
                // A login page's server ID alone must never earn a saved token.
                if let account = model.signedInAccount,
                    let server = servers.first(where: { $0.id == serverID && $0.client.userID == account.userID && $0.client.baseURL == url })
                {
                    picture?.setValue(server.client.identity.authorization(token: server.client.token), forHTTPHeaderField: "Authorization")
                }
            }
            return FirstRunPerson(id: id, name: name, picture: picture)
        }
        users = model.publicUsers.map { person($0.id, $0.name, $0.primaryImageTag) }
        if let signedIn = model.signedInAccount {
            self.person = person(signedIn.userID, signedIn.userName, signedIn.primaryImageTag)
        } else if let chosen = model.chosenUser {
            self.person = person(chosen.id, chosen.name, chosen.primaryImageTag)
        } else {
            self.person = FirstRunPerson(id: "", name: model.username)
        }
        var seen: Set<String> = []
        self.servers = servers.filter { seen.insert($0.id).inserted }.map {
            FirstRunServer(id: $0.id, name: $0.name, url: $0.client.baseURL)
        }
    }
}
