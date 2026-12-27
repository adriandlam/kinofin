import AppKit
import KinofinKit
import KinofinTestSupport
import SwiftUI
import Testing

@testable import KinofinUI

/// A tinted glass on the hero's buttons left the page undrawn (2026-12-01): Home must cover the window.
@MainActor @Test func homeDraws() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    let rep = try await renderWindow(
        LibraryView(app: app, library: library).frame(width: 1200, height: 700).transaction { $0.animation = nil }, size: CGSize(width: 1200, height: 700),
        name: "home-library", appearance: .darkAqua)
    // Undrawn pixels are transparent (they only look white in a viewer).
    var drawn = 0, total = 0
    for y in stride(from: rep.pixelsHigh / 10, to: rep.pixelsHigh, by: 16) {
        for x in stride(from: rep.pixelsWide / 4, to: rep.pixelsWide, by: 16) {
            total += 1
            if (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 { drawn += 1 }
        }
    }
    #expect(Double(drawn) / Double(total) > 0.95, "\(drawn) of \(total) drawn")
}
