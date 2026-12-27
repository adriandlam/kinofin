import Foundation
import KinofinKit

/// What Kinofin says about a server behind a login proxy, and about one with a certificate of its own.
public enum ServerAccessWords {
    // MARK: Custom headers

    public static let headers = String(localized: "Custom Headers")
    public static let addHeader = String(localized: "Add Header")
    public static let name = String(localized: "Name")
    public static let value = String(localized: "Value")
    /// In place of a value the Keychain holds, which is never shown again.
    public static let saved = String(localized: "Saved")
    public static let editHeaders = String(localized: "Edit Headers…")

    /// The first question went unanswered by Jellyfin: the form is right below.
    public static let mayNeedHeaders = String(
        localized: "No Jellyfin server at this address. If yours is behind a login proxy, add its headers below.")
    public static let headersRefused = String(
        localized: "The login proxy didn’t accept these headers. Check the names and values.")
    public static let headersNotSaved = String(
        localized: "Kinofin couldn’t save these headers, so you’ll need to enter them again next time.")

    /// Under the form: who has them, and where the secrets go.
    public static func about(_ urls: [URL]) -> String {
        let hosts = FirstRunPresentation.serverNames(urls.map { FirstRunPresentation.serverLabel($0) })
        return String(
            localized: "Whoever set up the login proxy can give you these. They’re sent to \(hosts) only.")
    }

    public static func value(for name: String) -> String {
        name.isEmpty ? value : String(localized: "Value for \(name)")
    }

    public static func problem(_ problem: ServerHeader.Problem) -> String {
        switch problem {
        case .authorization:
            // The other one that Authelia can read, and URLSession does send it (measured).
            String(
                localized: """
                    Jellyfin’s own sign-in uses the Authorization header, so the proxy has to read another one, such as \
                    Proxy-Authorization.
                    """)
        case .unusable: String(localized: "This header can’t be sent. Check its name and value.")
        }
    }

    // MARK: Certificates

    public static let untrusted = String(localized: "This server’s certificate isn’t trusted.")
    /// Under an address just typed, also once the question is cancelled. At home a router may answer the server's
    /// public address itself, and then this helps.
    public static let untrustedAddress = String(
        localized: """
            This server’s certificate isn’t trusted. Use its http:// address at home, or give it a trusted certificate.
            """)
    public static let reviewCertificate = String(localized: "Review Certificate…")
    public static let trust = String(localized: "Trust")

    // MARK: What only works for Jellyfin so far

    public static let seerrBehindProxy = String(
        localized: "No Seerr at this address. If yours is behind a login proxy, Kinofin can’t get past it yet.")
    /// Nobody is asked about Seerr's, so this says what else to do.
    public static let seerrCertificate = String(
        localized:
            "Seerr’s certificate isn’t trusted. Use its http:// address at home, or give it a trusted certificate.")

    // MARK: Playing

    public static let airPlay = String(localized: "AirPlay plays only the sound from this server.")
}

/// Asked before a certificate is trusted that nobody vouches for. Cancel is the button Return presses, never Trust.
public struct CertificateQuestion: Equatable, Sendable {
    public let url: URL
    public let certificate: ServerCertificate
    /// Of a server in use: it was fine before.
    public let again: Bool

    public init(url: URL, certificate: ServerCertificate, again: Bool = false) {
        (self.url, self.certificate, self.again) = (url, certificate, again)
    }

    /// The address is in the message: an alert cuts a title off after two lines.
    public static let title = String(localized: "Can’t Verify Server")

    public var message: String { [why, details, "SHA-256 " + fingerprint].joined(separator: "\n\n") }

    private var why: String {
        let host = url.host() ?? ""
        if again {
            return String(
                localized: """
                    The certificate of “\(host)” changed or ran out. If you don’t know why, don’t trust it: something else may \
                    be answering, like a Wi-Fi network that wants you to sign in first.
                    """)
        }
        // A certificate made at home is usual at home. Out there the address most likely has a good one, and this is
        // somebody else's.
        if !ServerAddress.isLocalNetwork(url) {
            return String(
                localized: """
                    Kinofin can’t tell whether “\(host)” is really your server. Something else may be answering, like \
                    a Wi-Fi network that wants you to sign in first. Trust it only if you’re sure it’s the right server.
                    """)
        }
        if certificate.hasRunOut {
            return String(
                localized: """
                    Kinofin can’t tell whether “\(host)” is really your server, as its certificate ran out. Trust it only if \
                    you’re sure it’s the right server.
                    """)
        }
        return String(
            localized: """
                Kinofin can’t tell whether “\(host)” is really your server. That’s usual with a certificate made at home. \
                Trust it only if you’re sure it’s the right server.
                """)
    }

    private var details: String {
        let name = certificate.name.isEmpty ? url.host() ?? "" : certificate.name
        guard let expires = certificate.expires else { return String(localized: "For \(name)") }
        return String(localized: "For \(name), valid until \(expires.formatted(date: .abbreviated, time: .omitted))")
    }

    /// In pairs, as `openssl` prints it, to compare the two; with spaces, so that no pair is broken over two lines.
    private var fingerprint: String {
        let hex = Array(certificate.fingerprint.uppercased())
        return stride(from: 0, to: hex.count, by: 2).map { String(hex[$0..<min($0 + 2, hex.count)]) }.joined(
            separator: " ")
    }
}
