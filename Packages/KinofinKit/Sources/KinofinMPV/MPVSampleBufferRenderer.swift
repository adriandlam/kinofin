import Accelerate
import Libmpv

/// mpv's frames drawn by the CPU, for Picture in Picture.
enum MPVFrame {
    static func context(for mpv: OpaquePointer) -> OpaquePointer? {
        var context: OpaquePointer?
        let result = MPV_RENDER_API_TYPE_SW.withCString { api in
            var params = [mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE, data: UnsafeMutableRawPointer(mutating: api)), mpv_render_param()]
            return mpv_render_context_create(&context, mpv, &params)
        }
        return result >= 0 ? context : nil
    }

    /// The next frame with its subtitles, as opaque 32BGRA. Asked for as bgr0: onto bgra, which has transparency, mpv
    /// draws subtitles with zimg alone, MPVKit is built without it, and Picture in Picture never showed any.
    static func draw(_ context: OpaquePointer, into base: UnsafeMutableRawPointer, width: Int, height: Int, rowBytes: Int) -> Bool {
        var size = [Int32(width), Int32(height)]
        var stride = rowBytes
        let drawn = size.withUnsafeMutableBufferPointer { size in
            withUnsafeMutablePointer(to: &stride) { stride in
                "bgr0".withCString { format in
                    var params = [
                        mpv_render_param(type: MPV_RENDER_PARAM_SW_SIZE, data: size.baseAddress),
                        mpv_render_param(type: MPV_RENDER_PARAM_SW_FORMAT, data: UnsafeMutableRawPointer(mutating: format)),
                        mpv_render_param(type: MPV_RENDER_PARAM_SW_STRIDE, data: stride),
                        mpv_render_param(type: MPV_RENDER_PARAM_SW_POINTER, data: base),
                        mpv_render_param(),
                    ]
                    return mpv_render_context_render(context, &params) >= 0
                }
            }
        }
        guard drawn else { return false }
        // mpv leaves anything at all in the fourth byte, which is the transparency here.
        var image = vImage_Buffer(data: base, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: rowBytes)
        return vImageOverwriteChannelsWithScalar_ARGB8888(255, &image, &image, 0b0001, vImage_Flags(kvImageNoFlags)) == kvImageNoError
    }
}

#if os(iOS)
import AVFoundation
import KinofinModels
import QuartzCore

/// Serializes libmpv render calls and keeps pixel conversion and enqueueing off main.
final class MPVSampleBufferRenderer: @unchecked Sendable {
    struct Format: Equatable, Sendable {
        let width: Int
        let height: Int
        let fps: Double?
    }

    private let queue = DispatchQueue(label: "kinofin.mpv.pip", qos: .userInitiated)
    private let updates: DispatchSourceUserDataAdd
    let timebase: CMTimebase
    private let context: OpaquePointer
    private let failed: @Sendable () -> Void

    // Accessed only on the render queue after initialization.
    private var video: AVSampleBufferVideoRenderer?
    private var format: Format?
    private var pool: CVPixelBufferPool?
    private var description: CMVideoFormatDescription?
    private var cadence = PictureInPicturePlayback.Cadence(sourceFPS: nil)

    init?(mpv: OpaquePointer, failed: @escaping @Sendable () -> Void) {
        var timebase: CMTimebase?
        guard CMTimebaseCreateWithSourceClock(allocator: nil, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &timebase) == noErr,
            let timebase else { return nil }
        guard let context = MPVFrame.context(for: mpv) else { return nil }
        self.context = context
        self.timebase = timebase
        self.failed = failed
        updates = DispatchSource.makeUserDataAddSource(queue: queue)
        updates.setEventHandler { [weak self] in self?.render() }
        updates.activate()
        mpv_render_context_set_update_callback(context, renderUpdate, Unmanaged.passUnretained(self).toOpaque())
    }

    fileprivate func scheduleRender() { updates.add(data: 1) }

    func bind(_ renderer: AVSampleBufferVideoRenderer?) {
        // The layer's renderer supports off-main enqueueing. All calls below use this queue.
        nonisolated(unsafe) let renderer = renderer
        queue.async {
            self.video?.flush()
            self.video = renderer
        }
    }

    func configure(_ format: Format?) {
        queue.async { self.use(format) }
    }

    func flush() {
        queue.async {
            self.video?.flush()
            self.cadence = PictureInPicturePlayback.Cadence(sourceFPS: self.format?.fps)
        }
    }

