import Foundation

public enum SortField: String, Codable, Sendable, CaseIterable {
    case dateAdded, title, year, rating, runtime

    var apiName: String {
        switch self {
        case .dateAdded: "DateCreated"
        case .title: "SortName"
        case .year: "ProductionYear"
        case .rating: "CommunityRating"
        case .runtime: "Runtime"
        }
    }
}

public enum ItemFilter: String, Codable, Sendable, CaseIterable {
    case all, unwatched, favorites
}

public struct ItemQuery: Hashable, Sendable {
    public var parentID: String?
    public var types: [ItemKind]
    public var sortBy: SortField = .dateAdded
    public var ascending = false
    public var filter: ItemFilter = .all
    public var startIndex = 0
    public var limit = 200
    /// Titles whose name matches, as the server's search does.
    public var searchTerm: String?
    /// Titles in any of these genres, and released in any of these years.
    public var genres: [String] = []
    public var years: [Int] = []
    /// Titles a person is in.
    public var personIDs: [String] = []
    /// False: only the parent's own children, folders among them, as Jellyfin's folder view lists them.
    public var recursive = true
    public var includeCounts = false
    public var identifiersOnly = false
    /// How many titles there are in all, for who reads a list to its end. The server looks through its library once more
    /// to count them. A search never asks: nobody goes by its total.
    public var wantsTotal = true
    /// What `renewed` asks for: only what the server saved since then, or what has a place in it, or what was played last
    /// first, whatever `sortBy` says.
    var savedSince: Date?
    var begunOnly = false
    var lastPlayedFirst = false

    public init(
        parentID: String? = nil, types: [ItemKind], sortBy: SortField = .dateAdded, ascending: Bool = false,
        filter: ItemFilter = .all, startIndex: Int = 0, limit: Int = 200, searchTerm: String? = nil,
        genres: [String] = [], years: [Int] = [], recursive: Bool = true
    ) {
        self.recursive = recursive
        self.searchTerm = searchTerm
        self.genres = genres
        self.years = years
        self.parentID = parentID
        self.types = types
        self.sortBy = sortBy
        self.ascending = ascending
        self.filter = filter
        self.startIndex = startIndex
        self.limit = limit
    }
}

extension JellyfinClient {
    /// Sent with every list: user data, the fields the app reads, and only the image kinds it draws. The shape of each
    /// title's own picture is one of them: without it the iPhone asks for a frame as small as a poster, and it is soft.
    var listQuery: [URLQueryItem] {
        let fields = "ProviderIds,Overview,Genres,DateCreated,DateLastMediaAdded,PrimaryImageAspectRatio,RemoteTrailers"
        return [
            URLQueryItem(name: "userId", value: userID),
            URLQueryItem(name: "enableUserData", value: "true"),
            URLQueryItem(name: "fields", value: fields),
            URLQueryItem(name: "enableImageTypes", value: "Primary,Backdrop,Logo,Thumb"),
        ]
    }

    public func views() async throws -> [BaseItem] {
        let page: ItemPage = try await send("GET", "/UserViews", query: [URLQueryItem(name: "userId", value: userID)])
        return page.items
    }

