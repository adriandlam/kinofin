import KinofinKit
import KinofinModels
import SwiftUI

/// PGS subtitles over the video, on the player's clock. Their coordinates are the subtitle stream's own frame
/// (1920 × 1080 on Blu-ray, 4K included), fitted to the player as the frame the video was mastered in.
struct PGSOverlay: View {
    let model: PlayerModel
    @State private var images = PGSImageCache()

    var body: some View {
        let sets = model.extras.pgs
        // Shown late by the delay: a line is due when the clock is that much past its start. With no lines the clock isn't
        // read, or each of its ticks would come here.
        let time = sets.isEmpty ? 0 : model.time - model.subtitleOffset
        GeometryReader { g in
            if let at = sets.lastIndex(where: { $0.start <= time }), sets[at].end.map({ time < $0 }) ?? true {
                let set = sets[at]
                let scale = min(g.size.width / CGFloat(set.screenWidth), g.size.height / CGFloat(set.screenHeight))
                let left = (g.size.width - CGFloat(set.screenWidth) * scale) / 2
                let top = (g.size.height - CGFloat(set.screenHeight) * scale) / 2
                ForEach(Array(set.images.enumerated()), id: \.offset) { n, image in
                    if let picture = images.image(set: at, index: n, image) {
                        Image(decorative: picture, scale: 1)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
                            .position(
                                x: left + (CGFloat(image.x) + CGFloat(image.width) / 2) * scale,
                                y: top + (CGFloat(image.y) + CGFloat(image.height) / 2) * scale)
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
