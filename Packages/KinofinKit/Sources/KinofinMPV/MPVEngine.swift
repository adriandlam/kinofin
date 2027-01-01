import Foundation
import Libmpv
import KinofinKit
import KinofinModels
import Observation
import Synchronization
import VideoToolbox
#if os(iOS)
import AVFoundation
import UIKit

private let decoderLog = KinofinLog(category: "mpv-decoder")
#endif
import QuartzCore

/// gnutls's own: puts its code for the chip's AES and SHA in the place of the plain C (lib/accelerated/aarch64).
@_silgen_name("register_aarch64_crypto") private func registerChipsCrypto()

/// libmpv behind the player's engine seam, written from mpv's client.h and options manual.
@MainActor public final class MPVEngine: PlaybackEngine {
    public static let make: @MainActor (MPVMedia) -> any PlaybackEngine = { MPVEngine($0) }

    /// Mozilla's root certificates, for iOS, where gnutls has no trust store of its own.
    nonisolated static let roots = Bundle.module.path(forResource: "cacert", ofType: "pem")
    /// gnutls reads https for mpv. It has code for the chip's own AES, but the only way it asks for that is Linux's: on
    /// Apple's systems it found none and decrypted every film in plain C, 20 ms of processor a MB on a Mac where the chip
    /// takes 0.7. Every chip that runs Kinofin has it. 0x3c: AES, SHA-1, SHA-2 and PMULL, as aarch64-common.h numbers them.
    nonisolated static let chipsCrypto: Void = {
        setenv("GNUTLS_CPUID_OVERRIDE", "0x3c", 1)
        registerChipsCrypto()
    }()

    public let layer: CALayer
    public private(set) var currentTime: Double?
    public private(set) var observedBitrate: Int?
    public private(set) var failure: String?
    public var onEvent: (@MainActor (EngineEvent) -> Void)?
    public var cues: [SubtitleCue] { shown.cues }
    public var videoSize: CGSize { shown.videoSize }
    /// What views follow; the engine itself isn't observable, as its clock moves with every frame.
    private let shown = Shown()
    public var rate: Float = 1 {
        didSet {
            set("speed", "\(rate)")
            #if os(iOS)
            updatePictureInPictureClock()
            #endif
        }
    }
    public var volume: Float = 1 { didSet { updateVolume() } }
    public var muted = false { didSet { set("mute", muted ? "yes" : "no") } }

    private var volumePercent: Float = 100
    private func updateVolume() { set("volume", "\(volume * volumePercent)") }

    private var media: MPVMedia
    let handle: Handle
    private var closed = false
    /// The first playback restart after a file starts is the landing; later ones are jumps.
    private var landed = false
    private var landedAt = ContinuousClock.now
    /// The file opening has its segments from the app (`MPVMedia.segments`).
    private var handsSegments = false
    /// Sought before the file was open, when mpv takes no seek: the title lands there, not where it opened.
    private var early: Double?
    /// The place asked for of an opening or a jump that goes to the keyframe before it.
    private var wanted: Double?
    private var duration: Double?
    private var buffered: Double = 0
    private var sentTime: Double?
    private var paused = true, waiting = false, seeking = false
    /// Counts the subtitles picked, so one that had to wait for `HanFont` doesn't undo a later one.
    private(set) var picks = 0
    private var hasHanFont = false
    /// Where `HanFont` keeps its file. Tests have their own.
    var caches = URL.cachesDirectory
    private static let shaders = URL.cachesDirectory
        .appending(path: KinofinInfo.bundleIdentifier).appending(path: "shaders")
    /// Subtitle files on their way, by Jellyfin index, and who waits for each.
    private var adding: [Int: (url: URL, waiters: [CheckedContinuation<Bool, Never>])] = [:]
    /// Replies to `sub-add` carry this plus the index; Picture in Picture numbers its own commands from 1.
    private static let subtitleReply: UInt64 = 1 << 32
    /// The one property watched for a while only, and so the one with a number: the frame on screen.
    private static let frame: UInt64 = 1
    /// Playback waited for the cache since the cache was last seen filling.
    private var afresh = false
    private var state: EngineState?
    private let drawsVideo: Bool
    #if os(iOS)
    private var loggedDecoder: String?
    private var pictureInPicture: MPVPictureInPicture?
    #endif

    /// How a film is fitted to an iPhone's or iPad's screen: in the one pass that draws it. mpv's own filters are made for a
    /// computer's screen and take four, which nobody sees there and the battery pays for: a frame of a 4K film took a Mac's
    /// chip 6.8 ms, this way 0.6. A film smaller than an iPad's screen keeps mpv's (`scale`), or it would look softer. On a
    /// phone, whose pixels are too small for that to show, only one far smaller does (`enlarging`).
    nonisolated static func filters(phone: Bool) -> [(String, String)] {
        [("cscale", "bilinear"), ("dscale", "bilinear"), ("correct-downscaling", "no")]
            + (phone ? [("scale", "bilinear")] : [])
    }
    /// A film in 1080p is made up to half as large again on a phone, and looks the same either way. 720p and DVDs don't, nor
    /// does any film on a TV or monitor the phone is plugged into: their pixels can be seen (`scale` 1).
    nonisolated static func enlarging(_ film: CGSize, to screen: CGSize, scale: CGFloat, fills: Bool) -> String {
        guard film.width > 0, film.height > 0 else { return "bilinear" }
        let (wide, high) = (screen.width / film.width, screen.height / film.height)
        return scale < 2 || (fills ? max(wide, high) : min(wide, high)) > 1.5 ? "lanczos" : "bilinear"
    }

    /// On iPhone and iPad the sound is decoded on a thread of its own: a tenth of a second ahead, and ten seconds while the
    /// picture is gone (`setPictureShown`). Those take 4 MB in stereo, 15 with eight channels. With a piece at a time, as
    /// mpv does without the thread, TrueHD took twice the processor's time: it has 1,200 a second.
    nonisolated static let soundAhead = [
        ("ad-queue-enable", "yes"), ("ad-queue-max-samples", "4800"), ("ad-queue-max-secs", "10"),
        ("ad-queue-max-bytes", "32MiB"),
    ]

