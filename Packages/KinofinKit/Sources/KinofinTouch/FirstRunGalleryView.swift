#if os(iOS)
#if DEBUG
import KinofinKit
import KinofinModels
import SwiftUI
import UIKit

struct FirstRunGalleryView: View {
    static let names = ["first-run-welcome", "first-run-choose-server", "first-run-choose-server-searching",
        "first-run-choose-server-refused", "first-run-address", "first-run-address-error",
        "first-run-address-again", "first-run-sign-in", "first-run-password", "first-run-quick-connect", "first-run-sso", "first-run-signed-in", "first-run-second",
        "first-run-signed-in-away", "first-run-away", "first-run-local-network", "first-run-certificate", "first-run-headers",
        "first-run-headers-refused"]
    @State private var values: FirstRunPresentation
    /// The steps that would have led here, so the stack has its Back.
    @State private var steps: [FirstRunModel.Step]
    @State private var question: CertificateQuestion?

    init(name: String) {
        let values = Self.fixture(name, idiom: DeviceIdiom.current)
        _values = State(initialValue: values)
        _question = State(initialValue: name == "first-run-certificate" ? Self.certificate : nil)
        let before: [FirstRunModel.Step]
        switch values.step {
        case .chooseServer: before = [.welcome]
        case .enterAddress, .username: before = [.welcome, .chooseServer]
        case .password, .quickConnect: before = [.welcome, .chooseServer, .username]
        case .awayAddress: before = [.signedIn]
        default: before = []
        }
        _steps = State(initialValue: before + [values.step])
    }

    // Quick Connect's QR shows on iPad: an iPad's capture of `first-run-quick-connect` has it.
    var body: some View {
        FirstRunScreen(values: values, steps: steps, action: act,
            quickConnectURL: values.viaSSO ? nil : values.code.map { URL(string: "https://jellyfin.example.com/web/#/quickconnect?code=\($0)")! })
            .asksAboutCertificate($question) { _ in
                (values.error, values.headers) = (ServerAccessWords.mayNeedHeaders, HeaderForm())
            }
    }

    static let certificate = CertificateQuestion(url: edinburgh.url, certificate: sampleCertificate)
    static let sampleCertificate = ServerCertificate(name: "jellyfin.example.com", expires: Date(timeIntervalSince1970: 1_893_456_000),
        fingerprint: "d2bb01c5f0e94a7711a5c3d6e8f9021b3c4d5e6f708192a3b4c5d6e7f8091a2b")
    static let sampleHeaders = [ServerHeader(name: "CF-Access-Client-Id", value: "sample"),
        ServerHeader(name: "CF-Access-Client-Secret", value: "sample")]

    private static let people = [FirstRunPerson(id: "alex", name: "Alex"), FirstRunPerson(id: "sam", name: "Sam"),
        FirstRunPerson(id: "robin", name: "Robin")]
    private static let bristol = FirstRunServer(id: "bristol", name: "Bristol", url: URL(string: "http://bristol.local:8096")!)
    private static let edinburgh = FirstRunServer(id: "edinburgh", name: "Edinburgh", url: URL(string: "https://jellyfin.example.com")!)

