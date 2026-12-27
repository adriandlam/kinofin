import Foundation

extension JellyfinClient {
    struct SegmentPage: Decodable {
        let items: [MediaSegment]
        enum CodingKeys: String, CodingKey { case items = "Items" }
    }

    /// The item's intro, credits, recap and preview, as the server's segment providers found them.
    public func segments(itemID: String) async throws -> [MediaSegment] {
        let data = try await segmentsData(itemID: itemID)
        do {
            return try JellyfinJSON.decoder.decode(SegmentPage.self, from: data).items
        } catch {
            throw JellyfinError.decoding
        }
    }

    func segmentsData(itemID: String) async throws -> Data {
        try await exchange("GET", "/MediaSegments/\(segment(itemID))")
    }
}

extension JellyfinClient {
    /// A PGS subtitle track as it is in the file, parsed into what to draw when.
    public func pgsSubtitles(
        itemID: String, sourceID: String, index: Int, pause: Duration = .seconds(5)
    ) async throws -> [PGSDisplaySet] {
        let data = try await patientSubtitleData(
            itemID: itemID, sourceID: sourceID, index: index, fileExtension: "sup", pause: pause)
        return try await Task.detached(priority: .userInitiated) { try PGS.parse(data) }.value
    }

    /// A text track as a file of its own, in the format it is in.
    package func textSubtitle(
        _ track: MediaStream, itemID: String, sourceID: String, pause: Duration = .seconds(5)
    ) async throws -> (text: String, format: String) {
        guard let format = PlaybackDecision.textFormat(track) else { throw JellyfinError.decoding }
        let data = try await patientSubtitleData(
            itemID: itemID, sourceID: sourceID, index: track.index, fileExtension: format, pause: pause)
        return (String(decoding: data, as: UTF8.self), format)
    }

    /// True once the server has a text track at hand as a stream carries it (WebVTT), false when it says it can't.
    package func hasSubtitle(itemID: String, sourceID: String, index: Int, pause: Duration = .seconds(5)) async -> Bool {
        (try? await patientSubtitleData(
            itemID: itemID, sourceID: sourceID, index: index, fileExtension: "vtt", pause: pause)) != nil
    }

    /// The first time, the server takes the track out of the film with ffmpeg before sending a byte, which on a large
    /// file can take minutes. A proxy gives up on a server that is silent for a minute or two, which works on: it is
    /// asked again. Nine times, each pause twice the last, which is Jellyfin's own limit of half an hour behind a proxy
    /// that waits a minute. Past that it starts its reading over for every ask still waiting there, also one given up
    /// on here (10.11.11, 12.4): asked for as long as the film played, it read on for hours after.
    private func patientSubtitleData(
        itemID: String, sourceID: String, index: Int, fileExtension: String, pause: Duration
    ) async throws -> Data {
        for tries in 0..<9 {
            if tries > 0 { try await Task.sleep(for: pause * (1 << (tries - 1))) }
            do {
                return try await subtitleData(
                    itemID: itemID, sourceID: sourceID, index: index, fileExtension: fileExtension)
            } catch JellyfinError.unreachable, JellyfinError.server(status: 502...) {}
        }
        throw JellyfinError.unreachable
    }

    func subtitleData(itemID: String, sourceID: String, index: Int, fileExtension: String) async throws -> Data {
        let path = "/Videos/\(segment(itemID))/\(segment(sourceID))/Subtitles/\(index)/Stream.\(fileExtension)"
        return try await exchange("GET", path, timeout: 300)
    }
}

extension JellyfinClient {
    /// Watched or not, on this server. It saves a show's mark an episode at a time, which can take minutes for hundreds
    /// on a busy one. Given up after ten seconds, the mark was sent again at every refresh, and each time cleared what
    /// had been watched since. `date`: when it was watched, when that wasn't now.
    public func setPlayed(_ played: Bool, itemID: String, on date: Date? = nil) async throws {
        let (method, path) = (played ? "POST" : "DELETE", "/UserPlayedItems/\(segment(itemID))")
        let query = user + (date.map { [URLQueryItem(name: "datePlayed", value: $0.formatted(.iso8601))] } ?? [])
        _ = try await whileReachable { try await exchange(method, path, query: query, timeout: 300) }
    }

    /// Ends this device's session: the token stops working on the server.
    public func logout() async throws {
        _ = try await exchange("POST", "/Sessions/Logout")
    }

    /// A favourite or not, on this server.
    public func setFavorite(_ favorite: Bool, itemID: String) async throws {
        _ = try await exchange(favorite ? "POST" : "DELETE", "/UserFavoriteItems/\(segment(itemID))", query: user)
    }

    /// A position reached while the server couldn't be told (`StateChange.Kind.progress`), as one write. Dropped when
    /// the server knows of a later play, from another device. Only `.progress` is sent here.
    public func syncPosition(_ kind: StateChange.Kind, itemID: String) async throws {
        guard case .progress(let ticks, let at, let finished) = kind else { return }
        struct Update: Encodable, Sendable {
            let ticks: Int64
            let played: Bool?
            let lastPlayed: String?
            enum CodingKeys: String, CodingKey {
                case ticks = "PlaybackPositionTicks", played = "Played", lastPlayed = "LastPlayedDate"
            }
        }
        let path = "/UserItems/\(segment(itemID))/UserData"
        if let last = try await userData(itemID: itemID).lastPlayedDate, last > at { return }
        // A cleared position (`Kind.cleared`) leaves the date alone, as `clearResumePosition` does: nothing was played.
        let update = Update(ticks: finished ? 0 : ticks, played: finished ? true : nil,
            lastPlayed: finished || ticks > 0 ? at.formatted(.iso8601) : nil)
        _ = try await exchange("POST", path, query: user, body: update)
    }

