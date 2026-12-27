import KinofinKit

public enum NowPlayingVersion {
    public static func copy(for target: RemoteTarget, in item: MergedItem?, serverNames: [String: String]) -> PlayableCopy? {
        guard let serving = target.servingSession, let sourceID = serving.session.playState?.mediaSourceID,
            let playing = serving.session.nowPlayingItem,
            let item = item?.copies.first(where: { $0.serverID == serving.serverID && $0.item.id == playing.id }),
            let source = item.item.mediaSources?.first(where: { $0.id == sourceID })
        else { return nil }
        return PlayableCopy(serverID: serving.serverID, serverName: serverNames[serving.serverID] ?? serving.serverID,
            itemID: item.item.id, source: source)
    }

    public static func caption(copy: PlayableCopy?, audioIndex: Int?) -> CaptionFacts? {
        guard let copy else { return nil }
        let streams = copy.source.mediaStreams
        let range = streams.first { $0.type == .video }.flatMap(MediaWording.dynamicRange)
        let audio: MediaStream?
        if let audioIndex { audio = streams.first { $0.type == .audio && $0.index == audioIndex } }
        else { audio = streams.first { $0.type == .audio && $0.isDefault == true } ?? streams.first { $0.type == .audio } }
        let detail = range?.hasPrefix("Dolby Vision") == true ? nil : audio.flatMap(sound)
        return CaptionFacts([copy.touchQuality, detail, copy.serverName])
    }

    /// "Dolby Digital 5.1", "DTS 5.0", "AAC 2.1": one style of channel wording, where the shared (Mac) wording mixes in
    /// ffmpeg's layouts ("5.0(Side)", "Downmix") and "3 channels".
    static func sound(_ track: MediaStream) -> String? {
        let channels: String? = switch track.channels {
        case 1: "Mono"
        case 2: "Stereo"
        case 3: "2.1"
        case 5: "5.0"
        case 6: "5.1"
        case 7: "6.1"
        case 8: "7.1"
        case let count?: "\(count) Channels"
        // No count: the layout without its ffmpeg suffix ("5.1(side)" → "5.1").
        case nil: track.channelLayout?.split(separator: "(").first.map(String.init)
        }
        let text = [MediaWording.codec(track.codec), channels].compactMap { $0 }.joined(separator: " ")
        return text.isEmpty ? nil : text
    }

    public static func menuHeader(copy: PlayableCopy?, playMethod: String?) -> String? {
        guard let copy else { return nil }
        let method = playMethod.flatMap(PlayMethod.init(rawValue:)).map(PlayerInfoWords.playback)
        return CaptionFacts([copy.touchQuality, method, copy.serverName]).text
    }
}
