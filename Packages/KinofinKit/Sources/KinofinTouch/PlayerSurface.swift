#if os(iOS)
import AVFoundation
import AVKit
import AVRouting
import KinofinKit
import KinofinModels
import SwiftUI
import UIKit

/// The picture, and what the system does with it: Picture in Picture (from the button, and by itself when the app
/// goes to the background mid-play), AirPlay, and the sound playing on in the background. AVPlayerLayer with
/// AVPictureInPictureController, not AVPlayerViewController: that one has no way to start Picture in Picture from a
/// button of the app's own, and its controls are hidden here. It outlives the player's screen: Picture in Picture
/// closes the screen and plays on, and coming back puts the same picture in a new one.
@MainActor @Observable final class PlayerSurfaceHandle: NSObject, AVPictureInPictureControllerDelegate,
    AVPictureInPictureSampleBufferPlaybackDelegate
{
    private(set) var avLayer = AVPlayerLayer()
    var layer: CALayer { mpvLayer ?? avLayer }
    private var mpvLayer: CALayer?
    @ObservationIgnored private weak var mpvEngine: (any PlaybackEngine)?
    @ObservationIgnored private weak var attachedPlayer: AVPlayer?
    @ObservationIgnored private var routeProbe: AVPlayer?
    @ObservationIgnored private var routeWatch: NSKeyValueObservation?
    @ObservationIgnored private var videoRoute = false
    @ObservationIgnored var onVideoRoute: ((Bool) -> Void)?

    private(set) var sampleLayer: AVSampleBufferDisplayLayer?
    @ObservationIgnored private weak var sampleModel: TouchPlayerModel?
    @ObservationIgnored private var sampleReady = false
    @ObservationIgnored private var systemPossible = false
    @ObservationIgnored private var enteredBackgroundInPiP = false
    @ObservationIgnored private var samplePlaybackState: SamplePlaybackState?
    private(set) var sampleUnavailable = false

    private struct SamplePlaybackState: Equatable {
        let playing: Bool
        let duration: Double
    }

    func attachMPV(_ engine: any PlaybackEngine, model: TouchPlayerModel) {
        guard mpvEngine !== engine else { return }
        replacePlayer { surface in
            guard model.engine === engine else { return }
            surface.installMPV(engine, model: model)
        }
    }

    private func installMPV(_ engine: any PlaybackEngine, model: TouchPlayerModel) {
        detachPlayer()
        avLayer.removeFromSuperlayer()
        mpvLayer?.removeFromSuperlayer()
        mpvEngine = engine
        mpvLayer = engine.layer
        engine.setFills(fills)

        // In the background without Picture in Picture, mpv would go on drawing into a Metal layer, which iOS refuses
        // (a fully pulled-down Notification Center backgrounds the app on iOS 27): the picture is dropped so the sound
        // plays on, as the avLayer lets go of its player below, and comes back on return. The app may have gone to the
        // background, or come back, between the engine's start and now, so the state is read here too.
        let inBackground = UIApplication.shared.applicationState == .background
        (engine as? any SampleBufferPlaybackEngine)?.setPictureShown(!inBackground)
        let center = NotificationCenter.default
        notes.append(
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.inPictureInPicture else { return }
                    (self.mpvEngine as? any SampleBufferPlaybackEngine)?.setPictureShown(false)
                }
            })
        notes.append(
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated {
                    (self?.mpvEngine as? any SampleBufferPlaybackEngine)?.setPictureShown(true)
                }
            })

        if model.offersPictureInPicture(supported: AVPictureInPictureController.isPictureInPictureSupported()),
            let engine = engine as? any SampleBufferPlaybackEngine
        {
            let sample = AVSampleBufferDisplayLayer()
            sample.videoGravity = .resizeAspect
            sample.isOpaque = true
            sampleLayer = sample
            sampleModel = model
            let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: sample, playbackDelegate: self)
            installPiP(AVPictureInPictureController(contentSource: source))
            engine.preparePictureInPicture(layer: sample) { [weak self, weak sample] readiness in
                guard let self, let sample, self.sampleLayer === sample else { return }
                self.sampleReady = readiness == .ready
                self.sampleUnavailable = readiness == .unavailable
                self.canPictureInPicture = self.systemPossible && self.sampleReady
                self.refreshPictureInPictureState()
                if self.sampleUnavailable, self.pip?.isPictureInPictureActive == true { self.restoreSamplePicture() }
            }
            observeSampleForeground()
        }

        if model.airPlaysVideo { probeVideoRoute() }
    }

    /// Hears that a TV was picked where the player showing the picture can't: beside mpv, and beside a film that comes
    /// through this device, which a TV can't reach. The model then asks the server for one that can go there.
    /// A paused video lets AVPlayer report external video independently of the audio session’s route.
    private func probeVideoRoute() {
        guard let url = Bundle.main.url(forResource: "AirPlayRouteProbe", withExtension: "mp4") else { return }
        let probe = AVPlayer(url: url)
        routeProbe = probe
        observeVideoRoute(probe)
    }

    @ObservationIgnored private var pip: AVPictureInPictureController?
    @ObservationIgnored private var watches: [NSKeyValueObservation] = []
    @ObservationIgnored private var notes: [NSObjectProtocol] = []
    private(set) var inPictureInPicture = false
    private(set) var canPictureInPicture = false
    /// AirPlay is showing the picture elsewhere; the screen says where.
    private var routeLabel: String?
    var physicalDisplay = false
    var externalName: String? { physicalDisplay ? "External Display" : routeLabel }
    /// Pinch out: the picture fills the screen, cropped; pinch in fits it again.
    var fills = false { didSet { avLayer.videoGravity = fills ? .resizeAspectFill : .resizeAspect; mpvEngine?.setFills(fills) } }
    /// A TV channel, set before its picture comes: Picture in Picture has no skips for one.
    @ObservationIgnored var isLive = false
    /// Picture in Picture began: the player's screen closes and the title plays on.
    @ObservationIgnored var onPictureInPicture: ((Bool) -> Void)?
    /// Back from Picture in Picture to the app: the screen opens again; the system waits for it.
    @ObservationIgnored var onRestore: ((@escaping (Bool) -> Void) -> Void)?
    /// Picture in Picture closed with its own close button: the title stops.
    @ObservationIgnored var onClosedInPictureInPicture: (() -> Void)?
    @ObservationIgnored private var restoring = false
    @ObservationIgnored private var pendingReplacement: ((PlayerSurfaceHandle) -> Void)?

    override init() {
        super.init()
        avLayer.videoGravity = .resizeAspect
    }

    /// The player's AVPlayer, once it has opened the title. `airPlays`: the title's server can be reached by a TV.
    func attach(_ player: AVPlayer, airPlays: Bool) {
        guard attachedPlayer !== player else { return }
        if pip != nil, sampleLayer == nil, mpvLayer == nil, inPictureInPicture || avLayer.player == nil {
            return takeOver(player, airPlays: airPlays)
        }
        replacePlayer { $0.installPlayer(player, airPlays: airPlays) }
    }

    /// Another player's picture closes Picture in Picture: the player's screen comes back first, or the title would
    /// play on with nothing on show.
    private func replacePlayer(_ install: @escaping (PlayerSurfaceHandle) -> Void) {
        guard inPictureInPicture, let pip, let onRestore else {
            install(self)
            return
        }
        let alreadyRequested = pendingReplacement != nil
        pendingReplacement = install
        guard !alreadyRequested else { return }
        restoring = true
        onRestore { [weak self, weak pip] restored in
            guard let self, let pip, self.pip === pip else { return }
            let install = self.pendingReplacement
            self.pendingReplacement = nil
            if restored { install?(self) } else { self.restoring = false }
        }
    }

    /// A new stream's AVPlayer in the same avLayer: Picture in Picture stays up, and in the background nothing is drawn.
    private func takeOver(_ player: AVPlayer, airPlays: Bool) {
        attachedPlayer = player
        player.usesExternalPlaybackWhileExternalScreenIsActive = true
        // Let go of in the background (`installPlayer`), the avLayer takes this one on return.
        if avLayer.player != nil { avLayer.player = player }
        routeProbe = nil
        observeVideoRoute(player)
        if airPlays, !player.airPlaysVideo { probeVideoRoute() }
    }

    /// The old stream's layer, held until the avLayer has drawn the new one.
    @ObservationIgnored private var last: CALayer?
    @ObservationIgnored private var lastWatch: NSKeyValueObservation?

    /// The old stream's last frame stays under the avLayer until that has drawn the new one: no black between them.
    /// Call with the new avLayer in place. Removed on a half-second timer, the frame gave way to the black view
    /// behind it whenever the new picture took longer.
    private func letGo(_ old: CALayer) {
        // A second change inside the hold: the one before goes now.
        drop(last)
        last = old
        // This change's frame, not whichever is held by then: a later change's would go before its picture drew.
        let held = ObjectIdentifier(old)
        lastWatch = avLayer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else { return }
            Task { @MainActor in
                guard let self, let last = self.last, ObjectIdentifier(last) == held else { return }
                self.drop(last)
            }
        }
        // ponytail: a stream that never draws (in the background the avLayer has no player) lets go after 2 s, as on
        // the Mac; an empty avLayer is clear, so the frame staying that long does no harm.
        Task { @MainActor [weak self, weak old] in
            try? await Task.sleep(for: .seconds(2))
            self?.drop(old)
        }
    }

    /// Only the layer still held: a timer from an earlier change doesn't take a later one's frame.
    private func drop(_ old: CALayer?) {
        guard let old, old === last else { return }
        (last, lastWatch) = (nil, nil)
        old.removeFromSuperlayer()
        (old as? AVPlayerLayer)?.player = nil
    }

    /// An mpv layer not on screen yet, as large as the picture it will replace.
    func fit(_ next: CALayer) {
        guard !layer.bounds.isEmpty else { return }
        (next.contentsScale, next.frame) = (layer.contentsScale, layer.frame)
    }

    private func installPlayer(_ player: AVPlayer, airPlays: Bool) {
        // An avLayer of its own, as one given another player goes black until that has drawn.
        if let mpvLayer {
            letGo(mpvLayer)
        } else if avLayer.player != nil {
            let old = avLayer
            avLayer = AVPlayerLayer()
            avLayer.videoGravity = fills ? .resizeAspectFill : .resizeAspect
            letGo(old)
        }
        detachPlayer()
        mpvLayer = nil; mpvEngine = nil
        attachedPlayer = player
        player.usesExternalPlaybackWhileExternalScreenIsActive = true
        avLayer.player = player
        if AVPictureInPictureController.isPictureInPictureSupported(), let pip = AVPictureInPictureController(playerLayer: avLayer) {
            installPiP(pip)
        }
        observeVideoRoute(player)
        if airPlays, !player.airPlaysVideo { probeVideoRoute() }
        // In the background without Picture in Picture, a picture on screen pauses the title: the avLayer lets go of the
        // player so the sound plays on, and takes it back on return.
        let center = NotificationCenter.default
        notes.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.inPictureInPicture == false { self?.avLayer.player = nil } }
        })
        notes.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.avLayer.player = self?.attachedPlayer }
        })
    }

    func togglePictureInPicture() {
        guard let pip else { return }
        if pip.isPictureInPictureActive { pip.stopPictureInPicture() }
        else if canPictureInPicture { pip.startPictureInPicture() }
    }

    private func installPiP(_ pip: AVPictureInPictureController) {
        pip.delegate = self
        pip.requiresLinearPlayback = isLive
        self.pip = pip
        refreshPictureInPictureState()
        watches.append(pip.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { @Sendable [weak self] pip, _ in
            let possible = pip.isPictureInPicturePossible
            let identity = ObjectIdentifier(pip)
            Task { @MainActor in
                guard let self, self.pip.map(ObjectIdentifier.init) == identity else { return }
                self.systemPossible = possible
                self.canPictureInPicture = possible && (self.sampleLayer == nil || self.sampleReady)
            }
        })
    }

    func refreshPictureInPictureState() {
        guard let pip else { return }
        guard let sampleModel else {
            // No switch of ours (owner, 2026-12-19): iOS has one for every app, General › Picture in Picture.
            pip.canStartPictureInPictureAutomaticallyFromInline = true
            return
        }
        let state = SamplePlaybackState(playing: sampleModel.showsPlaying, duration: sampleModel.duration)
        pip.canStartPictureInPictureAutomaticallyFromInline = sampleReady && state.playing
        if state != samplePlaybackState {
            samplePlaybackState = state
            pip.invalidatePlaybackState()
        }
    }

    private func observeSampleForeground() {
        let center = NotificationCenter.default
        notes.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.enteredBackgroundInPiP = true }
        })
        notes.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.enteredBackgroundInPiP else { return }
                self.enteredBackgroundInPiP = false
                if self.inPictureInPicture, !self.restoring { self.restoreSamplePicture() }
            }
        })
    }

    private func restoreSamplePicture() {
        guard let pip else { return }
        restoring = true
        onRestore? { [weak self, weak pip] restored in
            guard let self, let pip, self.pip === pip else { return }
            if restored { pip.stopPictureInPicture() } else { self.restoring = false }
        }
    }

    private func observeVideoRoute(_ player: AVPlayer) {
        player.allowsExternalPlayback = player.airPlaysVideo
        AVRoutingPlaybackArbiter.shared().preferredParticipantForExternalPlayback = player
        routeWatch = player.observe(\.isExternalPlaybackActive, options: [.initial, .old, .new]) {
            @Sendable [weak self, weak player] _, change in
            guard let active = change.newValue else { return }
            let wasActive = change.oldValue == true
            Task { @MainActor in
                guard let self, let player, self.attachedPlayer === player || self.routeProbe === player else { return }
                if self.attachedPlayer === player { self.routeLabel = active ? Self.routeName() : nil }
                if active, self.physicalDisplay || AVAudioSession.sharedInstance().currentRoute.outputs.contains(where: { $0.portType == .HDMI }) {
                    return
                }
                // The new player may initially report false while it negotiates the same route.
                guard (active || wasActive), active != self.videoRoute else { return }
                self.videoRoute = active
                self.onVideoRoute?(active)
            }
        }
    }

    private func detachPlayer() {
        pendingReplacement = nil
        restoring = false
        routeWatch?.invalidate()
        let arbiter = AVRoutingPlaybackArbiter.shared()
        if let participant = routeProbe ?? attachedPlayer,
            arbiter.preferredParticipantForExternalPlayback === participant
        {
            arbiter.preferredParticipantForExternalPlayback = nil
        }
        routeWatch = nil; routeProbe = nil
        (mpvEngine as? any SampleBufferPlaybackEngine)?.detachPictureInPicture()
        sampleLayer?.removeFromSuperlayer()
        sampleLayer = nil; sampleModel = nil
        sampleReady = false; sampleUnavailable = false; systemPossible = false
        enteredBackgroundInPiP = false; samplePlaybackState = nil
        pip?.delegate = nil
        if pip?.isPictureInPictureActive == true { pip?.stopPictureInPicture() }
        pip = nil
        if inPictureInPicture {
            inPictureInPicture = false
            onPictureInPicture?(false)
        }
        canPictureInPicture = false
        watches.forEach { $0.invalidate() }
        notes.forEach { NotificationCenter.default.removeObserver($0) }
        (watches, notes) = ([], [])
        avLayer.player = nil
        attachedPlayer = nil
        routeLabel = nil
    }

    func end() {
        PadExternalDisplay.shared.end(self)
        detachPlayer()
        mpvLayer?.removeFromSuperlayer(); mpvLayer = nil; mpvEngine = nil
    }

    private static func routeName() -> String {
        AVAudioSession.sharedInstance().currentRoute.outputs.first { $0.portType == .airPlay || $0.portType == .HDMI }?.portName ?? "External Display"
    }

    private func ownsPiPController(_ identity: ObjectIdentifier) -> Bool { pip.map(ObjectIdentifier.init) == identity }

    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        let identity = ObjectIdentifier(controller)
        MainActor.assumeIsolated {
            guard ownsPiPController(identity) else { return }
            inPictureInPicture = true
            restoring = false
            (mpvEngine as? any SampleBufferPlaybackEngine)?.setPictureInPictureActive(true)
            if sampleLayer == nil { onPictureInPicture?(true) }
        }
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        let identity = ObjectIdentifier(controller)
        MainActor.assumeIsolated {
            guard ownsPiPController(identity), sampleLayer != nil else { return }
            if sampleUnavailable { restoreSamplePicture() } else { onPictureInPicture?(true) }
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        let identity = ObjectIdentifier(controller)
        MainActor.assumeIsolated {
            guard ownsPiPController(identity) else { return }
            inPictureInPicture = false
            if restoring { (mpvEngine as? any SampleBufferPlaybackEngine)?.setPictureInPictureActive(false) }
            onPictureInPicture?(false)
            if !restoring { onClosedInPictureInPicture?() }
            restoring = false
        }
    }

    /// Picture in Picture closed the screen and then couldn't start: the screen comes back rather than leave the title
    /// playing with nothing on show.
    nonisolated func pictureInPictureController(
        _ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: any Error
    ) {
        let identity = ObjectIdentifier(controller)
        MainActor.assumeIsolated {
            guard ownsPiPController(identity), inPictureInPicture else { return }
            inPictureInPicture = false
            restoring = false
            (mpvEngine as? any SampleBufferPlaybackEngine)?.setPictureInPictureActive(false)
            onPictureInPicture?(false)
            onRestore? { _ in }
        }
    }

    nonisolated func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completion: @escaping (Bool) -> Void
    ) {
        let identity = ObjectIdentifier(controller)
        nonisolated(unsafe) let completion = completion
        MainActor.assumeIsolated {
            guard ownsPiPController(identity) else { completion(false); return }
            restoring = true
            if let onRestore { onRestore { completion($0) } } else { completion(true) }
        }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        let identity = ObjectIdentifier(controller)
        MainActor.assumeIsolated {
            guard ownsPiPController(identity), let model = sampleModel else { return }
            if model.showsPlaying != playing { model.togglePlayback() }
            refreshPictureInPictureState()
        }
    }

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        let identity = ObjectIdentifier(controller)
        return MainActor.assumeIsolated {
            guard ownsPiPController(identity), let model = sampleModel else { return .invalid }
            return PictureInPicturePlayback.timeRange(duration: model.duration, live: model.isLive)
        }
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
        let identity = ObjectIdentifier(controller)
        return MainActor.assumeIsolated { !ownsPiPController(identity) || sampleModel?.showsPlaying != true }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, didTransitionToRenderSize size: CMVideoDimensions) {}

    nonisolated func pictureInPictureController(
        _ controller: AVPictureInPictureController, skipByInterval interval: CMTime, completion: @escaping () -> Void
    ) {
        let identity = ObjectIdentifier(controller)
        nonisolated(unsafe) let completion = completion
        MainActor.assumeIsolated {
            if ownsPiPController(identity) { sampleModel?.skipInPictureInPicture(by: interval) }
            // Now, not once the picture is there: until this is called Picture in Picture stays in its seeking state, for as
            // long as the server takes. The clock is on the new place already, and the next tap adds to it.
            completion()
        }
    }
}

