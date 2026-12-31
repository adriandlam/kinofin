import KinofinKit
import KinofinModels
import MediaPlayer
import Testing

@Test func systemNowPlayingUsesTheShowBackdropAndItsClockRunsWithThePicture() {
    var episode = BaseItem(id: "e7", name: "Don't Do Anything Rash", serverID: "s1", type: "Episode")
    (episode.seriesName, episode.parentIndexNumber, episode.indexNumber) = ("Harbour Lights", 4, 7)
    episode.imageTags = ["Primary": "still"]
    episode.parentBackdropItemID = "show"
    episode.parentBackdropImageTags = ["backdrop"]
    let info = SystemNowPlaying.info(
        item: episode, title: "", duration: 3000, time: 120, playing: false, speed: 1.5)
    #expect(info[MPMediaItemPropertyTitle] as? String == episode.name)
    #expect(info[MPMediaItemPropertyArtist] as? String == episode.seriesName)
    #expect(info[MPMediaItemPropertyAlbumTitle] == nil)
    #expect(info[MPMediaItemPropertyPlaybackDuration] as? Double == 3000)
    #expect(info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double == 120)
    #expect(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 0)
    #expect(info[MPNowPlayingInfoPropertyMediaType] as? UInt == MPNowPlayingInfoMediaType.video.rawValue)
    #expect(SystemNowPlaying.artworkReference(for: episode) ==
        ImageRef(serverID: "s1", itemID: "show", kind: .backdrop, tag: "backdrop", maxWidth: 600))

    var movie = BaseItem(id: "m1", name: "The Long Voyage", serverID: "s1", type: "Movie")
    movie.backdropImageTags = ["fallback"]
    let playing = SystemNowPlaying.info(
        item: movie, title: "", duration: 6000, time: 0, playing: true, speed: 1.5, holding: true)
    #expect(playing[MPMediaItemPropertyTitle] as? String == movie.name)
    #expect(playing[MPMediaItemPropertyArtist] == nil)
    #expect(playing[MPNowPlayingInfoPropertyPlaybackRate] as? Double == Double(PlayerGestures.holdRate))
    #expect(SystemNowPlaying.artworkReference(for: movie)?.tag == "fallback")
    movie.imageTags = ["Primary": "poster"]
    #expect(SystemNowPlaying.artworkReference(for: movie)?.tag == "poster")
}

@Test func aChannelIsLive() {
    let channel = BaseItem(id: "c1", name: "Harbour News", serverID: "s1", type: .channel)
    func info(_ title: String, _ line: String?, playing: Bool = true) -> [String: Any] {
        SystemNowPlaying.info(
            item: channel, title: "", duration: 0, time: 12, playing: playing, speed: 1, live: (title, line))
    }
    let news = info("News at Eight", "Harbour News")
    #expect(news[MPMediaItemPropertyTitle] as? String == "News at Eight")
    #expect(news[MPMediaItemPropertyArtist] as? String == "Harbour News")
    #expect(news[MPNowPlayingInfoPropertyIsLiveStream] as? Bool == true)
    #expect(news[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 1)
    #expect(news[MPMediaItemPropertyPlaybackDuration] == nil)
    #expect(news[MPNowPlayingInfoPropertyElapsedPlaybackTime] == nil)
    let bare = info("Harbour News", nil, playing: false)
    #expect(bare[MPMediaItemPropertyTitle] as? String == "Harbour News" && bare[MPMediaItemPropertyArtist] == nil)
    #expect(bare[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 0)
}

@MainActor @Test func aFilmsCardIsAsItWas() {
    let center = MPRemoteCommandCenter.shared()
    let film = BaseItem(id: "m1", name: "The Long Voyage", serverID: "s1", type: .movie)
    func offered(live: Bool, queued: Bool = false) -> [Bool] {
        SystemNowPlaying.offer(for: film, queued: queued, next: queued ? film : nil, live: live)
        return [
            center.skipBackwardCommand, center.skipForwardCommand, center.previousTrackCommand, center.nextTrackCommand,
            center.changePlaybackPositionCommand,
        ].map(\.isEnabled)
    }
    #expect(offered(live: true, queued: true) == [false, false, false, false, false])
    #expect(offered(live: true) == [false, false, false, false, false])
    #expect(offered(live: false) == [true, true, false, false, true], "after a channel too")
    let info = SystemNowPlaying.info(item: film, title: "", duration: 6000, time: 3, playing: true, speed: 1)
    #expect(info[MPNowPlayingInfoPropertyIsLiveStream] == nil)
    #expect(info[MPMediaItemPropertyPlaybackDuration] as? Double == 6000)
}
