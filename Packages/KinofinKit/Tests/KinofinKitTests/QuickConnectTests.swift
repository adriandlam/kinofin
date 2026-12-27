import Foundation
@testable import KinofinKit
import KinofinTestSupport
import Testing

@Suite struct QuickConnectTests {
    @Test(arguments: [true, false]) func authorizingACodeUsesTheSignedInUserAndReturnsTheServersAnswer(approved: Bool) async throws {
        let server = FakeTransport { _ in (200, Data(String(approved).utf8)) }
        let identity = ClientIdentity(deviceID: "phone", deviceName: "Phone")
        let client = JellyfinClient(
            baseURL: URL(string: "https://jellyfin.example.com/jellyfin")!, identity: identity,
            token: "token", userID: "u1", transport: server)
        #expect(try await client.quickConnectAuthorize(code: "123456") == approved)
        let request = try #require(server.requests.first)
        #expect(request.httpMethod == "POST" && request.url?.path == "/jellyfin/QuickConnect/Authorize")
        #expect(request.url?.query == "code=123456" && request.httpBody == nil)
        #expect(request.value(forHTTPHeaderField: "Authorization") == identity.authorization(token: "token"))
    }

    @Test func aRefusedQuickConnectApprovalPropagatesTheAuthenticationError() async {
        let server = FakeTransport { _ in (401, Data()) }
        let client = JellyfinClient(
            baseURL: URL(string: "https://jellyfin.example.com")!,
            identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "token", transport: server)
        await #expect(throws: JellyfinError.unauthorized) { try await client.quickConnectAuthorize(code: "123456") }
    }
}
