#if os(iOS)
import KinofinKit
import KinofinModels
import MessageUI
import SwiftUI
import UIKit

/// A new mail to support, with `attachment` the person can look at or delete before sending. Without Mail set up, the
/// share sheet with the file instead: Send Feedback… tries the person's own mail app before it gets here.
struct SupportMailSheet: UIViewControllerRepresentable, Identifiable {
    let id = UUID()
    let subject: String
    let attachment: URL?

    func makeUIViewController(context: Context) -> UIViewController {
        let dismiss = context.environment.dismiss
        guard MFMailComposeViewController.canSendMail() else {
            let share = UIActivityViewController(activityItems: attachment.map { [$0] } ?? [], applicationActivities: nil)
            share.completionWithItemsHandler = { _, _, _, _ in dismiss() }
            return share
        }
        let mail = MFMailComposeViewController()
        mail.setToRecipients([KinofinInfo.supportEmail])
        mail.setSubject(subject)
        if let attachment, let data = try? Data(contentsOf: attachment) {
            mail.addAttachmentData(data, mimeType: "text/plain", fileName: attachment.lastPathComponent)
        }
        context.coordinator.dismiss = dismiss
        mail.mailComposeDelegate = context.coordinator
        return mail
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    // Mail calls its delegate on the main thread.
    @MainActor final class Coordinator: NSObject, @preconcurrency MFMailComposeViewControllerDelegate {
        var dismiss: DismissAction?

        func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: Error?) {
            dismiss?()
        }
    }
}

extension View {
    /// The launch after a crash: asks once whether to mail its report (`CrashReporter`). `diagnostics` is given the
    /// playback the crashed run noted.
    func crashReportPrompt(diagnostics: @escaping @MainActor (LastPlayback?) async -> String) -> some View {
        modifier(CrashReportPrompt(diagnostics: diagnostics))
    }
}

private struct CrashReportPrompt: ViewModifier {
    let diagnostics: @MainActor (LastPlayback?) async -> String
    @State private var crashes = CrashReporter.shared
    @State private var mail: SupportMailSheet?

    func body(content: Content) -> some View {
        content
            .task { crashes.start() }
            // Either answer discards the report: it's asked about once. The buttons do it, not the closing: SwiftUI
            // closes an alert before running the button pressed, so Send would find nothing left to send.
            .alert(CrashReports.title, isPresented: Binding(get: { !crashes.pending.isEmpty }, set: { _ in })) {
                Button(CrashReports.decline, role: .cancel) { crashes.discard() }
                Button(CrashReports.send) {
                    let (payloads, play) = (crashes.pending, crashes.play)
                    crashes.discard()
                    Task {
                        let text = await CrashReports.text(
                            diagnostics: diagnostics(play), payloads: payloads, hosts: AccountStore.savedHosts())
                        mail = SupportMailSheet(subject: SupportMail.crashSubject,
                            attachment: SupportMail.file(text, named: SupportMail.crashFilename))
                    }
                }
            } message: {
                Text(CrashReports.message)
            }
            .sheet(item: $mail) { $0.ignoresSafeArea() }
    }
}
#endif
