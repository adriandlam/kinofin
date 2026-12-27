#if os(iOS)
    import KinofinKit
    import KinofinModels
    import SwiftUI

    extension UITextContentType {
        /// A secret that is no password. iOS took a header's name and value for a sign-in and asked "Save Password?" over
        /// the next step, also with an empty type; a code used once it doesn't offer to keep (iOS 27.2, 2026-12-24).
        static let secret = UITextContentType.oneTimeCode
    }

    /// The headers a login proxy wants, as a section of the form an address is typed in and of `CustomHeadersPage`.
    struct CustomHeadersSection: View {
        @Binding var form: HeaderForm
        /// Where they go, said under the form.
        let addresses: [URL]
        /// Why they didn't work, or can't be kept.
        var problem: String? = nil
        /// False on a page that has that title already.
        var titled = true
        @FocusState private var focused: Field?

        private struct Field: Hashable {
            let row: HeaderForm.Row.ID
            var value = false
        }

        var body: some View {
            Section {
                ForEach(form.rows) { row in
                    // One row for the two, so that it reads, and is swiped away, as one header.
                    VStack(spacing: 0) {
                        TextField(
                            ServerAccessWords.name, text: $form[row.id].name, prompt: Text(ServerAccessWords.name)
                        )
                        .submitLabel(.next).onSubmit { focused = Field(row: row.id, value: true) }
                        .modifier(HeaderField(focused: $focused, field: Field(row: row.id)))
                        Divider()
                        SecureField(ServerAccessWords.value, text: $form[row.id].value, prompt: Text(row.placeholder))
                            .accessibilityLabel(ServerAccessWords.value(for: row.name))
                            .submitLabel(.done)
                            .modifier(HeaderField(focused: $focused, field: Field(row: row.id, value: true)))
                    }
                    .listRowInsets(.vertical, 0)
                    .swipeActions { Button("Delete", systemImage: "trash") { form.remove(row.id) }.tint(.red) }
                }
                Button(ServerAccessWords.addHeader, systemImage: "plus") {
                    form.add()
                    focused = form.rows.last.map { Field(row: $0.id) }
                }
            } header: {
                if titled { Text(ServerAccessWords.headers) }
            } footer: {
                if let problem = form.problem.map(ServerAccessWords.problem) ?? problem {
                    Text(problem).foregroundStyle(.red)
                } else {
                    Text(ServerAccessWords.about(addresses))
                }
            }
            // Return here is this section's: the page's own would check the address with a header half typed.
            .submitScope()
        }

        private struct HeaderField: ViewModifier {
            let focused: FocusState<Field?>.Binding
            let field: Field

            func body(content: Content) -> some View {
                content.keyboardType(.asciiCapable).textContentType(.secret)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    // Cloudflare's two names differ only at their end.
                    .minimumScaleFactor(0.5)
                    .focused(focused, equals: field)
                    .fieldRow { focused.wrappedValue = field }
            }
        }
    }

    /// A server's headers, to change later: pushed from its page in Settings, and in a sheet from whatever says that its proxy
    /// no longer lets Kinofin in.
    struct CustomHeadersPage: View {
        let addresses: [URL]
        /// Why they didn't work, or can't be kept; nil once they do.
        let save: @MainActor ([ServerHeader]) async -> String?
        @State private var form: HeaderForm
        @State private var problem: String?
        @State private var saving = false
        @Environment(\.dismiss) private var dismiss

        init(account: Account, problem: String? = nil, save: @escaping @MainActor ([ServerHeader]) async -> String?) {
            (addresses, self.save) = (account.httpsAddresses, save)
            _form = State(initialValue: HeaderForm(saved: account.headers))
            _problem = State(initialValue: problem)
        }

        var body: some View {
            Form { CustomHeadersSection(form: $form, addresses: addresses, problem: problem, titled: false) }
                .disabled(saving)
                .fitsSheet()
                .navigationTitle(ServerAccessWords.headers)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        if saving {
                            LoadingIndicator(small: true).accessibilityLabel("Saving")
                        } else {
                            // White with a black label, as the other sheets' (`SeasonSelectionSheet`).
                            Button("Save", role: .confirm, action: submit).tint(.white).foregroundStyle(.black)
                                .disabled(!form.isReady)
                        }
                    }
                }
                .onChange(of: form) { problem = nil }
                .onChange(of: problem) { _, problem in
                    if let problem { AccessibilityNotification.Announcement(problem).post() }
                }
                .touchHaptic(.error, trigger: problem) { _, new in new != nil }
        }

        private func submit() {
            saving = true
            Task {
                problem = await save(form.headers)
                saving = false
                if problem == nil { dismiss() }
            }
        }
    }

    extension View {
        /// The question about a certificate nobody vouches for. Cancel is the bold button, and Return's: trusting takes a
        /// choice.
        func asksAboutCertificate(
            _ question: Binding<CertificateQuestion?>, trust: @escaping @MainActor (CertificateQuestion) -> Void
        ) -> some View {
            alert(
                CertificateQuestion.title, isPresented: Binding(presence: question), presenting: question.wrappedValue
            ) { asked in
                Button(ServerAccessWords.trust) { trust(asked) }
                Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
            } message: {
                Text($0.message)
            }
        }
    }
#endif
