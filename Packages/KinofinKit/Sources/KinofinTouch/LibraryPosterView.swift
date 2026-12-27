#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

/// The artwork's one table: every poster and still takes its corner and shelf size from here, so the app has one look.
enum Artwork {
    static let cornerRadius: CGFloat = 10
    /// A poster on a horizontal shelf; views scale it with Dynamic Type through `@ScaledMetric`.
    static let shelfPoster: CGFloat = 112
    /// A list row's picture height (Downloads' rows): a poster 2:3 or a still 16:9 at this height.
    static let rowHeight: CGFloat = 72
    /// A title page's extra (a trailer, a featurette): a landscape still.
    static let extraWidth: CGFloat = 200
    /// A person's round face in a row of them, as wide as its tile (the Mac's `FaceTile`): the first face and the
    /// longest name both start on the page's margin.
    static let face: CGFloat = 88
    /// An episode's 16:9 still on a shelf (Search's Episodes).
    static let stillWidth: CGFloat = 200
    /// Between a poster grid's rows, where titles always show (Search, Discover, Requests); Library's follow Show Titles.
    static let gridRowSpacing: CGFloat = PosterLook.rowSpacing(titles: true)

    /// Home's shelf tiles: Up Next's stills and the posters, bigger in the iPad's wide layout.
    static func homeTile(landscape: Bool, wide: Bool) -> CGSize {
        switch (landscape, wide) {
        case (true, false): CGSize(width: 240, height: 135)
        case (false, false): CGSize(width: 140, height: 210)
        case (true, true): CGSize(width: 280, height: 158)
        case (false, true): CGSize(width: 160, height: 240)
        }
    }

    /// The most a tile grows with Dynamic Type, as the episode strip's still (220 to 320): at the largest sizes a
    /// tile still fits the iPhone's width.
    static let maxTileScale: CGFloat = 320.0 / 220
    /// Home's shelf tile at a Dynamic Type scale (`@ScaledMetric` of 1), up to `maxTileScale`. Posters also follow
    /// Settings › Appearance › Poster Size; stills don't: they aren't posters, and Small would leave no room for an
    /// episode's number beside its time left.
    static func homeTile(landscape: Bool, wide: Bool, scale: CGFloat, posterSize: Double = Preferences.Default.posterSize) -> CGSize {
        let size = homeTile(landscape: landscape, wide: wide)
        let chosen: CGFloat = landscape ? 1 : PosterLook.rowScale(posterSize)
        let scale = min(scale, maxTileScale) * chosen
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    /// Library's grid, which Search and Requests share: columns by Settings › Poster size, the system's spacing.
    /// `landscape`: a page of home or music videos (`GridRules.landscape`), whose wide tiles need more room each.
    static func gridColumns(posterSize: Double, wide: Bool, typeSize: DynamicTypeSize,
        landscape: Bool = false) -> [GridItem] {
        let posterSize = gridPoster(posterSize, typeSize, landscape: landscape && wide)
        return wide ? [GridItem(.adaptive(minimum: posterSize, maximum: posterSize * 1.25), alignment: .top)]
            : Array(repeating: GridItem(.flexible(), alignment: .top),
                count: phoneColumns(posterSize, landscape: landscape))
    }
    /// At the accessibility sizes a grid's posters grow, as a shelf's do: under three across a name kept four letters.
    private static func gridPoster(_ size: Double, _ typeSize: DynamicTypeSize, landscape: Bool) -> Double {
        (typeSize.isAccessibilitySize ? size * maxTileScale : size) * (landscape ? 1.5 : 1)
    }
    /// Half as many wide tiles across as posters.
    private static func phoneColumns(_ posterSize: Double, landscape: Bool) -> Int {
        let posters = SettingsChoices.phoneColumns(posterSize)
        return landscape ? (posters + 1) / 2 : posters
    }
    static func posterScreenful(_ viewport: CGSize, posterSize: Double, wide: Bool, typeSize: DynamicTypeSize,
        titles: Bool = true, landscape: Bool = false) -> Int {
        let posterSize = gridPoster(posterSize, typeSize, landscape: landscape && wide)
        let width = max(viewport.width - 40, 1)
        let columns = wide ? max(1, Int(width / max(posterSize + 8, 1)))
            : phoneColumns(posterSize, landscape: landscape)
        let tileWidth = max(1, (width - CGFloat(columns - 1) * 8) / CGFloat(columns))
        let underPoster: CGFloat = PosterLook.rowSpacing(titles: titles) + (titles ? 44 : 0)
        let rows = max(1, Int(ceil(viewport.height / (tileWidth * (landscape ? 9.0 / 16 : 1.5) + underPoster))))
        return min(30, max(2, columns * rows))
    }

}

/// A section's title on a scrolling media page (Home's shelves, Library, Search, Requests, title pages), the way Music
/// and TV title theirs: Title 2, bold.
struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.title2.bold()).foregroundStyle(.primary).accessibilityAddTraits(.isHeader)
    }
}

