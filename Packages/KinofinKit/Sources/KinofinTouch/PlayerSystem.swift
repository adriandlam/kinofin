#if os(iOS)
import AVFoundation
import KinofinKit
import KinofinModels
import MediaPlayer
import Observation
import UIKit
import UserNotifications

/// The app's delegate, for what SwiftUI leaves to one: which ways the screen may turn.
@Observable public final class TouchAppDelegate: UIResponder, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    public var downloadLink: URL?
    private let downloadActivity = TouchDownloadActivity()

    public func application(_ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        downloadActivity.register()
        UNUserNotificationCenter.current().delegate = self
        // The iPad raises an app in a window, which turns the system background from black to grey: Home stayed black and
        // every other tab went grey. A sheet still raises itself.
        NotificationCenter.default.addObserver(forName: UIWindow.didBecomeVisibleNotification, object: nil, queue: .main) { note in
            nonisolated(unsafe) let window = note.object
            MainActor.assumeIsolated { (window as? UIWindow)?.traitOverrides.userInterfaceLevel = .base }
        }
        return true
    }

    /// The iPad's menu bar has no File menu when there is nothing for it (HIG, the menu bar); SwiftUI's commands can empty
    /// it, not take it away.
    public override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        builder.remove(menu: .file)
    }

    // With completion handlers, not async: Swift calls the system back off the main thread after an async one, and UIKit
    // closed the app on every tap of "Ready to watch offline".
    public nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) { completionHandler([]) }

    public nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void) {
        let url = response.actionIdentifier == UNNotificationDefaultActionIdentifier
            ? DownloadNotice.link(in: response.notification.request.content.userInfo) : nil
        nonisolated(unsafe) let completionHandler = completionHandler
        DispatchQueue.main.async {
            if let url { self.downloadLink = url }
            completionHandler()
        }
    }

    public func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        guard TouchDownloads.sessionIDs.contains(identifier) else { completionHandler(); return }
        TouchDownloads.shared.backgroundEvents(identifier, completion: completionHandler)
    }

    public func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        PlayerOrientation.mask
    }
}

/// The player is landscape only: it turns the screen whichever way the phone is held, and turns it back on leaving.
/// Controlling another device never rotates anything.
@MainActor enum PlayerOrientation {
    private static var animationRestore: Task<Void, Never>?
    /// The iPhone browses upright only (the owner, 2026-12-11: leaving the player with the phone still on its side
    /// left the pages sideways), as Apple's TV app does; only the player turns.
    static var mask: UIInterfaceOrientationMask = UIDevice.current.userInterfaceIdiom == .pad ? .all : .portrait
    static var appScene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let index = PlayerWindowSelection.preferredIndex(in: scenes.map {
            (application: $0.session.role == .windowApplication, key: $0.keyWindow != nil, active: $0.activationState == .foregroundActive)
        })
        return index.map { scenes[$0] }
    }

    /// Before the iPhone's cover is presented: UIKit then opens it already on its side. Asked for once the cover was
    /// up, the turn was refused mid-presentation and the loading screen stood upright first (owner, 2026-12-15).
    static func willPresent() {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        mask = .landscape
        holdAnimations()
    }

    static func landscape(_ on: Bool) {
        let idiom = UIDevice.current.userInterfaceIdiom
        // The iPad's player has its own layout for every orientation (`Pad-Player.png`): nothing turns.
        guard idiom != .pad else { mask = .all; return }
        mask = on ? .landscape : .portrait
        guard let scene = appScene else { return }
        holdAnimations()
        for window in scene.windows {
            var controller = window.rootViewController
            while let presented = controller?.presentedViewController { controller?.setNeedsUpdateOfSupportedInterfaceOrientations(); controller = presented }
            controller?.setNeedsUpdateOfSupportedInterfaceOrientations()
        }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask), errorHandler: turnRefused)
    }

    /// iOS calls this off the main thread when it refuses a turn. A closure written inside this main-actor type is
    /// checked for the main thread when it runs, and that check ended the app (TestFlight build 4, 2026-12-16).
    private nonisolated static func turnRefused(_ error: any Error) {}

    /// A snap, not iOS's quarter-turn animation: the player opens straight into landscape and closes straight back
    /// upright, under its black cover (owner, 2026-12-13).
    /// ponytail: animations stay off for 0.4 s, the length of the system's turn; anything else animating then jumps.
    /// They always come back on: this switch is the whole app's, and putting back "what it was" once put back an
    /// off that was read mid-cut, which left every page without its transition until the app was quit.
    private static func holdAnimations() {
        animationRestore?.cancel()
        UIView.setAnimationsEnabled(false)
        animationRestore = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            UIView.setAnimationsEnabled(true)
            animationRestore = nil
        }
    }
}

