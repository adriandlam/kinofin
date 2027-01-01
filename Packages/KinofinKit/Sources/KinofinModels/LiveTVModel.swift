import Foundation
import KinofinKit
import Observation

/// Every server's TV channels and what is on them. One person's, as `LibraryPlaylists`: the next gets another of these.
/// Two servers with one channel list give their channels the same IDs, so everything here goes by server and ID.
@MainActor @Observable public final class LiveTVModel {
    private struct Key: Hashable { let server: String, channel: String }
    /// `says`: the answer it came in had a program for some channel.
    private struct Guide { let programs: [LiveProgram], says: Bool, askedAt: Date }

    /// By server, in its order.
    public private(set) var channels: [String: [LiveChannel]] = [:]
    public private(set) var loaded = false
    public private(set) var failed = false
    /// Raised when the rows on screen have to ask again.
    public private(set) var round = 0
    /// By server, whether its last answer had a program: a guess for the channels it hasn't been asked about yet.
    private var says: [String: Bool] = [:]
    private var guides: [Key: Guide] = [:]
    /// As the last `load` had them.
    @ObservationIgnored private var servers: [SignedInServer] = []
    @ObservationIgnored private var away: Set<String> = []
    /// The servers a load under way asks, and those that answered the last one.
    @ObservationIgnored private var asking: Set<String> = []
    @ObservationIgnored private var answered: Set<String> = []
    @ObservationIgnored private var loadedAt: Date?
    /// A load asked before a later one drops what it brings.
    @ObservationIgnored private var ticket = 0
    /// Channels whose programs are being asked for, and those whose question failed: scrolling asked a server that gives
    /// no answer again for each row that came in.
    @ObservationIgnored private var wanted: Set<Key> = []
    @ObservationIgnored private var missed: Set<Key> = []
    /// Raised where every question about programs starts again: what an older one brings is dropped.
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void

    public init(
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        (self.now, self.sleep) = (now, sleep)
    }

    /// Every answering server's channels; one that doesn't answer keeps those it had. Asked for again once five minutes
    /// old, as a grid, when a server that was away or silent is there, and with `force`. True when a server doesn't let
    /// this person watch any more.
    @discardableResult public func load(
        servers: [SignedInServer], failing: Set<String>, force: Bool = false
    ) async -> Bool {
        let known = Set(servers.map(\.id))
        let inReach = known.subtracting(failing)
        // Signed in again, or found at another address: as good as back.
        let isNew = servers.contains { server in
            guard inReach.contains(server.id), let old = self.servers.first(where: { $0.id == server.id }) else {
                return false
            }
            return TargetSessions.key(old.client) != TargetSessions.key(server.client)
        }
        let isBack = isNew || !inReach.isDisjoint(with: away)
        self.servers = servers
        // One no longer among them counts as away too: back within five minutes, it was taken for still answered.
        away = away.union(known).union(channels.keys).subtracting(inReach)
        // Signed out of, or without live TV now: gone before any other server has answered.
        if !known.isSuperset(of: channels.keys) { channels = channels.filter { known.contains($0.key) } }
        if force || isBack {
            // Marked as old, they stay on screen until the new ones are in.
            if force {
                guides = guides.mapValues { Guide(programs: $0.programs, says: $0.says, askedAt: .distantPast) }
            }
            (wanted, missed) = ([], [])
            turn += 1
            round += 1
        } else {
            guard asking.isEmpty || !inReach.isSubset(of: asking) else { return false }
            let isFresh = loadedAt.map { now().timeIntervalSince($0) < GridRules.freshFor } == true
            guard !isFresh || !inReach.isSubset(of: answered) else { return false }
        }

        ticket += 1
        let asked = ticket
        asking = inReach
        var refused = false
        func show(_ found: [String: Channels]) {
            guard asked == ticket else { return }
            for (server, answer) in found {
                if answer.refused { refused = true }
                if channels[server] != answer.list { channels[server] = answer.list }
            }
        }
        // Its own task: the page that asked takes its task along as it leaves the screen, which read as no server having
        // answered.
        let found = await Task {
            await BrowseSources.byServer(servers, skipping: failing, late: show) { await Self.channels(of: $0) }
        }.value
        guard asked == ticket else { return false }
        show(found)
        failed = found.isEmpty && !servers.isEmpty
        loaded = true
        // One without channels may still be looking for them: it is asked each time the page opens. Not one that
        // refused: Home is asked again for it, which would ask here again.
        answered = Set(found.filter { $1.refused || !$1.list.isEmpty }.keys)
        (asking, loadedAt) = ([], now())
        return refused
    }

