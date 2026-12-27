import Foundation
import KinofinKit

/// One server's watched states by item, changed by the calls it takes as Jellyfin 10.11 and 12 change them: marked
/// watched, a title loses its place and gets today's date unless it is given one or has one; marked unwatched, it loses
/// both.
public final class StateServer: Sendable {
    public let states: Locked<[String: UserData]>
    /// What a request about an item's state is answered with instead: a status, or 0 for no answer. Under "", any request.
    public let faults = Locked<[String: Int]>([:])
    public let transport: FakeTransport

    /// `other`: what it says to any other request.
    public init(_ id: String, _ titles: [MergedItem], other: @escaping @Sendable (URLRequest) throws -> (Int, Data) = { _ in (404, Data()) }) {
        let held = titles.flatMap(\.copies).filter { $0.serverID == id }.map { ($0.item.id, $0.item.userData ?? UserData()) }
        let states = Locked(Dictionary(held, uniquingKeysWith: { first, _ in first })), faults = faults
        self.states = states
        transport = FakeTransport { request in
            let path = request.url!.path.split(separator: "/").map(String.init)
            let item = path.count > 1 && ["UserPlayedItems", "UserItems"].contains(path[0]) ? path[1] : ""
            if let fault = faults.value[""] ?? faults.value[item] {
                guard fault != 0 else { throw JellyfinError.unreachable }
                return (fault, Data())
            }
            if request.url!.path == "/System/Info/Public" {
                return (200, Data(#"{"Id":"\#(id)","ServerName":"Bristol","Version":"12.4.0"}"#.utf8))
            }
            guard let now = states.value[item] else { return try other(request) }
            switch (path[0], request.httpMethod) {
            case ("UserPlayedItems", "POST"):
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
                let given = try query?.first { $0.name == "datePlayed" }?.value.map { try Date($0, strategy: .iso8601) }
                states.value[item] = UserData(played: true, isFavorite: now.isFavorite, lastPlayedDate: given ?? now.lastPlayedDate ?? .now)
            case ("UserPlayedItems", _):
                states.value[item] = UserData(isFavorite: now.isFavorite)
            case (_, "POST"):
                // Only what the update names.
                var fields = try StateServer.fields(StateServer.encoder.encode(now))
                fields.merge(try StateServer.fields(request.httpBody ?? Data())) { $1 }
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                states.value[item] = try decoder.decode(UserData.self, from: JSONSerialization.data(withJSONObject: fields))
            default: break
            }
            return (200, try StateServer.encoder.encode(states.value[item]))
        }
    }

    /// The marks it was sent, as "POST e1" and "DELETE e1": what its Trakt plugin hears.
    public var marks: [String] {
        transport.requests.filter { $0.url!.path.hasPrefix("/UserPlayedItems/") }.map { "\($0.httpMethod!) \($0.url!.lastPathComponent)" }
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
    private static func fields(_ data: Data) throws -> [String: Any] { try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:] }
}
