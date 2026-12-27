// Adapted from Loupe, the maintainer's own earlier app.
import AppKit
import SwiftUI

/// The selection moves to the new row. At rest it is the system's own; only while it moves is the new row's selection
/// hidden and a copy of it, the same material, glided or faded under the rows.
struct SelectionMotion: NSViewRepresentable {
    /// The groups whose rows can be dragged into order (`SidebarReorder`, on the same list), and what that does.
    let counts: [Int]
    let move: (_ group: Int, _ from: Int, _ to: Int) -> Void
    let again: () -> Void

    func makeNSView(context: Context) -> SidebarSelectionMotion { SidebarSelectionMotion() }

    func updateNSView(_ view: SidebarSelectionMotion, context: Context) {
        view.reorder.counts = counts
        view.reorder.move = move
        view.reorder.again = again
    }
}

/// Watches the sidebar's outline view, found beside it in the hosting view.
final class SidebarSelectionMotion: NSView {
    let reorder = SidebarReorder()
    private weak var outline: NSOutlineView?
    /// The selected row's item, not its index: pinned albums load and sections fold after the list appears.
    private var last: AnyObject?
    private var glide: Glide?
    private var sliding = false
    /// The system's selection, hidden under the glide.
    private weak var covered: NSView?
    /// The new row, its emphasis held off while the glide moves.
    private var held: NSTableRowView?
    private var generation = 0
    /// Where the pointer is in the window; nil once it has left the list.
    private var pointer: NSPoint?
    private var hover: Hover?
    /// The selection's insets in its row, and its corner radius: the hover fill's shape. Kept from the last selection
    /// seen, as the selected row can be scrolled away or folded; insets, not a frame, so it follows the sidebar's width.
    private var shape: (insets: NSEdgeInsets, radius: CGFloat)?

    /// The row under the pointer, filled quietly. The renders, which have no pointer, set it directly.
    var hovered: Int? {
        didSet { if hovered != oldValue { placeHover() } }
    }

