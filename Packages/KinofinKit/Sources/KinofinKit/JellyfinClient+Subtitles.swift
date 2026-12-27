import Foundation

public struct RemoteSubtitle: Decodable, Identifiable, Sendable {
    public let id: String
    public let name: String?
    public let providerName: String?
    public let format: String?
    public let isHashMatch: Bool?
    enum CodingKeys: String, CodingKey {
        case id = "Id", name = "Name", providerName = "ProviderName", format = "Format", isHashMatch = "IsHashMatch"
    }
}

extension JellyfinClient {
    /// The server asks its subtitle providers one after another before it answers, and waits for the file as well.
    public func searchSubtitles(itemID: String, language: String) async throws -> [RemoteSubtitle] {
        try await send("GET", "/Items/\(segment(itemID))/RemoteSearch/Subtitles/\(segment(language))", patient: true)
    }
    public func downloadSubtitle(itemID: String, subtitleID: String) async throws {
        let path = "/Items/\(segment(itemID))/RemoteSearch/Subtitles/\(segment(subtitleID))"
        _ = try await whileReachable { try await exchange("POST", path, timeout: 60) }
    }
}