    private struct Channels: Sendable { let list: [LiveChannel], refused: Bool }

    /// nil from a server that gave no answer. One that says 403 has taken the right to watch away: its channels go.
    private nonisolated static func channels(of server: SignedInServer) async -> Channels? {
        let list: [LiveChannel]?
        do { list = try await server.client.channels() } catch JellyfinError.server(status: 403) {
            return Channels(list: [], refused: true)
        } catch { list = nil }
        return list.map { Channels(list: $0, refused: false) }
    }

    /// The row is on screen: asks for the programs of its hundred channels, from now to three hours on, unless that has
    /// been done within the hour. No programs is an answer too.
    public func want(_ row: LiveTVRow) async {
        let server = row.serverID
        let key = Key(server: server, channel: row.channel.id)
        let from = now()
        guard !wanted.contains(key), !missed.contains(key), !away.contains(server),
            // Either way: a clock put right left what was asked for in the future, and nothing was asked until then.
            guides[key].map({ abs(from.timeIntervalSince($0.askedAt)) >= 3600 }) ?? true,
            let client = servers.first(where: { $0.id == server })?.client,
            let list = channels[server], let place = list.firstIndex(where: { $0.id == row.channel.id })
        else { return }
        let ids = list[(place / 100 * 100)...].prefix(100).map(\.id)
        let keys = ids.map { Key(server: server, channel: $0) }
        let asked = turn
        wanted.formUnion(keys)
        // Its own task, as above: a row that scrolls away takes its own along, and ninety-nine others wait for this.
        let found = await Task {
            try? await client.programs(channelIDs: ids, from: from, to: from.addingTimeInterval(3 * 3600))
        }.value
        guard asked == turn else { return }
        wanted.subtract(keys)
        guard let found else {
            missed.formUnion(keys)
            return askLater()
        }
        let says = found.contains { !$1.isEmpty }
        guides.merge(
            found.map { (Key(server: server, channel: $0), Guide(programs: $1, says: says, askedAt: from)) },
            uniquingKeysWith: { $1 })
        if self.says[server] != says { self.says[server] = says }
    }

    /// One wait for every question that failed meanwhile.
    private func askLater() {
        guard retry == nil else { return }
        retry = Task { [weak self, sleep] in
            try? await sleep(.seconds(300))
            guard let self else { return }
            retry = nil
            missed = []
            round += 1
        }
    }

    /// nil: not asked for yet, or no answer yet.
    public func programs(_ row: LiveTVRow) -> [LiveProgram]? {
        guides[Key(server: row.serverID, channel: row.channel.id)]?.programs
    }

    /// Whether the row is as tall as one with programs. Its own hundred's answer decides: with one for the whole server,
    /// a later hundred's made every row above it taller under the finger.
    public func keepsRoom(_ row: LiveTVRow) -> Bool {
        guides[Key(server: row.serverID, channel: row.channel.id)]?.says ?? says[row.serverID] ?? true
    }
}

/// A channel in one of the page's sections: a favorite is in two, each with its own ID.
public struct LiveTVRow: Identifiable, Hashable, Sendable {
    /// "favorites" or "all".
    public let section: String
    public let serverID: String
    /// Only where two servers have a channel of this name under one heading.
    public let serverName: String?
    public let channel: LiveChannel
    public var id: String { "\(section)/\(serverID)/\(channel.id)" }
    /// "Harbour News", or "Harbour News (Open Films)".
    public var title: String { serverName.map { "\(channel.item.name) (\($0))" } ?? channel.item.name }
    /// For Play, the menu and the heart. Never merged with another server's channel of the same ID.
    public var merged: MergedItem { MergedItem(serverID: serverID, item: channel.item) }

    public init(section: String, serverID: String, serverName: String?, channel: LiveChannel) {
        (self.section, self.serverID, self.serverName, self.channel) = (section, serverID, serverName, channel)
    }
}

public struct LiveTVSection: Identifiable, Sendable {
    public let id: String
    public let title: String?
    public let rows: [LiveTVRow]
}

