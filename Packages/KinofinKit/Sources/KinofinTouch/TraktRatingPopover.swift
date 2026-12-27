#if os(iOS)
    import KinofinModels
    import SwiftUI

    struct TraktRatingPopover: View {
        let title: String
        let rating: Int?
        let rate: @MainActor (Int?) -> Void
        @Environment(\.dismiss) private var dismiss
        /// Trakt's own 1 to 10, two to a star.
        @State private var selection: Int?
        /// The finger lifted: the popover closes. VoiceOver's steps leave it open, for the next one.
        @State private var chosen = 0
        private let starWidth: CGFloat = 52
        private var points: Int { selection ?? rating ?? 0 }

        var body: some View {
            VStack(spacing: 8) {
                Text(title).font(.headline).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                HStack(spacing: 0) {
                    ForEach(1...5, id: \.self) { star in
                        Image(systemName: points >= 2 * star ? "star.fill" : points == 2 * star - 1 ? "star.leadinghalf.filled" : "star")
                            .font(.title)
                            .frame(width: starWidth, height: 44)
                    }
                }
                .contentShape(.rect)
                // One touch along the row, not five buttons: half a star is too narrow to tap for sure, so the stars
                // follow the finger and it slides to the right one before it lifts.
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { selection = TraktRules.rating(at: $0.location.x / (5 * starWidth)) }
                    .onEnded { _ in chosen += 1 })
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Rating")
                .accessibilityValue(TraktRules.starCount(points))
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: if points < 10 { selection = points + 1 }
                    case .decrement: if points > 1 { selection = points - 1 }
                    @unknown default: break
                    }
                }
                if rating != nil {
                    Button("Remove Rating", systemImage: "star.slash") {
                        selection = nil
                        rate(nil)
                        dismiss()
                    }
                    .frame(minHeight: 44)
                }
            }
            .padding(16)
            .frame(width: 5 * starWidth + 32)
            .fixedSize(horizontal: false, vertical: true)
            .touchHaptic(.selection, trigger: selection) { _, new in new != nil }
            .task(id: chosen) {
                guard chosen > 0 else { return }
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                dismiss()
            }
            // Save the last adjustment even when the person closes the popover before the beat ends.
            .onDisappear {
                if let selection { rate(selection) }
            }
            .presentationCompactAdaptation(.popover)
        }

        static func fact(_ rating: Int?) -> PageFact {
            PageFact("Your Rating", rating.map(TraktRules.starCount) ?? "")
        }
    }
#endif
