import Foundation

public enum JellyfinError: Error, Equatable, Sendable {
    case invalidAddress
    case unreachable
    case untrustedCertificate
    case unauthorized
    case notJellyfin
    case unsupportedVersion(ServerVersion)
    case server(status: Int)
    case decoding
}
