import Foundation
import KinofinKit

public enum PlaybackPlan: Equatable, Sendable {
    case play(PlayableCopy)
    /// Another copy plays; a corner card says "Playing from <server>" and why.
    case fallBack(to: PlayableCopy, reason: String)
    /// Only this copy, and it would lose HDR: asked first.
    case ask(question: String, copy: PlayableCopy)
    /// Nothing plays; a corner card says why.
    case none(reason: String)
}

/// Which copy really plays: another one when the chosen server is down, and never a silent
/// re-encode of 4K HDR, which loses HDR and may not keep up.
public enum PlaybackChoice {
    /// Why a copy's video would be encoded again: subtitles burned into it, or a format the device doesn't play.
    public enum Reencode: Sendable { case subtitles, format }

    public static func plan(
        chosen: PlayableCopy, copies: [PlayableCopy], unreachable: Set<String>, device: DeviceIdiom,
        reencodesVideo: (PlayableCopy) -> Bool,
        why: Reencode = .subtitles
    ) -> PlaybackPlan {
        let others = copies.filter { $0 != chosen && !unreachable.contains($0.serverID) }
        if unreachable.contains(chosen.serverID) {
            let reason = "\(chosen.serverName) isn’t reachable."
            guard let other = others.max(by: { $0.width < $1.width }) else {
                return .none(reason: reason)
            }
            return .fallBack(to: other, reason: reason)
        }
        guard chosen.isHDR, reencodesVideo(chosen) else { return .play(chosen) }
        if let other = others.first(where: { !reencodesVideo($0) }) {
            return .fallBack(to: other, reason: "The \(chosen.quality) copy would lose HDR.")
        }
        let question =
            switch why {
            case .subtitles: "Turning on these subtitles means \(chosen.serverName) re-encodes the video in SDR. Play in SDR?"
            case .format: "\(chosen.serverName) has to re-encode this video in SDR for this \(device.name). Play in SDR?"
            }
        return .ask(question: question, copy: chosen)
    }
}