    public func items(_ q: ItemQuery) async throws -> ItemPage {
        let fields = q.identifiersOnly ? [
            URLQueryItem(name: "userId", value: userID), URLQueryItem(name: "enableImages", value: "false"),
            URLQueryItem(name: "enableUserData", value: "false"),
        ] : listQuery.map { field in
            guard field.name == "fields" else { return field }
            let more = ",SortName" + (q.includeCounts ? ",ChildCount,RecursiveItemCount" : "")
            return URLQueryItem(name: "fields", value: (field.value ?? "") + more)
        }
        var query = fields + [
            URLQueryItem(name: "recursive", value: q.recursive ? "true" : "false"),
                URLQueryItem(name: "sortBy", value: q.lastPlayedFirst ? "DatePlayed" : q.sortBy.apiName),
                URLQueryItem(name: "sortOrder", value: q.ascending && !q.lastPlayedFirst ? "Ascending" : "Descending"),
            URLQueryItem(name: "startIndex", value: String(q.startIndex)),
            URLQueryItem(name: "limit", value: String(q.limit)),
            // A server set to group films into collections lists each collection in place of its films. They have a
            // page of their own here, and Movies, search and Trakt need every film.
            URLQueryItem(name: "collapseBoxSetItems", value: "false"),
        ]
        if !q.types.isEmpty { query.append(URLQueryItem(name: "includeItemTypes", value: q.types.map(\.rawValue).joined(separator: ","))) }
        if let parent = q.parentID { query.append(URLQueryItem(name: "parentId", value: parent)) }
        if let term = q.searchTerm { query.append(URLQueryItem(name: "searchTerm", value: term)) }
        if !q.wantsTotal || q.searchTerm != nil { query.append(URLQueryItem(name: "enableTotalRecordCount", value: "false")) }
        if !q.genres.isEmpty { query.append(URLQueryItem(name: "genres", value: q.genres.joined(separator: "|"))) }
        if !q.personIDs.isEmpty { query.append(URLQueryItem(name: "personIds", value: q.personIDs.joined(separator: ","))) }
        if !q.years.isEmpty { query.append(URLQueryItem(name: "years", value: q.years.map(String.init).joined(separator: ","))) }
        if let since = q.savedSince {
            query.append(URLQueryItem(name: "minDateLastSaved", value: since.formatted(.iso8601)))
        }
        switch q.filter {
        case .all: if q.begunOnly { query.append(URLQueryItem(name: "filters", value: "IsResumable")) }
        case .unwatched: query.append(URLQueryItem(name: "filters", value: "IsUnplayed"))
        case .favorites: query.append(URLQueryItem(name: "filters", value: "IsFavorite"))
        }
        // A search is typed: what it can't have in ten seconds nobody waits for.
        return try await send("GET", "/Items", query: query, patient: q.searchTerm == nil)
    }

    /// `held`, all the films this server listed for `query` at `since`, as they are now: five small questions in place of
    /// the whole list, which for 19,508 films was 98 pages, 7.9 MB and 18 seconds. Those played last and those saved since
    /// come as they are now, and so does what is a favourite. The server's own numbers are the proof: as many films, as many
    /// favourites and unwatched ones, as many with a place in them. nil when one of them says otherwise, or when too much
    /// has changed: a film is gone, or was marked on another device in a way that these don't show.
    public func renewed(_ held: [BaseItem], for query: ItemQuery, since: Date) async throws -> [BaseItem]? {
        // A day more, as a server's clock or time zone can be wrong.
        let since = since - 86_400
        func asking(_ change: (inout ItemQuery) -> Void) -> ItemQuery {
            var asked = query
            change(&asked)
            return asked
        }
        let played = asking { ($0.lastPlayedFirst, $0.limit) = (true, 30) }
        let saved = asking { $0.savedSince = since }
        let favorite = asking { ($0.filter, $0.identifiersOnly, $0.limit) = (.favorites, true, 1_000) }
        let unwatched = asking { ($0.filter, $0.limit) = (.unwatched, 0) }
        let begun = asking { ($0.begunOnly, $0.limit) = (true, 0) }
        async let lastPlayed = items(played)
        async let lastSaved = items(saved)
        async let favorites = items(favorite)
        async let unseen = items(unwatched)
        async let open = items(begun)
        let (last, new, loved) = try await (lastPlayed, lastSaved, favorites)
        let (unwatchedCount, begunCount) = try await (unseen.totalRecordCount, open.totalRecordCount)
        guard new.items.count == new.totalRecordCount, loved.items.count == loved.totalRecordCount,
            last.items.count < played.limit || (last.items.last?.userData?.lastPlayedDate ?? .distantPast) < since
        else { return nil }
        var films = held
        var places = Dictionary(held.indices.map { (held[$0].id, $0) }, uniquingKeysWith: { first, _ in first })
        for film in new.items + last.items {
            if let place = places[film.id] {
                films[place] = film
            } else {
                places[film.id] = films.count
                films.append(film)
            }
        }
        let hearts = Set(loved.items.map(\.id))
        for i in films.indices where films[i].userData?.isFavorite != hearts.contains(films[i].id) {
            films[i].userData?.isFavorite.toggle()
        }
        guard films.count == last.totalRecordCount,
            films.count(where: { $0.userData?.isFavorite == true }) == loved.totalRecordCount,
            films.count(where: { $0.userData?.marked != true }) == unwatchedCount,
            films.count(where: { ($0.userData?.playbackPositionTicks ?? 0) > 0 }) == begunCount
        else { return nil }
        return films
    }

