import KinofinKit
import KinofinModels
import SwiftUI

/// "41 min left", "1 hr 12 min left", in the TV app's words: time left, never time elapsed.
enum TimeLeft {
    /// What's left of a started title; nil when it isn't started.
    static func left(_ item: MergedItem) -> String? {
        guard let ticks = item.resumeTicks, let runtime = item.representative.runTimeTicks else { return nil }
        return HomeWords.timeLeft(ticks: max(runtime - ticks, 0))
    }

}

/// What the hero shows for a title: its logo when the server has one, else the name set large.
enum HeroContent: Equatable {
    case logo(ImageRef)
    case title(String)

    static func `for`(_ item: MergedItem) -> HeroContent {
        item.image(.logo, maxWidth: TitlePage.logoWidth).map(HeroContent.logo) ?? .title(item.title)
    }
}

/// A hero's heading, the same on Home and on a title's page: the logo at the bottom left of a 360 by 140 pt slot, or
/// the name set large. A logo has no line gap under it as type does, so it keeps 6 pt more before the facts.
struct HeroHeading: View {
    let name: String
    let content: HeroContent

    var body: some View {
        switch content {
        case .logo(let ref):
            // Centred in its slot, a wide logo floated 30 pt above the facts and a tall one sat off the margin.
            Artwork(ref: ref, contentMode: .fit, alignment: .bottomLeading)
                .frame(width: 360, height: 140)
                .padding(.bottom, 6)
                .accessibilityLabel(name)
        case .title(let name):
            Text(name).font(.system(size: 34, weight: .bold)).lineLimit(2).accessibilityAddTraits(.isHeader)
        }
    }
}

/// A person: their face in a circle as wide as the tile, so a row's first face starts on the page's margin, and
/// their name and one line centred under it.
struct FaceTile<Face: View>: View {
    /// 88 pt: at 104 a row of faces outweighed the posters above it (owner, 2026-12-02: "feels a bit big").
    static var size: CGFloat { 88 }
    let name: String
    var detail = ""
    /// No picture: the person symbol stands in.
    let hasFace: Bool
    /// A face that opens nothing doesn't light under the pointer.
    var opens = true
    @ViewBuilder var face: Face

    var body: some View {
        Hover { hovering in
            VStack(spacing: 0) {
                face
                    .frame(width: Self.size, height: Self.size)
                    .background(Palette.fill)
                    .overlay(Color.white.opacity(hovering && opens ? 0.06 : 0))
                    .clipShape(.circle)
                    .overlay {
                        if !hasFace {
                            Image(systemName: "person.fill").font(.system(size: 28)).foregroundStyle(.tertiary)
                        }
                    }
                Text(name).font(.system(size: 12, weight: .medium)).lineLimit(2).multilineTextAlignment(.center)
                    .padding(.top, 8)
                if !detail.isEmpty {
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).padding(.top, 2)
                }
            }
            .frame(width: Self.size)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// The one mark a tile may carry.
enum TileMark: Equatable {
    case none
    case progress(Double)
    case watched

    static func of(_ item: MergedItem) -> TileMark {
        let base = item.representative
        if let ticks = item.resumeTicks, let runtime = base.runTimeTicks, runtime > 0 {
            return .progress(min(max(Double(ticks) / Double(runtime), 0), 1))
        }
        // No mark for a show with episodes left: the accent dot read as noise (owner, 2026-12-01).
        if PageRules.tileIsWatched(item) { return .watched }
        return .none
    }
}

/// A 2:3 poster, its title and one line under it: 148 pt wide on a shelf; nil fills a grid's column. `landscape`: 16:9,
/// for home and music videos, whose picture is a frame of them (`GridRules.landscape`).
struct PosterTile: View {
    let item: MergedItem
    var width: CGFloat? = 148
    /// For a grid's tile, the size picked in Settings: its picture is asked for by it (`gridPixels`).
    var posterSize = Preferences.Default.posterSize
    var landscape = false
    var detail: String?
    /// At the line's other end: Search's "TV Show" or "Movie", after the year.
    var trailing: String?
    @Environment(\.downServers) private var down
    @Environment(\.downloadedIDs) private var downloaded

    var body: some View {
        TileBody(caption: item.title, detail: detail ?? LibraryWords.tileLine(item), trailing: trailing ?? "",
            width: width) {
            let pixels = width.map { Int($0 * 2) } ?? Self.gridPixels(item, posterSize: posterSize)
            Artwork(ref: item.image(.primary, maxWidth: pixels))
                .aspectRatio(landscape ? 16 / 9 : 2 / 3, contentMode: .fit)
                .frame(width: width)
                .overlay {
                    if let symbol = PlaylistRules.symbol(for: item) {
                        Image(systemName: symbol)
                            .font(.system(size: 40)).foregroundStyle(.tertiary)
                    }
                }
                .tileArt(cornerRadius: 12, mark: TileMark.of(item))
        }
        .opacity(Reachability.dimmed(item, down: down, saved: downloaded) ? 0.5 : 1)
    }

    /// The pixels a grid's picture is asked for at, whatever the column's width: `width` nil. A poster is drawn 216 to
    /// 307 wide in a window of 1440 pt or more, up to 340 in a few narrower ones, and at Large up to 430. A video's
    /// frame fills a wider tile, or is cut to a poster's shape, as every other picture that is no poster.
    nonisolated static func gridPixels(_ item: MergedItem, posterSize: Double) -> Int {
        let title = item.representative
        if ItemKind.clips.contains(title.type) { return 600 }
        return title.hasPoster && posterSize <= Preferences.Default.posterSize ? 320 : 400
    }
}

/// A row of home and music videos, as wide as Continue Watching's: an added library's on Home, and Search's.
struct ClipShelf: View {
    let title: AttributedString
    let items: [MergedItem]
    var seeAll: (() -> Void)?

    var body: some View {
        Shelf(title: title, items: items, seeAll: seeAll, artHeight: 280 * 9 / 16) {
            PosterTile(item: $0, width: 280, landscape: true)
        }
    }
}

/// Over a poster tile, the one Return acts on (a grid's type-to-select, search's best match): a field's ring, 2 pt of
/// white hugging the poster. Brighter than a field's, which also lifts its fill; accent read as off for the app.
struct PosterRing: View {
    var landscape = false

    var body: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(.white.opacity(0.5), lineWidth: 2)
            .padding(-2)
            .aspectRatio(landscape ? 16 / 9 : 2 / 3, contentMode: .fit)
            .frame(maxHeight: .infinity, alignment: .top)
            .allowsHitTesting(false)
    }
}

/// The pointer resting on a tile fetches what a click on it will ask for: the page it opens (its details, a show's
/// episodes, its backdrop), or with `plays` the copies it plays. The page then opens whole, and Play starts at once.
/// A pointer passing over asks for nothing.
private struct FetchedWhenPointedAt: ViewModifier {
    let fetch: @MainActor (LibraryModel) async -> Void
    @Environment(LibraryModel.self) private var library: LibraryModel?
    @State private var pointedAt = false

