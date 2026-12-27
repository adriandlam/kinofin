import Foundation

public enum MediaWording {
    public static func dynamicRange(_ video: MediaStream) -> String? {
        switch (video.videoRangeType ?? "").uppercased() {
        case "DOVI", "DOVIWITHSDR", "DOVIWITHEL", "DOVIWITHELHDR10PLUS", "DOVIINVALID": return "Dolby Vision"
        case "DOVIWITHHDR10": return "Dolby Vision, HDR10"
        case "DOVIWITHHDR10PLUS": return "Dolby Vision, HDR10+"
        case "DOVIWITHHLG": return "Dolby Vision, HLG"
        case "HDR10": return "HDR10"
        case "HDR10PLUS": return "HDR10+"
        case "HLG": return "HLG"
        case "SDR": return "SDR"
        default: break
        }
        // Jellyfin also says "Unknown".
        guard let range = video.videoRange?.uppercased(), ["SDR", "HDR"].contains(range) else { return nil }
        return range
    }

    private static let names = [
        "hevc": "HEVC", "h265": "HEVC", "h264": "H.264", "avc": "H.264", "av1": "AV1", "vp9": "VP9", "vp8": "VP8",
        "mpeg2video": "MPEG-2", "mpeg4": "MPEG-4", "vc1": "VC-1", "aac": "AAC", "ac3": "Dolby Digital",
        "eac3": "Dolby Digital Plus", "truehd": "Dolby TrueHD", "dts": "DTS", "flac": "FLAC", "opus": "Opus", "mp3": "MP3",
        "vorbis": "Vorbis", "alac": "Apple Lossless", "subrip": "SRT", "srt": "SRT", "ass": "ASS", "ssa": "SSA",
        "pgssub": "PGS", "hdmv_pgs_subtitle": "PGS", "dvdsub": "VobSub", "dvd_subtitle": "VobSub", "webvtt": "WebVTT",
        "vtt": "WebVTT", "mov_text": "Timed Text",
    ]

    public static func codec(_ name: String?) -> String? {
        guard let name, !name.isEmpty else { return nil }
        let key = name.lowercased()
        if key.hasPrefix("pcm") { return "PCM" }
        return names[key] ?? name.uppercased()
    }

    public static func channels(_ track: MediaStream) -> String? {
        switch track.channels {
        case 1: return "Mono"
        case 2: return "Stereo"
        case 6: return "5.1"
        case 8: return "7.1"
        default: break
        }
        if let layout = track.channelLayout, !layout.isEmpty { return layout.capitalized }
        return track.channels.map { "\($0) channels" }
    }

    public static func sound(_ track: MediaStream) -> String? {
        [codec(track.codec), channels(track)].compactMap { $0 }.joined(separator: " ").nilIfEmpty
    }
}