    func preview(_ data: Data, width: Int, height: Int, stride: Int, format: Format, time: CMTime,
                 completion: @escaping @Sendable (Bool) -> Void) {
        queue.async {
            self.use(format)
            guard let pixel = self.makePixelBuffer(), self.video != nil else { completion(false); return }
            let result = self.withPixels(pixel) { base, rowBytes in
                data.withUnsafeBytes { bytes in
                    var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: bytes.baseAddress),
                        height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: stride)
                    var destination = vImage_Buffer(data: base, height: vImagePixelCount(format.height),
                        width: vImagePixelCount(format.width), rowBytes: rowBytes)
                    return vImageScale_ARGB8888(&source, &destination, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError
                }
            }
            completion(result && self.enqueue(pixel, at: time))
        }
    }

    /// The owner calls this on its teardown queue before destroying the mpv handle.
    func close() {
        queue.sync {
            mpv_render_context_set_update_callback(context, nil, nil)
            updates.cancel()
            mpv_render_context_free(context)
            video = nil
        }
    }

    private func use(_ format: Format?) {
        guard self.format != format else { return }
        self.format = format
        description = nil
        pool = nil
        cadence = PictureInPicturePlayback.Cadence(sourceFPS: format?.fps)
        guard let format else { return }
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: format.width,
            kCVPixelBufferHeightKey: format.height,
            kCVPixelBufferBytesPerRowAlignmentKey: 64,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
        ]
        CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
    }

    private func makePixelBuffer() -> CVPixelBuffer? {
        guard let pool else { return nil }
        let limits = [kCVPixelBufferPoolAllocationThresholdKey: 6] as CFDictionary
        var pixel: CVPixelBuffer?
        return CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, limits, &pixel) == kCVReturnSuccess ? pixel : nil
    }

    private func render() {
        guard mpv_render_context_update(context) & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue) != 0 else { return }
        var info = mpv_render_frame_info()
        _ = withUnsafeMutablePointer(to: &info) {
            mpv_render_context_get_info(context, mpv_render_param(type: MPV_RENDER_PARAM_NEXT_FRAME_INFO, data: $0))
        }
        guard info.flags & UInt64(MPV_RENDER_FRAME_INFO_PRESENT.rawValue) != 0 else { return }
        if let video, video.requiresFlushToResumeDecoding { video.flush() }
        let duplicate = info.flags & UInt64(MPV_RENDER_FRAME_INFO_REPEAT.rawValue) != 0
        guard !duplicate, let format, video?.isReadyForMoreMediaData == true,
            cadence.accept(at: CACurrentMediaTime()), let pixel = makePixelBuffer()
        else {
            // mpv still needs to advance its video output when AVKit cannot accept a frame.
            var skip: Int32 = 1
            withUnsafeMutablePointer(to: &skip) {
                var params = [mpv_render_param(type: MPV_RENDER_PARAM_SKIP_RENDERING, data: $0), mpv_render_param()]
                _ = mpv_render_context_render(context, &params)
            }
            return
        }
        let rendered = withPixels(pixel) { base, rowBytes in
            MPVFrame.draw(context, into: base, width: format.width, height: format.height, rowBytes: rowBytes)
        }
        guard rendered else { failed(); return }
        _ = enqueue(pixel, at: CMTimebaseGetTime(timebase))
    }

    private func withPixels(_ pixel: CVPixelBuffer, draw: (UnsafeMutableRawPointer, Int) -> Bool) -> Bool {
        guard CVPixelBufferLockBaseAddress(pixel, []) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(pixel, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixel) else { return false }
        return draw(base, CVPixelBufferGetBytesPerRow(pixel))
    }

    private func enqueue(_ pixel: CVPixelBuffer, at time: CMTime) -> Bool {
        if description == nil { CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixel, formatDescriptionOut: &description) }
        guard let video, let description else { return false }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixel, formatDescription: description,
            sampleTiming: &timing, sampleBufferOut: &sample) == noErr, let sample,
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) else { return false }
        // libmpv has already waited for this frame's audio-synchronized display time.
        let attachment = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
        CFDictionarySetValue(attachment, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
            Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        video.enqueue(sample)
        return true
    }
}

private func renderUpdate(_ opaque: UnsafeMutableRawPointer?) {
    if let opaque { Unmanaged<MPVSampleBufferRenderer>.fromOpaque(opaque).takeUnretainedValue().scheduleRender() }
}
#endif