    /// Shorter than a click takes to follow the pointer's arrival, longer than a pass across a shelf.
    static let rest = Duration.milliseconds(120)

    func body(content: Content) -> some View {
        content
            .onHover { pointedAt = $0 }
            .task(id: pointedAt) {
                guard pointedAt, let library else { return }
                try? await Task.sleep(for: Self.rest)
                guard !Task.isCancelled else { return }
                await fetch(library)
            }
    }
}

extension View {
    func fetchedWhenPointedAt(_ item: MergedItem, plays: Bool = false) -> some View {
        modifier(FetchedWhenPointedAt { if plays { await $0.readAhead(item) } else { await $0.prefetch(item) } })
    }

    /// A Seerr title In Library: its library copy, found by name on every server, and that title's page. One to
    /// request: what Request can ask for, so its choices open in the click.
    func fetchedWhenPointedAt(_ title: SeerrTitle) -> some View {
        modifier(
            FetchedWhenPointedAt { library in
                if [.notRequested, .declined].contains(library.seerr.shown(title).status) { await library.seerr.loadRequestOptions() }
                guard library.seerr.shown(title).status == .available, let found = await library.libraryItem(for: title) else { return }
                await library.prefetch(found)
            })
    }
}

/// A 16:9 still, 280 pt wide: Continue Watching and Next Up. Two facts about it sit at the two ends of its line.
struct StillTile: View {
    let item: MergedItem
    var width: CGFloat = 280
    var hidden = false
    var words: (title: String, detail: String)?
    @Environment(\.downServers) private var down
    @Environment(\.downloadedIDs) private var downloaded

    var body: some View {
        let base = item.representative
        let lines = Self.lines(item)
        TileBody(caption: words?.title ?? lines.caption, detail: words?.detail ?? lines.detail, trailing: lines.trailing, width: width) {
            SpoilerStill(ref: Self.still(base, width: Int(width * 2)), hidden: hidden)
                .frame(width: width, height: width * 9 / 16)
                .tileArt(cornerRadius: 10, mark: TileMark.of(item))
        }
        .opacity(Reachability.dimmed(item, down: down, saved: downloaded) ? 0.5 : 1)
    }

    /// The title, then the line under it: which one it is at the left (an episode's number, a movie's year) and the
    /// time left, or its length, at the right. A movie's time sat at the left, so along Continue Watching it jumped
    /// from one end of the line to the other.
    static func lines(_ item: MergedItem) -> (caption: String, detail: String, trailing: String) {
        let base = item.representative
        let time = item.resumeTicks.map { HomeWords.timeLeft(ticks: max((base.runTimeTicks ?? $0) - $0, 0)) }
            ?? base.runTimeTicks.map(EpisodeLabels.runtime(ticks:)) ?? ""
        if base.type == .episode { return (base.seriesName ?? base.name, Spoilers.number(base), time) }
        // An extra's year is its title's, said already by the page it is on: its length alone, under its name. A home
        // video under way is the same kind of item, among Continue Watching's others.
        if extraTypes.contains(base.type), item.resumeTicks == nil { return (base.name, time, "") }
        return (base.name, LibraryWords.tileDetail(base), time)
    }