    public func resume(limit: Int) async throws -> [BaseItem] {
        let page: ItemPage = try await send(
            "GET", "/UserItems/Resume",
            query: listQuery + [
                URLQueryItem(name: "mediaTypes", value: "Video"), URLQueryItem(name: "limit", value: String(limit)),
                URLQueryItem(name: "enableTotalRecordCount", value: "false"),
            ])
        return page.items
    }

    /// Asks for no total, which nobody reads: for that Jellyfin 10 looks up the next episode of every show ever watched,
    /// not only of these. With 300 shows it took 0.3 s in place of 0.03 (10.11.11).
    public func nextUp(limit: Int) async throws -> [BaseItem] {
        let page: ItemPage = try await send(
            "GET", "/Shows/NextUp",
            query: listQuery + [
                URLQueryItem(name: "limit", value: String(limit)),
                URLQueryItem(name: "enableTotalRecordCount", value: "false"),
            ], patient: true)
        return page.items
    }

    /// `type`: only these, from a library of several kinds; its own kind decides otherwise.
    /// The unwatched and the watched, `limit` of each: asked for neither, the server leaves the watched out unless a
    /// setting of the person's there says otherwise. Hide Watched in Recently Added is the app's to do.
    /// `whole`: what the caller makes of them, in their order, before the old ones among the watched go. Only its show
    /// knows when a season's newest episode came.
    public func latest(
        parentID: String, limit: Int, type: ItemKind? = nil,
        whole: @Sendable ([BaseItem]) async -> [BaseItem] = { $0 }
    ) async throws -> [BaseItem] {
        func list(played: Bool) async throws -> [BaseItem] {
            let list: ItemList = try await send(
                "GET", "/Items/Latest",
                query: listQuery + [
                    URLQueryItem(name: "parentId", value: parentID), URLQueryItem(name: "limit", value: String(limit)),
                    URLQueryItem(name: "isPlayed", value: played ? "true" : "false"),
                ] + (type.map { [URLQueryItem(name: "includeItemTypes", value: $0.rawValue)] } ?? []), patient: true)
            // Several new episodes come as their show, or from Jellyfin 12 as their season, dated when the server first
            // saw that one. 10 also gives how many are new for its number of seasons, and 0 for a film. A show says
            // when its newest episode came, on 10.10 late or with the year 1. The list is newest first, so each is also
            // at least as new as the next title that came by itself, which is all there is to know of a season. Not as
            // the next show: that one's newest may be watched, and an older one what put it here.
            var items = list.items
            var next: Date?
            for index in items.indices.reversed() {
                items[index].childCount = nil
                switch items[index].type {
                case .series:
                    let newest = [items[index].dateLastMediaAdded, next].compactMap(\.self).max()
                    if let newest, newest > .distantPast { items[index].dateCreated = newest }
                case .season: items[index].dateCreated = next
                default: next = items[index].dateCreated
                }
            }
            return items
        }
        async let watched = list(played: true)
        let unwatched = try await list(played: false)
        let listed = Set(unwatched.map(\.id))
        // ponytail: `whole` also asks for the shows of watched episodes that are cut right after, 20 at most: 1 ms each
        // on 10.11, nothing on 12. Cutting those that came by themselves first is the upgrade if a server is slow.
        let all = await whole(unwatched + (try await watched).filter { !listed.contains($0.id) })
        // A full list goes back only so far: watched ones from before that would stand next to it as if nothing had
        // been added between.
        guard unwatched.count >= limit, let since = all.prefix(limit).compactMap(\.dateCreated).min() else {
            return all
        }
        return all.filter { ($0.dateCreated ?? since) >= since }
    }

