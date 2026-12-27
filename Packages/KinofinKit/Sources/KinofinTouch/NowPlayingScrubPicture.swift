#if os(iOS)
import CoreGraphics
import KinofinModels
import SwiftUI

struct NowPlayingScrubPicture<Picture: View>: View {
    let ticks: Int64?
    let chapter: String?
    let frame: CGImage?
    @ViewBuilder let picture: () -> Picture
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var frameContent: AnyView? = nil

    var body: some View {
        picture()
            .overlay {
                if ticks != nil {
                    if let frameContent { frameContent } else { preview }
                }
            }
            .overlay(alignment: .bottomLeading) {
                if let ticks {
                    VStack(alignment: .leading, spacing: 4) {
                        if let chapter { Text(chapter).font(.subheadline.weight(.semibold)) }
                        Text(PlaybackTime.elapsed(ticks)).font(.subheadline.monospacedDigit())
                    }
                    .foregroundStyle(.white).padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(alignment: .bottom) {
                        LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
                    }
                }
            }
            .aspectRatio(16.0 / 9, contentMode: .fit)
            .clipShape(.rect(cornerRadius: 12, style: .continuous))
            .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: ticks != nil)
            .accessibilityHidden(true)
    }

    @ViewBuilder private var preview: some View {
        if let frame {
            GeometryReader { geometry in
                Image(decorative: frame, scale: 1).resizable().scaledToFill()
                    .frame(width: geometry.size.width, height: geometry.size.height).clipped()
            }
            .transition(.opacity)
        }
    }
}
#endif