/// What a row says beside the channel's name.
public struct LiveLine: Equatable, Sendable {
    /// The program that is on, and how far it has got. nil: none is known.
    public let on: String?
    public let fraction: Double?
    /// "8:30 PM  Weather", or "Ends at 8:30 PM" with no next one known.
    public let last: String?
    /// The next one's two parts, for the wide page's column.
    public let time: String?
    public let next: String?
    public let spoken: String
}

public enum LiveTVRules {
    /// The page's sections; while the field holds something, the one of what it finds. None: nothing found, or no
    /// channels. Every order is the servers' own.
    public static func sections(
        _ channels: [String: [LiveChannel]], servers: [SignedInServer], isFavorite: (LiveTVRow) -> Bool, find: String
    ) -> [LiveTVSection] {
        let all = servers.map { server in
            (
                server,
                (channels[server.id] ?? []).map {
                    LiveTVRow(section: "all", serverID: server.id, serverName: nil, channel: $0)
                }
            )
        }
        let rows = all.flatMap(\.1)
        let find = find.trimmingCharacters(in: .whitespacesAndNewlines)
        /// By servers, not by rows: one server's list can have a name several times, and there its own says nothing.
        func named(_ rows: [LiveTVRow], in section: String) -> [LiveTVRow] {
            let homes = Dictionary(grouping: rows, by: \.channel.item.name).mapValues { Set($0.map(\.serverID)).count }
            return rows.map { row in
                let isOnlyOne = homes[row.channel.item.name] == 1
                return LiveTVRow(
                    section: section, serverID: row.serverID,
                    serverName: isOnlyOne ? nil : servers.first { $0.id == row.serverID }?.name, channel: row.channel)
            }
        }
        if !find.isEmpty {
            let found = named(Self.found(find, in: rows), in: "all")
            return found.isEmpty ? [] : [LiveTVSection(id: "found", title: nil, rows: found)]
        }
        let favorites = named(rows.filter(isFavorite), in: "favorites")
        let rest = all.map { server, rows in
            LiveTVSection(
                id: server.id,
                title: servers.count > 1 ? server.name : favorites.isEmpty ? nil : String(localized: "Channels"),
                rows: rows)
        }
        return ([LiveTVSection(id: "favorites", title: String(localized: "Favorites"), rows: favorites)] + rest)
            .filter { !$0.rows.isEmpty }
    }

    /// Digits are the start of a number, the exact one first; anything else is part of a name.
    private static func found(_ find: String, in rows: [LiveTVRow]) -> [LiveTVRow] {
        guard find.allSatisfy({ $0.isNumber || $0 == "." }) else {
            return rows.filter { $0.channel.item.name.localizedStandardContains(find) }
        }
        let rows = rows.filter { $0.channel.number?.hasPrefix(find) == true }
        return rows.filter { $0.channel.number == find } + rows.filter { $0.channel.number != find }
    }

    public static func line(_ row: LiveTVRow, programs: [LiveProgram]?, isFavorite: Bool, at now: Date) -> LiveLine {
        let (on, next) = LiveProgram.onAndNext(programs ?? [], at: now)
        let time = next.map { LiveWords.time($0.start) }
        let last =
            next.flatMap { next in time.map { "\($0)  \(next.name)" } } ?? on.map { PlaybackClock.endsAt($0.end) }
        let name = row.channel.number.map { String(localized: "\(row.title), channel \($0)") } ?? row.title
        let spoken = [
            name, on.map { LiveWords.program($0, at: now) },
            next.map { String(localized: "Next at \(LiveWords.time($0.start)), \($0.name)") },
            isFavorite ? String(localized: "Favorite") : nil,
        ]
        return LiveLine(
            on: on?.name, fraction: on?.fraction(at: now), last: last, time: time, next: next?.name,
            spoken: spoken.compactMap { $0.map { $0 + "." } }.joined(separator: " "))
    }

    /// A server that hasn't said yet which channels it has. A page without any is about this one: "No Channels" said
    /// nothing of the server that has them and is away.
    public static func silent(_ channels: [String: [LiveChannel]], servers: [SignedInServer]) -> String? {
        servers.first { channels[$0.id] == nil }?.id
    }

    /// Whether a row has columns: the program and the next one beside the name, not under it.
    public static func isWide(_ width: Double, accessibilitySize: Bool) -> Bool { width >= 700 && !accessibilitySize }
}
