#if os(iOS)
#if DEBUG
import SwiftUI

/// The button roles side by side (`buttons`): in the content layer (bordered) and floating over it (glass), each over
/// artwork and over black, so the two can be judged in one capture.
struct ButtonsGalleryView: View {
    static let names: Set<String> = ["buttons"]
    @ScaledMetric(relativeTo: .body) private var symbolSize: CGFloat = 24

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                section("Over artwork", artwork: true)
                section("Over black", artwork: false)
            }
            .scenePadding(.horizontal).padding(.vertical)
        }
        .background(.black).preferredColorScheme(.dark)
    }

    private func section(_ title: String, artwork: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(title)
            HStack(alignment: .top, spacing: 12) {
                column("In content", floating: false, artwork: artwork)
                column(artwork ? "Title actions" : "Floating", floating: true, artwork: artwork)
            }
        }
    }

    private func column(_ title: String, floating: Bool, artwork: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            Button {} label: { Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity) }
                .primaryButton(floating: floating)
            Button {} label: { Label("Trailer", systemImage: "film").frame(maxWidth: .infinity) }
                .secondaryButton(floating: floating)
            HStack {
                // Each symbol in the same box, as the title page draws them, so the three circles match.
                TouchHeartButton(on: false, toggle: {}, symbolSize: symbolSize, floating: floating)
                Button {} label: { Image(systemName: "arrow.down").frame(width: symbolSize, height: symbolSize) }
                    .circleButton(floating: floating).accessibilityLabel("Download")
                Button {} label: { Image(systemName: "ellipsis").frame(width: symbolSize, height: symbolSize) }
                    .circleButton(floating: floating).accessibilityLabel("More")
            }
            Button("Disabled") {}.primaryButton(floating: floating).disabled(true)
        }
        .controlSize(.large)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if artwork { GalleryPictureScene() } else { Color.black }
        }
        .clipShape(.rect(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).stroke(.separator) }
    }
}
#endif
#endif
