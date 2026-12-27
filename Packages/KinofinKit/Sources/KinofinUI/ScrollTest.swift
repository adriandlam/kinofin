// Adapted from Loupe, the maintainer's own earlier app.
import Foundation
import KinofinKit
import SwiftUI

public struct ScrollRun: Sendable, Equatable {
    public var stats: FrameStats
    public var scrolledPoints: Double
    public var tilesShown: Int
    /// Ten seconds at the display link's own rate; 0 when it never fired.
    public var expectedFrames: Int
}

/// Scrolls a grid down for five seconds and back up for five at ten screens a second, counting the frames the main
/// thread missed.
@MainActor enum ScrollTest {
    static func run(library: LibraryModel, expected: Int, meter: FrameMeter) async -> ScrollRun {
        let (grid, scroll) = (library.grid(.movies), library.scroll(.movies))
        while library.items(in: grid).count < expected { try? await Task.sleep(for: .milliseconds(100)) }
        // The first screen's artwork lands before the clock starts.
        try? await Task.sleep(for: .seconds(2))
        meter.reset()
        var offset: CGFloat = 0
        var travelled: CGFloat = 0
        var frameDuration: TimeInterval?
        let started = ContinuousClock.now
        meter.onFrame = { duration in
            if frameDuration == nil { frameDuration = duration }
            let geometry = scroll.geometry
            let down = ContinuousClock.now - started < .seconds(5)
            let step = 10 * duration * geometry.viewport
            let next = min(max(offset + (down ? step : -step), 0), max(geometry.content - geometry.viewport, 0))
            travelled += abs(next - offset)
            offset = next
            scroll.position.scrollTo(y: offset)
        }
        try? await Task.sleep(for: .seconds(10))
        meter.onFrame = nil
        let expectedFrames = frameDuration.map { Int((10 / $0).rounded()) } ?? 0
        return ScrollRun(
            stats: meter.stats, scrolledPoints: Double(travelled), tilesShown: library.items(in: grid).count,
            expectedFrames: expectedFrames)
    }

    /// At most 1 % of frames missed, the display link ran, and the grid moved.
    nonisolated static func passes(_ run: ScrollRun) -> Bool {
        run.expectedFrames > 0 && run.stats.dropped * 100 <= run.stats.frames
            && run.stats.frames * 10 >= run.expectedFrames * 9 && run.scrolledPoints > 0 && run.tilesShown > 0
    }

    nonisolated static func report(_ run: ScrollRun) -> String {
        "KINOFIN_SCROLLTEST dropped=\(run.stats.dropped) frames=\(run.stats.frames) expected_frames=\(run.expectedFrames)"
            + " scrolled_pt=\(Int(run.scrolledPoints.rounded())) tiles=\(run.tilesShown)"
            + " footprint_mb=\(footprintBytes() / 1_048_576)"
    }

    nonisolated static func footprintBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }
}