/// The avLayer in the view tree, sized to the screen.
struct PlayerSurfaceView: UIViewRepresentable {
    let handle: PlayerSurfaceHandle
    var external = false

    func makeUIView(context: Context) -> LayerView {
        let view = LayerView()
        view.backgroundColor = .black
        updateUIView(view, context: context)
        return view
    }

    func updateUIView(_ view: LayerView, context: Context) {
        guard external || !handle.physicalDisplay else { return }
        // Back from the external display, the layer still has that screen's frame.
        if handle.layer.superlayer !== view.layer { view.layer.addSublayer(handle.layer); view.setNeedsLayout() }
        if !external, let sample = handle.sampleLayer, sample.superlayer !== view.layer {
            view.layer.insertSublayer(sample, below: handle.layer)
            view.setNeedsLayout()
        }
    }

    final class LayerView: UIView {
        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            // A sublayer starts at scale 1, and mpv draws at its layer's scale: without this its picture is a third
            // of the screen's resolution, stretched.
            layer.sublayers?.forEach { $0.frame = bounds; $0.contentsScale = traitCollection.displayScale }
            CATransaction.commit()
        }
    }
}

/// AirPlay's own picker, in the look of the bar's other buttons.
struct RoutePicker: UIViewRepresentable {
    var active = false
    /// Whether a TV can have the picture: the picker lists those first then.
    var video = true

    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = video
        view.accessibilityLabel = "AirPlay"
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {
        view.tintColor = active ? .black : .white
        view.activeTintColor = view.tintColor
        view.accessibilityValue = active ? "Active" : nil
    }
}

/// The system volume control, kept on screen and invisible (`SystemVolume`).
struct VolumeHost: UIViewRepresentable {
    let volume: SystemVolume
    func makeUIView(context: Context) -> MPVolumeViewHost { MPVolumeViewHost(volume.view) }
    func updateUIView(_ view: MPVolumeViewHost, context: Context) {}

    final class MPVolumeViewHost: UIView {
        init(_ child: UIView) {
            super.init(frame: .zero)
            addSubview(child)
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { nil }
    }
}
#endif
