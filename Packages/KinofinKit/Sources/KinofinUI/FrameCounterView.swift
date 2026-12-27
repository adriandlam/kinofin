// Adapted from Loupe, the maintainer's own earlier app.
import AppKit
import SwiftUI

/// A label that counts frames from its own display link. It draws itself, so the counter costs no SwiftUI updates.
public struct FrameCounterView: NSViewRepresentable {
    let meter: FrameMeter

    public init(meter: FrameMeter) { self.meter = meter }

    public func makeNSView(context: Context) -> CounterView { CounterView(meter: meter) }
    public func updateNSView(_ view: CounterView, context: Context) {}

    @MainActor public final class CounterView: NSView {
        private let meter: FrameMeter
        private let label = NSTextField(labelWithString: "dropped 0  0 frames")
        private var link: CADisplayLink?

        init(meter: FrameMeter) {
            self.meter = meter
            super.init(frame: .zero)
            wantsLayer = true
            layer?.backgroundColor = NSColor.black.withAlphaComponent(0.75).cgColor
            layer?.cornerRadius = 6
            label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            label.textColor = .white
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
                label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
                label.topAnchor.constraint(equalTo: topAnchor, constant: 4),
                label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            ])
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        public override var intrinsicContentSize: NSSize { NSSize(width: 190, height: 24) }

        public override func viewDidMoveToWindow() {
            link?.invalidate()
            link = nil
            guard window != nil else { return }
            let link = displayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        @objc private func tick(_ link: CADisplayLink) {
            meter.record(timestamp: link.timestamp, frameDuration: link.targetTimestamp - link.timestamp)
            let s = meter.stats
            if s.frames % 30 == 0 { label.stringValue = "dropped \(s.dropped)  \(s.frames) frames" }
        }
    }
}
