import Foundation
import KinofinKit

public struct GridLetterIndex: Equatable, Identifiable, Sendable {
    public let letter: String
    public let firstID: String
    public var id: String { letter }

    public static func entries(kind: GridKind, sort: SortField, posters: [LibraryPoster]) -> [Self] {
        guard [.movies, .shows, .collections].contains(kind) || kind.library != nil,
            sort == .title, posters.count > 60 else { return [] }
        var seen = Set<String>()
        let entries = posters.compactMap { poster -> Self? in
            // A to Z, and "#" for the rest: a Chinese or Japanese library had an entry for each first character,
            // hundreds squeezed into the screen's height.
            let initial = GridRules.sortName(poster.item.representative).first?.uppercased() ?? ""
            let letter = ("A"..."Z").contains(initial) ? initial : "#"
            guard seen.insert(letter).inserted else { return nil }
            return Self(letter: letter, firstID: poster.id)
        }
        // One entry jumps nowhere.
        return entries.count > 1 ? entries : []
    }
}
