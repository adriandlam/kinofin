import Foundation
import KinofinKit

public enum ConnectionState: Equatable, Sendable {
    case connected, notReachable, signedOut, keyRefused, untrustedCertificate, blocked
    /// It answers, and lets the account have nothing just now.
    case refused

    public enum Tone: Equatable, Sendable { case good, warning, error }

    public var title: String {
        switch self {
        case .connected: "Connected"
        case .notReachable: "Not Reachable"
        case .signedOut: "Signed Out"
        case .refused: "No Access"
        case .keyRefused: "Key Refused"
        case .untrustedCertificate: String(localized: "Untrusted Certificate")
        case .blocked: String(localized: "Blocked by Proxy")
        }
    }

    /// What helps with a Jellyfin server in this state, on the button beside it. Trying again is no button's: every
    /// server is asked again by itself.
    public var action: String? {
        switch self {
        case .signedOut: "Sign In…"
        case .untrustedCertificate: ServerAccessWords.reviewCertificate
        case .blocked: ServerAccessWords.editHeaders
        case .connected, .notReachable, .keyRefused, .refused: nil
        }
    }

    public init(_ trouble: ServerTrouble) {
        self = switch trouble {
        case .certificate: .untrustedCertificate
        case .loginPage: .blocked
        }
    }

    public var tone: Tone {
        switch self {
        case .connected: .good
        case .signedOut, .refused: .warning
        case .notReachable, .keyRefused, .untrustedCertificate, .blocked: .error
        }
    }

    public static func seerrFailure(_ problem: SeerrError, signedIn: Bool) -> Self {
        switch problem {
        case .untrustedCertificate: .untrustedCertificate
        case .sessionRejected: .signedOut
        case .keyRejected: signedIn ? .signedOut : .keyRefused
        default: .notReachable
        }
    }
}
