import Foundation
import KinofinKit
import Synchronization
import Testing

public let testTraktApp = TraktApp(clientID: "CID", redirectURI: "kinofin://trakt")!
public let testTraktHome = Account(
    serverID: "s1", serverName: "home", baseURL: URL(string: "https://a.example.com")!, userID: "u1", userName: "alex",
    primaryImageTag: nil)
public let testTraktEdinburgh = Account(
    serverID: "s2", serverName: "edinburgh", baseURL: URL(string: "https://b.example.com")!, userID: "u9", userName: "alex",
    primaryImageTag: nil)

private func page(_ items: [BaseItem]) -> Data {
    try! JSONSerialization.data(withJSONObject: [
        "Items": try! JSONSerialization.jsonObject(with: JSONEncoder().encode(items)), "TotalRecordCount": items.count,
    ])
}

public func traktTestItem(_ id: String, _ name: String, _ type: String, server: String, ids: [String: String]) -> BaseItem {
    var item = BaseItem(id: id, name: name, serverID: server, type: ItemKind(rawValue: type))
    item.providerIDs = ids
    item.productionYear = 2026
    return item
}

/// Trakt and two servers: the movie is only on edinburgh, the show only on home; a third title is on neither.
public final class TraktTestServer: @unchecked Sendable {
    public let trakt = Mutex<[String: (Int, String)]>([:])
    public let traktDown = Mutex(false)
    public let plugin = Mutex<Int>(403)
    public init() {}

    public func handle(_ request: URLRequest) throws -> (Int, Data) {
        let url = request.url!
        if url.host()?.hasSuffix("trakt.tv") == true {
            if traktDown.withLock({ $0 }) { throw JellyfinError.unreachable }
            let canned = trakt.withLock { $0[url.path] }
            if let canned { return (canned.0, Data(canned.1.utf8)) }
            switch url.path {
            case "/oauth/token":
                return (200, Data(#"{"access_token":"A","refresh_token":"R","expires_in":604800,"created_at":4000000000}"#.utf8))
            case "/users/settings": return (200, Data(#"{"user":{"username":"traktfan"}}"#.utf8))
            case "/sync/watchlist":
                return (200, Data("""
                    [{"type":"movie","movie":{"title":"The Long Voyage","year":2026,"ids":{"trakt":1,"slug":"the-long-voyage","tmdb":1001}}},
                     {"type":"show","show":{"title":"Harbour Lights","year":2024,"ids":{"trakt":2,"tvdb":2001}}},
                     {"type":"movie","movie":{"title":"Unseen Shore","year":2027,"ids":{"trakt":3,"slug":"unseen-shore","tmdb":3003}}}]
                    """.utf8))
            case "/sync/ratings/movies": return (200, Data("[]".utf8))
            case "/sync/ratings/shows":
                let show = #"{"title":"Harbour Lights","ids":{"trakt":2,"tvdb":2001}}"#
                return (200, Data(#"[{"rating":9,"type":"show","show":\#(show)}]"#.utf8))
            default: return (201, Data("{}".utf8))
            }
        }
        if url.host() == "seerr.example.com" {
            return (200, Data(#"{"id":3003,"title":"Unseen Shore","releaseDate":"2027-03-01","posterPath":"/p.jpg","mediaInfo":{"status":2,"requests":[{"id":5,"status":2}]}}"#.utf8))
        }
        let server = url.host() == "a.example.com" ? "s1" : "s2"
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let types = query.first { $0.name == "includeItemTypes" }?.value
        switch url.path {
        case "/Plugins": return (plugin.withLock { $0 }, Data(#"[{"Name":"Trakt","Status":"Active","Id":"plugin"}]"#.utf8))
        case "/Plugins/plugin/Configuration": return (200, Data(#"{"TraktUsers":[{"LinkedMbUserId":"u1"}]}"#.utf8))
        case "/Items" where types == "Movie":
            return (200, page(server == "s2" ? [traktTestItem("m1", "The Long Voyage", "Movie", server: "s2", ids: ["Tmdb": "1001"])] : []))
        case "/Items" where types == "Series":
            return (200, page(server == "s1" ? [traktTestItem("t1", "Harbour Lights", "Series", server: "s1", ids: ["Tvdb": "2001"])] : []))
        case "/Items/t1": return (200, try JSONEncoder().encode(traktTestItem("t1", "Harbour Lights", "Series", server: "s1", ids: ["Tvdb": "2001", "Imdb": "tt2001"])))
        default: return (404, Data())
        }
    }
}

/// The sign-in page Trakt is asked for, answered as Trakt would: back to kinofin://trakt with the code and our state.
public func approveTraktSignIn(_ url: URL, _ scheme: String) throws -> URL {
    #expect(scheme == "kinofin")
    let state = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "state" }?.value ?? ""
    return URL(string: "kinofin://trakt?code=C1&state=\(state)")!
}

