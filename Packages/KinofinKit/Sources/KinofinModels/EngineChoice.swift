import KinofinKit

public enum EngineChoice {
    /// ASS and SSA carry the look their maker gave them, and only mpv draws it: AVPlayer gets the words from the server.
    public static func keepsStyle(_ subtitle: MediaStream?) -> Bool {
        ["ass", "ssa"].contains(subtitle?.codec?.lowercased() ?? "")
    }

    static let ownStyle = "These subtitles keep their own style."
    private static let videoAsItIs = "The video plays as it is, without converting."
    private static let audioAsItIs = "The audio plays as it is."

    /// What is left of `reason` for the next stream: once the quality is lowered, nothing plays as it is any more.
    package static func kept(_ reason: String?, method: PlayMethod) -> String? {
        method == .transcode && [videoAsItIs, audioAsItIs].contains(reason) ? nil : reason
    }

    /// Why mpv should play this instead of AVPlayer; nil keeps AVPlayer.
    public static func mpvReason(
        decision: PlaybackDecision, copy: PlayableCopy, subtitle: MediaStream?, audio: MediaStream?,
        audioOffset: Double, limited: Bool, showsHDR: Bool, multichannel: Bool
    ) -> String? {
        // Nothing automatic may cost HDR, and a capped link needs the server's conversion.
        if copy.isHDR && !showsHDR || limited { return nil }
        if keepsStyle(subtitle) { return ownStyle }
        if PlaybackDecision.convertsVideo(decision.reasons) { return videoAsItIs }
        if ["truehd", "dts"].contains(audio?.codec?.lowercased() ?? ""), decision.reasons.contains("AudioCodecNotSupported"),
            multichannel
        {
            return audioAsItIs
        }
        return audioOffset != 0 ? "This show’s audio delay needs mpv." : nil
    }

    /// mpv can present this copy's HDR on this display, in a build where that has been verified.
    public static func showsHDR(_ copy: PlayableCopy, display: DisplayCapabilities, verified: Bool) -> Bool {
        verified && display.supportsHDR && copy.isHDR
    }
}
