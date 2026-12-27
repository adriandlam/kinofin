import Foundation
import Testing

@testable import KinofinKit

@Test func syntheticCount() async throws {
    let library = SyntheticLibrary(count: 1000)
    #expect(library.movies.count == 1000)
    let posters = library.movies.compactMap { $0.image(.primary, maxWidth: 300) }
    #expect(Set(posters).count == 1000)
    // Served from memory: the transport never touches the network.
    let url = posters[0].url(baseURL: SyntheticLibrary.account.baseURL)
    let (data, response) = try await library.transport.send(URLRequest(url: url))
    #expect(response.statusCode == 200 && data.count > 0)
    let client = JellyfinClient(
        baseURL: SyntheticLibrary.account.baseURL, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: SyntheticLibrary.account.userID, transport: library.transport)
    let page = try await client.items(ItemQuery(types: ["Movie"], startIndex: 200))
    #expect(page.totalRecordCount == 1000 && page.items.count == 200 && page.items[0].id == library.movies[200].id)
    // It answers as itself when asked whether it is there: unanswered, it read as down and its grid stayed empty.
    #expect(try await client.publicInfo().id == SyntheticLibrary.account.serverID)
}
