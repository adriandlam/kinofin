import AppKit
import KinofinKit
import KinofinModels

/// Help › Copy Diagnostics: what a bug report needs, as plain text, with nothing in it that finds or opens a server.
/// The text, the scrubbing and the log are `DiagnosticsReport`'s, shared with iOS's Share Diagnostics.
enum Diagnostics {
    /// A new mail to support with `file` attached, in the person's mail app; false when there's none to compose in.
    @MainActor static func mail(subject: String, file: URL) -> Bool {
        guard let mail = NSSharingService(named: .composeEmail), mail.canPerform(withItems: [file]) else { return false }
        mail.recipients = [KinofinInfo.supportEmail]
        mail.subject = subject
        mail.perform(withItems: [file])
        return true
    }
}

extension AppModel {
    /// Help › Copy Diagnostics. Each server is asked for its version, for 3 s at most: one that doesn't answer is
    /// written down as not reachable rather than holding up the copy.
    public func copyDiagnostics(to pasteboard: NSPasteboard = .general) async {
        let text = await diagnosticsText()
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        library?.cards.show(CornerCard(title: "Diagnostics Copied"))
    }

    /// Help › Send Feedback…: a mail to support with the diagnostics attached, which the person can take out before
    /// sending. Where the mail app takes no attachment, its text; where there is no mail app at all, the file shown in
    /// the Finder. Mail without an account asks for one, and nothing tells us before: Copy Diagnostics is beside this.
    public func sendFeedback() async {
        let text = await diagnosticsText()
        let file = SupportMail.file(text, named: SupportMail.diagnosticsFilename)
        if !Diagnostics.mail(subject: SupportMail.feedbackSubject, file: file),
            !NSWorkspace.shared.open(SupportMail.mailto(subject: SupportMail.feedbackSubject, text: text))
        {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        }
    }

    /// The crash alert's Send Report…: the report attached to a mail. Without Mail set up, the file shown in the Finder,
    /// to send however the person likes.
    func sendCrashReport(_ payloads: [Data], play: LastPlayback?) async {
        let text = await CrashReports.text(
            diagnostics: diagnosticsText(play: play), payloads: payloads, hosts: AccountStore.savedHosts())
        let file = SupportMail.file(text, named: SupportMail.crashFilename)
        if !Diagnostics.mail(subject: SupportMail.crashSubject, file: file) { NSWorkspace.shared.activateFileViewerSelecting([file]) }
    }

    func diagnosticsText(play: LastPlayback? = DiagnosticsReport.lastPlay()) async -> String {
        var seen: Set<String> = []
        let servers = (library?.accounts ?? []).filter { seen.insert($0.serverID).inserted }
        let clients = servers.map {
            JellyfinClient(baseURL: $0.baseURL, identity: identity, token: "", userID: $0.userID, transport: transport)
        }
        // Every address a server has been reached at, not only the one in use, and other people's servers too: a log
        // line may name any of them.
        let addresses = (library?.allAccounts ?? []).flatMap { [$0.baseURL] + $0.addresses }
        return await DiagnosticsReport.make(servers: clients, hosts: addresses.flatMap(ServerAddress.names), play: play)
    }
}