    private let isMetered: () -> Bool
    /// What is held of a stream ahead of the picture; `init` says why by size. On a phone's hotspot it is paid for, and lost
    /// when the film is stopped: a gigabyte is 13 minutes of one at 11 Mbit/s, and what a Mac holds there still three.
    /// `rest`: with this much of it left it fills up again (`demuxer-hysteresis-bytes`).
    private var held: (cache: String, rest: String) {
        #if os(iOS)
        ("96MiB", "72MiB")
        #else
        isMetered() ? ("256MiB", "232MiB") : ("1GiB", "1000MiB")
        #endif
    }

    /// `video: false` draws and plays nothing (`vo=null`, `ao=null`), for tests.
    public init(
        _ media: MPVMedia, video: Bool = true,
        isMetered: @escaping () -> Bool = { NetworkUnderneath.look()?.isMetered == true }
    ) {
        self.media = media
        self.isMetered = isMetered
        drawsVideo = video
        let layer = MPVLayer()
        handle = Handle(layer: layer)
        self.layer = layer
        _ = Self.chipsCrypto
        let held = held
        let options = [
            ("config", "no"),
            // LuaJIT must never JIT under hardened runtime, so no scripts run at all. load-scripts=no only stops the
            // scripts folder; each built-in script has its own switch (ytdl_hook would hand a failed URL to yt-dlp).
            ("load-scripts", "no"), ("ytdl", "no"), ("load-stats-overlay", "no"), ("load-console", "no"),
            ("load-select", "no"), ("load-positioning", "no"), ("load-commands", "no"), ("load-context-menu", "no"),
            ("load-auto-profiles", "no"),
            ("osc", "no"), ("input-default-bindings", "no"), ("input-vo-keyboard", "no"), ("input-media-keys", "no"),
            ("terminal", "no"), ("msg-level", "all=error"),
            ("keep-open", "yes"), ("pause", "yes"),
            // Held by size, not seconds (mpv's cache-secs default is 1000 h): a pause on a slow link banks minutes,
            // and back skips play from memory. RAM only: never cache-on-disk, under which these caps bound only
            // metadata and a whole 4K remux could be written to disk.
            ("cache", "yes"), ("demuxer-max-bytes", held.cache), ("demuxer-max-back-bytes", "256MiB"),
            // A conversion is one for each name: the app asks for its first segments (`MPVMedia.segments`).
            ("user-agent", KinofinInfo.agent),
            // Fewer, longer waits on a slow link. Only safe because a wait still loading sends `.loading`, which
            // keeps the stall watchdog from calling it a lost server.
            ("cache-pause-wait", "5"),
            // Full, the buffer lets 24 MiB play and then fills up in one go. By itself mpv fetches each piece as another is
            // played, and a phone's radio was awake 99 % of a film (12 Mbit/s on a line of 100). This way 17 %.
            ("demuxer-hysteresis-bytes", held.rest),
            ("hwdec", "videotoolbox"), ("tls-verify", "yes"), ("sub-scale-with-window", "no"),
            // An untouched DVD rip or a 1080i recording showed comb lines on movement. Only frames marked interlaced
            // are filtered; every other picture stays as it is.
            ("deinterlace", "auto"),
        ]
        let picture =
            video
            ? [
                ("vo", "gpu-next"), ("gpu-api", "vulkan"), ("gpu-context", "moltenvk"),
                ("target-colorspace-hint", "yes"),
                // mpv compiles its shaders as a film starts and keeps them for the next one, but only in a folder it knows:
                // with `config` off it has none, and every start had the main thread wait half a second for them.
                ("gpu-shader-cache-dir", Self.shaders.path(percentEncoded: false)),
                // The screen maps an HDR film to what it can show. Measuring each scene, mpv 0.42 maps it before that as
                // well, and in a bright one 900 nits came out as 550.
                ("hdr-compute-peak", "no"),
            ]
            : [("vo", "null"), ("ao", "null")]
        for (name, value) in options + picture { mpv_set_option_string(handle.mpv, name, value) }
        mpv_stream_cb_add_ro(handle.mpv, "kinofin", Unmanaged.passUnretained(handle).toOpaque(), openSegments)
        // VP9, what most of YouTube is in, is decoded by the chip only for an app that asks. FFmpeg asks on the Mac but not
        // on iPhone and iPad, where apps may since iOS 26.2: the processor took 1.7 W for a 4K film on a Mac, the chip 0.1.
        if #available(iOS 26.2, *) { VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_VP9) }
        #if os(iOS)
        // FFmpeg asks gnutls for the system's trust store, iOS gives it none, and tls-verify then failed every https
        // stream at its certificate: mpv never opened one on a phone (seen on a real server, 2026-12-12).
        // ponytail: public authorities only. A certificate trusted in Kinofin never gets here: such a server's streams
        // come through `ServerRelay`, which checks it. A server on a private authority installed on the phone still
        // fails here and plays in AVPlayer, a conversion after the seconds the app handed over
        // (`TouchPlayerModel.fellBehind`); send it through the relay too if that ever matters.
        if let roots = Self.roots { mpv_set_option_string(handle.mpv, "tls-ca-file", roots) }
        else { decoderLog.error("No root certificates in the bundle: mpv will refuse every https stream") }
        // Keep the stream cache within a phone-sized memory budget. Back 10 s comes out of what is kept behind the
        // picture: 16 MiB held less than that of a film over 13 Mbit/s, and all that was loaded ahead went with it.
        mpv_set_option_string(handle.mpv, "demuxer-max-back-bytes", "64MiB")
        // AudioUnit otherwise makes the AVAudioSession mixable on every init, losing Now Playing eligibility.
        if video { mpv_set_option_string(handle.mpv, "audio-exclusive", "yes") }
        // Picture in Picture's frames are drawn by the CPU (`MPVSampleBufferRenderer`), and only there do these count. As
        // mpv has them, one 1080p frame took 15 ms on a Mac and 24 on its slow cores, out of the 42 it is up for; this way, 5.
        // At that window's size the picture looks the same.
        for (name, value) in [("sws-allow-zimg", "no"), ("sws-scaler", "fast-bilinear"), ("sws-fast", "yes")] {
            mpv_set_option_string(handle.mpv, name, value)
        }
        for (name, value) in Self.soundAhead + Self.filters(phone: UIDevice.current.userInterfaceIdiom == .phone) {
            mpv_set_option_string(handle.mpv, name, value)
        }
        // Try GPU interop first, then VideoToolbox with copy-back, then mpv’s software fallback.
        let hwdec = mpv_set_option_string(handle.mpv, "hwdec", "videotoolbox,videotoolbox-copy")
        let fallback = mpv_set_option_string(handle.mpv, "hwdec-software-fallback", "yes")
        if hwdec < 0 || fallback < 0 {
            let codes = "hwdec: \(hwdec), fallback: \(fallback)"
            decoderLog.error("Decoder option rejected (\(codes, privacy: .public))")
        }
        #endif
        if let ahead = media.loadsAhead { mpv_set_option_string(handle.mpv, "demuxer-max-bytes", "\(ahead)") }
        if media.opensSilently { mpv_set_option_string(handle.mpv, "ao", "null") }
        if video {
            var wid = Int64(Int(bitPattern: Unmanaged.passUnretained(layer).toOpaque()))
            mpv_set_option(handle.mpv, "wid", MPV_FORMAT_INT64, &wid)
        }
        // Until the track is known: a line the app draws mustn't show in mpv's look first (`updateSubtitles`).
        mpv_set_option_string(handle.mpv, "sub-visibility", "no")
        mpv_initialize(handle.mpv)
        for (name, format) in [
            ("time-pos", MPV_FORMAT_DOUBLE), ("duration", MPV_FORMAT_DOUBLE), ("demuxer-cache-time", MPV_FORMAT_DOUBLE),
            ("pause", MPV_FORMAT_FLAG), ("paused-for-cache", MPV_FORMAT_FLAG), ("seeking", MPV_FORMAT_FLAG),
            ("eof-reached", MPV_FORMAT_FLAG), ("cache-speed", MPV_FORMAT_INT64),
            ("current-tracks/sub/codec", MPV_FORMAT_STRING), ("sub-text/ass", MPV_FORMAT_STRING),
            ("osd-dimensions/aspect", MPV_FORMAT_DOUBLE), ("video-dec-params/aspect", MPV_FORMAT_DOUBLE),
        ] {
            mpv_observe_property(handle.mpv, 0, name, format)
        }
        // The file's tracks are known, its decoder and output not yet made: mpv waits here for drain's answer.
        mpv_hook_add(handle.mpv, 0, "on_preloaded", 0)
        handle.engine = self
        layer.onResize = { [weak self] in MainActor.assumeIsolated { self?.resized() } }
        mpv_set_wakeup_callback(handle.mpv, wakeup, Unmanaged.passUnretained(handle).toOpaque())
    }

