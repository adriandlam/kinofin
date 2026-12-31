import AppKit
import KinofinKit
import KinofinModels
import MediaPlayer

/// The system's Now Playing (Control Center, the menu bar, AirPods) and its remote commands, so media keys and
/// headphone controls drive the player.
@MainActor final class NowPlaying {
    private weak var model: PlayerModel?
    private var targets: [(MPRemoteCommand, Any)] = []
    private var artwork: MPMediaItemArtwork?
    private static weak var shown: NowPlaying?

    func attach(_ model: PlayerModel, images: ImageLoader?) {
        (self.model, Self.shown) = (model, self)
        let center = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ act: @escaping @MainActor (PlayerModel, MPRemoteCommandEvent) -> Void) {
            command.isEnabled = true
            // @Sendable: a closure written here would otherwise belong to the main actor, and Swift traps on entry
            // when the system calls it from another thread, before the guard below can refuse it.
            let target = command.addTarget { @Sendable [weak model] event in
                // The system calls these on the main thread; anything else is refused rather than raced.
                guard Thread.isMainThread else { return .commandFailed }
                // On the main thread already (checked above), so the event never crosses threads.
                nonisolated(unsafe) let event = event
                MainActor.assumeIsolated { if let model { act(model, event) } }
                return .success
            }
            targets.append((command, target))
        }
        on(center.playCommand) { model, _ in model.setPlaying(true) }
        on(center.pauseCommand) { model, _ in model.setPlaying(false) }
        on(center.togglePlayPauseCommand) { model, _ in model.togglePlayback() }
        center.skipForwardCommand.preferredIntervals = [NSNumber(value: model.prefs.seekStep)]
        center.skipBackwardCommand.preferredIntervals = [NSNumber(value: model.prefs.seekStep)]
        on(center.skipForwardCommand) { model, _ in model.seek(by: Double(model.prefs.seekStep)) }
        on(center.skipBackwardCommand) { model, _ in model.seek(by: -Double(model.prefs.seekStep)) }
        on(center.previousTrackCommand) { model, _ in model.remote(.previousTrack, from: model.copy.serverID) }
        on(center.nextTrackCommand) { model, _ in model.remote(.nextTrack, from: model.copy.serverID) }
        on(center.changePlaybackPositionCommand) { model, event in
            if let event = event as? MPChangePlaybackPositionCommandEvent { model.seek(to: event.positionTime) }
        }
        update()
        let ref = model.item.flatMap { SystemNowPlaying.artworkReference(for: $0) }
        Task { [weak self, images] in
            guard let ref, let picture = await images?.image(ref) else { return }
            self?.artwork = Self.artwork(picture)
            self?.update()
        }
    }

    /// MediaPlayer asks for the picture on its own queue, so the handler mustn't belong to the main actor: Swift checks
    /// that at run time and traps.
    nonisolated static func artwork(_ picture: CGImage) -> MPMediaItemArtwork {
        let size = CGSize(width: picture.width, height: picture.height)
        return MPMediaItemArtwork(boundsSize: size) { _ in NSImage(cgImage: picture, size: size) }
    }

    /// The position, rate and state as they are now; the system runs the clock between updates. Not for a title that
    /// the next one has followed: its picture can still come while its window fades out.
    func update() {
        guard let model, Self.shown === self else { return }
        SystemNowPlaying.offer(for: model.item, queued: model.shuffling, next: model.next, live: model.isLive)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = SystemNowPlaying.info(
            item: model.item, title: model.title, duration: model.duration, time: model.time,
            playing: model.pictureRuns, speed: model.speed, artwork: artwork,
            live: model.live.map { ($0.title, $0.line) })
        MPNowPlayingInfoCenter.default().playbackState = model.showsPlaying ? .playing : .paused
    }

    func detach() {
        targets.forEach { $0.0.removeTarget($0.1) }
        targets.removeAll()
        // The next title can be on before this one's window has faded out: what the system shows is that one's.
        guard Self.shown === self else { return }
        Self.shown = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }
}
