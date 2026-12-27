#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

struct PlaybackScrubber: View {
    let position: Int64?
    let duration: Int64?
    let step: Int
    let canSeek: Bool
    var chapters: [Chapter] = []
    let seek: (Int64) -> Void
    var heldPosition: Int64? = nil
    var heldRate: ScrubRate = .full
    var scrubbing: (Int64?, ScrubRate) -> Void = { _, _ in }
    @State private var drag: ScrubDrag?
    @GestureState private var holding = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var moved = false
    @State private var detents = ScrubDetents()
    @State private var markFeedback = 0
    @State private var edgeFeedback = 0
    @State private var snapped: Int64?
    @State private var rateFeedback = 0

    private var shown: Int64? { heldPosition ?? snapped ?? drag?.position ?? position }
    private var rate: ScrubRate { heldPosition != nil ? heldRate : drag?.rate ?? .full }
    private var held: Bool { enabled && (holding || heldPosition != nil) }
    private var enabled: Bool { canSeek && (duration ?? 0) > 0 }

    var body: some View {
        if enabled {
            scrubber.accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: adjust(forward: true)
                case .decrement: adjust(forward: false)
                @unknown default: break
                }
            }
        } else {
            scrubber
        }
    }

    private var scrubber: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                let width = geometry.size.width
                let x = ScrubPosition.x(ticks: shown, duration: duration, width: Double(width))
                ZStack(alignment: .leading) {
                    // The player's timeline, drawn the same: a 5 pt track, and a knob that grows under the finger.
                    Capsule().fill(.fill.secondary).frame(height: 5)
                    Capsule().fill(.white).frame(width: x, height: 5)
                    ForEach(NowPlayingExtras.chapterPositions(chapters, duration: duration, width: Double(width), thumb: enabled ? shown : nil), id: \.self) { tick in
                        // A gap cut through the track, played or not: one kind of mark along its length.
                        Rectangle().frame(width: 2, height: 5).offset(x: tick - 1).blendMode(.destinationOut)
                    }
                    if enabled {
                        Circle().fill(.white).frame(width: held ? 22 : 16, height: held ? 22 : 16)
                            .shadow(color: .black.opacity(0.3), radius: 3)
                            .animation(reduceMotion ? nil : TouchMotion.press, value: held)
                            // Its largest size, held: it grows about its middle, where an offset of its own jumped.
                            .frame(width: 22, height: 22).offset(x: x - 11)
                    }
                }
                .compositingGroup()
                .frame(height: 44)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .updating($holding) { _, state, _ in state = true }
                    .onChanged { value in
                        guard enabled else { return }
                        guard let position else { return }
                        var next = drag ?? ScrubDrag(position: position)
                        let oldRate = next.rate
                        let travel = Double(value.translation.width)
                        if travel != 0 { moved = true }
                        next.move(travel: travel, distanceBelowTrack: Double(value.location.y - 22), width: Double(width), duration: duration)
                        let mark = moved ? detents.position(Double(next.position), duration: Double(duration ?? 0), width: width,
                            chapters: NowPlayingExtras.chapterStarts(chapters, duration: duration).map(Double.init))
                            : (value: Double(next.position), tap: false)
                        if mark.tap {
                            if ScrubDetents.isEdge(mark.value, duration: Double(duration ?? 0)) { edgeFeedback += 1 } else { markFeedback += 1 }
                        }
                        if oldRate != next.rate {
                            if !mark.tap { rateFeedback += 1 }
                            AccessibilityNotification.Announcement(next.rate.announcement).post()
                        }
                        drag = next
                        snapped = moved ? (mark.value >= Double(Int64.max) ? Int64.max : Int64(mark.value)) : nil
                        scrubbing(snapped ?? next.position, next.rate)
                    }
                    .onEnded { _ in
                        if moved, let snapped { seek(snapped) }
                        endDrag()
                    })
            }
            .frame(height: 44)
            HStack {
                Text(PlaybackTime.elapsed(shown))
                Spacer(minLength: 4)
                if let label = rate.label { Text(label).lineLimit(1) }
                Spacer(minLength: 4)
                Text(PlaybackTime.remaining(position: shown, duration: duration))
            }
            .font(.footnote.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        // As the player's timeline reads.
        .accessibilityLabel("Timeline")
        .accessibilityValue("\(PlaybackTime.elapsed(shown)) of \(PlaybackTime.elapsed(duration))")
        // A chapter ticks; either end stops hard.
        .touchHaptic(.selection, trigger: markFeedback)
        .touchHaptic(.impact(flexibility: .rigid), trigger: edgeFeedback)
        .touchHaptic(.selection, trigger: rateFeedback)
        .onChange(of: holding) { _, value in if !value && drag != nil { endDrag() } }
        .onDisappear { if drag != nil { endDrag() } }
    }

    private func endDrag() {
        drag = nil
        moved = false
        detents = ScrubDetents()
        snapped = nil
        scrubbing(nil, .full)
    }

    private func adjust(forward: Bool) {
        if let ticks = ScrubPosition.step(from: shown, seconds: step, forward: forward, duration: duration) { seek(ticks) }
    }
}
#endif