    public func start(at seconds: Double) { load(media.url, at: seconds) }

    public func replace(with url: URL, at seconds: Double, while wanted: @escaping @MainActor () -> Bool = { true }) {
        (media.url, media.onKeyframe) = (url, false)
        observedBitrate = nil
        load(url, at: seconds)
    }

    private func load(_ url: URL, at seconds: Double) {
        // Until the new file lands. The old one's clock passed for a landing: no spinner showed, and Control Center's
        // clock ran on over a still picture.
        currentTime = nil
        early = nil
        soundLasts = nil
        // From the beginning none, not 0: told a place mpv jumps there once the file is open, reading an MKV's index at its
        // end and the beginning a second time. On a line of 60 ms the picture took 1.2 s that way, 0.5 this way.
        set("start", seconds > 0 ? "\(seconds)" : "none")
        // Only for the opening: `seek` always asks for the very frame.
        set("hr-seek", media.onKeyframe ? "no" : "default")
        wanted = media.onKeyframe ? seconds : nil
        set("pause", "yes")
        // Sidecars load with the file, on mpv's thread and before it lands; sub-add would need the file loaded
        // first and would fetch on the caller's thread. Set as a node list, so no comma in a URL splits it.
        setList("sub-files", media.sidecars.keys.sorted().compactMap { media.sidecars[$0].map(Self.name) })
        let streamed = !url.isFileURL, converted = url.pathExtension.lowercased() == "m3u8"
        #if os(iOS)
        let mp4Buffer = "32MiB"
        #else
        let mp4Buffer = "64MiB"
        #endif
        // Asked for each opening: a Mac may have changed networks since the last.
        let held = held
        if media.loadsAhead == nil { set("demuxer-max-bytes", held.cache) }
        if pictureShown { set("demuxer-hysteresis-bytes", held.rest) }
        // To a place up to this much further on, mpv reads its way through the file; beyond it, it asks the server
        // anew. An MP4 needs the room, as its sound can lie far from its picture: with 30 s between them, 2 MiB made 97
        // requests in five seconds and stood still, 32 MiB made one. Any other file only waits for it: at 8 Mbit/s a
        // 22 MB MKV opened after 22 s, with 2 MiB after 0.4, and a jump 25 MB on took 28 s, with 2 MiB 1.4.
        // ponytail: fixed sizes, size by bitrate if memory matters.
        set("stream-buffer-size", !streamed || converted ? "128KiB" : media.isMP4 ? mp4Buffer : "2MiB")
        // A phone changes networks mid-film, and a Mac's drops. A dropped connection redials from where it stopped, for
        // up to ten minutes (a channel's for a second), instead of ending the file early; a conversion's segment that
        // never answers is given up on after 20 s and asked for again, not waited on forever. Written on every load: one
        // file's values never carry.
        // Not reconnect_on_network_error or reconnect_on_http_error: FFmpeg applies those to the first connection
        // too, so a server that could not be reached, or failed its certificate check, was retried in silence
        // for 17 minutes behind a spinner. A drop mid-file redials without them (http.c's read loop, n9.1).
        let patience = media.isLive ? 1 : 600
        // What a film reads before it plays (its beginning, its index, the place) comes in pieces of 64 KB, which one
        // connection carries. Asked for without an end, each took a new one, and that three trips to the server: an MKV
        // went on from its middle 0.8 s later at 200 ms. One that needs only its beginning waits a trip longer now.
        let pieces = media.isLive || converted ? "" : ",initial_request_size=65536"
        let redials = "reconnect=1,reconnect_streamed=1,reconnect_delay_max=\(patience)"
        set("stream-lavf-o", streamed ? redials + pieces : "")
        set("network-timeout", streamed && converted ? "20" : "60")
        // http_multiple asks for a segment while the one before it is still coming. FFmpeg did so by itself until mpv 0.42
        // took over opening the list; without it 40 s of a stream from 150 ms away took 25 s to fetch, with it 19.
        set("demuxer-lavf-o", streamed && converted
            ? "reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,http_multiple=1" : "")
        let segments = converted && streamed ? media.segments : nil
        if let segments {
            // A folder for each opening: one called off may still be writing.
            try? FileManager.default.removeItem(at: handle.folder)
            let folder = handle.folder.appending(path: UUID().uuidString)
            handle.segments.withLock { $0 = { await segments(url, seconds, folder) } }
        }
        handsSegments = segments != nil
        command("loadfile", segments == nil ? Self.name(url) : "kinofin://main.m3u8", "replace")
    }