    private static func fixture(_ name: String, idiom: DeviceIdiom) -> FirstRunPresentation {
        let step: FirstRunModel.Step
        switch name {
        case "first-run-choose-server", "first-run-choose-server-searching", "first-run-choose-server-refused": step = .chooseServer
        case "first-run-address", "first-run-address-error", "first-run-address-again", "first-run-local-network", "first-run-certificate", "first-run-headers",
            "first-run-headers-refused": step = .enterAddress
        case "first-run-sign-in": step = .username
        case "first-run-password": step = .password
        case "first-run-quick-connect", "first-run-sso": step = .quickConnect
        case "first-run-signed-in", "first-run-second", "first-run-signed-in-away": step = .signedIn
        case "first-run-away": step = .awayAddress
        default: step = .welcome
        }
        var values = FirstRunPresentation(step: step, idiom: idiom)
        values.person = people[0]
        values.owner = "Alex"
        values.users = people
        values.found = name.hasPrefix("first-run-choose-server-") ? [] : [bristol, edinburgh]
        values.searching = true
        values.serverURL = bristol.url
        values.serverName = "Bristol"
        values.quickConnectAvailable = true
        values.provider = "Pocket ID"
        values.viaSSO = name == "first-run-sso"
        values.canGoBack = step != .welcome && step != .signedIn
        values.canContinue = ![.chooseServer, .enterAddress, .awayAddress, .username].contains(step)
        values.code = "123456"
        values.needsAwayAddress = name == "first-run-signed-in-away" || name == "first-run-away"
        if name == "first-run-address-error" || name == "first-run-address-again" {
            values.address = "http://wrong.local:8096"
            values.canContinue = true
            values.error = "No Jellyfin server at this address."
            values.offersDiagnostics = name == "first-run-address-again"
        }
        if name == "first-run-certificate" || name.hasPrefix("first-run-headers") {
            (values.address, values.canContinue) = (edinburgh.url.absoluteString, true)
            values.error = ServerAccessWords.untrustedAddress
            values.headerAddresses = [edinburgh.url]
        }
        if name.hasPrefix("first-run-headers") {
            var form = HeaderForm()
            values.error = ServerAccessWords.mayNeedHeaders
            if name == "first-run-headers-refused" {
                form.rows[0].name = sampleHeaders.map { "\($0.name): \($0.value)" }.joined(separator: "\n")
                values.error = ServerAccessWords.headersRefused
            }
            values.headers = form
            values.canContinue = form.isReady
        }
        if name == "first-run-choose-server-refused" {
            (values.error, values.searching) = (FirstRunModel.localNetworkRefused, false)
        }
        if name == "first-run-local-network" {
            values.address = "192.168.1.20:8096"
            values.canContinue = true
            values.error = FirstRunModel.localNetworkRefused
        }
        if step == .signedIn || step == .awayAddress { values.servers = name == "first-run-second" ? [bristol, edinburgh] : [bristol] }
        return values
    }

    private func act(_ action: FirstRunAction) {
        switch action {
        case .address(let value):
            guard values.address != value else { return }
            values.address = value; values.error = nil; values.headers = nil; values.canContinue = !value.isEmpty
        case .headers(let value): (values.headers, values.canContinue) = (value, value.isReady)
        case .username(let value): values.username = value; values.canContinue = !value.isEmpty
        case .password(let value): values.password = value
        case .chooseUser(let id):
            if let person = values.users.first(where: { $0.id == id }) { values.person = person; show(.password) }
        case .switchAccount: values.username = ""; values.forward = false; show(.username)
        case .quickConnect: show(.quickConnect)
        case .addServer: values.address = ""; values.username = ""; values.password = ""; steps = []; show(.chooseServer)
        case .server(let id):
            guard let server = values.found.first(where: { $0.id == id }) else { return }
            (values.serverURL, values.serverName, values.forward) = (server.url, server.name, true)
            show(.username)
        case .enterAddress: values.forward = true; show(.enterAddress)
        case .addAwayAddress: values.address = ""; show(.awayAddress)
        case .back:
            values.forward = false
            if let before = steps.dropLast().last { show(before) }
        case .next:
            values.forward = true
            switch values.step {
            case .welcome: show(.chooseServer)
            case .enterAddress: show(.username)
            case .username: values.person = FirstRunPerson(id: "typed", name: values.username); show(.password)
            case .password: values.servers = [Self.bristol]; show(.signedIn)
            case .awayAddress: values.needsAwayAddress = false; show(.signedIn)
            default: break
            }
        case .copyCode: UIPasteboard.general.string = values.code
        case .authorize, .sso, .submitCredentials: break
        }
    }

    private func show(_ step: FirstRunModel.Step) {
        // Back to a step already taken pops to it; Signed In starts over; anything else is pushed.
        if let at = steps.firstIndex(of: step) { steps = Array(steps.prefix(through: at)) }
        else if step == .signedIn { steps = [.signedIn] }
        else { steps.append(step) }
        values.step = step
        (values.error, values.headers) = (nil, nil)
        values.canGoBack = step != .welcome && step != .signedIn
        values.canContinue = ![.chooseServer, .enterAddress, .awayAddress].contains(step) || !values.address.isEmpty
        if step == .username { values.canContinue = !values.username.isEmpty }
    }
}
#endif
#endif
