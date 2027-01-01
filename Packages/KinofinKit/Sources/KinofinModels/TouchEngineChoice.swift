import Foundation
import KinofinKit

package enum TouchEngineChoice {
    package static func prefersMPVForAudio(nightAudio: Bool, volumeBoost: VolumeBoost, isHDR: Bool, method: PlayMethod) -> Bool {
        (nightAudio || volumeBoost != .off) && !isHDR && method != .transcode
    }

    /// The phone also keeps audio that would be converted to stereo, and picture subtitles that AVPlayer cannot draw.
    /// Whatever else AVPlayer would need the server to repackage plays in mpv as the file it is.
    static func mpvReason(
        _ av: PlaybackDecision, copy: PlayableCopy, subtitle: MediaStream?, audio: MediaStream?,
        limited: Bool
    ) -> String? {
        guard !limited, !PlayerPolicy.bitrateLimited(av) else { return nil }
        guard !copy.isHDR || av.method == .transcode else { return nil }
        guard av.method != .directPlay else { return nil }

        if ["pgssub", "dvdsub", "dvbsub"].contains(subtitle?.codec?.lowercased() ?? ""),
            av.reasons.contains(where: { $0.hasPrefix("Subtitle") })
        {
            return "These subtitles keep their own style."
        }

        if let reason = EngineChoice.mpvReason(
            decision: av, copy: copy, subtitle: subtitle, audio: audio, audioOffset: 0,
            limited: false, showsHDR: av.method == .transcode, multichannel: true
        ) { return reason }

        if av.method == .transcode { return "The video plays as it is, without converting." }
        if av.reasons.contains(where: { $0.hasPrefix("Audio") }) { return "The audio plays as it is." }
        if query(av, "allowAudioStreamCopy") == "false" { return "The audio plays as it is." }
        // Only the container is in AVPlayer's way (an MKV).
        return "The file plays as it is."
    }

    /// A download has no server to say what AVPlayer plays, so its file is held to what a server is told. AVPlayer
    /// plays most of the rest black or silent, with no error to fall back on. What isn't known counts as fine.
    static func needsMPV(container: String, streams: [MediaStream], audio: Int?, av1: Bool) -> Bool {
        func unlisted(_ value: String?, _ list: [String]) -> Bool {
            value.map { !list.contains($0.lowercased()) } ?? false
        }
        let video = streams.first { $0.type == .video }
        let sound = streams.first { $0.type == .audio && $0.index == audio }
        return unlisted(container, DeviceProfile.containers)
            || unlisted(video?.codec, DeviceProfile.videoCodecs(av1: av1))
            || video?.codec?.lowercased() == "hevc" && unlisted(video?.codecTag, DeviceProfile.hevcTags)
            || unlisted(sound?.codec, DeviceProfile.audioCodecs)
    }

    /// What AVPlayer plays only once the server has repackaged or converted it. An MP4 comes with every name it has.
    static func isForMPV(_ source: MediaSource, audio: Int?) -> Bool {
        !source.isMP4
            || needsMPV(container: "mp4", streams: source.mediaStreams, audio: audio, av1: VTCapabilities.av1)
    }

    enum MPVStream: Equatable {
        case original
        case converted(cap: Int?)
    }

    /// At Original, leave a fifth of the measured link free for bitrate peaks. With no sample, trust the server.
    static func mpvStream(limited: Bool, speed: Int?, bitrate: Int?) -> MPVStream {
        guard let speed, speed > 0 else { return limited ? .converted(cap: nil) : .original }
        let cap = LinkSpeed.start(speed)
        if let bitrate, bitrate > 0, bitrate <= cap { return .original }
        return .converted(cap: cap)
    }

    private static func query(_ decision: PlaybackDecision, _ name: String) -> String? {
        URLComponents(url: decision.url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value?.lowercased()
    }
}