    /// What the link carries, bits/s: the fastest the cache was seen to fill for this stream. Once the cache is full it
    /// fills only as fast as playback empties it, and at zero it isn't filling at all; neither is the link's pace.
    /// `afresh`: playback has waited for the cache since, and the link may have got slower; the first fill from then on
    /// starts over.
    nonisolated static func fastest(_ seen: Int?, bytesPerSecond: Int64, afresh: Bool = false) -> Int? {
        let now = bytesPerSecond > 0 ? Int(bytesPerSecond) * 8 : nil
        return [afresh && now != nil ? nil : seen, now].compactMap(\.self).max()
    }

    public func play() {
        if media.loadsAhead != nil {
            media.loadsAhead = nil
            set("demuxer-max-bytes", held.cache)
        }
        if media.opensSilently {
            media.opensSilently = false
            // mpv's own choice again: it opens there and then, and says so (`audioReconfigured`).
            set("ao", drawsVideo ? "" : "null,")
        }
        set("pause", "no")
    }
    public func pause() { set("pause", "yes") }
    public func seek(to seconds: Double) {
        jump(to: seconds, "exact")
        wanted = nil
    }

    public func seek(near seconds: Double) {
        jump(to: seconds, "keyframes")
        wanted = seconds
    }

    private func jump(to seconds: Double, _ how: String) {
        // The first two thousandths of a second are only what mpv opens the film with (`StreamList.placed`).
        let seconds = handsSegments ? max(seconds, 0.003) : seconds
        sought = true
        soundLasts = nil
        #if os(iOS)
        if !closed { pictureInPicture?.synchronize(time: seconds, duration: duration, rate: 0, discontinuity: true) }
        #endif
        early = command("seek", "\(seconds)", "absolute+\(how)") < 0 ? seconds : nil
    }

    public func selectInPlace(audio: Int?, subtitle: Int?, streams: [MediaStream], changed: Set<StreamKind>) async -> Bool {
        let tracks = tracks
        var selectedAudio = true, selectedSubtitle = true
        // What a new address for the same film opens with (`replace`).
        if changed.contains(.audio) { media.picked?.audio = audio }
        if changed.contains(.subtitle) { media.picked?.subtitle = subtitle }
        if changed.contains(.audio) {
            soundLasts = nil
            if let audio {
                selectedAudio = MPVTrack.audioID(for: audio, streams: streams, in: tracks)
                    .map { set("aid", String($0)) } ?? false
            } else {
                set("aid", "auto")
            }
        }
        if changed.contains(.subtitle) {
            let id = subtitle.flatMap { MPVTrack.subtitleID(for: $0, streams: streams, sidecars: media.sidecars, in: tracks) }
            set("sub-visibility", "no")
            picks += 1
            let pick = picks
            if id != nil, !hasHanFont, HanFont.helps(PlayerPolicy.track(subtitle, type: .subtitle, in: streams)),
                let folder = await HanFont.folder(in: caches)
            {
                // Another track was picked while the letters were made.
                guard pick == picks, !closed else { return selectedAudio }
                hasHanFont = true
                set("sub-fonts-dir", folder.path)
                // Read as a track opens, and mpv may have this one open already.
                set("sid", "no")
            }
            set("sid", id.map(String.init) ?? "no")
            updateSubtitles()
            selectedSubtitle = subtitle == nil || id != nil
        }
        return selectedAudio && selectedSubtitle
    }

    private var tracks: [MPVTrack] {
        let json = property("track-list").map { Data($0.utf8) } ?? Data()
        return (try? JSONDecoder().decode([MPVTrack].self, from: json)) ?? []
    }

    /// Another track inside the file makes mpv drop its cache and read again from before the picture: seconds of frozen
    /// frame on a server stream. A file of its own doesn't (owner, 2026-12-17: "switching subtitles freezes the frame").
    public func addSubtitle(_ index: Int, from url: URL) async -> Bool {
        guard !closed else { return false }
        if MPVTrack.id(for: index, type: "sub", sidecars: [index: url], in: tracks) != nil {
            media.sidecars[index] = url
            return true
        }
        return await withCheckedContinuation { waiter in
            if adding[index] != nil {
                adding[index]?.waiters.append(waiter)
                return
            }
            // The server sends nothing until it has extracted the track, minutes for a large file (as `pgsSubtitles`).
            // The stream already open keeps the timeout it was opened with.
            set("network-timeout", "300")
            // "auto": added, not shown. By the time it is here another track may have been picked.
            let reply = Self.subtitleReply + UInt64(index)
            guard withArgv(["sub-add", Self.name(url), "auto"], { mpv_command_async(handle.mpv, reply, &$0) }) >= 0 else {
                waiter.resume(returning: false)
                return
            }
            adding[index] = (url, [waiter])
        }
    }

    private func subtitleAdded(_ index: Int, loaded: Bool) {
        guard let added = adding.removeValue(forKey: index) else { return }
        if loaded { media.sidecars[index] = added.url }
        for waiter in added.waiters { waiter.resume(returning: loaded) }
    }

