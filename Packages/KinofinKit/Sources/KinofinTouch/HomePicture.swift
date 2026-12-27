#if os(iOS)
import CoreGraphics
import Foundation
import KinofinKit
import KinofinModels
import SwiftUI

extension EnvironmentValues {
    /// Pictures are decoded for this long side, in points, whatever size they are drawn at. For the poster size's
    /// preview: at each step its pictures would otherwise fade into another decode of themselves, a flicker.
    @Entry var pictureLongSide: CGFloat? = nil
}

struct HomePicture: View {
    let request: URLRequest?
    /// The same title's picture by another address (a title page whose full item came from another server), or at
    /// another size (a held tile's card): the old picture stays until the new one replaces it, rather than blanking in
    /// between.
    var keepsUntilReplaced = false
    var artwork: TouchArtwork? = nil
    var fallbackColor: Color? = nil
    /// Names the picture until it loads, or for good when there is none: a poster with no title under it, or a logo
    /// (the one picture that is fitted), whose name stands in the middle as the logo does.
    var fallbackTitle: String? = nil
    /// Stands for a picture the title doesn't have, where no name does (`PlaylistRules.symbol`).
    var fallbackSymbol: String? = nil
    var localData: (@Sendable () async -> Data?)? = nil
    var contentMode: ContentMode = .fill
    @Environment(\.images) private var images
    @Environment(\.displayScale) private var displayScale
    @Environment(\.pictureLongSide) private var longSide
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(HomeModel.self) private var home: HomeModel?
    /// Every try failed: once other servers are away or back, it is asked for again, as when Try Again brought one back.
    @State private var missing = false
    @State private var round = 0
    @State private var loaded: (key: String, request: URLRequest, image: CGImage)?

    var body: some View {
        GeometryReader { geometry in
            let picture = artwork.flatMap { images.picture(request, $0) }
            let pixels = PictureSize.bucket(longSide: longSide ?? max(geometry.size.width, geometry.size.height), scale: displayScale)
            let key = request.flatMap { TouchPictures.decodedName($0, pixels: pixels) }
            let cached = key.flatMap { TouchPictures.decoded.image(named: $0) }
            // A page's backdrop is decoded ahead at one size, a card's cover by its tile, at whatever size that is.
            let warmed = keepsUntilReplaced && cached == nil ? request.flatMap { request in
                stride(from: TouchPictures.openingBackdropPixels, to: 0, by: -128).lazy.compactMap { pixels in
                    TouchPictures.decodedName(request, pixels: pixels).flatMap { TouchPictures.decoded.image(named: $0) }
                }.first
            } : nil
            let previous = loaded.flatMap { picture in
                let sameRequest = picture.request.url == request?.url
                return keepsUntilReplaced || sameRequest ? picture : nil
            }
            ZStack {
                if let fallbackColor { fallbackColor } else { Rectangle().fill(.fill.quaternary) }
                if let fallbackTitle, picture == nil, cached == nil, warmed == nil, previous == nil {
                    // Halfway down, clear of the checkmark above it and the progress bar below. It shrinks before it is
                    // cut, and stops growing with the text size where a small poster no longer holds a word.
                    let logo = contentMode == .fit
                    Text(fallbackTitle).font(.subheadline.weight(.semibold)).minimumScaleFactor(0.6)
                        .multilineTextAlignment(logo ? .center : .leading).padding(logo ? 0 : 10)
                        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: logo ? .center : .leading)
                }
                if fallbackTitle == nil, request == nil, let fallbackSymbol {
                    Image(systemName: fallbackSymbol).font(.system(size: 40)).foregroundStyle(.tertiary)
                }
                if let picture {
                    picture
                } else if let image = cached ?? warmed ?? previous?.image {
                    Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: contentMode)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .id(cached != nil ? key : warmed != nil ? key.map { $0 + "/prefetched" } : previous?.key)
                        .transition(.opacity)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height).clipped()
            // Clipping hides a filled picture's overflow but still lets it catch taps meant for the tile beside it.
            .contentShape(.rect)
            .onChange(of: missing ? home?.failingIDs : nil) { old, new in if old != nil, new != nil { round += 1 } }
            .task(id: [AnyHashable(key), round]) {
                guard picture == nil else { return }
                guard let key, let request else {
                    if !keepsUntilReplaced { loaded = nil }
                    return
                }
                if let cached {
                    loaded = (key, request, cached)
                    return
                }
                // At the size it is drawn. The key keeps the address it was given: with this one in it, a tile that
                // grew past a step went blank until its larger cover was in.
                let asked = PictureSize.cover(request, pixels: pixels)
                @MainActor func stand(on data: Data?) async {
                    guard let data, let image = await ImageDecoder.decode(data, maxPixel: pixels), !Task.isCancelled else { return }
                    withAnimation(reduceMotion ? nil : TouchMotion.easeOut(0.2)) { loaded = (key, request, image) }
                }
                let ask = localData ?? { [images] in await images.data(asked) }
                var data: Data?
                // A failed fetch tries twice more, a little apart, so a dropped connection doesn't leave it grey; a
                // picture that is truly missing stops after the third.
                for delay in [0, 2, 8] {
                    if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                    if Task.isCancelled { return }
                    async let answer = ask()
                    // Shelves, grids, a held tile's card and the poster size's preview ask for one cover at their own
                    // sizes: a smaller one already here stands until this one's own is in. It is looked for while that
                    // is asked for, or every picture would come a little later.
                    if delay == 0, warmed == nil, previous == nil { await stand(on: TouchPictures.smaller(asked)) }
                    data = await answer
                    if data != nil || localData != nil { break }
                    if delay == 0 { await stand(on: TouchPictures.saved(asked)) }
                }
                if !Task.isCancelled { missing = data == nil }
                guard let data, !Task.isCancelled,
                    let image = await ImageDecoder.decode(data, maxPixel: pixels), !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : TouchMotion.easeOut(0.2)) {
                    TouchPictures.decoded.insert(image, named: key)
                    loaded = (key, request, image)
                }
            }
        }
        .accessibilityHidden(true)
    }
}
#endif

#if os(iOS)
/// A widescreen backdrop in the iPhone's tall frame: a square at the top that keeps about 60% of the picture's
/// width, fading into black behind the title, rather than the middle third cropped to the whole frame
/// (owner, 2026-12-13; no blur). Home's spotlight and the title page both, so one still lines up with the other.
struct TallBackdrop<Picture: View>: View {
    @ViewBuilder let picture: () -> Picture
    var body: some View {
        // The width's square, in a frame a little less tall than it is wide too (half an iPad): black stood at its sides.
        GeometryReader { frame in
            picture().frame(width: frame.size.width, height: frame.size.width)
                .mask(LinearGradient(stops: [.init(color: .black, location: 0.5), .init(color: .clear, location: 1)],
                    startPoint: .top, endPoint: .bottom))
        }
        .clipped()
        .background(.black)
        .shadedUnderBar()
    }
}

extension View {
    /// Artwork that runs under the status bar, darker at its top: on a white picture the clock was gone and Back hard
    /// to see. `leading`: darker at that side too, as the Mac's hero, where a wide page's words stand beside the picture.
    func shadedUnderBar(leading: Bool = false) -> some View {
        overlay {
            if leading {
                LinearGradient(stops: [.init(color: .black.opacity(0.55), location: 0), .init(color: .clear, location: 0.6)],
                    startPoint: .leading, endPoint: .trailing)
            }
        }
        .overlay(alignment: .top) {
            LinearGradient(colors: [.black.opacity(0.5), .black.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 140)
        }
    }
}
#endif
