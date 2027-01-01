#if os(iOS)
import KinofinModels
import SwiftUI

struct MetadataLineView: View {
    let line: MetadataLine
    var showsScore = true
    var watched = false
    var reservesRows = false
    var reservesRatings = false
    var showsRatings = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        contents
            .animation(reduceMotion ? nil : TouchMotion.toggle, value: watched)
            .font(.subheadline).foregroundStyle(.overArtworkSecondary)
    }

    /// Two rows, so the row says what a thing is: what the title is (genre, year, length, then its age rating), then how
    /// it's rated (the critics', then the audience's). One run of all of them read as a jumble (owner, 2026-12-12).
    /// Facts are a sentence, with commas: gaps alone looked odd and middle dots generated (owner, 2026-12-22).
    private var contents: some View {
        VStack(alignment: .leading, spacing: 6) {
            if reservesRows, typeSize.isAccessibilitySize {
                // The lines they need, up to three: all three held left a hole over the ratings.
                ZStack(alignment: .topLeading) {
                    Text(" ").hidden().accessibilityHidden(true)
                    // On an iPad's page the lines after the first were given no room: "Adventure, 2026, 2 hr 5…".
                    facts.lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else if reservesRows {
                Text(" ").hidden().accessibilityHidden(true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .topLeading) { facts.lineLimit(1) }
            } else if !line.parts.isEmpty || line.rating != nil || watchedInFacts {
                facts
            }
            if reservesRatings {
                Text(" ").hidden().accessibilityHidden(true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .leading) {
                        fittedRatings
                            .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: line)
                    }
                    .lineLimit(1)
            } else if showsRatings && ((showsScore && line.score != nil) || !line.badges.isEmpty) {
                fittedRatings
            }
        }
        // At accessibility sizes the facts wrap rather than shrink or cut a year or runtime short.
        .lineLimit(typeSize.isAccessibilitySize ? nil : 1).minimumScaleFactor(typeSize.isAccessibilitySize ? 1 : 0.8)
    }

    @ViewBuilder private var fittedRatings: some View {
        if line.badges.isEmpty {
            ratingRow([])
        } else {
            // At narrow widths, keep the critics', then the audience's, then the person's.
            ViewThatFits(in: .horizontal) {
                ratingRow(line.badges).fixedSize(horizontal: true, vertical: false)
                ratingRow(Array(line.badges.prefix(2))).fixedSize(horizontal: true, vertical: false)
                ratingRow(Array(line.badges.prefix(1))).fixedSize(horizontal: true, vertical: false)
                ratingRow([])
            }
            .transition(.opacity)
        }
    }

    private var facts: some View {
        // Under facts that wrap: beside them the mark left them half the width, and cut the length.
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            if !line.parts.isEmpty { FactRun(parts: line.parts).layoutPriority(1) }
            if let rating = line.rating {
                Text(rating).font(.caption2.bold()).padding(.horizontal, 4).padding(.vertical, 1)
                    .overlay { RoundedRectangle(cornerRadius: 3).stroke(.overArtworkSecondary, lineWidth: 1) }
                    .fixedSize()
                    .accessibilityLabel("Rated \(rating)")
            }
            if watchedInFacts { watchedMark }
        }
    }

    /// Watched ends the ratings' row where that row always has its place; the facts are long enough on a narrow iPhone.
    private var watchedInFacts: Bool { watched && !reservesRatings }

    @ViewBuilder private func ratingRow(_ badges: [RatingBadge]) -> some View {
        let marked = watched && reservesRatings
        if (showsScore && line.score != nil) || !badges.isEmpty || marked {
            HStack(spacing: 10) {
                ratings(badges)
                if marked { watchedMark }
            }.transition(.opacity)
        }
    }

    @ViewBuilder private func ratings(_ badges: [RatingBadge]) -> some View {
            // The star inline with its number: one text space, scaling with the font.
            if showsScore, let score = line.score {
                Text("\(Image(systemName: "star.fill")) \(score)")
                    .accessibilityLabel("Score \(score)")
            }
            ForEach(badges) { RatingBadgeView(badge: $0) }
    }

    private var watchedMark: some View {
        // The check close to its word, as a rating badge's glyph is (4 pt), not a Label's wider icon gap.
        HStack(spacing: 4) {
            Image(systemName: "checkmark")
                .transition(.symbolEffect(.appear))
                .symbolEffectsRemoved(reduceMotion)
            Text("Watched")
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Watched")
    }
}

/// A rating's glyph, the height of the line's text, then its value.
/// Proportional digits: tabular ones are for numbers that change in place (clocks, progress); on a fixed "8.1" they
/// leave a gap around the narrow 1 (owner, 2026-12-14).
struct RatingBadgeView: View {
    let badge: RatingBadge
    @ScaledMetric(relativeTo: .subheadline) private var size: CGFloat = 14

    var body: some View {
        HStack(spacing: 4) {
            glyph
            Text(badge.value)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(badge.accessibilityLabel)
    }

    @ViewBuilder private var glyph: some View {
        switch badge.glyph {
        case .tomato:
            // A red tomato under a green leaf: no logo file, drawn at the text's size.
            Circle().fill(Color(red: 0.98, green: 0.2, blue: 0.08))
                .padding(size * 0.08).padding(.top, size * 0.1)
                .overlay(alignment: .top) { Splat().fill(Color(red: 0.0, green: 0.6, blue: 0.2)).frame(width: size * 0.5, height: size * 0.3) }
                .frame(width: size, height: size)
        case .splat:
            Splat().fill(Color(red: 0.04, green: 0.73, blue: 0.29)).frame(width: size, height: size)
        case .star:
            Image(systemName: "star.fill")
        case .mine:
            Image(systemName: "heart.fill").foregroundStyle(.red)
        }
    }
}

/// A splat: a ring of points, for a fresh tomato's leaf and a rotten score.
private struct Splat: Shape {
    func path(in rect: CGRect) -> Path {
        let points = 8
        var path = Path()
        for step in 0..<(points * 2) {
            let angle = Double(step) * .pi / Double(points) - .pi / 2
            let scale = step.isMultiple(of: 2) ? 1 : 0.55
            let point = CGPoint(x: rect.midX + rect.width / 2 * scale * cos(angle), y: rect.midY + rect.height / 2 * scale * sin(angle))
            if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }
}

/// Facts as a sentence, "Horror, 2021, 10 min". At narrow widths it wraps or scales with the enclosing view.
struct FactRun: View {
    let parts: [String]

    var body: some View {
        // A year or a length stays whole where the line breaks: "12 min", not "12" and "min" under it.
        Text(parts.map { $0.first?.isNumber == true ? $0.replacing(" ", with: "\u{A0}") : $0 }.joined(separator: ", "))
            .accessibilityLabel(parts.joined(separator: ", "))
    }
}

struct CaptionFactsView: View {
    let facts: CaptionFacts
    /// In a list's row, as wide as the page: two facts stand together and wrap, where a tile sets them at its two edges.
    var inList = false

    var body: some View {
        if facts.parts.count > 2 || inList && facts.parts.count > 1 {
            FactRun(parts: facts.parts)
        } else if !facts.trailing.isEmpty {
            HStack(spacing: 0) {
                Text(facts.leading).lineLimit(1)
                Spacer(minLength: 8)
                // No priority for either: the shorter stays whole and the longer gives way, whichever it is.
                Text(facts.trailing).lineLimit(1)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(facts.text)
        } else if !facts.leading.isEmpty {
            Text(facts.leading).lineLimit(inList ? nil : 1)
        }
    }
}

#endif
