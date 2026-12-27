import Foundation

public enum HeartPop {
    /// The heart grows past its size and settles inside a ring that spreads and thins. The one bounce.
    public static let duration = 0.35
    public static let overshootPoints = (x1: 0.17, y1: 0.89, x2: 0.32, y2: 1.49)
    public static let initialScale = 0.3
    public static let ringLineWidth = 1.5
    public static let ringScale = 2.0
    public static let ringOpacity = 0.6
}

public enum ProfileFaceAppearance {
    /// The Signed In face blinks once after it arrives. Not with Reduce Motion.
    public static let blinkDelay: Duration = .milliseconds(450)

    /// The eyes' size and gap (12%, 27.5% and 10% of the face), on whole pixels with even margins. Off the grid, a
    /// 24 pt face on a 1x display drew them thinner and further apart than first run's 64 pt one (owner, 2026-12-05).
    public static func eyes(size: CGFloat, scale: CGFloat) -> (width: CGFloat, height: CGFloat, gap: CGFloat) {
        let px = (size * scale).rounded()
        // To the nearest pixel; then, where the margins would be uneven, one pixel toward the exact share.
        func snap(_ share: CGFloat, leaving rest: CGFloat) -> CGFloat {
            let exact = px * share, near = max(1, exact.rounded())
            guard (px - rest - near).truncatingRemainder(dividingBy: 2) != 0 else { return near }
            return near > exact ? near - 1 : near + 1
        }
        let width = max(1, (px * 0.12).rounded())
        let gap = snap(0.10, leaving: 2 * width)
        let height = snap(0.275, leaving: 0)
        return (width / scale, height / scale, gap / scale)
    }

    /// Blue (0) for the owner, and for anyone while there is none; else FNV-1a of the name over the other colours. Not
    /// `hashValue`: the colour must be the same on every launch. The name as typed and as the server spells it are one
    /// key.
    public static func faceColourIndex(name: String, owner: String?, paletteCount: Int) -> Int {
        let key = { (s: String) in s.trimmingCharacters(in: .whitespaces).lowercased() }
        guard paletteCount > 1, let owner, !key(owner).isEmpty, key(owner) != key(name) else { return 0 }
        var hash: UInt32 = 2_166_136_261
        for byte in key(name).utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16_777_619
        }
        return 1 + Int(hash) % (paletteCount - 1)
    }
}
