import KinofinKit
import KinofinModels
import SwiftUI

/// The top of a person's page: their picture beside their name and the page's controls, then when and where they
/// were born (and died) and their whole biography, as their Jellyfin item has them. What it doesn't have isn't shown.
struct PersonHeader<TitleLine: View>: View {
    let person: MergedItem
    @ViewBuilder let titleLine: TitleLine
    @Environment(LibraryModel.self) private var library
    /// The person's full item; a cast face carries only the name and the picture.
    @State private var full: BaseItem?

    static var faceSize: CGFloat { 120 }

    var body: some View {
        let item = full ?? person.representative
        let facts = item.lifeFacts
        let bio = item.overview?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        HStack(alignment: .top, spacing: 24) {
            if let face = item.image(.primary, maxWidth: Int(Self.faceSize * 2)) {
                Artwork(ref: face)
                    .frame(width: Self.faceSize, height: Self.faceSize)
                    .background(Palette.fill)
                    .clipShape(.circle)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 0) {
                titleLine
                ForEach(facts, id: \.self) { Text($0) }
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                if !bio.isEmpty {
                    Text(bio)
                        .font(.system(size: 13))
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        // A line as long as reads easily, however wide the window.
                        .frame(maxWidth: 680, alignment: .leading)
                        .padding(.top, facts.isEmpty ? 0 : 12)
                }
            }
        }
        .animation(Motion.easeOut(Motion.fade), value: full)
        .task(id: person.id) {
            if let found = await library.details(person).first?.item { full = found }
        }
    }
}

// `BaseItem.lifeFacts` ("Born …", "Died …") is KinofinModels' (`PersonPresentation.swift`), shared with iOS.