/// Sound as a film plays it: on with the ring switch silent, on in the background, and Picture in Picture allowed.
enum PlayerAudio {
    static func activate() -> Bool {
        let session = AVAudioSession.sharedInstance()
        do {
            if session.category != .playback || session.mode != .moviePlayback
                || session.routeSharingPolicy != .longFormVideo || !session.categoryOptions.isEmpty
            {
                try session.setCategory(.playback, mode: .moviePlayback, policy: .longFormVideo, options: [])
            }
            try session.setActive(true)
            return true
        } catch { return false }
    }

    static func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// The Lock Screen and Control Center's Now Playing: the title, the show, the artwork, and play, pause, skip, scrub and
/// the next episode from there and from headphones. And the title's turn to pause, when the system takes the sound for
/// something else.
@MainActor final class PlayerNowPlaying {
    private let model: TouchPlayerModel
    private var targets: [(MPRemoteCommand, Any)] = []
    private var notes: [NSObjectProtocol] = []
    private var artwork: MPMediaItemArtwork?
    private var audioActive = false
    private var ended = false

    init(model: TouchPlayerModel) {
        self.model = model
        let center = MPRemoteCommandCenter.shared()
        let step = NSNumber(value: Preferences.shared.seekStep)
        center.skipForwardCommand.preferredIntervals = [step]
        center.skipBackwardCommand.preferredIntervals = [step]
        func on(_ command: MPRemoteCommand, _ act: @escaping @MainActor (Double?) -> Void) {
            command.isEnabled = true
            let target = command.addTarget(handler: Self.handler(act))
            targets.append((command, target))
        }
        // Each press tells the Lock Screen at once, as the player's own buttons answer at once.
        on(center.playCommand) { [weak model, weak self] _ in if model?.showsPlaying == false { model?.togglePlayback(); self?.update() } }
        on(center.pauseCommand) { [weak model, weak self] _ in model?.pause(); self?.update() }
        on(center.togglePlayPauseCommand) { [weak model, weak self] _ in model?.togglePlayback(); self?.update() }
        on(center.skipForwardCommand) { [weak model] _ in model?.seek(by: Double(Preferences.shared.seekStep)) }
        on(center.skipBackwardCommand) { [weak model] _ in model?.seek(by: -Double(Preferences.shared.seekStep)) }
        on(center.previousTrackCommand) { [weak model] _ in if let model { model.remote(.previousTrack, from: model.copy.serverID) } }
        on(center.nextTrackCommand) { [weak model] _ in if let model { model.remote(.nextTrack, from: model.copy.serverID) } }
        on(center.changePlaybackPositionCommand) { [weak model] position in
            if let position { model?.seek(to: position) }
        }
        offer()
        // A call, Siri or an alarm; headphones gone too, which count as an interruption since iOS 17.
        let system = NotificationCenter.default
        notes.append(system.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) {
            [weak model] note in
            let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let began = type == AVAudioSession.InterruptionType.began.rawValue
            let resumes = AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume)
            MainActor.assumeIsolated {
                if began { model?.interruptionBegan() } else { model?.interruptionEnded(shouldResume: resumes) }
            }
        })
        let reset = AVAudioSession.mediaServicesWereResetNotification
        notes.append(system.addObserver(forName: reset, object: nil, queue: .main) { [weak model] _ in
            MainActor.assumeIsolated { model?.mediaServicesReset() }
        })
        // A TV was picked, and the picture stays here: said as the sound goes there, not when it was there all along.
        if !model.airPlaysVideo {
            notes.append(system.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) {
                [weak model] note in
                func isAirPlay(_ route: AVAudioSessionRouteDescription?) -> Bool {
                    route?.outputs.contains { $0.portType == .airPlay } == true
                }
                guard isAirPlay(AVAudioSession.sharedInstance().currentRoute),
                    !isAirPlay(note.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription)
                else { return }
                MainActor.assumeIsolated { model?.showNotice(ServerAccessWords.airPlay, for: .seconds(5)) }
            })
        }
        loadArtwork()
    }

    nonisolated private static func handler(_ act: @escaping @MainActor (Double?) -> Void)
        -> (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus
    {
        { event in
            let position = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime
            Task { @MainActor in act(position) }
            return .success
        }
    }

    private func offer() {
        SystemNowPlaying.offer(
            for: model.item, queued: model.queue != nil, next: model.nextEpisode, live: model.isLive)
    }

    /// The system runs the clock between changes to playback state, speed, duration and position.
    func update(reactivatingAudio: Bool = false) {
        guard !ended else { return }
        offer()
        if reactivatingAudio { audioActive = PlayerAudio.activate() }
        guard audioActive else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = SystemNowPlaying.info(
            item: model.item, title: model.title, duration: model.duration, time: model.time,
            playing: model.pictureRuns, speed: model.speed, holding: model.holding,
            artwork: artwork, live: model.live.map { ($0.title, $0.line) })
    }

    func end() {
        ended = true
        for (command, target) in targets { command.removeTarget(target) }
        notes.forEach { NotificationCenter.default.removeObserver($0) }
        (targets, notes) = ([], [])
        // The card stays for the title that follows, its clock stopped: it left the Lock Screen between two episodes.
        MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] = 0.0
    }

    /// Nothing follows: the card goes.
    static func clear() { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }

    private func loadArtwork() {
        guard let request = model.artworkRequest else { return }
        Task { [weak self] in
            var data = await TouchPictures.data(request)
            // A download played with no server: the size asked for here is seldom kept, a tile's is.
            if data == nil { data = await TouchPictures.saved(request) }
            guard let data, let image = UIImage(data: data) else { return }
            self?.artwork = Self.artwork(image)
            self?.update()
        }
    }

    /// MediaPlayer calls the handler on its own queue; built here, outside the main actor, it isn't main-actor
    /// isolated, so Swift 6's isolation check doesn't trap there (the crash on every play). The Mac does the same.
    nonisolated private static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image }
    }
}

/// The system volume, set from a drag: only an MPVolumeView's slider moves it, and one on screen keeps the system's
/// own volume badge away while the player shows its level.
@MainActor final class SystemVolume {
    let view: MPVolumeView = {
        let view = MPVolumeView(frame: CGRect(x: -100, y: -100, width: 40, height: 40))
        view.alpha = 0.01
        view.isUserInteractionEnabled = false
        return view
    }()

    var level: Float { AVAudioSession.sharedInstance().outputVolume }

    func changes() -> AsyncStream<Float> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let observation = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.old, .new]) { _, change in
                if let value = change.newValue, value != change.oldValue { continuation.yield(value) }
            }
            continuation.onTermination = { _ in observation.invalidate() }
        }
    }

    func set(_ level: Float) {
        guard let slider = view.subviews.compactMap({ $0 as? UISlider }).first else { return }
        slider.value = min(max(level, 0), 1)
        slider.sendActions(for: .valueChanged)
    }
}
#endif
