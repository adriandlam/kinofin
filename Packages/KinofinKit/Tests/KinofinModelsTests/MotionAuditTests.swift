import Foundation
import Testing

/// Every animation runs on Kinofin's ease-out (Motion), so the whole app moves alike: the system's gentle ease-out and
/// ease-in-out read as sluggish (2026-12-01). Allowed: the hero's cross-fade between two pictures, the
/// command bar's push (a critically damped spring), and the hero's bar and Up Next's ring, which measure
/// time.
@Test func everyAnimationUsesKinofinsCurve() throws {
    let offenders = try motionOffenders(in: "KinofinUI", allowed: ["heroAdvance", "heroDwell", "countdown", "barPush"])
    #expect(offenders.isEmpty, "\(offenders.joined(separator: "\n"))")
}

/// iPhone and iPad: every animation is a TouchMotion curve, defined in TouchMotion.swift alone. Allowed:
/// the release spring, and the linear fills that measure something (the skip ring's time, a download's progress).
@Test func everyTouchAnimationUsesTouchMotion() throws {
    let offenders = try motionOffenders(in: "KinofinTouch", allowed: ["value: left)", "value: progress)"], skipping: "TouchMotion.swift")
    #expect(offenders.isEmpty, "\(offenders.joined(separator: "\n"))")
}

/// Every haptic goes through TouchHaptics, one place for which device feels what and when.
@Test func everyHapticGoesThroughTouchHaptics() throws {
    var offenders: [String] = []
    for folder in ["../../Sources/KinofinTouch", "../../../../App-iOS"] {
        offenders += try lines(in: folder, skipping: "TouchHaptics.swift") { $0.contains(".sensoryFeedback(") || $0.contains("FeedbackGenerator") }
    }
    #expect(offenders.isEmpty, "\(offenders.joined(separator: "\n"))")
}

private func motionOffenders(in target: String, allowed: [String], skipping skipped: String? = nil) throws -> [String] {
    let pattern = /\.(easeInOut|easeIn|spring|bouncy|snappy|smooth|interactiveSpring)\b|\.easeOut\(duration|\.linear\(/
    return try lines(in: "../../Sources/\(target)", skipping: skipped) { line in
        line.contains(pattern) && !allowed.contains(where: { line.contains($0) })
    }
}

/// Uncommented lines of the Swift files under `folder` (relative to this file) that `matches` picks out.
func lines(in folder: String, skipping skipped: String?, where matches: (Substring) -> Bool) throws -> [String] {
    let sources = URL(filePath: #filePath).deletingLastPathComponent().appending(path: folder).standardized
    let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
    var found: [String] = []
    for case let file as URL in files where file.pathExtension == "swift" && file.lastPathComponent != skipped {
        for (n, line) in try String(contentsOf: file, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).enumerated()
        where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") && matches(line) {
            found.append("\(file.lastPathComponent):\(n + 1): \(line.trimmingCharacters(in: .whitespaces))")
        }
    }
    return found
}
