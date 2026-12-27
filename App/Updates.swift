import Combine
import Sparkle
import SwiftUI

/// New versions of the released Mac app, through Sparkle and its own windows. Info.plist says where they come from and
/// how they are checked (project.yml).
@MainActor @Observable final class Updates {
    private(set) var canCheck = false
    /// Sparkle asks at the second launch and keeps the answer in the app's defaults. Only the person changes it.
    var automatic: Bool {
        didSet {
            if automatic != updater.automaticallyChecksForUpdates { updater.automaticallyChecksForUpdates = automatic }
        }
    }

    @ObservationIgnored private let controller: SPUStandardUpdaterController
    @ObservationIgnored private var changes: Set<AnyCancellable> = []
    private var updater: SPUUpdater { controller.updater }

    /// nil without a public key, which only `make release-mac-signed` puts in: the test app never looks for updates.
    init?() {
        guard let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String, !key.isEmpty else {
            return nil
        }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        automatic = controller.updater.automaticallyChecksForUpdates
        updater.publisher(for: \.canCheckForUpdates).sink { [weak self] in self?.canCheck = $0 }.store(in: &changes)
        // The answer to Sparkle's own question shows in Settings.
        updater.publisher(for: \.automaticallyChecksForUpdates).sink { [weak self] in self?.automatic = $0 }
            .store(in: &changes)
    }

    func check() { updater.checkForUpdates() }
}

/// A view of its own, so the menu follows `canCheck`.
struct CheckForUpdatesButton: View {
    let updates: Updates

    var body: some View {
        Button("Check for Updates…") { updates.check() }
            .disabled(!updates.canCheck)
    }
}
