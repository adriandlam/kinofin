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
