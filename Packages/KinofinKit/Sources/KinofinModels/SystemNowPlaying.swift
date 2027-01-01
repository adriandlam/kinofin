import KinofinKit
import MediaPlayer

public enum SystemNowPlaying {
    /// `playing`: the picture runs, and so does the clock. Neither does while a stream loads or is asked for again.
    /// `live`: a TV channel's heading and the line under it (`LivePlayback.title`, `line`). Given again when they change.
    public static func info(
        item: BaseItem?, title: String, duration: Double, time: Double, playing: Bool,
        speed: Float, holding: Bool = false, artwork: MPMediaItemArtwork? = nil,
        live: (title: String, channel: String?)? = nil
    ) -> [String: Any] {
        let title = item.map { $0.seriesName ?? $0.name } ?? title
        let episode = item.flatMap { item in
            item.type == .episode && item.parentIndexNumber != nil && item.indexNumber != nil ? item : nil
        }
        let rate: Double = playing ? Double(holding ? PlayerGestures.holdRate : speed) : 0
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: episode?.name ?? title,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: time,
            MPNowPlayingInfoPropertyPlaybackRate: rate,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
        ]
        if episode != nil { info[MPMediaItemPropertyArtist] = title }
        if let live {
            info[MPMediaItemPropertyTitle] = live.title
            info[MPMediaItemPropertyArtist] = live.channel
            info[MPNowPlayingInfoPropertyIsLiveStream] = true
            // Either one draws a scrubber.
            info[MPMediaItemPropertyPlaybackDuration] = nil
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = nil
        }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        return info
    }

    /// The Lock Screen and Control Center show one pair beside Play: Previous and Next for an episode, and for what a
    /// playlist plays, the skips for a film. Headphones, cars and the Mac's keys send the first.
    /// Known from the start, whatever the episode list says later: the buttons would change under the thumb.
    /// `live`: a TV channel has Play and Pause alone. Every title is told to the one center, so a film after a channel
    /// gets its buttons and its scrubber back.
    @MainActor public static func offer(for item: BaseItem?, queued: Bool, next: BaseItem?, live: Bool = false) {
        let center = MPRemoteCommandCenter.shared()
        let steps = !live && (queued || item?.type == .episode)
        center.skipBackwardCommand.isEnabled = !steps && !live
        center.skipForwardCommand.isEnabled = !steps && !live
        center.previousTrackCommand.isEnabled = steps
        center.nextTrackCommand.isEnabled = steps && next != nil
        center.changePlaybackPositionCommand.isEnabled = !live
    }

    /// A film's poster; for an episode the show's backdrop, as its still could spoil it.
    public static func artworkReference(for item: BaseItem) -> ImageRef? {
        if item.type == .episode { return item.image(.backdrop, maxWidth: 600) }
        return item.image(.primary, maxWidth: 600) ?? item.image(.backdrop, maxWidth: 600)
    }
}
