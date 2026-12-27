import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinModels

/// Switch User with both on Trakt leaves the app signed in, as somebody else. Home hears of it by `onSignOut`: going by
/// `signedIn`, the iPhone kept the last person's watchlist.
@MainActor @Test func aSwitchBetweenTwoOnTraktTakesTheWatchlistOffHome() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let secret = Locked<String?>(nil)
    let trakt = TraktModel(app: testTraktApp, secret: { secret.value }, setSecret: { secret.value = $0 },
        transport: FakeTransport(TraktTestServer().handle), servers: { [] },
        defaults: try #require(testDefaults(suiteName: "trakt-switch-\(UUID())")), queueFolder: folder)
    let home = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")))
    trakt.onSignOut = { home.showWatchlist(nil, held: []) }
    for person in ["Sam", "Alex"] {
        await trakt.follow(person)
        #expect(await trakt.signIn(authenticate: approveTraktSignIn) == nil)
    }
    home.showWatchlist([TraktTitle(kind: .movie, title: "Low Tide", year: 2026, ids: TraktIDs(tmdb: 1))], held: [])
    #expect(home.watchlist.count == 1)
    await trakt.follow("Sam")
    #expect(trakt.signedIn && home.watchlist.isEmpty)

    // The line that does it is in the app itself, which these tests don't build.
    #expect(try lines(in: "../../../../App-iOS", skipping: nil) { $0.contains("trakt.onSignOut = ") }.count == 1)
}
