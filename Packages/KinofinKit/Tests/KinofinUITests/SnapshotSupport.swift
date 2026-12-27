// Adapted from Loupe, the maintainer's own earlier app.
import AppKit
import Foundation
import KinofinTestSupport
import SwiftUI
import Testing

/// NSHostingView in an off-screen window. Renders AppKit-backed controls too.
/// The view alone has no backdrop, so the window background colour is added underneath.
@MainActor func renderWithHostingView(_ view: some View, name: String, appearance: NSAppearance.Name = .aqua) throws
    -> NSBitmapImageRep
{
    let (host, window) = offscreen(view.background(Color(nsColor: .windowBackgroundColor)), appearance: appearance)
    _ = window
    host.layoutSubtreeIfNeeded()
    let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: rep)
    _ = try write(rep, name)
    return rep
}

/// `view` in a hosting view, the content of a borderless window that is never shown: `size`, or the view's fitting
/// size. Nothing is laid out yet. The caller keeps the window: the view has none once it is released.
@MainActor func offscreen<V: View>(_ view: V, size: CGSize? = nil, appearance: NSAppearance.Name? = nil) -> (
    NSHostingView<V>, NSWindow
) {
    let host = NSHostingView(rootView: view)
    let window = NSWindow(
        contentRect: NSRect(origin: .zero, size: size ?? host.fittingSize), styleMask: [.borderless],
        backing: .buffered, defer: false)
    if let appearance { window.appearance = NSAppearance(named: appearance) }
    window.contentView = host
    return (host, window)
}