    private var fitting: Task<Void, Never>?
    /// Once for all that a turn or a drag changes in a moment.
    private func resized() {
        guard fitting == nil else { return }
        fitting = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            self?.fitting = nil
            self?.fitPicture()
        }
    }

    /// The next restart is mpv drawing the picture it is paused on again: no jump, unless a seek was asked for too.
    private var redrawing = false
    private var sought = false

    /// mpv asks its layer for the size only when the picture's shape changes (MPVKit's Vulkan context tells it of no
    /// resize), so after a turn of the phone, or in a window made larger, it drew on at the size from before. The same
    /// shape a ten-millionth wider is a change to mpv and nothing to see. It holds for this file only, and not past a
    /// change in the file itself (`changed`).
    func fitPicture() {
        (layer as? MPVLayer)?.takeSize()
        let size = (layer as? MPVLayer)?.drawableSize ?? .zero
        var pixel = 0.0
        // Not at the end, which mpv would tell of again, nor with the picture dropped: it comes back at this size.
        guard !closed, landed, pictureShown, property("eof-reached") != "yes",
            property("osd-dimensions/w") != "\(Int(size.width))" || property("osd-dimensions/h") != "\(Int(size.height))",
            mpv_get_property(handle.mpv, "video-out-params/par", MPV_FORMAT_DOUBLE, &pixel) >= 0,
            let width = property("video-out-params/w").flatMap(Double.init),
            let height = property("video-out-params/h").flatMap(Double.init)
        else { return }
        // Paused, mpv seeks to where it is for a frame to draw.
        redrawing = property("pause") == "yes"
        set("file-local-options/video-aspect-override", "\(Float(pixel * width / height).nextUp)")
    }

    private var fills = false

    /// The lines mpv draws keep their size and stay whole: left alone, they grow with the picture and are cropped with it.
    public func setFills(_ fills: Bool) {
        self.fills = fills
        set("panscan", fills ? "1.0" : "0.0")
        set("sub-ass-force-margins", fills ? "yes" : "no")
        set("stretch-image-subs-to-screen", fills ? "yes" : "no")
        updateSubtitles()
        updateFilter()
    }

    private var filter = "bilinear"
    private func updateFilter() {
        #if os(iOS)
        let screen = (layer as? MPVLayer)?.drawableSize ?? .zero
        let wanted = Self.enlarging(videoSize, to: screen, scale: layer.contentsScale, fills: fills)
        guard wanted != filter, UIDevice.current.userInterfaceIdiom == .phone else { return }
        filter = wanted
        set("scale", wanted)
        #endif
    }

    /// Picture in Picture shows mpv's frames and nothing of the app's.
    var inPictureInPicture = false { didSet { updateSubtitles() } }
    private var drawsSubtitles = false

    /// Who draws the track showing, and at what scale.
    private func updateSubtitles() {
        let codec = property("current-tracks/sub/codec")
        drawsSubtitles = SubtitleDrawing.mpvDraws(codec: codec, pictureInPicture: inPictureInPicture)
        let screen = property("osd-dimensions/aspect").flatMap(Double.init) ?? 0
        let film = videoSize.height > 0 ? videoSize.width / videoSize.height : 0
        set("sub-scale", "\(SubtitleDrawing.mpvScale(codec: codec, fills: fills, screen: screen, film: film))")
        set("sub-visibility", drawsSubtitles ? "yes" : "no")
        updateCues()
    }

    /// Read after a change here as well as on mpv's word: paused, it can miss telling of one.
    private func updateCues() {
        let lines = drawsSubtitles ? [] : SubtitleCue.lines(ass: property("sub-text/ass") ?? "")
        if shown.cues != lines { shown.cues = lines }
    }

    private var pictureShown = true
    private var decodesAhead = false {
        didSet { if decodesAhead != oldValue { set("ad-queue-max-samples", decodesAhead ? "100000000" : "4800") } }
    }
    /// The picture came back, and the sound was decoded up to here: it plays on, and mpv doesn't stop for its cache.
    private var soundLasts: Double? {
        didSet { if soundLasts != oldValue { set("cache-pause", soundLasts == nil ? "yes" : "no") } }
    }

    /// Up to where the sound has left mpv's buffer for its decoder. mpv forgets it as the picture comes back, until the
    /// decoder asks for more: until then `soundLasts` has it.
    var soundDecoded: Double? {
        let json = property("demuxer-cache-state").map { Data($0.utf8) } ?? Data()
        let state = try? JSONSerialization.jsonObject(with: json) as? [String: Any]
        let kinds = state?["ts-per-stream"] as? [[String: Any]]
        return kinds?.first { $0["type"] as? String == "audio" }?["reader-pts"] as? Double
    }

    /// The sound on, the picture off. Notification Center pulled all the way down backgrounds the app on iOS 27
    /// (Apple's forums, thread 845964), and iOS refuses GPU work from the background: mpv drawing into its Metal layer
    /// there stalls or ends the title, where Apple's player plays on with its picture let go (owner, 2026-12-19:
    /// playback goes on, as with Apple's player). Dropping the video track takes its decoder and the output with it,
    /// so nothing is decoded or drawn; the sound, seeking and Now Playing go on. "auto" brings the track back, with
    /// mpv's refresh seek at the current position: Kinofin never picks a video track by hand, so no id is kept, and a
    /// file loaded in between keeps the dropped state until the return. A file with no sound keeps its picture: with
    /// no track left mpv is at its end at once, and the title would be marked watched and closed. Before a file
    /// is open its sound isn't known, so the hook in `drain` looks again once it is, before anything is drawn.
    public func setPictureShown(_ shown: Bool) {
        guard pictureShown != shown, shown || !hasNoSound else { return }
        pictureShown = shown
        // The buffer is held by size, and the sound alone doesn't fill it: with the phone locked, mpv loaded the film as
        // fast as the line could, up to half an hour of it ahead, and threw the pictures away. Without them it is held by
        // time, mpv's own thousand hours otherwise: three minutes, filled up again once one is left, so the radio rests.
        set("cache-secs", shown ? "3600000" : "180")
        set("demuxer-hysteresis-secs", shown ? "0" : "60")
        // Under this many bytes mpv never rests, whatever the time says, and three minutes of sound are 14 MB.
        set("demuxer-hysteresis-bytes", shown ? held.rest : "0")
        // For the picture mpv throws away all it has loaded and reads the film again from before its place. Sound and picture
        // stood still for it: 2 s with a server 60 ms away, 5 on a line not quite twice as fast as the film. What was decoded
        // ahead stays: it plays on, and the picture joins it.
        let decoded = shown && !media.isLive ? soundDecoded ?? 0 : 0
        soundLasts = decoded - (currentTime ?? decoded) > Double(rate) ? decoded : nil
        decodesAhead = false
        set("vid", shown ? "auto" : "no")
        // A stream that can't be sought, a channel's, has its picture back only once all it had loaded has played and
        // the next whole one comes.
        guard landed, !closed, property("vid") != "no" else { return }
        send(.picture(false))
        mpv_observe_property(handle.mpv, Self.frame, "video-frame-info/interlaced", MPV_FORMAT_FLAG)
    }

    /// "aid" reads "auto" until the file has landed, when its tracks may already be listed.
    private var hasNoSound: Bool {
        let tracks = tracks
        return property("aid") == "no" || !tracks.isEmpty && !tracks.contains { $0.type == "audio" }
    }

    public func setDelays(audio: Double, subtitle: Double) {
        set("audio-delay", "\(audio)")
        set("sub-delay", "\(subtitle)")
        updateCues()
    }

    /// 0.05 is Bottom, where the app's own lines sit: mpv's are where the file puts them, and move up from there.
    public func setSubtitlePosition(_ fractionFromBottom: Double) {
        set("sub-pos", "\(100 - max(fractionFromBottom - 0.05, 0) * 100)")
    }

    public func setSubtitleStyle(_ style: SubtitleStyle) {
        for (name, value) in MPVOptions.subtitles(style) { set(name, value) }
    }

    /// The compression a Dolby Digital (Plus) mix carries. MPVKit's FFmpeg is built without dynaudnorm, loudnorm or
    /// acompressor, so other codecs have nothing to use. mpv restarts the audio decoder when this changes, so it is
    /// heard at once.
    public func setReduceLoudSounds(_ on: Bool) {
        let ahead = max(soundLasts ?? 0, soundDecoded ?? 0) - (currentTime ?? .infinity)
        set("ad-lavc-ac3drc", on ? "1" : "0")
        // What was decoded ahead for the picture's return went with the decoder.
        if ahead > 1, let time = currentTime { seek(to: time) }
    }

    private var nightAudio: Bool?

    public func setNightAudio(_ on: Bool) {
        guard nightAudio != on else { return }
        nightAudio = on
        set("audio-channels", on ? "stereo" : "auto-safe")
        // The pinned FFmpeg lacks general-purpose dynamics filters. Use the Dolby mix's compression.
        setReduceLoudSounds(on)
    }

    public func setVolumeBoost(_ boost: VolumeBoost) {
        volumePercent = Float(boost.rawValue)
        set("volume-max", "\(boost.rawValue)")
        updateVolume()
    }

    public func close() {
        guard !closed else { return }
        closed = true
        onEvent = nil
        for index in adding.keys { subtitleAdded(index, loaded: false) }
        #if os(iOS)
        pictureInPicture?.detach(restoreInline: false)
        #endif
        handle.destroy()
    }

    public func closeAndWait() async {
        close()
        // Ending mpv can wait on a network read: a second at most, or the next stream would be held up by this one.
        let deadline = ContinuousClock.now + .seconds(1)
        while !handle.gone, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
    }

    /// An engine let go without close(): the wakeup callback must be cleared while the handle is still alive, or a
    /// wakeup racing the handle's deinit would keep a freed handle.
    deinit { handle.destroy() }

    // MARK: Events

    fileprivate func drain() {
        while !closed, let event = mpv_wait_event(handle.mpv, 0)?.pointee, event.event_id != MPV_EVENT_NONE {
            switch event.event_id {
            case MPV_EVENT_START_FILE:
                (landed, sentTime, redrawing, sought, failure) = (false, nil, false, false, nil)
                #if os(iOS)
                loggedDecoder = nil
                pictureInPicture?.fileStarted()
                #endif
            case MPV_EVENT_HOOK:
                // Dropped before the file was open, and the file has no sound: see setPictureShown.
                if !pictureShown, hasNoSound { setPictureShown(true) }
                let hook = event.data.assumingMemoryBound(to: mpv_event_hook.self).pointee.id
                guard let picked = media.picked else {
                    mpv_hook_continue(handle.mpv, hook)
                    break
                }
                Task {
                    _ = await selectInPlace(
                        audio: picked.audio, subtitle: picked.subtitle, streams: picked.streams,
                        changed: [.audio, .subtitle])
                    if !closed { mpv_hook_continue(handle.mpv, hook) }
                }
            case MPV_EVENT_VIDEO_RECONFIG:
                // Nothing to tell while the picture is dropped: the film keeps its shape.
                if let size = mpvVideoSize(handle.mpv) { shown.videoSize = size }
                updateSubtitles()
                updateFilter()
                #if os(iOS)
                if landed { logDecoder() }
                pictureInPicture?.reconfigured(landed: false)
                // A title opened in the background landed with no frame to ready Picture in Picture with, and its
                // picture coming back sends no restart.
                if landed, pictureShown { pictureInPicture?.preview() }
                #endif
            case MPV_EVENT_COMMAND_REPLY where event.reply_userdata >= Self.subtitleReply:
                subtitleAdded(Int(event.reply_userdata - Self.subtitleReply), loaded: event.error >= 0)
            #if os(iOS)
            case MPV_EVENT_AUDIO_RECONFIG:
                if property("current-ao") == "audiounit" { send(.audioReconfigured) }
            case MPV_EVENT_SET_PROPERTY_REPLY, MPV_EVENT_COMMAND_REPLY: pictureInPicture?.event(event)
            #endif
            case MPV_EVENT_PLAYBACK_RESTART:
                if let place = early, property("seekable") != "no" {
                    seek(to: place)
                    break
                }
                let time = property("time-pos").flatMap(Double.init)
                // x264 and x265 set a keyframe at least every 250 frames, 10.4 s at 24 a second. In a file with far fewer,
                // or whose list of them is wrong, the place counts after all.
                if let wanted, let time, !(wanted - 12...wanted + 0.5).contains(time) {
                    seek(to: wanted)
                    break
                }
                wanted = nil
                #if os(iOS)
                logDecoder()
                #endif
                // Read now: the time-pos change may come after the restart.
                if let time { currentTime = time }
                #if os(iOS)
                pictureInPicture?.reconfigured(landed: true)
                updatePictureInPictureClock(discontinuity: true)
                pictureInPicture?.preview()
                #endif
                // Cleared first: who hears of a landing may seek at once (`catchUp`), and that one's end is told too.
                let tells = sought || !redrawing
                (redrawing, sought) = (false, false)
                if tells { send(landed ? .jumped : .landed) }
                if !landed {
                    (landed, landedAt) = (true, .now)
                    // The layer may have changed while the file loaded.
                    resized()
                }
            case MPV_EVENT_END_FILE:
                let end = event.data.assumingMemoryBound(to: mpv_event_end_file.self).pointee
                if end.reason == MPV_END_FILE_REASON_ERROR, handsSegments, !landed {
                    // The app couldn't get them. What is wrong is what mpv finds when it asks the server itself.
                    handsSegments = false
                    command("loadfile", Self.name(media.url), "replace")
                } else if end.reason == MPV_END_FILE_REASON_ERROR {
                    failure = "mpv \(end.error), \(String(cString: mpv_error_string(end.error)))"
                    // As AVPlayer does: with no file, mpv went on saying that it plays.
                    pause()
                    send(.failed)
                }
            case MPV_EVENT_PROPERTY_CHANGE:
                changed(event.data.assumingMemoryBound(to: mpv_event_property.self).pointee)
            default: break
            }
        }
    }

    #if os(iOS)
    private func logDecoder() {
        guard let codec = property("video-codec"), let hwdec = property("hwdec-current") else { return }
        let decoder = hwdec == "no" ? "software" : hwdec
        guard loggedDecoder != decoder else { return }
        loggedDecoder = decoder
        let configured = property("options/hwdec") ?? "unknown"
        decoderLog.notice("Item \(self.media.itemID ?? "unknown", privacy: .public): \(codec, privacy: .public) via \(decoder, privacy: .public) (hwdec: \(configured, privacy: .public))")
    }
    #endif

    private func changed(_ property: mpv_event_property) {
        let value = property.data  // nil while the property is unavailable
        func flag() -> Bool { value?.load(as: Int32.self) == 1 }
        func double() -> Double? { value?.load(as: Double.self) }
        switch String(cString: property.name) {
        case "time-pos":
            currentTime = double()
            // Not for a channel, nor with less than mpv waits for once it has run out (`cache-pause-wait`): it would have to
            // fill both.
            decodesAhead = !pictureShown && !media.isLive && buffered - (currentTime ?? buffered) > 5
            if let decoded = soundLasts, let time = currentTime, decoded - time < Double(rate) {
                // That sound is over in a second. With the film loaded again all is as ever. With nothing loaded mpv must
                // stop: only its stop says that the film waits for a line that is gone, and it is made as the sound runs
                // out or never.
                let loaded = (self.property("demuxer-cache-time").flatMap(Double.init) ?? 0) - time
                if loaded < Double(rate) || loaded > 5 { soundLasts = nil }
            }
            // time-pos changes with every frame; ten a second is what the model's periodic work expects.
            if landed, let time = currentTime, abs(time - (sentTime ?? -1)) >= 0.1 {
                sentTime = time
                send(.time(time, duration: duration, buffered: buffered))
            }
        case "duration": duration = double()
        case "demuxer-cache-time": buffered = double() ?? 0
        case "pause":
            paused = flag()
            if !paused { redrawing = false }
        case "paused-for-cache":
            waiting = flag()
            if waiting { afresh = true }
        case "seeking": seeking = flag()
        case "eof-reached": if flag() { send(.ended) } else { resized() }
        case "cache-speed":
            let speed = value?.load(as: Int64.self) ?? 0
            // What the app hands it to open the film isn't the link's doing, and mpv's figure is the mean of two seconds.
            if !handsSegments || landed && landedAt.duration(to: .now) > .seconds(3) {
                observedBitrate = Self.fastest(observedBitrate, bytesPerSecond: speed, afresh: afresh)
                if speed > 0 { afresh = false }
            }
            if speed > 0, waiting || seeking { send(.loading) }
        case "current-tracks/sub/codec", "osd-dimensions/aspect":
            updateSubtitles()
            updateFilter()
        case "video-dec-params/aspect": set("file-local-options/video-aspect-override", "no")
        case "sub-text/ass": updateCues()
        case "video-frame-info/interlaced" where value != nil:
            // Up. mpv looks this up again with every frame.
            mpv_unobserve_property(handle.mpv, Self.frame)
            send(.picture(true))
        default: break
        }
        #if os(iOS)
        if !closed { updatePictureInPictureClock() }
        #endif
        let now: EngineState = paused ? .paused : waiting || seeking ? .waiting(nil) : .playing
        if now != state {
            state = now
            send(.state(now))
        }
    }

    private func send(_ event: EngineEvent) {
        guard !closed else { return }
        onEvent?(event)
    }

    // MARK: Calls into mpv; none after close, when the handle is gone

    @discardableResult private func set(_ name: String, _ value: String) -> Bool {
        guard !closed else { return false }
        return mpv_set_property_string(handle.mpv, name, value) >= 0
    }

    private func setList(_ name: String, _ values: [String]) {
        guard !closed else { return }
        let strings = values.map { strdup($0) }
        defer { for string in strings { free(string) } }
        var nodes = strings.map { string in
            var node = mpv_node()
            node.format = MPV_FORMAT_STRING
            node.u.string = string
            return node
        }
        nodes.withUnsafeMutableBufferPointer { buffer in
            var list = mpv_node_list(num: Int32(buffer.count), values: buffer.baseAddress, keys: nil)
            withUnsafeMutablePointer(to: &list) { list in
                var node = mpv_node()
                node.format = MPV_FORMAT_NODE_ARRAY
                node.u.list = list
                mpv_set_property(handle.mpv, name, MPV_FORMAT_NODE, &node)
            }
        }
    }

    @discardableResult func command(_ args: String...) -> Int32 {
        guard !closed else { return MPV_ERROR_UNINITIALIZED.rawValue }
        return withArgv(args) { mpv_command(handle.mpv, &$0) }
    }

    /// A property as mpv prints it; nil after close or while it's unavailable.
    func property(_ name: String) -> String? {
        closed ? nil : mpvString(handle.mpv, name)
    }

    private static func name(_ url: URL) -> String { url.isFileURL ? url.path : url.absoluteString }
}