    init() { super.init(frame: .zero) }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        reorder.detach()
        guard window != nil else { return }
        if let outline { return reorder.attach(outline) }
        // The list is made in the same update as this view: look once it is in the hierarchy.
        DispatchQueue.main.async { [weak self] in self?.attach() }
    }

    // ponytail: one look, one turn after the view lands, taking the nearest outline. No outline by then leaves the
    // motion off (the system's selection as before); a second List in the window needs a tag to find this one.
    private func attach() {
        var ancestor = superview
        while let view = ancestor, outline == nil {
            outline = descendants(of: view).lazy.compactMap { $0 as? NSOutlineView }.first
            ancestor = view.superview
        }
        // A focused list draws its selection in the accent colour; the sidebar's stays grey (⌘1 to ⌘3 move it).
        outline?.refusesFirstResponder = true
        guard let outline else { return }
        last = selectedItem(outline)
        reorder.lifted = { [weak self] in
            self?.settle()
            self?.hovered = nil
        }
        reorder.shape = { [weak self] in self?.shape }
        reorder.attach(outline)
        NotificationCenter.default.addObserver(
            self, selector: #selector(selectionChanged), name: NSOutlineView.selectionDidChangeNotification,
            object: outline)
        // Scrolling moves the rows under a pointer that stays still.
        if let clip = outline.enclosingScrollView?.contentView {
            NotificationCenter.default.addObserver(
                self, selector: #selector(updateHover), name: NSView.boundsDidChangeNotification, object: clip)
        }
        outline.addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                owner: self))
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseMoved(with event: NSEvent) {
        pointer = event.locationInWindow
        updateHover()
    }

    override func mouseExited(with event: NSEvent) {
        pointer = nil
        updateHover()
    }

    @objc private func updateHover() {
        guard let outline else { return }
        hovered = Motion.sidebarHover(
            at: pointer.map { outline.convert($0, from: nil) },
            rows: (0..<outline.numberOfRows).map { outline.rect(ofRow: $0) },
            isHeader: { row in
                outline.item(atRow: row).map { outline.delegate?.outlineView?(outline, isGroupItem: $0) == true }
                    ?? false
            },
            selected: outline.selectedRow, buttonDown: NSEvent.pressedMouseButtons != 0)
    }

    // ponytail: placed when the hovered row changes; rows added or folded under a still pointer leave it where it was
    // until the pointer moves.
    private func placeHover() {
        let fade = Motion.hoverFade(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        if let old = hover {
            hover = nil
            if let fade {
                // From where it is now: it may still be on its way in.
                Self.fade(old, from: old.layer?.presentation()?.opacity ?? 1, to: 0, fade.out) {
                    old.removeFromSuperview()
                }
            } else {
                old.removeFromSuperview()
            }
        }
        guard let outline, let hovered else { return }
        if outline.selectedRow >= 0, let rowView = outline.rowView(atRow: outline.selectedRow, makeIfNecessary: false),
            let selection = Self.selection(in: rowView)
        {
            let (frame, row) = (selection.convert(selection.bounds, to: outline), rowView.frame)
            let insets = NSEdgeInsets(
                top: frame.minY - row.minY, left: frame.minX - row.minX, bottom: row.maxY - frame.maxY,
                right: row.maxX - frame.maxX)
            shape = (insets, selection.layer?.cornerRadius ?? 0)
        }
        guard let shape else { return }
        let (row, insets) = (outline.rect(ofRow: hovered), shape.insets)
        let fill = Hover(
            frame: CGRect(
                x: row.minX + insets.left, y: row.minY + insets.top, width: row.width - insets.left - insets.right,
                height: row.height - insets.top - insets.bottom))
        fill.layer?.cornerRadius = shape.radius
        outline.addSubview(fill, positioned: .below, relativeTo: nil)
        // A zero-length Core Animation runs the default 0.25 s, so an instant fade in adds none.
        if let fade, fade.in > 0 { Self.fade(fill, from: 0, to: 1, fade.in) }
        hover = fill
    }

    /// Opacity only. The view has its final value at once and the animation runs over it: a fill on its way out
    /// already reads as gone (alpha 0), and a render, which draws no animation, shows the end.
    private static func fade(
        _ view: Hover, from: Float, to: CGFloat, _ duration: TimeInterval, then done: (@MainActor () -> Void)? = nil
    ) {
        view.alphaValue = to
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = from
        animation.duration = duration
        animation.timingFunction = Motion.easeOutTiming
        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { done?() } }
        view.layer?.add(animation, forKey: "opacity")
        CATransaction.commit()
    }

    private static func selection(in rowView: NSTableRowView) -> NSVisualEffectView? {
        rowView.subviews.lazy.compactMap { $0 as? NSVisualEffectView }.first { $0.material == .selection }
    }

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    private func selectedItem(_ outline: NSOutlineView) -> AnyObject? {
        outline.selectedRow >= 0 ? outline.item(atRow: outline.selectedRow) as AnyObject? : nil
    }

    @objc private func selectionChanged() {
        guard let outline else { return }
        updateHover()
        let row = outline.selectedRow
        // A change made in code deselects first: the move is from the row before that. SwiftUI also selects the row
        // already selected again, which must not stop the glide on its way there.
        guard let item = selectedItem(outline), item !== last else { return }
        defer { last = item }
        let old = last.map { outline.row(forItem: $0) }.flatMap { $0 >= 0 ? $0 : nil }
        guard let rowView = outline.rowView(atRow: row, makeIfNecessary: false),
            let selection = Self.selection(in: rowView)
        else { return settle() }
        let to = selection.convert(selection.bounds, to: outline)
        let from = old.map { to.offsetBy(dx: 0, dy: outline.rect(ofRow: $0).minY - rowView.frame.minY) }
        var visible = outline.visibleRect
        if let insets = outline.enclosingScrollView?.contentInsets {
            visible.origin.y += insets.top
            visible.size.height -= insets.top + insets.bottom
        }
        let move = Motion.sidebarMove(
            from: from, to: to, visible: visible, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        guard let from, move != .none else { return settle() }
        // Interrupted mid-glide: on from where the glide is now.
        let start = sliding ? glide?.layer?.presentation()?.frame ?? from : from
        settle()
        let glide = Glide(copying: selection)
        outline.addSubview(glide, positioned: .below, relativeTo: nil)
        self.glide = glide
        if move == .slide {
            covered = selection
            selection.alphaValue = 0
            // The new row's label turns white with the selection; held in its plain colour until the glide lands, it
            // is never white on the bare sidebar. A fade leaves the new selection whole from the start instead: held,
            // its emphasis would turn it grey until the end.
            held = rowView
            rowView.isEmphasized = false
        }
        glide.frame = start
        sliding = move == .slide
        // A later move settles this one first; the generation keeps this one from settling the later one.
        let current = generation
        NSAnimationContext.runAnimationGroup { context in
            context.duration = move == .slide ? Motion.sidebarSlide : Motion.sidebarFade
            context.timingFunction = Motion.easeOutTiming
            if move == .slide { glide.animator().frame = to } else { glide.animator().alphaValue = 0 }
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated { if self?.generation == current { self?.settle() } }
        }
        // Handed to the render server now: the glide runs there while the main thread builds the new page.
        CATransaction.flush()
    }

    /// The system's selection back, the copy gone.
    private func settle() {
        generation += 1
        covered?.alphaValue = 1
        covered = nil
        // Worked out again, not put back: the window can stop being key, or the focus leave the list, mid-glide.
        if let held, let outline {
            let responder = outline.window?.firstResponder as? NSView
            held.isEmphasized = outline.window?.isKeyWindow == true && responder?.isDescendant(of: outline) == true
        }
        held = nil
        glide?.removeFromSuperview()
        glide = nil
        sliding = false
    }

    /// The same material, shape and emphasis as the selection it copies; never hit and never read by VoiceOver.
    final class Glide: NSVisualEffectView {
        convenience init(copying selection: NSVisualEffectView) {
            self.init(frame: selection.frame)
            material = selection.material
            blendingMode = selection.blendingMode
            state = selection.state
            isEmphasized = selection.isEmphasized
            wantsLayer = true
            layer?.cornerRadius = selection.layer?.cornerRadius ?? 0
            layer?.cornerCurve = selection.layer?.cornerCurve ?? .continuous
            layer?.masksToBounds = true
            setAccessibilityElement(false)
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    /// The system's quaternary fill, under the rows as the glide is.
    final class Hover: NSView {
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.cornerCurve = .continuous
            setAccessibilityElement(false)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override var wantsUpdateLayer: Bool { true }

        // Here, not once: a layer's colour does not follow the appearance by itself. The sidebar's vibrant appearance
        // resolves the fill to an opaque grey (near black in dark) meant for a vibrancy blend this layer does not get;
        // the plain light or dark appearance gives the translucent fill.
        override func updateLayer() {
            let plain = NSAppearance(named: effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) ?? .aqua)
            plain?.performAsCurrentDrawingAppearance { layer?.backgroundColor = NSColor.quaternarySystemFill.cgColor }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
