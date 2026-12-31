#if os(iOS)
import Foundation
import KinofinModels
import SwiftUI

struct PlayerStill: View {
    let title: String?
    let request: URLRequest?
    var body: some View {
        NowPlayingPicture(title: title ?? "", request: request, smallTitle: true, hidesTitle: title == nil)
    }
}

struct NowPlayingPicture: View {
    let title: String
    let request: URLRequest?
    var smallTitle = false
    var hidesTitle = false
    /// A channel's: whole, on the grey of the list's logos, where a black and a white one both show.
    var isLogo = false

    var body: some View {
        // The box gives the size and the picture lies over it: in a stack a still wider than 16:9 made this wider than
        // the page, which then ran off both sides of an iPhone.
        let grey = Color(red: 0x63 / 255, green: 0x63 / 255, blue: 0x66 / 255)
        Rectangle().fill(isLogo ? AnyShapeStyle(grey) : AnyShapeStyle(.fill.quaternary))
            .aspectRatio(16.0 / 9, contentMode: .fit)
            .overlay {
                if !hidesTitle {
                    Text(title).font(smallTitle ? .caption.weight(.semibold) : .title2.weight(.semibold))
                        .multilineTextAlignment(smallTitle ? .leading : .center).padding(smallTitle ? 8 : 16)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: smallTitle ? .topLeading : .center)
                }
            }
            .overlay {
                GeometryReader { box in
                    // As the show's page draws them: what it has shown is here already, and a server that is away isn't asked.
                    HomePicture(
                        request: request, artwork: isLogo ? nil : .still, fallbackColor: .clear,
                        fallbackSymbol: isLogo ? "tv" : nil, contentMode: isLogo ? .fit : .fill
                    )
                    .padding(isLogo ? 32 : 0)
                    .environment(\.pictureLongSide, PictureSize.longSide(cutToWidth: box.size.width))
                    // The last episode's goes at once, whatever else is moving when the next one starts.
                    .animation(nil, value: request?.url)
                }
            }
            .clipShape(.rect(cornerRadius: 12, style: .continuous))
            .accessibilityHidden(true)
    }
}
#endif
