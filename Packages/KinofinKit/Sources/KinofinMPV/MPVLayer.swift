import Foundation
import Metal
import QuartzCore

/// mpv's picture. MoltenVK draws at the layer's drawableSize, so it follows the bounds and scale.
///
/// MoltenVK sets the layer up from mpv's video thread, which has no run loop: Core Animation keeps those changes open
/// until the thread ends and commits them there, and that commit lays out the window's UIKit views off the main
/// thread, which aborts (the Sully crash, 2026-12-18, as mpv closed its video). So a change from any other thread is
/// sent to main and nothing is set where it came from. Never `sync`: main waits on mpv (`mpv_command`), and mpv's core
/// waits on its video thread.
public final class MPVLayer: CAMetalLayer {
    override public init() {
        super.init()
        // MoltenVK's own device, set here so its first drawable doesn't wait for the device to arrive from main.
        device = MTLCreateSystemDefaultDevice()
        // And the format mpv asks for: a first frame drawn before that arrived from main came out green and magenta.
        pixelFormat = .bgr10a2Unorm
    }

    override public init(layer: Any) { super.init(layer: layer) }

    required init?(coder: NSCoder) { super.init(coder: coder) }

    override public var bounds: CGRect { didSet { fitDrawable() } }
    override public var contentsScale: CGFloat { didSet { fitDrawable() } }

    override public var drawableSize: CGSize {
        get { super.drawableSize }
        set {
            // MoltenVK shrinks it to 1x1 when it tears a swapchain down, to make Metal finish the last frames (a Metal
            // regression it works around). The picture would flicker, and fitDrawable sets the real size: skipped, as
            // MPVKit's own demo does. Nor any other from mpv's thread: it is the size read there, and reaching main
            // after a turn it put the size from before back.
            guard newValue.width > 1, newValue.height > 1, Thread.isMainThread else { return }
            super.drawableSize = newValue
        }
    }

    override public var device: (any MTLDevice)? {
        get { super.device }
        set { if Thread.isMainThread { super.device = newValue } else { onMain { $0.device = newValue } } }
    }

    override public var pixelFormat: MTLPixelFormat {
        get { super.pixelFormat }
        set { if Thread.isMainThread { super.pixelFormat = newValue } else { onMain { $0.pixelFormat = newValue } } }
    }

    override public var maximumDrawableCount: Int {
        get { super.maximumDrawableCount }
        set {
            if Thread.isMainThread { super.maximumDrawableCount = newValue }
            else { onMain { $0.maximumDrawableCount = newValue } }
        }
    }

    override public var framebufferOnly: Bool {
        get { super.framebufferOnly }
        set { if Thread.isMainThread { super.framebufferOnly = newValue } else { onMain { $0.framebufferOnly = newValue } } }
    }

    override public var isOpaque: Bool {
        get { super.isOpaque }
        set { if Thread.isMainThread { super.isOpaque = newValue } else { onMain { $0.isOpaque = newValue } } }
    }

    override public var colorspace: CGColorSpace? {
        get { super.colorspace }
        set { if Thread.isMainThread { super.colorspace = newValue } else { onMain { $0.colorspace = newValue } } }
    }

    override public var wantsExtendedDynamicRangeContent: Bool {
        get { super.wantsExtendedDynamicRangeContent }
        set {
            if Thread.isMainThread { super.wantsExtendedDynamicRangeContent = newValue }
            else { onMain { $0.wantsExtendedDynamicRangeContent = newValue } }
        }
    }

    override public var edrMetadata: CAEDRMetadata? {
        get { super.edrMetadata }
        set { if Thread.isMainThread { super.edrMetadata = newValue } else { onMain { $0.edrMetadata = newValue } } }
    }

    override public var contentsGravity: CALayerContentsGravity {
        get { super.contentsGravity }
        set {
            #if os(iOS)
            // The iPad's picture makes room for the controls, and until mpv has drawn at the new size its last frame
            // stands as it is: MoltenVK's own choice stretches it to the new shape.
            let newValue = CALayerContentsGravity.center
            #endif
            if Thread.isMainThread { super.contentsGravity = newValue } else { onMain { $0.contentsGravity = newValue } }
        }
    }

    override public var minificationFilter: CALayerContentsFilter {
        get { super.minificationFilter }
        set {
            if Thread.isMainThread { super.minificationFilter = newValue }
            else { onMain { $0.minificationFilter = newValue } }
        }
    }

    override public var magnificationFilter: CALayerContentsFilter {
        get { super.magnificationFilter }
        set {
            if Thread.isMainThread { super.magnificationFilter = newValue }
            else { onMain { $0.magnificationFilter = newValue } }
        }
    }

    #if os(macOS)
    override public var displaySyncEnabled: Bool {
        get { super.displaySyncEnabled }
        set {
            if Thread.isMainThread { super.displaySyncEnabled = newValue }
            else { onMain { $0.displaySyncEnabled = newValue } }
        }
    }
    #endif

    /// MoltenVK also marks the layer for redrawing with every frame it shows. The frame is the picture, so there is nothing
    /// to redraw, and the mark alone left a change open on mpv's thread: the same crash, as Picture in Picture swapped
    /// mpv's video output (2026-12-23).
    override public func setNeedsDisplay(_ rect: CGRect) {
        if Thread.isMainThread { super.setNeedsDisplay(rect) }
    }

    private func onMain(_ set: @escaping (MPVLayer) -> Void) {
        nonisolated(unsafe) let layer = self
        nonisolated(unsafe) let set = set
        DispatchQueue.main.async { set(layer) }
    }

    /// mpv doesn't look for a new size itself (`MPVEngine.fitPicture`).
    var onResize: (() -> Void)?

    private func fitDrawable() {
        #if os(iOS)
        // Mid-film the size waits for mpv to take it (`MPVEngine.fitPicture`): until then it drew the old one into the
        // corner of the new, and the picture jumped there and back as the iPad's controls came and went.
        if let onResize, super.drawableSize.width > 0 { return onResize() }
        #endif
        takeSize()
        onResize?()
    }

    func takeSize() {
        // Whole, as MoltenVK rounds what it reads: another size than the layer's has it make its drawables over.
        let size = CGSize(
            width: (bounds.width * contentsScale).rounded(.toNearestOrEven),
            height: (bounds.height * contentsScale).rounded(.toNearestOrEven))
        // A zero drawable gets no drawables at all.
        if size.width > 0, size.height > 0, size != drawableSize { drawableSize = size }
    }
}
