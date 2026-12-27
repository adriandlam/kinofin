#if os(iOS)
import KinofinModels
import SwiftUI

struct AcknowledgementsSettingsView: View {
    var body: some View {
        Form {
            Section {
                row(Acknowledgements.kinofin)
            } footer: {
                Text(Acknowledgements.tmdb)
            }
            Section {
                ForEach(Acknowledgements.all, id: \.name) { row($0) }
            }
        }
        .modifier(SettingsNavigation(title: "Acknowledgements"))
    }

    private func row(_ component: Acknowledgement) -> some View {
        Link(destination: component.url) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(component.name).foregroundStyle(Color.primary)
                    Text(component.license).font(.subheadline).foregroundStyle(Color.secondary)
                }
                Spacer()
                Image(systemName: "arrow.up.forward").font(.footnote.weight(.semibold))
                    .foregroundStyle(Color(.tertiaryLabel)).accessibilityHidden(true)
            }
        }
    }
}
#endif
