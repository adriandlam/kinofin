import Foundation
import KinofinKit

// What the player says about values KinofinKit works out.

extension PlaybackDecision {
    /// The reasons in words for the playback info panel; never a codec name.
    public static func reasonText(_ reasons: [String]) -> [String] {
        let words = [
            "ContainerNotSupported": "The file’s container", "VideoCodecNotSupported": "The video format",
            "VideoCodecTagNotSupported": "The file’s container",
            "AudioCodecNotSupported": "The audio format", "SubtitleCodecNotSupported": "Subtitles burned in",
            "AudioChannelsNotSupported": "The audio channels", "VideoRangeTypeNotSupported": "The video’s HDR format",
            "VideoBitrateNotSupported": "The quality limit", "ContainerBitrateExceedsLimit": "The quality limit",
            "VideoResolutionNotSupported": "The video’s resolution", "VideoLevelNotSupported": "The video format",
            "VideoProfileNotSupported": "The video format", "VideoBitDepthNotSupported": "The video’s color depth",
            "AudioIsExternal": "Audio from another file", "AudioBitrateNotSupported": "The audio quality",
        ]
        var seen = Set<String>()
        return reasons.map { reason in
            words[reason] ?? reason.replacing("NotSupported", with: "").replacing(/([a-z])([A-Z])/) { "\($0.1) \($0.2.lowercased())" }
        }
        .filter { seen.insert($0).inserted }
    }
}

extension SubtitleSync {
    /// "On time", "250 ms later", "1,500 ms earlier": in the steps' own unit (owner, 2026-12-05).
    public static func label(_ offset: Double) -> String {
        guard abs(offset) >= step / 2 else { return "On time" }
        let ms = Int((abs(offset) * 1000).rounded()).formatted(.number.locale(Locale(identifier: "en_US")))
        return "\(ms) ms \(offset > 0 ? "later" : "earlier")"
    }
}

extension AudioTrackMatch {
    public static let unavailable = "Couldn’t switch audio. Choose another track."
}

public enum SubtitleTrackMatch {
    public static let unavailable = "Couldn’t load those subtitles. Choose another track."
}