/// Supporting text over artwork (the hero, a title page, the player). Artwork isn't a system background, so the
/// system's secondary label can't be trusted on it: one white, the same everywhere, stronger with Increase Contrast.
struct OverArtworkSecondary: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color.Resolved {
        Color.white.opacity(environment.colorSchemeContrast == .increased ? 0.9 : 0.7).resolve(in: environment)
    }
}

extension ShapeStyle where Self == OverArtworkSecondary {
    static var overArtworkSecondary: OverArtworkSecondary { .init() }
}

/// One watched mark on posters and stills alike; a still's sits a little closer to its smaller corner. A Seerr title
/// downloading wears the same mark with an arrow, so its bar doesn't read as a resume point's.
struct WatchedArtworkMark: View {
    var episode = false
    var symbol = "checkmark.circle.fill"

    var body: some View {
        Image(systemName: symbol).resizable().symbolRenderingMode(.palette)
            .foregroundStyle(.black.opacity(0.85), .white).frame(width: 20, height: 20)
            .shadow(color: .black.opacity(0.35), radius: 1.5, y: 0.5).padding(episode ? 6 : 8)
    }
}

extension View {
    /// The checkmark, and a poster's light dim under it. `unavailable`: the tile is already faded, its server away.
    func watchedArtwork(_ watched: Bool, episode: Bool = false, unavailable: Bool = false) -> some View {
        overlay(alignment: .topTrailing) {
            WatchedArtworkOverlay(watched: watched, episode: episode,
                dim: PosterLook.watchedDim(still: episode, unavailable: unavailable))
        }
    }

    /// Hide Spoilers: the still blurred under an eye, which says the blur is meant. Dimmed under the glyph, so it reads
    /// on a bright still too.
    func spoilerHidden(_ hidden: Bool) -> some View {
        blur(radius: hidden ? 14 : 0).scaleEffect(hidden ? 1.12 : 1)
            .overlay { if hidden { Color.black.opacity(0.3).overlay { Image(systemName: "eye.slash").font(.title3).foregroundStyle(.white) } } }
    }
}

private struct WatchedArtworkOverlay: View {
    let watched: Bool
    let episode: Bool
    let dim: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.opacity(watched ? dim : 0)
            if watched {
                WatchedArtworkMark(episode: episode)
                    .transition(.symbolEffect(.appear))
                    .symbolEffectsRemoved(reduceMotion)
                    .accessibilityLabel("Watched")
            }
        }
        .allowsHitTesting(false)
        .animation(reduceMotion ? nil : TouchMotion.toggle, value: watched)
    }
}

/// Library's tile, also Search's and Requests': the poster, then the title and one secondary line.
struct LibraryPosterView: View {
    /// What a tile draws, from a library item or a title Seerr has.
    struct Tile {
        var title: String
        var detail: String
        /// Up Next's time left, against the caption's trailing edge as on Home's tile.
        var trailing = ""
        var picture: URLRequest?
        var symbol: String? = nil
        var progress: Double = 0
        var watched = false
        var dimmed = false
        /// A Seerr download's bar: the poster wears a download mark, as the bar is a resume point's white.
        var downloading = false
        /// 16:9, for home and music videos, whose picture is a frame of them.
        var landscape = false
        var accessibilityLabel: String
    }

