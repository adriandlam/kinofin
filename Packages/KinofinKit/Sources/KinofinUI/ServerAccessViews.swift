import KinofinKit
import KinofinModels
import SwiftUI

/// The headers a login proxy wants, as a section of a grouped form: the Add Server sheet's and a server's Details.
struct CustomHeadersSection: View {
    @Binding var form: HeaderForm
    /// Where they go, said under the form.
    let addresses: [URL]
    /// Why they didn't work, or can't be kept.
    var problem: String? = nil

    var body: some View {
        Section {
            ForEach(form.rows) { row in
                HStack(spacing: 8) {
                    TextField(ServerAccessWords.name, text: $form[row.id].name, prompt: Text(ServerAccessWords.name))
                        .labelsHidden().multilineTextAlignment(.leading)
                    SecureField(ServerAccessWords.value, text: $form[row.id].value, prompt: Text(row.placeholder))
                        .labelsHidden().multilineTextAlignment(.leading)
                        .accessibilityLabel(ServerAccessWords.value(for: row.name))
                    RemoveHeaderButton { form.remove(row.id) }
                }
            }
            Button(ServerAccessWords.addHeader) { form.add() }
        } header: {
            Text(ServerAccessWords.headers)
        } footer: {
            if !form.rows.isEmpty || problem != nil {
                HeadersFootnote(form: form, addresses: addresses, problem: problem)
            }
        }
    }
}

/// The same under the address in first run's window, in its own fields.
struct CustomHeadersFields: View {
    @Binding var form: HeaderForm
    let addresses: [URL]

    var body: some View {
        VStack(spacing: 8) {
            Text(ServerAccessWords.headers).font(.system(size: 13, weight: .semibold))
                .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, FirstRunMetrics.field / 2.4)
                .accessibilityAddTraits(.isHeader)
            ForEach(form.rows) { row in
                HeaderCapsules(row: $form[row.id]) { form.remove(row.id) }
            }
            Button(ServerAccessWords.addHeader) { form.add() }.buttonStyle(TextActionStyle()).padding(.top, 4)
            HeadersFootnote(form: form, addresses: addresses, problem: nil)
                .font(.system(size: 12)).multilineTextAlignment(.center).padding(.top, 4)
        }
        .transition(.opacity)
    }
}

private struct HeaderCapsules: View {
    @Binding var row: HeaderForm.Row
    let remove: () -> Void
    @FocusState private var name: Bool
    @FocusState private var value: Bool

    var body: some View {
        HStack(spacing: 8) {
            CapsuleField(ServerAccessWords.name, text: $row.name, focus: $name)
            CapsuleField(placeholder: row.placeholder, text: $row.value, secure: true, focus: $value) {
                RemoveHeaderButton(remove: remove).padding(.trailing, 8)
            }
            .accessibilityLabel(ServerAccessWords.value(for: row.name))
        }
    }
}

private struct RemoveHeaderButton: View {
    let remove: () -> Void

    var body: some View {
        Button("Remove Header", systemImage: "minus.circle", action: remove)
            .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary).help("Remove Header")
    }
}

/// Where the headers go, or what is wrong with them.
private struct HeadersFootnote: View {
    let form: HeaderForm
    let addresses: [URL]
    let problem: String?

    var body: some View {
        Group {
            if let problem = form.problem.map(ServerAccessWords.problem) ?? problem {
                Text(problem).foregroundStyle(Palette.red)
            } else {
                Text(ServerAccessWords.about(addresses)).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

extension View {
    /// The question about a certificate nobody vouches for. Return and Esc both cancel: trusting takes a choice.
    func asksAboutCertificate(
        _ question: Binding<CertificateQuestion?>, trust: @escaping @MainActor (CertificateQuestion) -> Void
    ) -> some View {
        alert(
            CertificateQuestion.title,
            isPresented: Binding(
                get: { question.wrappedValue != nil }, set: { if !$0 { question.wrappedValue = nil } }),
            presenting: question.wrappedValue
        ) { asked in
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
            Button(ServerAccessWords.trust) { trust(asked) }
        } message: {
            Text($0.message)
        }
    }
}
