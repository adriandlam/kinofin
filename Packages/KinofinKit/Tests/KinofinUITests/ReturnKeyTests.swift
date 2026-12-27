import AppKit
import KinofinKit
import KinofinTestSupport
import SwiftUI
import Testing

@testable import KinofinUI

/// Return in the password field signs in, as the arrow does (2026-12-01).
@MainActor @Test(arguments: [false, true]) func returnSignsIn(sheet: Bool) async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let first = try await model(at: .password, folder: folder)
    first.error = nil
    first.password = "secret"
    let (host, window) = offscreen(FirstRunView(model: first, cancel: sheet ? {} : nil).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900))
    _ = host
    await waitUntil { descendants(of: window.contentView!).contains { $0 is NSSecureTextField } }
    let field = try #require(descendants(of: window.contentView!).first { $0 is NSSecureTextField })
    window.makeFirstResponder(field)
    let enter = try #require(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
        characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    // Straight to the field: the running app gave it Return before the default button saw it.
    window.sendEvent(enter)
    await waitUntil { first.error != nil || first.step != .password }
    #expect(first.error != nil || first.step != .password, "Return did nothing")
}
