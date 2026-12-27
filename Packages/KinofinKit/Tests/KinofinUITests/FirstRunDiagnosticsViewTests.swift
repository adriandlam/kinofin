import AppKit
import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import SwiftUI
import Testing

@testable import KinofinUI

/// Share Diagnostics on the Mac, under the words of an address that has failed again: in first run's window and in the Add
/// Server sheet. Its report is made as it comes up, and not before.
@MainActor @Suite struct FirstRunDiagnosticsViewTests {
    @Test(arguments: [false, true]) func theSecondFailureMakesAReport(inASheet: Bool) async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = makeApp(server([:]), folder: folder)
        await app.start()
        let model = try #require(app.firstRun)
        model.go(to: .enterAddress)
        model.address = "wrong.example.com"
        let size = inASheet ? nil : CGSize(width: 960, height: 600)
        var made = 0
        for time in 1...2 {
            await model.next()
            let page = FirstRunView(model: model, cancel: inASheet ? {} : nil).frame(
                width: size?.width, height: size?.height
            )
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.diagnostics) {
                made += 1
                return "Kinofin 1.0"
            }
            .environment(\.colorScheme, .dark).transaction { $0.animation = nil }
            let picture = try await renderWindow(
                page, size: size, name: "\(inASheet ? "add-server" : "first-run")-failed-\(time)",
                appearance: .darkAqua,
                until: { _ in time == 1 || made > 0 })
            #expect(hasContent(picture) && (made > 0) == (time == 2))
        }
    }
}