    /// Several items at once, as lists have them; none asked for is no request.
    public func items(ids: [String]) async throws -> [BaseItem] {
        guard !ids.isEmpty else { return [] }
        let page: ItemPage = try await send(
            "GET", "/Items", query: listQuery + [
                URLQueryItem(name: "ids", value: ids.joined(separator: ",")),
                // Older servers do not infer a recursive search from the filter.
                URLQueryItem(name: "recursive", value: "true"),
            ])
        return page.items
    }

    public func item(id: String) async throws -> BaseItem {
        let whole: WholeItem = try await send(
            "GET", "/Items/\(segment(id))", query: [URLQueryItem(name: "userId", value: userID)])
        return whole.item
    }

    public func seasons(seriesID: String) async throws -> [BaseItem] {
        let page: ItemPage = try await send("GET", "/Shows/\(segment(seriesID))/Seasons", query: listQuery)
        return page.items
    }

    /// A title's extras: its trailers kept on the server, then its special features (behind the scenes, deleted
    /// scenes and the like).
    public func extras(itemID: String) async throws -> [BaseItem] {
        let query = [URLQueryItem(name: "userId", value: userID)]
        async let trailers: [BaseItem] = send("GET", "/Items/\(segment(itemID))/LocalTrailers", query: query)
        async let features: [BaseItem] = send("GET", "/Items/\(segment(itemID))/SpecialFeatures", query: query)
        return try await trailers + features
    }

    /// One season's episodes, or with no season every episode of the show, leaving out those the server has no file
    /// for, which it adds for someone who shows missing episodes: nothing here could play them. `files`: with their
    /// media sources (sizes, paths), for downloading them.
    public func episodes(seriesID: String, seasonID: String? = nil, files: Bool = false) async throws -> [BaseItem] {
        let season = seasonID.map { [URLQueryItem(name: "seasonId", value: $0)] } ?? []
        let filed = [URLQueryItem(name: "isMissing", value: "false")]
        let query = listQuery.map { q in
            files && q.name == "fields" ? URLQueryItem(name: "fields", value: (q.value ?? "") + ",MediaSources") : q
        }
        let page: ItemPage = try await send(
            "GET", "/Shows/\(segment(seriesID))/Episodes", query: query + filed + season, patient: true)
        return page.items
    }
}

/// One of the server's recommendation rows: "Because You Watched" this, these.
public struct Recommendation: Decodable, Sendable {
    public let baselineItemName: String?
    public let recommendationType: String?
    public let items: [BaseItem]

    enum CodingKeys: String, CodingKey {
        case baselineItemName = "BaselineItemName", recommendationType = "RecommendationType", items = "Items"
    }
}

extension JellyfinClient {
    /// The genres of this server's titles of `types`, by name.
    public func genres(types: [ItemKind], parentID: String? = nil) async throws -> [String] {
        let parent = parentID.map { [URLQueryItem(name: "parentId", value: $0)] } ?? []
        let page: ItemPage = try await send(
            "GET", "/Genres",
            query: [
                URLQueryItem(name: "userId", value: userID), URLQueryItem(name: "includeItemTypes", value: types.map(\.rawValue).joined(separator: ",")),
                URLQueryItem(name: "recursive", value: "true"), URLQueryItem(name: "sortBy", value: "SortName"),
            ] + parent)
        return page.items.map(\.name)
    }