/// Writes `<name>.png` into `$KINOFIN_SNAPSHOT_DIR`, else `$TMPDIR/kinofin-snapshots`, and returns its URL.
func write(_ rep: NSBitmapImageRep, _ name: String) throws -> URL {
    let env = ProcessInfo.processInfo.environment
    let dir =
        env["KINOFIN_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? FileManager.default.temporaryDirectory.appendingPathComponent("kinofin-snapshots", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent("\(name).png")
    try #require(rep.representation(using: .png, properties: [:])).write(to: url)
    return url
}

/// True when the bitmap holds at least two different pixel colours. Compares bytes: `colorAt` makes an object for every
/// pixel, which took a seventh of the suite's time (2026-12-25).
func hasContent(_ rep: NSBitmapImageRep) -> Bool {
    guard let first = rep.bitmapData else { return false }
    let pixel = rep.bitsPerPixel / 8
    return (0..<rep.pixelsHigh).contains { y in
        let row = first + y * rep.bytesPerRow
        // The row starts as the picture does, and each of its pixels is the one before it.
        return memcmp(row, first, pixel) != 0 || memcmp(row, row + pixel, (rep.pixelsWide - 1) * pixel) != 0
    }
}

/// True when the two bitmaps' PNG data are not equal.
func differ(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) -> Bool {
    a.representation(using: .png, properties: [:]) != b.representation(using: .png, properties: [:])
}

/// `view` in both appearances, as `<name>-light.png` and `<name>-dark.png`: each has content and the two differ.
@MainActor func renderBoth(_ view: some View, _ name: String, sourceLocation: SourceLocation = #_sourceLocation)
    throws
{
    let light = try renderWithHostingView(view, name: "\(name)-light", appearance: .aqua)
    let dark = try renderWithHostingView(view, name: "\(name)-dark", appearance: .darkAqua)
    #expect(hasContent(light) && hasContent(dark) && differ(light, dark), sourceLocation: sourceLocation)
}

/// Reports itself key and main, so controls draw enabled; it is still never ordered in.
private final class SnapshotWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
}

/// A whole titled window around `view`, `size` or the view's own size: title bar, toolbar and sidebar, drawn at 2x.
/// `size` is the whole window, as the app sets the library's; the view's own size goes below the title bar and
/// toolbar, as `.windowResizability(.contentSize)` sizes a window. The window is never ordered in.
@MainActor func renderWindow(
    _ view: some View, size: CGSize? = nil, name: String, appearance: NSAppearance.Name = .aqua,
    until ready: (NSWindow) -> Bool = { _ in true }
) async throws -> NSBitmapImageRep {
    let controller = NSHostingController(rootView: view)
    controller.sceneBridgingOptions = .all
    controller.sizingOptions = []
    let fitting = NSHostingView(rootView: view).fittingSize
    let window = SnapshotWindow(
        contentRect: NSRect(origin: .zero, size: size ?? fitting),
        styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered,
        defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: appearance)
    window.contentViewController = controller
    window.setContentSize(size ?? fitting)
    let frame = try #require(window.contentView?.superview)
    let root = try #require(frame.layer)
    await waitUntil {
        frame.layoutSubtreeIfNeeded()
        return ready(window)
    }
    if size == nil {
        let chrome = window.frame.height - window.contentLayoutRect.height
        window.setContentSize(CGSize(width: fitting.width, height: fitting.height + chrome))
    }
    // `cacheDisplay` ignores layer compositing filters, so the glass segment's `destOut` knockout paints black and the
    // sidebar selection's vibrant fill paints black. The window is thrown away, so both are patched in place; the
    // selection resets its own layer on every display, so the fill goes in a layer of ours on top. Other vibrant
    // content (the sidebar's other rows, dim in dark) and the title (inactive: the process is never active) cannot be.
    func layers(_ layer: CALayer) -> [CALayer] { [layer] + (layer.sublayers ?? []).flatMap(layers) }
    func capture() -> NSBitmapImageRep? {
        frame.layoutSubtreeIfNeeded()
        frame.displayIfNeeded()
        for layer in layers(root) where "\(layer.compositingFilter ?? "")" == "destOut" {
            layer.isHidden = true
        }
        for case let effect as NSVisualEffectView in descendants(of: frame) where effect.material == .selection {
            guard let host = effect.layer else { continue }
            let fill = host.sublayers?.first { $0.name == "snapshotFill" } ?? CALayer()
            fill.name = "snapshotFill"
            host.addSublayer(fill)
            fill.frame = host.bounds
            fill.cornerRadius = host.cornerRadius
            fill.cornerCurve = host.cornerCurve
            let color: NSColor =
                effect.isEmphasized ? .selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor
            effect.effectiveAppearance.performAsCurrentDrawingAppearance { fill.backgroundColor = color.cgColor }
        }
        // 2x whatever the main display is, so the size does not depend on the machine.
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(frame.bounds.width) * 2,
                pixelsHigh: Int(frame.bounds.height) * 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        rep.size = frame.bounds.size
        frame.cacheDisplay(in: frame.bounds, to: rep)
        return rep
    }
    // Toolbar items fade in and take the window's appearance late, and two captures straight after each other can
    // agree mid-fade: capture until two that are 300 ms apart agree. Not more often: a capture holds the main thread,
    // which every other test waits for, some 40 ms.
    var last: NSBitmapImageRep?
    func settle() async {
        last = capture()
        var captured = ContinuousClock.now
        await waitUntil {
            guard ContinuousClock.now - captured >= .milliseconds(300) else { return false }
            let next = capture()
            defer { (last, captured) = (next, .now) }
            guard let a = last?.bitmapData, let b = next?.bitmapData, last?.size == next?.size else { return false }
            return memcmp(a, b, next?.bytesPerPlane ?? 0) == 0
        }
    }
    await settle()
    // Items made while the window is still settling collapse the search field and draw some glyphs for vibrancy
    // (white: `cacheDisplay` drops the filter), and which ones varies from run to run. Made again now, they are
    // laid out at the final size, as in a window the user sees.
    let toolbar = window.toolbar
    window.toolbar = nil
    window.toolbar = toolbar
    await settle()
    let rep = try #require(last)
    _ = try write(rep, name)
    return rep
}

/// The test runner’s icon is a folder; the generic app icon stands in for Kinofin’s, at the same size and margin.
@MainActor func useAnAppIcon() {
    NSApplication.shared.applicationIconImage = NSWorkspace.shared.icon(for: .applicationBundle)
}

/// Every view under `view`, depth first.
@MainActor func descendants(of view: NSView) -> [NSView] {
    view.subviews.flatMap { [$0] + descendants(of: $0) }
}

// MARK: Gestures

/// Ordered in, so SwiftUI's gestures answer events sent to it, but 30,000 pt off every screen: nothing shows on the
/// display, in Mission Control or in the window cycle, and it never takes the keyboard. A window that is never
/// ordered in (`offscreen`, `renderWindow`) draws, but its gestures hear nothing.
private final class FarWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// `view` in a whole titled window, as `renderWindow` makes, far off every screen. The caller orders it out.
@MainActor func farWindow(_ view: some View, size: CGSize) -> NSWindow {
    let controller = NSHostingController(rootView: view)
    controller.sceneBridgingOptions = .all
    controller.sizingOptions = []
    let far = NSPoint(x: -30_000, y: -30_000)
    let window = FarWindow(
        contentRect: NSRect(origin: far, size: size),
        styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered,
        defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentViewController = controller
    window.setContentSize(size)
    window.ignoresMouseEvents = true
    window.collectionBehavior = [.transient, .ignoresCycle, .stationary]
    window.setFrameOrigin(far)
    window.orderFrontRegardless()
    return window
}

/// Repeats a click or a drag until SwiftUI has taken it. Beside the other tests' windows the main thread can stand still for
/// longer than a press lasts: its events arrive in one go then, and SwiftUI misses them (two full runs of three, 2026-12-24).
@MainActor func gesture(until taken: @autoclosure () -> Bool, _ events: () async throws -> Void) async throws {
    for _ in 0..<10 where !taken() {
        try await events()
        try await Task.sleep(for: .milliseconds(300))
    }
}

/// A mouse event at `point` (the window's own, from its bottom left), for `NSWindow.sendEvent`.
@MainActor func mouse(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow) throws -> NSEvent {
    try #require(
        NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
}

/// The mean colour of a block of the window, in points from its top left: enough to tell one backdrop from another.
@MainActor func tint(of window: NSWindow, in block: CGRect) -> [Int] {
    guard let view = window.contentView?.superview, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
    else { return [] }
    view.layoutSubtreeIfNeeded()
    view.cacheDisplay(in: view.bounds, to: rep)
    let scale = CGFloat(rep.pixelsWide) / view.bounds.width
    var (red, green, blue, count) = (0.0, 0.0, 0.0, 0.0)
    for y in stride(from: Int(block.minY * scale), to: Int(block.maxY * scale), by: 8) {
        for x in stride(from: Int(block.minX * scale), to: Int(block.maxX * scale), by: 8) {
            guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
            red += color.redComponent
            green += color.greenComponent
            blue += color.blueComponent
            count += 1
        }
    }
    return [red, green, blue].map { Int($0 / max(count, 1) * 255) }
}
