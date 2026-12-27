#if os(iOS)
    import KinofinModels
    import SwiftUI

    /// The rows of Choose a Server, in first run and in Settings' sheet: a tap on one goes on to signing in there.
    struct FoundServers: View {
        let values: FirstRunPresentation
        let choose: (String) -> Void

        var body: some View {
            if values.found.isEmpty, !values.searchRefused {
                // Room for one from the start, so the first moves nothing that is about to be tapped.
                ConnectionLabel(name: " ", address: " ").hidden().listRowBackground(Color.clear)
            }
            ForEach(values.found) { server in
                let asked = values.asked == server.id
                Button {
                    choose(server.id)
                } label: {
                    HStack {
                        ConnectionLabel(
                            name: server.name, address: server.address, fullAddress: server.url, lineLimit: nil)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                            .foregroundStyle(Color(.tertiaryLabel)).accessibilityHidden(true)
                            .opacity(asked ? 0 : 1)
                            .overlay(alignment: .trailing) {
                                if asked { LoadingIndicator(small: true).accessibilityLabel("Checking Server") }
                            }
                    }
                }
            }
            .allowsHitTesting(values.asked == nil)
        }
    }

    /// Over them. The spinner beside the words is all that says Kinofin is looking, as over Settings' Wi-Fi networks.
    struct FoundServersHeader: View {
        let searching: Bool

        var body: some View {
            HStack(spacing: 8) {
                Text(FirstRunPresentation.onThisNetwork).accessibilityAddTraits(.isHeader)
                if searching { LoadingIndicator(small: true) }
            }
        }
    }
#endif
