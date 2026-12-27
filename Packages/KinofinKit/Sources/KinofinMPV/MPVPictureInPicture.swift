#if os(iOS)
import AVFoundation
import Libmpv
import KinofinKit
import KinofinModels

@MainActor final class MPVPictureInPicture {
    private static let log = KinofinLog(category: "mpv-pip")
    private let mpv: OpaquePointer
    let renderer: MPVSampleBufferRenderer
    private var readiness: (@MainActor (SampleBufferReadiness) -> Void)?
    private var format: MPVSampleBufferRenderer.Format?
    private var seeded = false
    private var previewID: UInt64?
    private var nextPreviewID: UInt64 = 1
    private var retries = 0
    private var wantsSoftware = false
    private var usesSoftware = false
    private var switchingTo: Bool?

    init?(mpv: OpaquePointer, failed: @escaping @Sendable () -> Void) {
        guard let renderer = MPVSampleBufferRenderer(mpv: mpv, failed: failed) else { return nil }
        self.mpv = mpv
        self.renderer = renderer
    }

    func attach(_ layer: AVSampleBufferDisplayLayer, readiness: @escaping @MainActor (SampleBufferReadiness) -> Void) {
        self.readiness = readiness
        layer.controlTimebase = renderer.timebase
        renderer.bind(layer.sampleBufferRenderer)
        fileStarted()
    }

    func detach(restoreInline: Bool = true) {
        readiness = nil
        previewID = nil
        if restoreInline { setActive(false) }
        renderer.bind(nil)
    }

    func fileStarted() {
        previewID = nil
        format = nil
        retries = 0
        renderer.flush()
        if !wantsSoftware {
            seeded = false
            readiness?(.preparing)
        }
    }

    func reconfigured(landed: Bool) {
        guard readiness != nil else { return }
        if let transfer = mpvString(mpv, "video-params/gamma"),
            ["pq", "hlg", "smpte2084", "arib-std-b67"].contains(transfer)
        {
            fail("HDR transfer function \(transfer)")
            return
        }
        guard let film = mpvVideoSize(mpv), let size = PictureInPicturePlayback.frameSize(width: Int(film.width), height: Int(film.height))
        else { return }
        let next = MPVSampleBufferRenderer.Format(width: size.width, height: size.height, fps: mpvString(mpv, "container-fps").flatMap(Double.init))
        format = next
        if wantsSoftware { renderer.configure(next) }
        if landed, wantsSoftware, switchingTo == nil, mpvString(mpv, "current-vo") != "libmpv" { fail("Software video output did not open") }
    }

    func synchronize(time: Double?, duration: Double?, rate: Double, discontinuity: Bool = false) {
        guard readiness != nil, let time, let position = PictureInPicturePlayback.mediaTime(time, duration: duration) else { return }
        let clock = renderer.timebase
        let host = CMClockGetTime(CMClockGetHostTimeClock())
        let drift = abs(CMTimebaseGetTime(clock).seconds - position.seconds)
        if discontinuity || drift > 0.15 || CMTimebaseGetRate(clock) != rate {
            CMTimebaseSetRateAndAnchorTime(clock, rate: rate, anchorTime: position, immediateSourceTime: host)
        }
        if discontinuity { renderer.flush() }
    }

    func preview() {
        guard readiness != nil, !wantsSoftware, !usesSoftware, switchingTo == nil, previewID == nil,
            !seeded, format != nil else { return }
        // Read back one frame already drawn by gpu-next to make AVKit eligible before a Home swipe.
        let id = nextPreviewID
        nextPreviewID += 1
        previewID = id
        if withArgv(["screenshot-raw", "scaled", "bgra"], { mpv_command_async(mpv, id, &$0) }) < 0 {
            previewFinished(id: id, valid: false)
        }
    }

    func event(_ event: mpv_event) {
        switch event.event_id {
        case MPV_EVENT_SET_PROPERTY_REPLY:
            guard let switchingTo else { return }
            self.switchingTo = nil
            if event.error >= 0 { usesSoftware = switchingTo }
            else {
                if switchingTo { fail("Software video output change failed (\(event.error))") }
                return
            }
            switchOutput()
        case MPV_EVENT_COMMAND_REPLY:
            let id = event.reply_userdata
            guard previewID == id else { return }
            guard event.error >= 0, let format, let eventData = event.data,
                let image = Self.screenshot(eventData.assumingMemoryBound(to: mpv_event_command.self).pointee.result)
            else { previewFinished(id: id, valid: false); return }
            renderer.preview(image.data, width: image.width, height: image.height, stride: image.stride, format: format,
                time: CMTimebaseGetTime(renderer.timebase)) { [weak self] ok in
                Task { @MainActor in self?.previewFinished(id: id, valid: ok) }
            }
        default: break
        }
    }

    func setActive(_ active: Bool) {
        guard !active || seeded else { return }
        wantsSoftware = active
        previewID = nil
        renderer.configure(active ? format : nil)
        switchOutput()
    }

    func fail(_ reason: String) {
        guard readiness != nil else { return }
        Self.log.error("\(reason, privacy: .public)")
        let tell = readiness
        readiness = nil
        seeded = false
        setActive(false)
        tell?(.unavailable)
    }

    private func switchOutput() {
        guard switchingTo == nil, wantsSoftware != usesSoftware else { return }
        let requested = wantsSoftware
        // Changing vo reconfigures only this player's output. libmpv re-seeks at the current position.
        let result = (requested ? "libmpv" : "gpu-next").withCString { output in
            var output = UnsafeMutablePointer(mutating: output)
            return mpv_set_property_async(mpv, 0, "vo", MPV_FORMAT_STRING, &output)
        }
        if result >= 0 { switchingTo = requested }
        else if requested { fail("Could not request the software video output (\(result))") }
    }

    private func previewFinished(id: UInt64, valid: Bool) {
        guard previewID == id else { return }
        previewID = nil
        if valid {
            seeded = true
            retries = 0
            readiness?(.ready)
        } else if !seeded {
            retries += 1
            if retries >= 3 {
                fail("Could not prepare a frame from the inline player")
            } else {
                Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(500))
                    self?.preview()
                }
            }
        }
    }

    private static func screenshot(_ result: mpv_node) -> (data: Data, width: Int, height: Int, stride: Int)? {
        guard result.format == MPV_FORMAT_NODE_MAP, let list = result.u.list?.pointee else { return nil }
        let fields = Dictionary(uniqueKeysWithValues: (0..<Int(list.num)).compactMap { index -> (String, mpv_node)? in
            guard let key = list.keys[index] else { return nil }
            return (String(cString: key), list.values[index])
        })
        func integer(_ key: String) -> Int? {
            guard let value = fields[key], value.format == MPV_FORMAT_INT64 else { return nil }
            return Int(exactly: value.u.int64)
        }
        guard let width = integer("w"), let height = integer("h"), let stride = integer("stride"),
            (1...16_384).contains(width), (1...16_384).contains(height), stride >= width * 4,
            let value = fields["data"], value.format == MPV_FORMAT_BYTE_ARRAY, let bytes = value.u.ba?.pointee,
            let data = bytes.data, stride <= bytes.size / height else { return nil }
        return (Data(bytes: data, count: stride * height), width, height, stride)
    }
}
#endif