#if os(iOS)
extension MPVEngine: SampleBufferPlaybackEngine {
    public func preparePictureInPicture(layer: AVSampleBufferDisplayLayer, readiness: @escaping @MainActor (SampleBufferReadiness) -> Void) {
        guard !closed, drawsVideo else { readiness(.unavailable); return }
        if pictureInPicture == nil {
            pictureInPicture = MPVPictureInPicture(mpv: handle.mpv) { [weak self] in
                Task { @MainActor in
                    guard let self, !self.closed else { return }
                    self.pictureInPicture?.fail("Could not render a software video frame")
                }
            }
            handle.pictureRenderer = pictureInPicture?.renderer
        }
        guard let pictureInPicture else { readiness(.unavailable); return }
        pictureInPicture.attach(layer, readiness: readiness)
        updatePictureInPictureClock()
        if landed {
            pictureInPicture.reconfigured(landed: true)
            pictureInPicture.preview()
        }
    }

    public func setPictureInPictureActive(_ active: Bool) {
        // Picture in Picture that starts after the background dropped the picture needs frames to show.
        if active { setPictureShown(true) }
        inPictureInPicture = active
        if !closed { pictureInPicture?.setActive(active) }
    }

    public func detachPictureInPicture() {
        if !closed { pictureInPicture?.detach() }
    }

