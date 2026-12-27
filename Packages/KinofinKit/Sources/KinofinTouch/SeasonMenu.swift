#if os(iOS)
import KinofinModels
import SwiftUI

struct SeasonMenu: View {
    let seasons: [Int]
    let selected: Int?
    let select: @MainActor (Int) -> Void
    var alignsLeading = false

    var body: some View {
        let ordered = EpisodesPresentation.orderedSeasons(seasons)
        if let first = ordered.first {
            let current = selected.flatMap { ordered.contains($0) ? $0 : nil } ?? first
            let selection = Binding(get: { current }, set: {
                guard $0 != current else { return }
                select($0)
            })
            if ordered.count == 1 && alignsLeading {
                // The caller's font, as the menu's label takes it, and the menu's height: one heading whatever the count.
                Text(EpisodesPresentation.seasonLabel(current)).accessibilityAddTraits(.isHeader)
                    .frame(minHeight: 44, alignment: .leading)
            } else if ordered.count == 1 {
                Text(EpisodesPresentation.seasonLabel(current)).font(.headline).accessibilityAddTraits(.isHeader)
            } else if alignsLeading {
                Menu {
                    picker(ordered, selection: selection).pickerStyle(.inline).labelsHidden()
                } label: {
                    HStack(spacing: 6) {
                        Text(EpisodesPresentation.seasonLabel(current))
                        Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold)).accessibilityHidden(true)
                    }
                    .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .contentShape(.hoverEffect, .capsule).hoverEffect(.highlight)
                .menuIndicator(.hidden)
                .accessibilityLabel("Season")
                .accessibilityValue(EpisodesPresentation.seasonLabel(current))
            } else {
                picker(ordered, selection: selection).pickerStyle(.menu)
            }
        }
    }

    private func picker(_ seasons: [Int], selection: Binding<Int>) -> some View {
        Picker("Season", selection: selection) {
            ForEach(seasons, id: \.self) { Text(EpisodesPresentation.seasonLabel($0)).tag($0) }
        }
    }
}
#endif
