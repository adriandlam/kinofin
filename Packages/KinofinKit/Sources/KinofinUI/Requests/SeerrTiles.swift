import KinofinModels
import KinofinKit
import SwiftUI

/// A TMDB image through Seerr's paths; the no-artwork tile (film symbol and name) while it loads or when there's none.
///
/// Held in memory once fetched. `AsyncImage`, which this was, forgets its picture when its tile goes, so every tile
/// that came back (a filter changed, a row scrolled in again, the page opened again) drew the film mark and faded
/// its poster in once more.
struct RemoteArt: View {
    /// A tile's poster on its longest side, in pixels: 148 by 222 points, and a Mac's display has two pixels to a point.
    static let tile = 444
    let url: URL?
    var name = ""
    var symbolSize: CGFloat = 20
    /// The longest side it is decoded to: what is drawn larger than a tile says so.
    var pixels = tile
    @State private var loaded: (url: URL, image: CGImage)?

    var body: some View {
        let shown = loaded.flatMap { $0.url == url ? $0.image : nil } ?? url.flatMap { Self.held($0, pixels: pixels) }
        // The frame it is given, whatever the picture's own shape: the picture fills it from behind.
        Color.clear
            .overlay {
                if let shown {
                    Image(decorative: shown, scale: 2).resizable().aspectRatio(contentMode: .fill).transition(.opacity)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "film").font(.system(size: symbolSize, weight: .light))
                        if !name.isEmpty { Text(name).font(.system(size: 11)).multilineTextAlignment(.center).lineLimit(3) }
                    }
                    .foregroundStyle(.tertiary)
                    .padding(12)
                }
            }
            .clipped()
            .task(id: url) {
                // Kept by its tile as well: the cache lets go of a picture that still shows, and nothing would ask again.
                guard let url, loaded?.url != url, let image = await Self.load(url, pixels: pixels), !Task.isCancelled
                else { return }
                withAnimation(Motion.artwork) { loaded = (url, image) }
            }
    }

    static let cache = MemoryImageCache(costLimit: 64 * 1024 * 1024)

    static func held(_ url: URL, pixels: Int = tile) -> CGImage? { cache.image(named: "\(pixels) \(url)") }

    static func load(_ url: URL, pixels: Int = tile) async -> CGImage? {
        if let hit = held(url, pixels: pixels) { return hit }
        // Decoded here, off the main thread, as the library's art is: an NSImage made from the data decoded at its
        // first draw, on the main thread, a few milliseconds a poster.
        guard let (data, _) = try? await URLSession.shared.data(from: url),
            let image = await ImageDecoder.decode(data, maxPixel: pixels)
        else { return nil }
        cache.insert(image, named: "\(pixels) \(url)")
        return image
    }
}

/// Discover and Search's tile for a Seerr title (board `Explore-Discover`): the poster says where it stands inside its
/// foot (green Requested, a download bar, or a Request capsule), the year and "In Library" or the release under it.
struct SeerrTile: View {
    let title: SeerrTitle
    /// Trakt's, on its lists: the tile has it before Seerr answers, and TMDB's would fade in over it for nothing.
    var poster: URL?
    var width: CGFloat = 148
    @Environment(LibraryModel.self) private var library

    var body: some View {
        let shown = library.seerr.shown(title)
        let poster = poster ?? shown.posterURL
        TileBody(caption: shown.title, detail: shown.year.map(String.init) ?? "", trailing: Self.trailing(shown), width: width) {
            RemoteArt(url: poster, name: poster == nil ? shown.title : "")
                .aspectRatio(2 / 3, contentMode: .fit)
                .frame(width: width)
                .overlay(alignment: .bottom) { foot(shown).padding(8) }
                .tileArt(cornerRadius: 12, mark: .none)
        }
    }

    /// "In Library", "In Theaters 18 Dec", "Ready in 20 min".
    static func trailing(_ title: SeerrTitle) -> String {
        switch title.status {
        case .available: "In Library"
        case .comingSoon, .downloading: RequestsRules.line(title)
        default: ""
        }
    }