    private func updatePictureInPictureClock(discontinuity: Bool = false) {
        pictureInPicture?.synchronize(time: currentTime, duration: duration,
            rate: paused || waiting || seeking ? 0 : Double(rate), discontinuity: discontinuity)
    }
}
#endif

/// Called on mpv's threads, where no client API call is allowed: it only hops to main. A file-level function, so
/// it carries no main-actor check (a closure written in the engine's init would trap on mpv's thread).
private func wakeup(_ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    let handle = Unmanaged<Handle>.fromOpaque(context).takeUnretainedValue()
    DispatchQueue.main.async { MainActor.assumeIsolated { handle.engine?.drain() } }
}

/// `args` as the nil-terminated argv mpv_command and mpv_command_async take; the C strings live until `body` returns.
func withArgv(_ args: [String], _ body: (inout [UnsafePointer<CChar>?]) -> Int32) -> Int32 {
    let strings = args.map { strdup($0) }
    defer { for string in strings { free(string) } }
    var pointers = strings.map { UnsafePointer($0) } + [nil]
    return body(&pointers)
}

/// A property as mpv prints it; nil while it's unavailable. The caller checks the handle is still open.
func mpvString(_ mpv: OpaquePointer, _ name: String) -> String? {
    guard let value = mpv_get_property_string(mpv, name) else { return nil }
    defer { mpv_free(value) }
    return String(cString: value)
}

