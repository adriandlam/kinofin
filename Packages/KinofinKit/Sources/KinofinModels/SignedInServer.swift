import Foundation
import KinofinKit

public struct SignedInServer: Sendable {
    public let id: String
    public let name: String
    public let client: JellyfinClient
    /// Every address it has here, the one in use first.
    public let addresses: [URL]

    public init(id: String, name: String, client: JellyfinClient, addresses: [URL] = []) {
        self.id = id
        self.name = name
        self.client = client
        self.addresses = [client.baseURL] + addresses.filter { $0 != client.baseURL }
    }
}

extension [SignedInServer] {
    /// Each server's name by its ID; the first wins where two share one.
    public var names: [String: String] { Dictionary(map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first }) }

    /// Whether pictures come from the same addresses, with the same sign-ins.
    func areAsked(as other: [SignedInServer]) -> Bool {
        elementsEqual(other) {
            $0.id == $1.id && $0.client.baseURL == $1.client.baseURL && $0.client.token == $1.client.token
        }
    }

    /// Whether `server` is used by the person who used it in `before`: Switch User can come while a server answers.
    public func hasSamePerson(as before: [SignedInServer], on server: String) -> Bool {
        func person(_ servers: [SignedInServer]) -> String? { servers.first { $0.id == server }?.client.userID }
        return person(self) == person(before)
    }

    /// Those that have their sign-in by now, held back in `before` until they had said who they are.
    public func signedIn(since before: [SignedInServer]) -> Set<String> {
        Set(
            filter { server in
                server.client.token != nil && before.contains { $0.id == server.id && $0.client.token == nil }
            }.map(\.id))
    }
}

extension [Account] {
    /// Each account's server name by its server's ID; the first wins where two share one.
    public var names: [String: String] { Dictionary(map { ($0.serverID, $0.serverName) }, uniquingKeysWith: { first, _ in first }) }
}