    public func similarItems(id: String, limit: Int = 12) async throws -> [BaseItem] {
        let page: ItemPage = try await send("GET", "/Items/\(segment(id))/Similar",
            query: listQuery.filter { $0.name == "userId" || $0.name == "fields" } +
                [URLQueryItem(name: "limit", value: String(limit))])
        return page.items
    }

    /// Titles like the ones watched lately, a row per watched title.
    public func recommendations(limit: Int) async throws -> [Recommendation] {
        try await send(
            "GET", "/Movies/Recommendations",
            query: listQuery.filter { $0.name != "userId" } + [
                URLQueryItem(name: "userId", value: userID), URLQueryItem(name: "categoryLimit", value: "4"),
                URLQueryItem(name: "itemLimit", value: String(limit)),
            ])
    }
}

extension JellyfinClient {
    /// The title's page in Jellyfin's own web app, for Share and Open in Jellyfin.
    public func webURL(itemID: String, serverID: String) -> URL {
        let id = itemID.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? itemID
        let server = serverID.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? serverID
        let path = "/web/#/details?id=\(id)&serverId=\(server)"
        return URL(string: ServerAddress.appendingPath(path, to: baseURL.absoluteString))!
    }

    /// The file as it is, for Open With: another player reads it straight from the server. The token rides in the URL,
    /// as every external player needs it to.
    public func streamURL(itemID: String, sourceID: String?) -> URL? {
        Self.streamURL(baseURL: baseURL, itemID: itemID, sourceID: sourceID,
            query: [URLQueryItem(name: "ApiKey", value: token)])
    }

    static func streamURL(baseURL: URL, itemID: String, sourceID: String?, query: [URLQueryItem]) -> URL? {
        guard var c = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return nil }
        let path = "/Videos/\(ImageRef.pathSegment(itemID))/stream"
        c.percentEncodedPath = ServerAddress.appendingPath(path, to: c.percentEncodedPath)
        c.queryItems = [URLQueryItem(name: "static", value: "true")]
            + (sourceID.map { [URLQueryItem(name: "mediaSourceId", value: $0)] } ?? [])
            + query
        return c.url
    }

    /// Asks for one byte of a film, for its disk to be running by the time Play is pressed. In home servers a disk stops
    /// after ten to thirty minutes, and takes 6 to 20 s to run again: the film waited for that. The byte is from the middle
    /// of what is still to be seen: its beginning and the part last watched may be in the server's memory, and the disk
    /// would sleep on.
    package func wakeDisk(of copy: PlayableCopy, watched ticks: Int64?) async {
        guard let size = copy.source.size, size > 0, var request = fileRequest(for: copy), await isThere()
        else { return }
        let seen = copy.source.runTimeTicks.map { $0 > 0 ? min(Double(ticks ?? 0) / Double($0), 1) : 0 } ?? 0
        let place = min(Int64(Double(size) * (1 + seen) / 2), size - 1)
        request.setValue("bytes=\(place)-\(place)", forHTTPHeaderField: "Range")
        // As long as the disk may need.
        request.timeoutInterval = 60
        // A proxy that knows no ranges would send the whole film.
        _ = try? await transport.send(request) { head, _ in head }
    }

    /// The film as the file it is.
    private func fileRequest(for copy: PlayableCopy) -> URLRequest? {
        try? request(
            "GET", "/Videos/\(segment(copy.itemID))/stream",
            query: [
                URLQueryItem(name: "static", value: "true"), URLQueryItem(name: "mediaSourceId", value: copy.source.id),
            ])
    }

    /// 8 KB of the film from `place` on, which come in one round trip, and how large all of it is. nil from a server that
    /// gives anything but that part of it, or sends the question on.
    package func part(of copy: PlayableCopy, from place: Int64) async -> (data: Data, size: Int64)? {
        guard var request = fileRequest(for: copy), await isThere() else { return nil }
        request.setValue("bytes=\(place)-\(place + 8191)", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        // One that knows no ranges would send the whole film, and may not say how long it is. An answer of the length
        // asked for ends by itself, and leaves the connection for the next part.
        guard let (data, answer) = try? await transport.send(request, whole: { $1 == 8192 ? nil : $0 }),
            answer.statusCode == 206, answer.url == request.url,
            let said = answer.value(forHTTPHeaderField: "Content-Range")?.wholeMatch(of: /bytes (\d+)-\d+\/(\d+)/),
            Int64(said.1) == place, let size = Int64(said.2)
        else { return nil }
        return (data, size)
    }

    func pictureData(_ ref: ImageRef) async throws -> Data {
        let (data, response) = try await transport.send(URLRequest(url: ref.url(baseURL: baseURL)))
        guard response.statusCode == 200 else { throw JellyfinError.server(status: response.statusCode) }
        return data
    }
}

