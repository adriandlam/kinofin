import Foundation
import KinofinKit

extension BaseItem {
    /// "Born July 9, 1956, in Concord, California, USA", "Died March 1, 2020": each part only when known.
    public var lifeFacts: [String] {
        // Jellyfin keeps these as midnight UTC: read anywhere else, they were a day early.
        let day = Date.FormatStyle(date: .long, time: .omitted, timeZone: .gmt)
        let place = productionLocations?.first { !$0.isEmpty }
        var born = [premiereDate.map { $0.formatted(day) }, place.map { "in \($0)" }].compactMap { $0 }.joined(separator: ", ")
        if !born.isEmpty { born = "Born " + born }
        return [born, endDate.map { "Died \($0.formatted(day))" } ?? ""].filter { !$0.isEmpty }
    }
}

/// The top of a person's page, as the Mac's PersonHeader has it: their picture, when and where they were born (and
/// died) and their biography, as their Jellyfin item has them. A cast face carries only the name and the picture, so
/// the rest waits for `full`; what it doesn't have isn't shown.
public struct PersonPresentation: Equatable, Sendable {
    public let name: String
    public let picture: URLRequest?
    public let facts: [String]
    public let biography: String
    /// False until the full item has come (or the servers didn't answer): the facts' place is held.
    public let loaded: Bool

    public init(person: MergedItem, full: BaseItem?, loaded: Bool, servers: [SignedInServer]) {
        let item = full ?? person.representative
        name = item.name
        picture = HomeWords.picture(item: person, kind: .primary, servers: servers, width: 360)
        facts = item.lifeFacts
        biography = item.overview?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.loaded = loaded || full != nil
    }

    /// A face says who and, on a title's page, as whom.
    public static func faceLabel(name: String, role: String) -> String { role.isEmpty ? name : "\(name), \(role)" }
}