    /// Undo of a mark made at `date`: back to `before`, unless it was played since. Watched or not goes the way a mark does,
    /// which Jellyfin's Trakt plugin listens to, and only where it changes; then the place and the date, which that takes off.
    public func restore(_ before: UserData, itemID: String, at date: Date) async throws {
        struct Update: Encodable, Sendable {
            let ticks: Int64
            let lastPlayed: String?
            enum CodingKeys: String, CodingKey { case ticks = "PlaybackPositionTicks", lastPlayed = "LastPlayedDate" }
        }
        let now = try await userData(itemID: itemID)
        guard !now.playedSince(date, over: before) else { return }
        if now.marked != before.marked { try await setPlayed(before.marked, itemID: itemID, on: before.marked ? before.lastPlayedDate : nil) }
        guard before.playbackPositionTicks > 0 || before.lastPlayedDate != nil else { return }
        _ = try await exchange("POST", "/UserItems/\(segment(itemID))/UserData", query: user,
            body: Update(ticks: before.playbackPositionTicks, lastPlayed: before.lastPlayedDate?.formatted(.iso8601)))
    }

    /// Where this person is in the title and when it was last played, as the server has it now.
    package func userData(itemID: String) async throws -> UserData {
        try await send("GET", "/UserItems/\(segment(itemID))/UserData", query: user)
    }

    /// Whether the server's owner lets this person download.
    package func allowsDownloads() async throws -> Bool {
        struct Me: Decodable {
            struct Policy: Decodable {
                let allows: Bool?
                enum CodingKeys: String, CodingKey { case allows = "EnableContentDownloading" }
            }
            let policy: Policy?
            enum CodingKeys: String, CodingKey { case policy = "Policy" }
        }
        let me: Me = try await send("GET", "/Users/Me")
        return me.policy?.allows ?? true
    }

    /// Whether a refusal lasts, asked of its server with a question it always answers for an account in good standing. A
    /// proxy says 404 to everything while the server is off, and Jellyfin 403 outside an account's hours or away from its
    /// home network: those pass. So does a login proxy's, in any of Jellyfin's words: it refuses what Jellyfin answers
    /// for anybody as well, until its headers are put right.
    package func stands(_ status: Int, server: String) async -> Bool {
        if status == 404 || !ServerAccess.headers(at: baseURL).isEmpty {
            guard (try? await publicInfo().id) == server else { return false }
        }
        guard status == 403 else { return true }
        return (try? await allowsDownloads()) != nil
    }

    /// The same for many titles at once, by ID; one the server no longer has is left out.
    package func userData(itemIDs: [String]) async throws -> [String: UserData] {
        var found: [String: UserData] = [:]
        // In pieces: the IDs go in the address, which servers and proxies cut off or refuse past a few kilobytes.
        for start in stride(from: 0, to: itemIDs.count, by: 100) {
            let page: ItemPage = try await send("GET", "/Items", query: user + [
                URLQueryItem(name: "ids", value: itemIDs[start...].prefix(100).joined(separator: ",")),
                URLQueryItem(name: "enableUserData", value: "true"), URLQueryItem(name: "enableImages", value: "false"),
            ])
            for item in page.items { found[item.id] = item.userData }
        }
        return found
    }

    public func clearResumePosition(itemID: String) async throws {
        _ = try await exchange("POST", "/UserItems/\(segment(itemID))/UserData", query: user,
            body: ["PlaybackPositionTicks": Int64(0)])
    }

    private var user: [URLQueryItem] { [URLQueryItem(name: "userId", value: userID)] }
}

extension JellyfinClient {
    /// Whether the active Trakt plugin is linked to this Jellyfin user. Its configuration is admin-only.
    public func traktPluginScrobbles() async -> Bool? {
        func field(_ key: String, in object: [String: Any]) -> Any? {
            object.first { $0.key.caseInsensitiveCompare(key) == .orderedSame }?.value
        }
        guard let userID else { return nil }
        let current = Self.normalizedTraktUserID(userID)
        guard !current.isEmpty, let data = try? await exchange("GET", "/Plugins"),
            let plugins = (try? JSONSerialization.jsonObject(with: data)) as? [Any]
        else { return nil }
        var missingFields = false
        var pluginID: String?
        for entry in plugins {
            guard let plugin = entry as? [String: Any], let name = field("Name", in: plugin) as? String else {
                missingFields = true
                continue
            }
            guard name.lowercased() == "trakt" else { continue }
            guard let status = field("Status", in: plugin) as? String else {
                missingFields = true
                continue
            }
            guard status.lowercased() == "active" else { continue }
            pluginID = field("Id", in: plugin) as? String
            guard let pluginID, !pluginID.isEmpty else { return nil }
            break
        }
        guard let pluginID else { return missingFields ? nil : false }
        guard let data = try? await exchange("GET", "/Plugins/\(segment(pluginID))/Configuration"),
            let config = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let users = field("TraktUsers", in: config) as? [Any]
        else { return nil }
        let linkedIDs = users.compactMap { entry -> String? in
            guard let user = entry as? [String: Any], let id = field("LinkedMbUserId", in: user) as? String else { return nil }
            let normalized = Self.normalizedTraktUserID(id)
            return normalized.isEmpty ? nil : normalized
        }
        if linkedIDs.contains(current) { return true }
        return linkedIDs.count == users.count ? false : nil
    }

    package static func normalizedTraktUserID(_ id: String) -> String {
        id.replacingOccurrences(of: "-", with: "").lowercased()
    }
}