extension JellyfinClient {
    /// The user's video playlists by name, or those whose name matches `term`. A music one is left out: Kinofin plays
    /// no music.
    public func playlists(includeCounts: Bool = false, term: String? = nil) async throws -> [BaseItem] {
        var query = ItemQuery(types: [.playlist], sortBy: .title, ascending: true, searchTerm: term)
        query.includeCounts = includeCounts
        return try await items(query).items.filter { $0.mediaType != "Audio" }
    }

    /// A playlist's items in its own order.
    public func playlistItems(playlistID: String) async throws -> [BaseItem] {
        let page: ItemPage = try await send("GET", "/Playlists/\(segment(playlistID))/Items", query: listQuery)
        return page.items
    }

    private struct Created: Decodable {
        let id: String
        enum CodingKeys: String, CodingKey { case id = "Id" }
    }

    /// A new playlist holding `itemIDs`; its ID.
    public func createPlaylist(name: String, itemIDs: [String]) async throws -> String {
        struct Body: Encodable, Sendable {
            let name: String, ids: [String], userID: String?, mediaType = "Video"
            /// Unless it is told, the server shows a new playlist to everybody who has an account there.
            let isPublic = false
            enum CodingKeys: String, CodingKey {
                case name = "Name"
                case ids = "Ids"
                case userID = "UserId"
                case mediaType = "MediaType"
                case isPublic = "IsPublic"
            }
        }
        let created: Created = try await send("POST", "/Playlists", body: Body(name: name, ids: itemIDs, userID: userID))
        return created.id
    }

    public func addToPlaylist(playlistID: String, itemIDs: [String]) async throws {
        _ = try await exchange(
            "POST", "/Playlists/\(segment(playlistID))/Items",
            query: [URLQueryItem(name: "ids", value: itemIDs.joined(separator: ",")), URLQueryItem(name: "userId", value: userID)])
    }

    /// Renames a playlist; its items and who shares it stay as they are (fields left out are left alone).
    public func renamePlaylist(playlistID: String, name: String) async throws {
        struct Body: Encodable, Sendable {
            let name: String
            enum CodingKeys: String, CodingKey { case name = "Name" }
        }
        _ = try await exchange("POST", "/Playlists/\(segment(playlistID))", body: Body(name: name))
    }

    /// Deletes a playlist itself, not the titles in it.
    public func deletePlaylist(playlistID: String) async throws {
        _ = try await exchange("DELETE", "/Items/\(segment(playlistID))")
    }

    /// `entryIDs` are the items' `playlistItemID`s: one title can be in a playlist twice.
    public func removeFromPlaylist(playlistID: String, entryIDs: [String]) async throws {
        _ = try await exchange(
            "DELETE", "/Playlists/\(segment(playlistID))/Items",
            query: [URLQueryItem(name: "entryIds", value: entryIDs.joined(separator: ","))])
    }
}
