#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

/// The top of a person's page, under the large title that names them (the Mac's PersonHeader): their photo beside when
/// and where they were born (and died), then the biography at three lines, a tap opening the rest in place.
struct PersonHeaderView: View {
    let values: PersonPresentation
    let subtitle: String
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The Mac's face, scaled with Dynamic Type.
    @ScaledMetric(relativeTo: .body) private var faceSize: CGFloat = 96

    @Environment(\.images) private var images

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 16) {
                picture.frame(width: faceSize, height: faceSize).clipShape(.circle)
                    .overlay { if values.picture == nil && images.picture(nil, .thumbnail(title: values.name)) == nil { Image(systemName: "person.fill").font(.title).foregroundStyle(.secondary) } }
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    // The iPad's bar has no large title here: the name stands with the face and the dates, as on the Mac.
                    if PadLayout.wide(width) {
                        Text(values.name).font(.largeTitle.bold()).foregroundStyle(.primary).accessibilityAddTraits(.isHeader)
                        if !subtitle.isEmpty { Text(subtitle) }
                    }
                    if values.loaded {
                        ForEach(values.facts, id: \.self) { Text($0) }.transition(.opacity)
                    } else if PadLayout.wide(width) {
                        ForEach(0..<2) { _ in Text(" ") }.accessibilityHidden(true)
                    } else {
                        // The dates' place, kept blank while the full item comes: the titles below hold the page's one spinner.
                        Color.clear.frame(maxWidth: .infinity, minHeight: faceSize)
                    }
                }
                .font(.subheadline).foregroundStyle(.secondary)
            }
            if !values.biography.isEmpty { biography.transition(.opacity) }
            // The biography's three lines held while the person loads, so its arrival doesn't push the titles down.
            else if !values.loaded { Text(" \n \n ").font(.callout).hidden().accessibilityHidden(true) }
        }
        .frame(maxWidth: PadLayout.wide(width) ? 520 : .infinity, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(reduceMotion ? nil : TouchMotion.easeOut(0.25), value: values.loaded)
    }

    // The title page's description, tap to open and all: one look and one behaviour for the same role.
    private var biography: some View { PageOverview(text: values.biography) }

    @ViewBuilder private var picture: some View {
        HomePicture(request: values.picture, artwork: .thumbnail(title: values.name))
    }
}
#endif
