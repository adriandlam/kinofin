import KinofinKit
import KinofinModels
import MediaAccessibility
import SwiftUI

/// How text subtitles look. It follows System Settings › Accessibility › Captions, the TV app's only setting, until
/// any part is changed here; that part then overrides it, the rest starting as the system has it.
struct SubtitlesPane: View {
    let app: AppModel
    @AppStorage(Preferences.Key.subtitleStyle.rawValue) private var saved: Data?
    @State private var system = SubtitleStyle.system()

    var body: some View {
        let style = SubtitleStyle(data: saved)
        let shown = style ?? system
        Form {
            Section {
                SubtitlePreview(style: shown, still: app.library?.homeContents.home?.hero.first?.representative.image(.backdrop, maxWidth: 1280))
            }
            Section {
                Picker("Style", selection: Binding(get: { style == nil }, set: { if $0 { saved = nil } else if style == nil { saved = system.data } })) {
                    Text("Follow System").tag(true)
                    Text("Custom").tag(false)
                }
                picker("Size", \.size, \.title)
                picker("Color", \.color, \.title)
                picker("Background", \.background, \.title)
                picker("Edge", \.edge, \.title)
                picker("Font", \.font, \.title)
            } footer: {
                Text(SettingsChoices.pictureSubtitlesFooter).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name(kMACaptionAppearanceSettingsChangedNotification as String))) { _ in
            system = .system()
        }
    }

    private func picker<V: CaseIterable & Hashable>(_ title: String, _ part: WritableKeyPath<SubtitleStyle, V>, _ name: KeyPath<V, String>)
        -> some View where V.AllCases: RandomAccessCollection
    {
        Picker(
            title,
            selection: Binding(
                get: { (SubtitleStyle(data: saved) ?? system)[keyPath: part] },
                set: { value in saved = SettingsChoices.change(SubtitleStyle(data: saved), system: system) { $0[keyPath: part] = value }.data })
        ) {
            ForEach(Array(V.allCases), id: \.self) { Text($0[keyPath: name]).tag($0) }
        }
    }
}

/// A line in `style` over a still from the library (Home's first backdrop), at the size it has on a 16:9 picture.
struct SubtitlePreview: View {
    let style: SubtitleStyle
    let still: ImageRef?

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.25, green: 0.3, blue: 0.36), Color(red: 0.08, green: 0.09, blue: 0.1)], startPoint: .top,
                endPoint: .bottom)
            Artwork(ref: still)
            TextSubtitleOverlay.Lines(cues: [SubtitleCue(text: AttributedString(SettingsChoices.previewLine)).styled(style)])
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(.rect(cornerRadius: 5))
        .accessibilityHidden(true)
    }
}