    /// A trailer and a special feature, as Jellyfin types them.
    static let extraTypes: Set<ItemKind> = [.trailer, .video]

    /// An episode's own image is its still, and an extra's; a movie's is its thumb, else its backdrop.
    static func still(_ item: BaseItem, width: Int) -> ImageRef? {
        if item.type == .episode || extraTypes.contains(item.type) { return item.image(.primary, maxWidth: width) ?? item.image(.backdrop, maxWidth: width) }
        return item.image(.thumb, maxWidth: width) ?? item.image(.backdrop, maxWidth: width)
    }
}

/// A tile's art, title and line, and what the pointer does to it: the art brightens a little, nothing moves.
struct TileBody<Art: View>: View {
    let caption: String
    var detail: String
    var trailing = ""
    let width: CGFloat?
    @ViewBuilder var art: Art

    var body: some View {
        Hover { hovering in
            VStack(alignment: .leading, spacing: 0) {
                // The art draws the wash inside its own rounded shape: a plain overlay here lit a square.
                art.environment(\.tileHovering, hovering)
                Text(caption)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .padding(.top, 8)
                HStack {
                    Text(detail)
                    Spacer(minLength: 8)
                    Text(trailing)
                }
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.top, 2)
            }
            .frame(width: width, alignment: .leading)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

extension View {
    /// The art's corners, hairline and its one mark.
    func tileArt(cornerRadius: CGFloat, mark: TileMark, markSize: CGFloat = 24) -> some View {
        background(Palette.fill)
            .overlay { TileHoverScrim() }
            .overlay(alignment: .bottom) {
                if case .progress(let fraction) = mark {
                    // On artwork as light as it is, its edge and a dark ground, as on the iPhone.
                    ProgressBar(fraction: fraction).padding(1).background(.black.opacity(0.55), in: .capsule)
                        .shadow(color: .black.opacity(0.35), radius: 1.5, y: 0.5).padding(7)
                }
            }
            .overlay(alignment: .topTrailing) {
                switch mark {
                case .watched:
                    // A white disc with a dark check: white is what you've watched, here as in the progress bar, and
                    // it reads on any artwork. The board's mark (60% black, a white check) sank into a dark poster
                    // (owner, 2026-12-02). Smaller than that one was: a wall of watched titles is a wall of these.
                    // Not glass: marks aren't controls.
                    Image(systemName: "checkmark.circle.fill")
                        .resizable()
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.black.opacity(0.85), .white)
                        .frame(width: markSize * 5 / 6, height: markSize * 5 / 6)
                        // On artwork as light as it is, its edge.
                        .shadow(color: .black.opacity(0.35), radius: 1.5, y: 0.5)
                        .padding(markSize / 3)
                        .accessibilityLabel("Watched")
                default: EmptyView()
                }
            }
            // Flattened before the clip: clipped layer by layer, the grey behind the picture showed through its
            // anti-aliased corners as a light fringe.
            .compositingGroup()
            .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// Progress over artwork: 4 pt on the translucent track. The colour says whose progress it is. White is yours: how
/// far you have watched. The accent is the system's: something on its way (a download), as macOS draws its own
/// progress bars. Tried all white on 2026-12-02 and put back the same day: the owner liked the blue, and one colour
/// for both made a download read as a film half watched.
struct ProgressBar: View {
    let fraction: Double
    var fill = Palette.progressFill
    var height: CGFloat = 4
    /// What VoiceOver says the share is of: "42 percent watched", or "downloaded".
    var spoken = "watched"

    var body: some View {
        Capsule().fill(Palette.progressTrack)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule().fill(fill).frame(width: proxy.size.width * fraction)
                }
            }
            .frame(height: height)
            .accessibilityLabel("\(Int(fraction * 100)) percent \(spoken)")
    }
}

extension EnvironmentValues {
    /// The pointer is on the tile this art belongs to.
    @Entry var tileHovering = false
}

/// A tile's hover, as Apple's TV app does it (measured on tv.apple.com, 2026-12-05): the art dims under a grey, 45%
/// where Apple's is 30% (owner: "dim a bit more"). Nothing moves and there is no ring: a ring is selection here
/// (`PosterRing`). A white wash and rim before it greyed dark posters and read as selected (owner chose this on the
/// hover board, 2026-12-05). No … on the art, though the TV app has one: right-click has the title's menu (owner,
/// 2026-12-05).
private struct TileHoverScrim: View {
    @Environment(\.tileHovering) private var hovering

    var body: some View {
        Color(white: 0.2).opacity(hovering ? 0.45 : 0).allowsHitTesting(false)
    }
}

extension View {
    /// A title's menu, on right-click.
    func itemMenu(_ item: MergedItem, omit: Set<ItemMenuEntry> = [], continuesWatching: Bool = false,
        mark: (@MainActor () -> EpisodesMark?)? = nil) -> some View {
        contextMenu { ItemMenuContent(item: item, omit: omit, continuesWatching: continuesWatching, mark: mark) }
    }
}
