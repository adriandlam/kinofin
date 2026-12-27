import KinofinKit
import KinofinModels
import SwiftUI

struct PlayerSubtitleSearch: View {
    let model: PlayerModel
    @Environment(\.dismiss) private var dismiss
    @State private var search = SubtitleSearch()

    var body: some View {
        @Bindable var search = search
        VStack(alignment: .leading, spacing: 12) {
            Text(SubtitleSearch.title).font(.headline).accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 20)
            Form {
                Section {
                    Picker("Language", selection: $search.language) {
                        ForEach(SettingsChoices.sortedLanguageCodes(with: search.language), id: \.self) { code in
                            Text(TrackLabels.language(code)).tag(code)
                        }
                    }
                    HStack {
                        Button("Search") { Task { await search.search(using: model.searchSubtitles) } }
                            .keyboardShortcut(.defaultAction)
                            .disabled(search.working)
                        if search.working { ProgressView().controlSize(.small).accessibilityLabel("Working") }
                    }
                } footer: {
                    if let error = search.error { Text(error).foregroundStyle(.red) }
                }
                if let message = search.message { Text(message).foregroundStyle(.secondary) }
                ForEach(search.results) { subtitle in
                    Button {
                        Task {
                            if await search.download(subtitle, using: model.downloadSubtitle) { dismiss() }
                        }
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(SubtitleSearch.resultTitle(subtitle))
                                Text(SubtitleSearch.facts(subtitle).text).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "arrow.down.circle").foregroundStyle(.secondary).accessibilityHidden(true)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(search.working)
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
        }
        .padding(.vertical, 20)
        .frame(width: 440, height: 360)
    }
}
