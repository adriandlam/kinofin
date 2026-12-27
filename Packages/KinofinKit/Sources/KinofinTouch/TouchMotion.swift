#if os(iOS)
import KinofinModels
import SwiftUI

enum TouchMotion {
    static func easeOut(_ duration: Double) -> Animation {
        let p = MotionTiming.easeOutPoints
        return .timingCurve(p.x1, p.y1, p.x2, p.y2, duration: duration)
    }
    static let press = Animation.smooth(duration: 0.16)
    static let toggle = Animation.smooth(duration: 0.2)
    static let reveal = Animation.smooth(duration: 0.25)
    static let move = Animation.smooth(duration: 0.28)
    static let release = Animation.spring(duration: 0.35, bounce: 0)
    static let downloadMorph = Animation.smooth(duration: 0.35)
    /// `LoadingIndicator`'s ring: one turn every 0.9 s. Linear and forever, as a turn that eased would look like it
    /// stops each time round, and it shows a wait, not a change of state. It turns under Reduce Motion too, as the
    /// system's spinner does.
    static let loaderSpin = Animation.linear(duration: 0.9).repeatForever(autoreverses: false)
    static let downloadSpin = Animation.linear(duration: 0.85).repeatForever(autoreverses: false)

    /// Another season's episodes come in from the side it lies on; with Reduce Motion they fade.
    static func seasonRow(forward: Bool, reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .opacity.combined(with: .offset(x: forward ? 16 : -16)), removal: .opacity)
    }
}
#endif
