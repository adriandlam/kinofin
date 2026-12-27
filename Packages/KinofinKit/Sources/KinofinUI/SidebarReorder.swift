// Adapted from Loupe, the maintainer's own earlier app.
import AppKit

/// A row of the sidebar's Library groups is dragged as itself, on a solid plate, straight up or down within its group,
/// and the rows it passes slide out of its way (the owner, 2026-12-22: "the same reordering implementation" as Loupe).
/// AppKit's row drag (a translucent copy that follows the pointer anywhere) cannot be held to one axis, so a press on
/// such a row never reaches the list: it is taken here, the row selected as a click would, and a drag past
/// `Motion.reorderThreshold` moves the row. Escape puts it back.
@MainActor final class SidebarReorder {
    /// How many rows each group that can be arranged holds: the list's first sections, in its order.
    var counts: [Int] = []
    /// The row at place `from` of a group was dropped at place `to`.
    var move: (_ group: Int, _ from: Int, _ to: Int) -> Void = { _, _, _ in }
    /// The selected row was pressed again: AppKit tells nobody of that, and it leads back to the row's own page.
    var again: () -> Void = {}
    /// Called as a row lifts: the selection's glide and the hover fill get out of the way.
    var lifted: () -> Void = {}
    /// How far into a row its checkbox reaches: a press there is the checkbox's, not the row's.
    var checkbox: CGFloat = 0
    /// The selection's insets in its row and its corner radius, so the plate is the selection's shape.
    var shape: () -> (insets: NSEdgeInsets, radius: CGFloat)? = { nil }
    var reducesMotion = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private weak var outline: NSTableView?
    private var monitor: Any?
    /// The row pressed, and where, in the list's coordinates.
    private var press: (row: Int, y: CGFloat)?
    private var drag: Drag?

    private struct Drag {
        let group: Int
        let rows: Range<Int>
        let origin: Int
        var target: Int
        /// From one row's top to the next one's.
        let step: CGFloat
        /// Each of its rows' views and their frames before the drag; nil for a row not drawn.
        let views: [NSTableRowView?]
        let frames: [CGRect]
        let plate: Plate
    }

