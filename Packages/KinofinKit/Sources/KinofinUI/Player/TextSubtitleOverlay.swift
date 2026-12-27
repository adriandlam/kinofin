import KinofinKit
import KinofinModels
import MediaAccessibility
import SwiftUI

/// The lines the engine leaves to the app, drawn where and how AVPlayer draws its own: centred near the bottom of the
/// picture (the top for a line placed there), in Settings' style or the system's. Placed and sized on the picture,
/// never the window: in a letterbox bar the box is black on black and the line reads as bare text.
struct TextSubtitleOverlay: View {
    let model: PlayerModel
    let host: PlayerLayerHost

    var body: some View {
        Lines(
            cues: (model.engine?.cues ?? []).map { $0.styled(model.subtitles.style) },
            video: model.engine?.videoSize ?? .zero, fills: host.fills, zoom: host.zoom)
    }

    struct Lines: View {
        let cues: [SubtitleCue]
        /// The picture's own size; zero takes the whole view as the picture (the settings preview).
        var video: CGSize = .zero
        var fills = false
        var zoom = 1.0

        var body: some View {
            GeometryReader { g in
                let picture = TextSubtitleOverlay.picture(in: g.size, video: video, fills: fills, zoom: zoom)
                // Fill crops the picture and leaves its lines the size they were.
                let height = TextSubtitleOverlay.picture(in: g.size, video: video, fills: false, zoom: zoom).height
                let size = CGSize(width: picture.width, height: height)
                ZStack {
                    TextSubtitleOverlay.lines(cues.filter(\.top), in: size).frame(maxHeight: .infinity, alignment: .top)
                    TextSubtitleOverlay.lines(cues.filter { !$0.top }, in: size).frame(maxHeight: .infinity, alignment: .bottom)
                }
                // 5% in from the picture's edge, the broadcast safe area; Apple's own inset is unmeasured.
                .padding(.vertical, picture.height * 0.05)
                .frame(width: picture.width, height: picture.height)
                .position(x: picture.midX, y: picture.midY)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// Where the picture shows in a view of `size`: fitted to the zoom's frame, or filling it, and cut to the view, as
    /// `PlayerLayerHost` places the video.
    static func picture(in size: CGSize, video: CGSize, fills: Bool, zoom: Double) -> CGRect {
        let bounds = CGRect(origin: .zero, size: size)
        let frame = PlayerLayerHost.videoFrame(in: bounds, zoom: zoom)
        guard video.width > 0, video.height > 0 else { return frame.intersection(bounds) }
        let fit = min(frame.width / video.width, frame.height / video.height)
        let scale = fills ? max(frame.width / video.width, frame.height / video.height) : fit
        let shown = CGSize(width: video.width * scale, height: video.height * scale)
        return CGRect(x: frame.midX - shown.width / 2, y: frame.midY - shown.height / 2, width: shown.width, height: shown.height)
            .intersection(bounds)
    }

    /// The box's corners as System Settings › Captions has them: 8 pt by default, square for Classic.
    private static var cornerRadius: CGFloat {
        var behavior = MACaptionAppearanceBehavior.useValue
        return MACaptionAppearanceGetWindowRoundedCornerRadius(.user, &behavior)
    }

    private static func lines(_ cues: [SubtitleCue], in size: CGSize) -> some View {
        VStack(spacing: 4) {
            let radius = cornerRadius
            ForEach(cues) { cue in
                let points = max(size.height * cue.size, 13)
                ZStack {
                    // A uniform edge: the line again in black, a hair out every way.
                    if cue.outlined {
                        let w = max(points * 0.045, 1)
                        ForEach(0..<8, id: \.self) { n in
                            let angle = Double(n) * .pi / 4
                            Text(cue.text).foregroundStyle(.black).offset(x: w * cos(angle), y: w * sin(angle))
                        }
                    }
                    Text(cue.text).foregroundStyle(Self.color(cue.color))
                }
                .font(cue.font.map { Font($0.ctFont(size: points)) } ?? .system(size: points, weight: .regular))  // medium read "thick" (owner, 2026-12-06)
                .multilineTextAlignment(.center)
                .shadow(color: .black.opacity(cue.shadowed ? 0.9 : 0), radius: points * 0.06, y: points * 0.04)
                .padding(.horizontal, points * 0.4)
                .padding(.vertical, points * 0.12)
                .background(Self.color(cue.background), in: .rect(cornerRadius: radius))
                .frame(maxWidth: size.width * 0.9)
            }
        }
    }

    static func color(_ argb: [Double]) -> Color {
        argb.count == 4 ? Color(.sRGB, red: argb[1], green: argb[2], blue: argb[3], opacity: argb[0]) : .white
    }
}