    let value: Tile
    /// The page it opens grows out of the artwork; unique on the stack's pages.
    var zoom: String? = nil
    /// Library's grids and rows and Home's pass Settings › Appearance › Show Titles. Elsewhere the words are the point:
    /// a search result's name, a Seerr title's status, a suggestion under a title's page.
    var showsTitle = true

    init(value: LibraryPoster, landscape: Bool = false, zoom: String? = nil, showsTitle: Bool = true) {
        self.init(tile: Tile(title: value.title, detail: value.detail, picture: value.picture,
            symbol: PlaylistRules.symbol(for: value.item), progress: value.progress,
            watched: value.watched, dimmed: value.dimmed, landscape: landscape,
            accessibilityLabel: value.accessibilityLabel), zoom: zoom, showsTitle: showsTitle)
    }

    /// A Seerr title: its one status ("Ready in 20 min", "18 Dec") under it, and the download's bar while it comes in.
    init(seerr poster: SeerrPoster, zoom: String? = nil) {
        var progress = 0.0
        if case .downloading(let fraction) = poster.foot { progress = max(0.04, fraction) }
        self.init(tile: Tile(title: poster.name, detail: poster.line,
            picture: poster.picture, progress: progress, downloading: progress > 0, accessibilityLabel: poster.accessibilityLabel),
            zoom: zoom)
    }

    init(tile: Tile, zoom: String? = nil, showsTitle: Bool = true) {
        value = tile
        self.zoom = zoom
        self.showsTitle = showsTitle
    }

    var body: some View {
        // Home's tile, everywhere (owner, 2026-12-12): 8 from the picture, 2 between the lines, the same sizes in a
        // grid as on a shelf.
        VStack(alignment: .leading, spacing: 8) {
            artwork
            if showsTitle { caption }
        }
        .contentShape(.hoverEffect, .rect(cornerRadius: Artwork.cornerRadius))
        .hoverEffect(.lift)
        .opacity(value.dimmed ? 0.5 : 1)
        .accessibilityElement(children: .ignore).accessibilityLabel(value.accessibilityLabel)
    }
    private var caption: some View {
        VStack(alignment: .leading, spacing: 2) {
            // One line, cut with an ellipsis, on every tile in the app: the year sits level on the second (owner,
            // 2026-12-12).
            Text(value.title).font(.subheadline.weight(.semibold)).lineLimit(1)
            if value.trailing.isEmpty {
                Text(value.detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            } else {
                // Where a narrow poster has no room for both, one under the other: which episode it is was cut.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        Text(value.detail)
                        Spacer(minLength: 0)
                        Text(value.trailing)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(value.detail)
                        Text(value.trailing)
                    }
                }
                .lineLimit(1).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
    private var artwork: some View {
        let art = picture.aspectRatio(value.landscape ? 16.0 / 9 : 2.0 / 3, contentMode: .fit)
            .watchedArtwork(value.watched, episode: value.landscape, unavailable: value.dimmed)
            .overlay(alignment: .topTrailing) {
                if value.downloading { WatchedArtworkMark(symbol: "arrow.down.circle.fill").accessibilityHidden(true) }
            }
            .overlay(alignment: .bottom) { HomeTileProgress(progress: value.progress, inset: value.landscape ? 6 : 8) }
            .clipShape(.rect(cornerRadius: Artwork.cornerRadius))
        return art.zoomSource(zoom, cornerRadius: Artwork.cornerRadius)
    }
    private var hasMark: Bool { value.watched || value.downloading }
    @ViewBuilder private var picture: some View {
        HomePicture(request: value.picture,
            artwork: value.landscape ? .still : .poster(title: value.title, badged: hasMark),
            fallbackTitle: showsTitle ? nil : value.title, fallbackSymbol: value.symbol)
    }
}
#endif
