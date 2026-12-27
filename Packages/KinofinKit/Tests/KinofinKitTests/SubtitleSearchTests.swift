import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@Test func subtitleSearchAndDownloadUseTheSelectedItemAndLanguage() async throws {
    let transport = FakeTransport { request in
        if request.httpMethod == "GET" {
            return (200, Data(#"[{"Id":"provider_track","Name":"English","ProviderName":"Provider","Format":"srt","IsHashMatch":true}]"#.utf8))
        }
        return (204, Data())
    }
    let client = JellyfinClient(baseURL: URL(string: "https://server.invalid")!, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"),
        token: "t", userID: "u", transport: transport)
    let results = try await client.searchSubtitles(itemID: "movie", language: "eng")
    #expect(results.count == 1 && results[0].isHashMatch == true)
    try await client.downloadSubtitle(itemID: "movie", subtitleID: results[0].id)
    #expect(transport.requests[0].url?.path == "/Items/movie/RemoteSearch/Subtitles/eng")
    #expect(transport.requests[1].httpMethod == "POST" && transport.requests[1].url?.path == "/Items/movie/RemoteSearch/Subtitles/provider_track")
}