/// The picture's own size as it is shown, its rotation counted in; nil while there is none.
func mpvVideoSize(_ mpv: OpaquePointer) -> CGSize? {
    guard let width = mpvString(mpv, "dwidth").flatMap(Double.init),
        let height = mpvString(mpv, "dheight").flatMap(Double.init)
    else { return nil }
    let turned = mpvString(mpv, "video-out-params/rotate").flatMap(Int.init).map { $0 % 180 != 0 } ?? false
    return turned ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
}

@MainActor @Observable private final class Shown {
    var cues: [SubtitleCue] = []
    var videoSize = CGSize.zero
}

/// Owns the mpv_handle. Unchecked Sendable: client.h documents the API as thread-safe.
final class Handle: @unchecked Sendable {
    let mpv: OpaquePointer
    /// mpv draws into it by address (`wid`) and holds no reference, so it lives as long as mpv does.
    let layer: CALayer
    /// Read on the main thread only.
    weak var engine: MPVEngine?
    /// Of the converted stream opening, for `openSegments`.
    let segments = Mutex((@Sendable () async -> Data?)?.none)
    /// Those mpv has opened, kept until it has ended: it can call one off just after it closed it, from another thread.
    /// Let go of as it closed, the reader was gone by then now and then, and the app crashed (2026-12-27).
    let readers = Mutex([SegmentReader]())
    /// What it opens the film with, for as long as it plays.
    let folder = folders.appending(path: UUID().uuidString)
    private static let folders = {
        let folder = URL.temporaryDirectory.appending(path: "Segments")
        sweep(folder)
        return folder
    }()

    /// What an app that was killed has left there: nothing else deletes it. Not what another is playing from.
    static func sweep(_ folder: URL) {
        let files = FileManager.default
        for name in (try? files.contentsOfDirectory(atPath: folder.path)) ?? [] {
            let path = folder.appending(path: name).path
            guard let last = try? files.attributesOfItem(atPath: path)[.modificationDate] as? Date,
                last < .now - 86_400
            else { continue }
            try? files.removeItem(atPath: path)
        }
    }

    private var destroyed = false
    /// mpv has ended, its sound with it. Main thread only.
    private(set) var gone = false
    #if os(iOS)
    var pictureRenderer: MPVSampleBufferRenderer?
    #endif

    init(layer: CALayer) {
        guard let mpv = mpv_create() else { fatalError("mpv_create failed: out of memory") }
        (self.mpv, self.layer) = (mpv, layer)
    }

    /// Once the wakeup callback is cleared, mpv never calls it again (it runs under the lock that clearing takes).
    func destroy() {
        guard !destroyed else { return }
        destroyed = true
        mpv_set_wakeup_callback(mpv, nil, nil)
        // Terminating waits for mpv's threads, a network read included, so it never runs on main. The handle, and
        // with it the layer, is let go on main once mpv is gone.
        DispatchQueue.global(qos: .utility).async {
            #if os(iOS)
            self.pictureRenderer?.close()
            #endif
            mpv_terminate_destroy(self.mpv)
            try? FileManager.default.removeItem(at: self.folder)
            DispatchQueue.main.async { self.gone = true }
        }
    }
}
