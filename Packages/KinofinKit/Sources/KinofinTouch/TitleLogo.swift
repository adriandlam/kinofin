#if os(iOS)
import CoreGraphics
import Foundation
import KinofinKit
import KinofinModels
import SwiftUI

/// A fixed title box with a text fallback for missing or failed logos.
struct TitleLogo: View {
    let request: URLRequest?
    let title: String
    /// The box's height, which is also the logo's largest.
    let height: CGFloat
    /// Whether the page knows its logo yet: until then, nil means "not known", not "none".
    var settled = true
    @Environment(\.images) private var images
    @State private var loaded: (request: URLRequest, image: CGImage)?
    @State private var failed: URLRequest?
    /// Counts the servers coming and going while there is no logo: it is asked for again, as other pictures are.
    @State private var round = 0
    @Environment(HomeModel.self) private var home: HomeModel?
    @State private var waitedLong = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var image: CGImage? {
        guard let request else { return nil }
        if let loaded, loaded.request == request, loaded.request.allHTTPHeaderFields == request.allHTTPHeaderFields { return loaded.image }
        return kept(request)
    }

    var body: some View {
        let picture = images.picture(request, .logo(title: title))
        ZStack(alignment: .bottomLeading) {
            Color.clear
            if let picture { picture } else { artwork }
        }
        .frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title).accessibilityAddTraits(.isHeader)
        // The name in words only once there's no logo to wait for: it flashed before the logo (owner, 2026-12-14).
        // A slow logo gets a second; then the words, which the logo replaces when it comes.
        .task { try? await Task.sleep(for: .seconds(1)); withAnimation(reduceMotion ? nil : TouchMotion.easeOut(0.2)) { waitedLong = true } }
        .onChange(of: failed != nil ? home?.failingIDs : nil) { old, new in if old != nil, new != nil { round += 1 } }
        .task(id: [AnyHashable(request), round]) {
            guard picture == nil, let request, let key = TouchPictures.decodedName(request, pixels: 720), kept(request) == nil else { return }
            // Kept on disk with the other artwork too, so it comes quickly after a relaunch.
            guard let data = await images.data(request), let image = await ImageDecoder.decode(data, maxPixel: 720),
                !Task.isCancelled else {
                if !Task.isCancelled { withAnimation(reduceMotion ? nil : TouchMotion.easeOut(0.2)) { failed = request } }
                return
            }
            withAnimation(reduceMotion ? nil : TouchMotion.easeOut(0.2)) { loaded = (request, image) }
            TouchPictures.decoded.insert(image, named: key)
        }
    }

    @ViewBuilder private var artwork: some View {
        if let image {
            Image(decorative: image, scale: 1).resizable().scaledToFit().frame(maxWidth: 320, maxHeight: height, alignment: .bottomLeading)
                .transition(.opacity)
        } else if showsWords {
            // The name in words: Large Title, bold, two lines at most.
            Text(title).font(.largeTitle.bold()).foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.7).transition(.opacity)
        }
    }

    private var showsWords: Bool {
        if waitedLong { return true }
        guard let request else { return settled }
        return failed == request
    }

    private func kept(_ request: URLRequest) -> CGImage? {
        TouchPictures.decodedName(request, pixels: 720).flatMap { TouchPictures.decoded.image(named: $0) }
    }
}
#endif
