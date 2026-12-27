import Foundation
import KinofinKit

/// The facts in a phone or iPad caption, in display and reading order.
public struct CaptionFacts: Equatable, Sendable {
    public let parts: [String]
    public var leading: String { parts.first ?? "" }
    public var trailing: String { parts.dropFirst().first ?? "" }
    /// A finished download's size, which its row draws at the far right, as iPhone Storage does.
    public let size: String?
    public var text: String { (parts + [size].compactMap { $0 }).joined(separator: ", ") }

    public init(_ parts: [String?], size: String? = nil) {
        self.parts = parts.compactMap { $0 }.filter { !$0.isEmpty }
        self.size = size
    }
}

/// A title's metadata on the phone and iPad. The view draws the age rating's badge, the star and the rating badges after
/// the facts.
public struct MetadataLine: Equatable, Sendable {
    public let parts: [String]
    public var text: String { parts.joined(separator: ", ") }
    /// "TV-14", drawn in its outlined badge.
    public let rating: String?
    /// "7.3", after a star.
    public let score: String?
    /// The title page's Rotten Tomatoes, audience and Trakt badges.
    public let badges: [RatingBadge]

    public init(_ parts: [String?], rating: String? = nil, score: String? = nil, badges: [RatingBadge] = []) {
        self.badges = badges
        self.parts = parts.compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        self.rating = rating.flatMap { $0.isEmpty ? nil : $0 }
        self.score = score.flatMap { $0.isEmpty ? nil : $0 }
    }
}

extension PageMetadata {
    /// The title page's line: a music video's artist, genre, year and length (or a show's seasons), then the age rating and
    /// the rating badges.
    public var line: MetadataLine { MetadataLine([artist, genre, year.map(String.init), length], rating: rating, score: score, badges: badges) }
}

extension RequestPagePresentation {
    /// A title not in the library: Seerr has no age rating for it. Its badges are the Tomatometer, TMDB's score, Trakt's and the person's own.
    public var line: MetadataLine { MetadataLine([genre, year, length], score: score, badges: badges) }
}

extension LibraryGridPresentation {
    /// A collection's header, with movie count, year range and total runtime.
    public var collectionLine: MetadataLine { MetadataLine(collectionFacts) }
}