    func attach(_ outline: NSTableView) {
        self.outline = outline
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .keyDown])
        { [weak self] event in
            // Monitors run on the main thread; NSEvent is not Sendable, so it is handed over unchecked.
            nonisolated(unsafe) let event = event
            let passes = MainActor.assumeIsolated { self?.passes(event) ?? true }
            return passes ? event : nil
        }
    }

    func detach() {
        // Taken off screen with a row in hand: nothing may stay lifted.
        if drag != nil { finish(moved: false) }
        press = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// False for an event taken here, which the window then never sees.
    func passes(_ event: NSEvent) -> Bool {
        guard let outline, let window = outline.window, event.window === window else { return true }
        let point = outline.convert(event.locationInWindow, from: nil)
        switch event.type {
        case .leftMouseDown:
            // Control-click is the right-click menu's; a double click goes to the list.
            guard drag == nil, event.clickCount == 1, !event.modifierFlags.contains(.control),
                case let row = outline.row(at: point), group(of: row) != nil, point.x >= checkbox,
                window.contentView?.superview?.hitTest(event.locationInWindow)?.isDescendant(of: outline) == true
            else { return true }
            press = (row, point.y)
            if outline.selectedRow == row { again() }
            // As the list would have: Delete is the chosen row's. The sidebar refuses the keys.
            if !outline.refusesFirstResponder { window.makeFirstResponder(outline) }
            outline.selectRowIndexes([row], byExtendingSelection: false)
            return false
        case .leftMouseDragged:
            guard let press else { return true }
            if drag == nil {
                guard abs(point.y - press.y) >= Motion.reorderThreshold else { return false }
                lift(press.row)
            }
            follow(point.y - press.y)
            return false
        case .leftMouseUp:
            guard press != nil else { return true }
            press = nil
            land()
            return false
        case .keyDown where event.keyCode == 53 && drag != nil:  // Escape
            press = nil
            putBack()
            return false
        default:
            return true
        }
    }

    /// The group `row` is in and that group's rows. Each section of the list starts with its header, a blank one here;
    /// the groups are its first sections. Nil for any other row, and while the list and the model disagree.
    private func group(of row: Int) -> (index: Int, rows: Range<Int>)? {
        guard let outline else { return nil }
        let headers = (outline as? NSOutlineView).map { outline in
            (0..<outline.numberOfRows).filter { row in
                outline.item(atRow: row).map { outline.delegate?.outlineView?(outline, isGroupItem: $0) == true } ?? false
            }
        } ?? []
        // A list with no sections is one group (Settings › Home).
        if headers.isEmpty { return counts == [outline.numberOfRows] && row >= 0 ? (0, 0..<outline.numberOfRows) : nil }
        guard let index = headers.lastIndex(where: { $0 < row }), index < counts.count, !headers.contains(row) else {
            return nil
        }
        let end = index + 1 < headers.count ? headers[index + 1] : outline.numberOfRows
        let rows = (headers[index] + 1)..<end
        return rows.count == counts[index] ? (index, rows) : nil
    }

    private func lift(_ row: Int) {
        guard let outline, let (group, rows) = group(of: row), let view = outline.rowView(atRow: row, makeIfNecessary: false)
        else { press = nil; return }
        lifted()
        let views = rows.map { outline.rowView(atRow: $0, makeIfNecessary: false) }
        let frames = rows.map { r in views[r - rows.lowerBound]?.frame ?? outline.rect(ofRow: r) }
        let step = rows.count > 1 ? frames[1].minY - frames[0].minY : frames[0].height
        let (insets, radius) = shape() ?? (NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10), 8)
        let plate = Plate(
            frame: CGRect(
                x: insets.left, y: insets.top, width: view.bounds.width - insets.left - insets.right,
                height: view.bounds.height - insets.top - insets.bottom), radius: radius)
        view.addSubview(plate, positioned: .below, relativeTo: nil)
        view.wantsLayer = true
        view.layer?.zPosition = 1
        plate.show(reducesMotion() ? 0 : Motion.reorderLift)
        drag = Drag(
            group: group, rows: rows, origin: row - rows.lowerBound, target: row - rows.lowerBound, step: step, views: views,
            frames: frames, plate: plate)
    }

    /// The held row follows the pointer up and down only; the rows it has passed slide toward the place it left.
    private func follow(_ dy: CGFloat) {
        guard var drag else { return }
        let last = drag.rows.count - 1
        let offset = Motion.reorderOffset(
            dy, min: -CGFloat(drag.origin) * drag.step, max: CGFloat(last - drag.origin) * drag.step,
            height: drag.step)
        drag.views[drag.origin]?.setFrameOrigin(drag.frames[drag.origin].origin.applying(.init(translationX: 0, y: offset)))
        let target = Motion.reorderTarget(origin: drag.origin, offset: offset, height: drag.step, count: drag.rows.count)
        guard target != drag.target else { return }
        drag.target = target
        self.drag = drag
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        animate(Motion.reorderShift) {
            for place in drag.views.indices where place != drag.origin {
                let shift = Motion.reorderShift(
                    place: place, origin: drag.origin, target: target, height: drag.step)
                drag.views[place]?.animator().setFrameOrigin(
                    drag.frames[place].origin.applying(.init(translationX: 0, y: shift)))
            }
        }
    }

    /// Into the place it is over, then the model takes the new order.
    private func land() {
        guard let drag else { return }
        let to = drag.frames[drag.target].origin
        drag.plate.hide(reducesMotion() ? 0 : Motion.reorderShift)
        animate(Motion.reorderShift, {
            drag.views[drag.origin]?.animator().setFrameOrigin(to)
        }) { [weak self] in self?.finish(moved: drag.target != drag.origin) }
    }

    /// Every row back where it was.
    private func putBack() {
        guard var drag else { return }
        drag.target = drag.origin
        self.drag = drag
        drag.plate.hide(reducesMotion() ? 0 : Motion.reorderShift)
        animate(Motion.reorderShift, {
            for (view, frame) in zip(drag.views, drag.frames) { view?.animator().setFrameOrigin(frame.origin) }
        }) { [weak self] in self?.finish(moved: false) }
    }

    private func finish(moved: Bool) {
        guard let drag, let outline else { return }
        self.drag = nil
        drag.plate.removeFromSuperview()
        drag.views[drag.origin]?.layer?.zPosition = 0
        if moved {
            move(drag.group, drag.origin, drag.target)
            // The list redraws the rows in their new order; laid out again here in case it reuses the moved views
            // in place, which would leave them where the drag put them.
            DispatchQueue.main.async {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0
                    outline.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: drag.rows))
                }
            }
        } else {
            for (view, frame) in zip(drag.views, drag.frames) { view?.setFrameOrigin(frame.origin) }
        }
    }

    private func animate(
        _ duration: TimeInterval, _ changes: () -> Void, then done: (@MainActor () -> Void)? = nil
    ) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = reducesMotion() ? 0 : duration
            context.timingFunction = Motion.easeOutTiming
            changes()
        } completionHandler: {
            MainActor.assumeIsolated { done?() }
        }
    }

    /// Under the held row: solid, so the rows it passes never show through it, with a shadow that says it is lifted.
    final class Plate: NSView {
        init(frame: NSRect, radius: CGFloat) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.cornerRadius = radius
            layer?.cornerCurve = .continuous
            layer?.shadowColor = NSColor.black.cgColor
            layer?.shadowOffset = CGSize(width: 0, height: -2)
            layer?.shadowRadius = 6
            layer?.opacity = 0
            setAccessibilityElement(false)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override var wantsUpdateLayer: Bool { true }

        // The plain appearance, not the sidebar's vibrant one, which would resolve the fill for a blend this layer does
        // not get (as `Hover` does). White in light; in dark a grey a step above the sidebar, so it reads as raised.
        override func updateLayer() {
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            layer?.backgroundColor = dark ? NSColor(white: 0.27, alpha: 1).cgColor : NSColor.white.cgColor
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func show(_ duration: TimeInterval) { fade(to: 1, shadow: 0.22, duration) }
        func hide(_ duration: TimeInterval) { fade(to: 0, shadow: 0, duration) }

        private func fade(to opacity: Float, shadow: Float, _ duration: TimeInterval) {
            guard let layer else { return }
            CATransaction.begin()
            CATransaction.setAnimationDuration(duration)
            CATransaction.setAnimationTimingFunction(Motion.easeOutTiming)
            CATransaction.setDisableActions(duration == 0)
            for (key, value) in [("opacity", opacity), ("shadowOpacity", shadow)] {
                let from = layer.presentation()?.value(forKeyPath: key) ?? layer.value(forKeyPath: key)
                layer.setValue(value, forKeyPath: key)
                guard duration > 0 else { continue }
                let animation = CABasicAnimation(keyPath: key)
                animation.fromValue = from
                layer.add(animation, forKey: key)
            }
            CATransaction.commit()
        }
    }
}
