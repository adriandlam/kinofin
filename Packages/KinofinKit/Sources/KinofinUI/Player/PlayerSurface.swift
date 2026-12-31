import AVFoundation
import AVKit
import KinofinKit
import KinofinModels
import SwiftUI

/// The engine's picture and what hangs off it. Picture in Picture is built on AVPlayer's layer, so the player owns its
/// controls.
@MainActor @Observable final class PlayerLayerHost: NSObject, AVPictureInPictureControllerDelegate {
    /// The engine's picture; nil until one is attached.
    @ObservationIgnored private(set) var layer: CALayer?
    @ObservationIgnored private var engine: (any PlaybackEngine)?
    private var video: AVPlayerLayer? { layer as? AVPlayerLayer }
    /// The window's part of the video: the video's layer sits in it, larger or smaller for a zoom, and is cut to it.
    /// Zooming only sizes that layer, so HDR and Picture in Picture see the same AVPlayerLayer as ever.
    @ObservationIgnored let clip = CALayer()
    @ObservationIgnored private let prefs: Preferences
    /// Fill crops the picture to the window rather than letterboxing it; kept for every title.
    var fills: Bool {
        didSet {
            engine?.setFills(fills)
            prefs.videoFill = fills
        }
    }
    /// This title's zoom, 1 at its start.
    private(set) var zoom: Double = 1
    /// A frame is up: the stream's own, or the last one's held over a change. Until then the timeline and buttons
    /// wait (owner, 2026-12-06: "dont think controls should be shown if video is not playing").
    var hasPicture = false
    @ObservationIgnored private var drawWatch: NSKeyValueObservation?
    @ObservationIgnored private var playerWatch: NSKeyValueObservation?
    @ObservationIgnored private var externalWatch: NSKeyValueObservation?
    @ObservationIgnored private var pinchedFrom: Double?

    init(prefs: Preferences = .shared) {
        self.prefs = prefs
        fills = prefs.videoFill
        super.init()
        clip.backgroundColor = .black
        clip.masksToBounds = true
    }

    /// The video's frame, or the one held over it while a new stream loads.
    private func showsPicture() {
        let external = video?.player?.isExternalPlaybackActive == true
        if external != onTV { onTV = external }
        let picture = Self.pictureUp(
            drawn: video?.isReadyForDisplay ?? (layer != nil), external: external, held: cover != nil && hasPicture)
        if picture != hasPicture { hasPicture = picture }
    }

    /// Over AirPlay the picture is on the TV and nothing may draw here: the controls, AirPlay's button among them, stay.
    nonisolated static func pictureUp(drawn: Bool, external: Bool, held: Bool) -> Bool { drawn || external || held }

    /// Zoom In and Out's steps: tens to 150%, then quarters to 200%.
    nonisolated static let zooms: [Double] = [0.5, 0.6, 0.7, 0.8, 0.9, 1, 1.1, 1.2, 1.3, 1.4, 1.5, 1.75, 2]

    /// The next step in (1) or out (-1) from wherever the zoom is.
    func zoom(by steps: Int) {
        let next = steps > 0 ? Self.zooms.first { $0 > zoom + 0.001 } : Self.zooms.last { $0 < zoom - 0.001 }
        if let next { setZoom(next, animated: true) }
    }

    func actualSize() { setZoom(1, animated: true) }

    /// A trackpad pinch, `magnification` times the zoom it started at.
    func pinch(_ magnification: Double) {
        let from = pinchedFrom ?? zoom
        pinchedFrom = from
        setZoom(min(max(from * magnification, Self.zooms[0]), Self.zooms[Self.zooms.count - 1]), animated: false)
    }

    func endPinch() { pinchedFrom = nil }

    private func setZoom(_ value: Double, animated: Bool) {
        zoom = value
        place(animated: animated)
    }

