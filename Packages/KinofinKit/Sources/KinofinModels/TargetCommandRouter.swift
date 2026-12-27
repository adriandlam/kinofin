import KinofinKit

public enum TargetCommandRouter {
    public struct Actions {
        let play: @MainActor (RemotePlay, String) -> Void
        let stop: @MainActor () -> Void
        let showContent: @MainActor (String, String) -> Void
        let showMessage: @MainActor (String, String) -> Void
        let reportNow: @MainActor () -> Void
        let control: @MainActor (RemoteCommand, String) -> Void

        public init(
            play: @escaping @MainActor (RemotePlay, String) -> Void, stop: @escaping @MainActor () -> Void,
            showContent: @escaping @MainActor (String, String) -> Void, showMessage: @escaping @MainActor (String, String) -> Void,
            reportNow: @escaping @MainActor () -> Void, control: @escaping @MainActor (RemoteCommand, String) -> Void
        ) {
            self.play = play
            self.stop = stop
            self.showContent = showContent
            self.showMessage = showMessage
            self.reportNow = reportNow
            self.control = control
        }
    }

    @MainActor public static func route(
        _ command: RemoteCommand, from server: String, combineMessageHeader: Bool, actions: Actions
    ) {
        switch command {
        case .play(let request): actions.play(request, server)
        case .stop: actions.stop()
        case .displayContent(let id): actions.showContent(id, server)
        case .displayMessage(let header, let text):
            if header.isEmpty || header == KinofinInfo.clientName {
                actions.showMessage(text, "")
            } else if combineMessageHeader {
                actions.showMessage("\(header), \(text)", "")
            } else {
                actions.showMessage(header, text)
            }
        case .connected: actions.reportNow()
        default: actions.control(command, server)
        }
    }

    /// The title on screen, as another device's commands find it and move it.
    package struct Player {
        /// The server the title plays from: track indexes belong to it.
        let server: String
        /// An engine holds the title; until then there is nothing to pause or seek.
        let isOpen: Bool
        let isPlaying: Bool
        let isMuted: Bool
        let seekStep: Double
        /// What Previous plays (`PlayerPolicy.previous`); nil restarts the title.
        let previous: BaseItem?
        let setPlaying: @MainActor (Bool) -> Void
        let seekTo: @MainActor (Double) -> Void
        let seekBy: @MainActor (Double) -> Void
        let setVolume: @MainActor (Float) -> Void
        let changeVolume: @MainActor (Float) -> Void
        let setMuted: @MainActor (Bool) -> Void
        /// These answer whether the command changed anything.
        let selectAudio: @MainActor (Int) -> Bool
        let selectSubtitle: @MainActor (Int?) -> Bool
        let playNext: @MainActor () -> Bool
        let play: @MainActor (BaseItem) -> Bool
        let noteInput: @MainActor () -> Void
        let reportNow: @MainActor () -> Void

        package init(
            server: String, isOpen: Bool, isPlaying: Bool, isMuted: Bool, seekStep: Double, previous: BaseItem?,
            setPlaying: @escaping @MainActor (Bool) -> Void, seekTo: @escaping @MainActor (Double) -> Void,
            seekBy: @escaping @MainActor (Double) -> Void, setVolume: @escaping @MainActor (Float) -> Void,
            changeVolume: @escaping @MainActor (Float) -> Void, setMuted: @escaping @MainActor (Bool) -> Void,
            selectAudio: @escaping @MainActor (Int) -> Bool, selectSubtitle: @escaping @MainActor (Int?) -> Bool,
            playNext: @escaping @MainActor () -> Bool, play: @escaping @MainActor (BaseItem) -> Bool,
            noteInput: @escaping @MainActor () -> Void, reportNow: @escaping @MainActor () -> Void
        ) {
            (self.server, self.isOpen, self.isPlaying, self.isMuted) = (server, isOpen, isPlaying, isMuted)
            (self.seekStep, self.previous) = (seekStep, previous)
            self.setPlaying = setPlaying
            self.seekTo = seekTo
            self.seekBy = seekBy
            self.setVolume = setVolume
            self.changeVolume = changeVolume
            self.setMuted = setMuted
            self.selectAudio = selectAudio
            self.selectSubtitle = selectSubtitle
            self.playNext = playNext
            self.play = play
            self.noteInput = noteInput
            self.reportNow = reportNow
        }
    }

    /// A command from another device, through any server's socket: there is one player, so it applies; tracks only
    /// through the server the title plays from. One that changed something counts as the person being there. Every one
    /// reports, so the device that sent it sees what happened.
    @MainActor package static func control(_ command: RemoteCommand, from server: String, player: Player) {
        if apply(command, from: server, to: player) { player.noteInput() }
        player.reportNow()
    }

    @MainActor private static func apply(_ command: RemoteCommand, from server: String, to player: Player) -> Bool {
        switch command {
        case .playPause where player.isOpen: player.setPlaying(!player.isPlaying)
        case .pause where player.isOpen: player.setPlaying(false)
        case .unpause where player.isOpen: player.setPlaying(true)
        case .seek(let ticks) where player.isOpen: player.seekTo(Double(ticks) / Double(PlaybackClock.tick))
        case .rewind where player.isOpen: player.seekBy(-player.seekStep)
        case .fastForward where player.isOpen: player.seekBy(player.seekStep)
        case .nextTrack: return player.playNext()
        case .previousTrack:
            if let previous = player.previous { return player.play(previous) }
            guard player.isOpen else { return false }
            player.seekTo(0)
        case .audio(let index) where server == player.server: return player.selectAudio(index)
        case .subtitle(let index) where server == player.server: return player.selectSubtitle(index)
        case .setVolume(let level): player.setVolume(Float(level) / 100)
        case .volumeUp: player.changeVolume(PlayerSessionRules.remoteVolumeStep)
        case .volumeDown: player.changeVolume(-PlayerSessionRules.remoteVolumeStep)
        case .mute: player.setMuted(true)
        case .unmute: player.setMuted(false)
        case .toggleMute: player.setMuted(!player.isMuted)
        default: return false
        }
        return true
    }
}
