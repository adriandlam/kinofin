#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

struct PhoneSubtitleSearch: View {
    let fetch: @MainActor (String) async throws -> [RemoteSubtitle]
    let save: @MainActor (RemoteSubtitle) async throws -> Void
    @State var search = SubtitleSearch()
    @Environment(\.dismiss) private var dismiss
    @State private var downloaded = 0

    @State private var failed = 0
    var body: some View {
        @Bindable var search = search
        NavigationStack {
            List {
                Section {
                    Picker("Language", selection: $search.language) {
                        ForEach(SettingsChoices.sortedLanguageCodes(with: search.language), id: \.self) { code in
                            Text(TrackLabels.language(code)).tag(code)
                        }
                    }
                    // The spinner beside the button, where nothing moves (progress-indicators: a consistent location).
                    HStack {
                        Button("Search") { Task { await search.search(using: fetch) } }.disabled(search.working)
                        Spacer()
                        if search.working { LoadingIndicator(small: true) }
                    }
                } footer: {
                    if let error = search.error { Text(error).foregroundStyle(.red) }
                }
                if let message = search.message { Text(message).foregroundStyle(Color.secondary) }
                ForEach(search.results) { subtitle in
                    Button {
                        Task {
                            if await search.download(subtitle, using: save) {
                                downloaded += 1
                                dismiss()
                            } else { failed += 1 }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(SubtitleSearch.resultTitle(subtitle))
                            CaptionFactsView(facts: SubtitleSearch.facts(subtitle), inList: true)
                                // Not the tint's hierarchical grey: the same grey as the note above, as ConnectionLabel.
                                .font(.subheadline).foregroundStyle(Color.secondary)
                        }.frame(minHeight: 44)
                    }.disabled(search.working)
                }
            }.navigationTitle(SubtitleSearch.title).navigationBarTitleDisplayMode(.inline)
                // A result applies on tap: nothing to cancel, so the standard Close, as the player's other sheets.
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() }.keyboardShortcut(.cancelAction) } }
        }.preferredColorScheme(.dark).touchHaptic(.success, trigger: downloaded).touchHaptic(.error, trigger: failed)
    }
}
#endif