    /// The video's layer for the zoom, about the window's middle; a step glides, a pinch and a resize follow at once.
    func place(animated: Bool = false) {
        CATransaction.begin()
        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            CATransaction.setAnimationDuration(0.2)
            CATransaction.setAnimationTimingFunction(Motion.easeOutTiming)
        } else {
            CATransaction.setDisableActions(true)
        }
        layer?.frame = Self.videoFrame(in: clip.bounds, zoom: zoom)
        cover?.frame = Self.videoFrame(in: clip.bounds, zoom: zoom)
        CATransaction.commit()
    }

    nonisolated static func videoFrame(in bounds: CGRect, zoom: Double) -> CGRect {
        bounds.insetBy(dx: bounds.width * (1 - zoom) / 2, dy: bounds.height * (1 - zoom) / 2)
    }
    /// A stream change (quality, a track, a recovery): the old player, paused on its frame, stays over the new one
    /// until the new one has a frame, then fades. Without it the picture went black for a moment (review, 2026-12-05).
    @ObservationIgnored private(set) var cover: AVPlayerLayer?
    @ObservationIgnored private var coverWatch: NSKeyValueObservation?

    private func cover(_ video: AVPlayerLayer, with old: AVPlayer) {
        uncover(fade: false)
        let cover = AVPlayerLayer(player: old)
        cover.videoGravity = video.videoGravity
        cover.frame = video.frame
        clip.addSublayer(cover)
        self.cover = cover
        let since = ContinuousClock.now, id = ObjectIdentifier(cover)
        // isReadyForDisplay may still speak for the old player as the new one is attached: a frame's grace first.
        coverWatch = video.observe(\.isReadyForDisplay, options: [.new]) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else { return }
            Task { @MainActor in
                try? await Task.sleep(until: since + .milliseconds(50))
                self?.uncover(id)
            }
        }
        // ponytail: a stream that never draws lets go after 2 s; the player says why by then.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            self?.uncover(id)
        }
    }

    private func uncover(_ id: ObjectIdentifier) {
        if let cover, ObjectIdentifier(cover) == id { uncover(fade: true) }
    }

    private func uncover(fade: Bool) {
        guard let cover else { return }
        (self.cover, coverWatch) = (nil, nil)
        CATransaction.begin()
        CATransaction.setAnimationDuration(fade ? 0.15 : 0)
        CATransaction.setCompletionBlock {
            cover.removeFromSuperlayer()
            // The old stream goes with its last layer.
            cover.player?.replaceCurrentItem(with: nil)
            cover.player = nil
        }
        cover.opacity = 0
        CATransaction.commit()
        showsPicture()
    }

    @ObservationIgnored private var pip: AVPictureInPictureController?
    /// Picture in Picture is AVPlayerLayer's alone: with mpv's layer there is none.
    var canPictureInPicture: Bool { pip != nil }
    private(set) var inPictureInPicture = false
    /// The picture is on a TV over AirPlay.
    private var onTV = false
    /// Where the lines the app draws can't follow.
    var away: Bool { inPictureInPicture || onTV }
    /// The floating window closed, or asked for the player back.
    @ObservationIgnored var onPictureInPictureEnd: (() -> Void)?
    @ObservationIgnored var onRestore: (() -> Void)?

    /// Shows the engine's picture in `clip`, in place of the last one's.
    func attach(_ engine: (any PlaybackEngine)?) {
        guard engine !== self.engine else { return }
        self.engine = engine
        layer?.removeFromSuperlayer()
        layer = engine?.layer
        (drawWatch, playerWatch, externalWatch) = (nil, nil, nil)
        if let engine {
            engine.setFills(fills)
            // Under a cover still fading.
            clip.insertSublayer(engine.layer, at: 0)
            place()
        }
        if let video {
            drawWatch = video.observe(\.isReadyForDisplay) { [weak self] _, _ in
                Task { @MainActor in self?.showsPicture() }
            }
            // A new stream takes over in the same layer (`AVPlayerEngine.replace`), on the main thread.
            shown = nil
            playerWatch = video.observe(\.player) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.playerChanged() }
            }
            playerChanged()
            if pip?.playerLayer !== video, AVPictureInPictureController.isPictureInPictureSupported() {
                pip = AVPictureInPictureController(playerLayer: video)
                pip?.delegate = self
            }
        } else if engine != nil {
            // mpv can't float: the player comes back to its window first, so the floating window's end doesn't close
            // it, and the controller's delegate may never call once it is let go.
            if inPictureInPicture {
                onRestore?()
                pip?.stopPictureInPicture()
                inPictureInPicture = false
            }
            pip = nil
        }
        showsPicture()
    }

    /// The player in `video` the last time it changed.
    @ObservationIgnored private var shown: AVPlayer?

    private func playerChanged() {
        guard let video, video.player !== shown else { return }
        if let old = shown, video.player != nil, old.currentItem != nil { cover(video, with: old) }
        shown = video.player
        externalWatch = video.player?.observe(\.isExternalPlaybackActive, options: [.initial]) { [weak self] _, _ in
            Task { @MainActor in self?.showsPicture() }
        }
    }

    func togglePictureInPicture() {
        guard let pip else { return }
        pip.isPictureInPictureActive ? pip.stopPictureInPicture() : pip.startPictureInPicture()
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated { inPictureInPicture = true }
    }

    nonisolated func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        MainActor.assumeIsolated { onRestore?() }
        completionHandler(true)
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            inPictureInPicture = false
            onPictureInPictureEnd?()
        }
    }
}

/// The video, letterboxed on black. While `floats`, its window stays above other apps' windows.
struct PlayerSurface: NSViewRepresentable {
    let host: PlayerLayerHost
    var floats = false

    func makeNSView(context: Context) -> NSView {
        let view = VideoView()
        view.host = host
        view.layer = host.clip
        view.wantsLayer = true
        // AppKit keeps the layer's masksToBounds to this, which is off by default: a zoomed picture ran past the window.
        view.clipsToBounds = true
        view.floats = floats
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { (view as? VideoView)?.floats = floats }

    /// A click that brings the window forward is only that: it never reaches the video.
    private final class VideoView: NSView {
        var floats = false { didSet { float() } }
        var host: PlayerLayerHost?

        override func setFrameSize(_ size: NSSize) {
            super.setFrameSize(size)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            host?.clip.frame = bounds
            CATransaction.commit()
            host?.place()
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
        override func viewDidMoveToWindow() { float() }

        /// The player closing gives the window its own level back.
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { window?.level = .normal }
        }

        private func float() { window?.level = floats ? .floating : .normal }
    }
}

/// The system's AirPlay route picker, drawn white like the controls beside it.
struct AirPlayButton: NSViewRepresentable {
    let player: AVPlayer?
    /// Its list of TVs opens.
    let opens: () -> Void

    @MainActor final class Coordinator: NSObject, @preconcurrency AVRoutePickerViewDelegate {
        var opens: () -> Void = {}
        func routePickerViewWillBeginPresentingRoutes(_ view: AVRoutePickerView) { opens() }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.delegate = context.coordinator
        view.isRoutePickerButtonBordered = false
        view.setRoutePickerButtonColor(.white, for: .normal)
        view.setRoutePickerButtonColor(NSColor.white.withAlphaComponent(0.7), for: .normalHighlighted)
        view.player = player
        return view
    }

    func updateNSView(_ view: AVRoutePickerView, context: Context) {
        context.coordinator.opens = opens
        if view.player !== player { view.player = player }
    }
}
