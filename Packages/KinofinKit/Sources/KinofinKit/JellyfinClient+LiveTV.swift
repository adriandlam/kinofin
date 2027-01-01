import Foundation

/// A TV channel as its server lists it.
public struct LiveChannel: Hashable, Identifiable, Sendable {
    public let item: BaseItem
    /// "2.1" as well as "2".
    public let number: String?
    public var id: String { item.id }

    public init(item: BaseItem, number: String?) {
        self.item = item
        self.number = number
    }
}

/// What a channel shows from `start` to `end`.
public struct LiveProgram: Hashable, Sendable {
    public let channelID: String
    public let name: String
    public let start: Date
    public let end: Date

    public init(channelID: String, name: String, start: Date, end: Date) {
        self.channelID = channelID
        self.name = name
        self.start = start
        self.end = end
    }

    /// `programs` of one channel by their start, as the server sorts them. On: the last that has started and not ended,
    /// as guides overlap. Next: the first that is still to start.
    public static func onAndNext(_ programs: [LiveProgram], at now: Date) -> (on: LiveProgram?, next: LiveProgram?) {
        (programs.last { $0.start <= now && now < $0.end }, programs.first { $0.start > now })
    }

    /// How far it has got, 0 to 1.
    public func fraction(at now: Date) -> Double {
        let length = end.timeIntervalSince(start)
        guard length > 0 else { return now < start ? 0 : 1 }
        return min(max(now.timeIntervalSince(start) / length, 0), 1)
    }
}

extension JellyfinClient {
    /// Read entry by entry, as `ItemList` is: one channel without a name must not hide the others, and a list with none
    /// that can be read isn't one of channels.
    private struct ChannelPage: Decodable {
        struct Entry: Decodable {
            let channel: LiveChannel?
            let isRadio: Bool

            enum CodingKeys: String, CodingKey {
                case number = "ChannelNumber"
                case type = "ChannelType"
            }

            init(from decoder: any Decoder) throws {
                let c = try? decoder.container(keyedBy: CodingKeys.self)
                let number = try? c?.decodeIfPresent(String.self, forKey: .number)
                channel = (try? BaseItem(from: decoder)).map { LiveChannel(item: $0, number: number) }
                isRadio = (try? c?.decodeIfPresent(String.self, forKey: .type)) == "Radio"
            }
        }
        let entries: [Entry]
        let total: Int
        enum CodingKeys: String, CodingKey {
            case entries = "Items"
            case total = "TotalRecordCount"
        }
    }

    /// Every channel this person may watch, in the server's order. Radio is left out where the server tells it apart: a
    /// station from an M3U list arrives as TV.
    public func channels() async throws -> [LiveChannel] {
        var channels: [LiveChannel] = []
        var asked = 0
        var canBeRead = false
        while true {
            let page: ChannelPage = try await send(
                "GET", "/LiveTv/Channels",
                query: [
                    URLQueryItem(name: "userId", value: userID),
                    // `programs` asks for them, a few channels at a time: the server looks each one's up.
                    URLQueryItem(name: "addCurrentProgram", value: "false"),
                    URLQueryItem(name: "enableImageTypes", value: "Primary"),
                    URLQueryItem(name: "imageTypeLimit", value: "1"),
                    URLQueryItem(name: "startIndex", value: String(asked)),
                    URLQueryItem(name: "limit", value: "500"),
                ], patient: true)
            canBeRead = canBeRead || page.entries.contains { $0.channel != nil }
            channels += page.entries.filter { !$0.isRadio }.compactMap(\.channel)
            asked += page.entries.count
            // The total can say more than there is: channels go while they are being asked for.
            guard page.entries.isEmpty || asked >= page.total else { continue }
            guard asked == 0 || canBeRead else { throw JellyfinError.decoding }
            return channels
        }
    }

    private struct ProgramsRequest: Encodable, Sendable {
        let userID: String?
        let channelIDs: [String]
        let minEndDate: String
        let maxStartDate: String
        let sortBy = ["StartDate"]
        let enableImages = false
        let enableUserData = false
        let enableTotalRecordCount = false

        enum CodingKeys: String, CodingKey {
            case userID = "UserId"
            case channelIDs = "ChannelIds"
            case minEndDate = "MinEndDate"
            case maxStartDate = "MaxStartDate"
            case sortBy = "SortBy"
            case enableImages = "EnableImages"
            case enableUserData = "EnableUserData"
            case enableTotalRecordCount = "EnableTotalRecordCount"
        }
    }

    private struct ProgramList: Decodable {
        /// nil for one that can't be read, or has no start or end: nothing says when it is on.
        struct Entry: Decodable {
            let program: LiveProgram?

            enum CodingKeys: String, CodingKey {
                case channelID = "ChannelId"
                case name = "Name"
                case start = "StartDate"
                case end = "EndDate"
            }

            init(from decoder: any Decoder) throws {
                program = try? {
                    let c = try decoder.container(keyedBy: CodingKeys.self)
                    return try LiveProgram(
                        channelID: c.decode(String.self, forKey: .channelID),
                        name: c.decode(String.self, forKey: .name),
                        start: c.decode(Date.self, forKey: .start), end: c.decode(Date.self, forKey: .end))
                }()
            }
        }
        let entries: [Entry]
        enum CodingKeys: String, CodingKey {
            case entries = "Items"
        }
    }

    /// What these channels show between the two dates, by channel and start. One without a guide has an empty list.
    public func programs(channelIDs: [String], from: Date, to: Date) async throws -> [String: [LiveProgram]] {
        // Asked for none, the server gives every channel's.
        guard !channelIDs.isEmpty else { return [:] }
        // Posted: five hundred IDs in an address were refused as too long.
        let list: ProgramList = try await send(
            "POST", "/LiveTv/Programs",
            body: ProgramsRequest(
                userID: userID, channelIDs: channelIDs, minEndDate: from.formatted(.iso8601),
                maxStartDate: to.formatted(.iso8601)),
            patient: true)
        let programs = Dictionary(grouping: list.entries.compactMap(\.program), by: \.channelID)
        return Dictionary(channelIDs.map { ($0, programs[$0] ?? []) }, uniquingKeysWith: { first, _ in first })
    }
}
