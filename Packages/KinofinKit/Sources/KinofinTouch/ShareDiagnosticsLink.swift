#if os(iOS)
    import KinofinModels
    import SwiftUI

    /// Share Diagnostics under the words of an address or a sign-in that has failed again: Settings, which has it too,
    /// can't be reached before the first sign-in. Off until the report is made, as on the player's alert.
    struct ShareDiagnosticsLink: View {
        /// First run's button, as wide as the others on its page. In a form it is a row.
        var wide = false
        @State private var report: String?
        @Environment(HomeModel.self) private var home: HomeModel?

        var body: some View {
            let link = ShareLink(item: report ?? "", preview: SharePreview(DiagnosticsReport.name)) {
                Text(DiagnosticsReport.share).frame(maxWidth: wide ? .infinity : nil)
            }
            Group { if wide { link.secondaryButton() } else { link } }
                .disabled(report == nil)
                .task { report = await RemoteSettingsView.diagnostics(home) }
        }
    }
#endif