    @ViewBuilder private func foot(_ shown: SeerrTitle) -> some View {
        switch shown.status {
        case .available:
            EmptyView()
        case .downloading:
            ProgressBar(fraction: shown.download?.fraction ?? 0, fill: .accentColor, spoken: "downloaded")
        case .notRequested, .declined:
            RequestCapsule(title: shown)
        default:
            // On Request's glass, so it reads on any cover: a grey word straight on the art was lost on most of them.
            HStack(spacing: 3) {
                Image(systemName: "checkmark").foregroundStyle(.green).font(.system(size: 10, weight: .bold))
                Text("Requested")
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Palette.onMedia)
            .frame(maxWidth: .infinity, minHeight: 26)
            .glassEffect(.regular, in: .capsule)
        }
    }
}

/// The tile's Request: a movie with one known choice is asked for at once. The other movie choices open off the
/// capsule, and a show opens its page to choose seasons.
private struct RequestCapsule: View {
    let title: SeerrTitle
    @Environment(LibraryModel.self) private var library
    /// The page model whose choices are open.
    @State private var choosing: RequestPageModel?

    var body: some View {
        Button {
            if title.mediaType == .movie {
                let page = library.seerr.page(title)
                Task { if await library.beginRequest(page) { choosing = page } }
            } else {
                library.path.append(.request(title))
            }
        } label: {
            // Glass, as every control over artwork is, but not interactive glass: its own springy highlight under the
            // pointer isn't Kinofin's motion, and on a grid of covers it read as foreign.
            Hover { hovering in
                HStack(spacing: 3) { Image(systemName: "plus"); Text("Request") }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.onMedia)
                    .frame(maxWidth: .infinity, minHeight: 26)
                    .glassEffect(.regular, in: .capsule)
                    .glassWash(Capsule(), hovering: hovering)
                    .contentShape(.capsule)
            }
        }
        .buttonStyle(.plain)
        .help(title.mediaType == .movie ? "Choose what to request" : "Choose seasons to request")
        .popover(isPresented: Binding(get: { choosing != nil }, set: { if !$0 { choosing = nil } }), arrowEdge: .bottom) {
            if let page = choosing {
                RequestChoices(model: page) { pick in Task { await library.askForRequest(page, pick: pick) } }
            }
        }
    }
}

/// A Seerr tile's click: the library's own page when the title is there, else its request page. A title In Library is
/// found while the pointer rests on its tile, so the click opens it at once; found on the click, the poster shows a
/// spinner until it is.
struct SeerrOpenButton<Tile: View>: View {
    let title: SeerrTitle
    @ViewBuilder let tile: () -> Tile
    @Environment(LibraryModel.self) private var library

    var body: some View {
        PendingButton { await library.openSeerr(library.seerr.shown(title)) } label: { pending in
            tile().overlay {
                if pending { ProgressView().controlSize(.small) }
            }
        }
        .buttonStyle(.plain)
        .fetchedWhenPointedAt(title)
    }
}

/// A row of Seerr tiles under a heading, scrolled sideways like a library shelf.
struct SeerrShelf: View {
    let title: String
    let titles: [SeerrTitle]?
    @Environment(LibraryModel.self) private var library

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 40)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 16) {
                    if let titles {
                        ForEach(titles) { title in
                            SeerrOpenButton(title: title) { SeerrTile(title: title) }
                        }
                    } else {
                        ForEach(0..<8, id: \.self) { n in
                            SeerrTile(title: SeerrTitle(tmdbID: -n, mediaType: .movie, title: "Title", year: 2026, posterPath: nil, backdropPath: nil, overview: nil, status: .available, download: nil))
                        }
                        .redacted(reason: .placeholder)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, 40, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .pagingArrows(artHeight: 148 * 3 / 2)
            .scrollClipDisabled()
        }
    }
}
