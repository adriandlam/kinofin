import Foundation

/// Only server IDs and Quick Connect codes travel in the QR; addresses are never trusted from a link.
public struct ApproveLink: Equatable, Sendable {
    public enum Kind: String, Sendable { case tv, tablet, phone, computer }
    public struct Code: Equatable, Sendable {
        public let serverID: String
        public let value: String

        public init?(serverID: String, value: String) {
            guard !serverID.isEmpty, value.utf8.count == 6, value.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            self.serverID = serverID
            self.value = value
        }
    }

    public let name: String
    public let kind: Kind?
    public let codes: [Code]

    public init(name: String?, kind: Kind?, codes: [Code]) {
        let cleaned = (name ?? "").unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) }
        let text = String(String.UnicodeScalarView(cleaned)).trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = text.isEmpty ? "another device" : String(text.prefix(40))
        self.kind = kind
        var seen = Set<String>()
        self.codes = codes.filter { seen.insert($0.serverID).inserted }
    }

    public init?(url: URL, signedInServerIDs: Set<String>) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            KinofinInfo.acceptsURLScheme(parts.scheme), parts.host == "approve", parts.user == nil, parts.password == nil,
            parts.port == nil, parts.path.isEmpty || parts.path == "/", parts.fragment == nil
        else { return nil }
        let query = parts.queryItems ?? []
        var seen = Set<String>()
        let codes = query.filter { $0.name == "code" }.compactMap { item -> Code? in
            guard let value = item.value, let colon = value.lastIndex(of: ":") else { return nil }
            let server = String(value[..<colon])
            guard seen.insert(server).inserted, signedInServerIDs.contains(server) else { return nil }
            return Code(serverID: server, value: String(value[value.index(after: colon)...]))
        }
        self.init(name: query.first { $0.name == "name" }?.value,
            kind: query.first { $0.name == "kind" }?.value.flatMap(Kind.init(rawValue:)), codes: codes)
    }

    public var url: URL {
        var parts = URLComponents()
        parts.scheme = KinofinInfo.urlScheme
        parts.host = "approve"
        parts.queryItems = [URLQueryItem(name: "name", value: name)]
            + (kind.map { [URLQueryItem(name: "kind", value: $0.rawValue)] } ?? [])
            + codes.map { URLQueryItem(name: "code", value: "\($0.serverID):\($0.value)") }
        return parts.url!
    }
}
