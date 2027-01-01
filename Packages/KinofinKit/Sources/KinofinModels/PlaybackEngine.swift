import Foundation
import KinofinKit
import QuartzCore
#if os(iOS)
import AVFoundation

public enum SampleBufferReadiness {
    case preparing, ready, unavailable
}

@MainActor public protocol SampleBufferPlaybackEngine: PlaybackEngine {
    func preparePictureInPicture(layer: AVSampleBufferDisplayLayer, readiness: @escaping @MainActor (SampleBufferReadiness) -> Void)
    func setPictureInPictureActive(_ active: Bool)
    func detachPictureInPicture()
    /// `false`: the sound plays on without a picture, for the background, where iOS refuses the drawing.
    func setPictureShown(_ shown: Bool)
}
#endif

/// What plays a title: AVPlayer, or mpv from KinofinMPV. Public because KinofinMPV conforms from another target.
@MainActor public protocol PlaybackEngine: AnyObject {
    /// The picture. PlayerLayerHost sizes it inside its clip layer for zoom.
    var layer: CALayer { get }
    /// Seconds; nil until the engine knows (until it has landed).
    var currentTime: Double? { get }
    /// What the link was seen to carry, bits/s; nil when unknown. What a lighter stream is offered
    /// from, and what the server is remembered to stream at.
    var observedBitrate: Int? { get }
    /// Bytes moved on this stream so far, and the seconds spent moving them, where the engine counts them (AVPlayer):
    /// what a stretch of steady playback alone carried. nil where it doesn't.
    var transferred: (bytes: Int64, seconds: Double)? { get }
    var rate: Float { get set }
    var volume: Float { get set }  // 0...1
    var muted: Bool { get set }
    var onEvent: (@MainActor (EngineEvent) -> Void)? { get set }
    /// The text subtitles due now, for the app to draw: the same views draw both players' lines, so they look the same.
    /// Empty while the player draws them itself (`SubtitleDrawing`).
    var cues: [SubtitleCue] { get }
    /// The picture's own size, for where the lines go; zero until it is known.
    var videoSize: CGSize { get }
    /// Why the stream failed, for the diagnostics: domains and numbers, never words that can quote an address. nil when
    /// nothing failed, or the engine doesn't say.
    var failure: String? { get }
    /// Opens what the engine was made with at `seconds`, paused; `.landed` follows once it's there.
    func start(at seconds: Double)
    /// A new stream for the same title (track change, recovery, a lower limit) at `seconds`, paused (the phone's
    /// AVPlayer goes on as it was). Returns once it has taken over: landed already when `currentTime` says where it is,
    /// else `.landed` follows. `wanted` turns false when it isn't to: the stream playing then stays.
    func replace(with url: URL, at seconds: Double, while wanted: @escaping @MainActor () -> Bool) async
    func play()
    func pause()
    func seek(to seconds: Double)
    /// A jump that needn't end at the very frame (`PlaybackClock.landsNear`): it goes to the keyframe before it.
    func seek(near seconds: Double)
    /// Changes the tracks without a new stream; false means the server must be asked again.
    func selectInPlace(audio: Int?, subtitle: Int?, streams: [MediaStream], changed: Set<StreamKind>) async -> Bool
    /// Loads a text subtitle as its own file while the picture plays on, without showing it: `selectInPlace` then finds
    /// it under Jellyfin's `index`. Once per file; true when it is there. mpv only.
    func addSubtitle(_ index: Int, from url: URL) async -> Bool
    /// After landing on a server stream: shows a subtitle of its playlist once `ready` says true, the one it was asked for
    /// with or the one `named`, or none. The next call or stream takes its place.
    func showServedSubtitle(_ shown: Bool, named name: String?, once ready: @escaping @MainActor () async -> Bool)
    /// The subtitles the stream's playlist names, known once one or none of them was shown.
    var servedSubtitles: Set<String> { get }
    func setFills(_ fills: Bool)
    func setDelays(audio: Double, subtitle: Double)
    /// The look and the place of the lines the player draws itself.
    func setSubtitleStyle(_ style: SubtitleStyle)
    func setSubtitlePosition(_ fractionFromBottom: Double)
    /// Evens out quiet dialogue and loud scenes; mpv only, on Dolby Digital (Plus) audio.
    func setReduceLoudSounds(_ on: Bool)
    /// Settings' Night Audio and Volume Boost; mpv only. Night Audio sets Reduce Loud Sounds with it.
    func setNightAudio(_ on: Bool)
    func setVolumeBoost(_ boost: VolumeBoost)
    /// Stops for good; no event after this.
    func close()
    /// `close()`, returning once it has let go of the sound: on iOS mpv turns the app's audio session off as it ends, a
    /// moment after `close()`, which would stop a stream that had already taken over.
    func closeAndWait() async
}

package enum WarmUp { case ready, loading, failed }

extension PlaybackEngine {
    public func closeAndWait() async { close() }
    public func seek(near seconds: Double) { seek(to: seconds) }

    /// Opens the stream paused and out of sight while another engine plays on, then catches up with it (owner,
    /// 2026-12-19: picking a quality "shouldn't immediately cut streaming"). `here` is where the one playing is;
    /// `wanted` turns false when a later pick replaces this one. One not ready within `stallLimit` is `.loading`: it
    /// takes over as it is, opens like a first stream and then catches up (`catchUp`). The caller sets `onEvent` again when
    /// it takes over.
    package func warmUp(
        at here: @MainActor () -> Double, while wanted: @MainActor () -> Bool,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async -> WarmUp {
        // mpv lands once it has drawn a frame, and a layer with no size yet gives it nothing to draw into. The screen
        // sizes it when it's shown.
        if layer.bounds.isEmpty { layer.bounds = CGRect(x: 0, y: 0, width: 1280, height: 720) }
        var landed = false, failed = false, late = false
        onEvent = {
            switch $0 {
            case .landed, .jumped: landed = true
            case .failed: failed = true
            default: break
            }
        }
        let limit = Task {
            do { try await sleep(KeepUpOffer.stallLimit) } catch { return }
            late = true
        }
        defer { limit.cancel() }
        // ponytail: polled, not observed; 50 ms is under a frame's notice next to the server's start.
        func settle() async {
            while !landed, !failed, wanted(), !late { try? await Task.sleep(for: .milliseconds(50)) }
        }
        let start = here()
        self.start(at: start)
        await settle()
        guard landed, !failed else { return failed ? .failed : .loading }
        // The other one played on, or was sought: a short seek inside what just loaded. From where this one landed, which
        // is on the keyframe before the place in mpv (`MPVMedia.onKeyframe`): beside a film that stands still too.
        if wanted(), abs(here() - (currentTime ?? start)) > 0.2 {
            landed = false
            seek(to: here())
            await settle()
        }
        return failed ? .failed : landed ? .ready : .loading
    }

    /// Whether one that is `.ready` stands where the film is by now, but for the second or two it has played on since. If
    /// not, somebody has jumped meanwhile, by five seconds at least, and it takes over `.loading`.
    package func isNear(_ place: Double) -> Bool { abs((currentTime ?? place) - place) < 3 }

    /// For a stream that takes over `.loading`. It opens where the switch was asked for, and the film played on since: it
    /// lands `here` instead, and tells nothing of the place it opened at.
    package func catchUp(to here: @escaping @MainActor () -> Double) {
        let heard = onEvent
        onEvent = { [weak self] event in
            switch event {
            case .time: break
            case .landed: self?.seek(to: here())
            case .jumped:
                self?.onEvent = heard
                heard?(.landed)
                // A seek made while it loaded has ended too.
                heard?(.jumped)
            default: heard?(event)
            }
        }
        // It may have opened since `warmUp` gave up on it. Until it has, mpv refuses a seek.
        seek(to: here())
    }
}

extension PlaybackEngine {
    /// A picked text subtitle as its own file from the server: another track inside the stream stops the picture in mpv.
    /// False for a picture track, or when the file can't be had. The first time, the server reads the whole title to take
    /// the track out, minutes for a large one: the player doesn't say so (owner, 2026-12-23). mpv asks once, which a
    /// proxy may end while the server reads on. In a `converted` stream, with no track of its own to fall back on, the
    /// lines are waited for then, as AVPlayer's are.
    package func addServedSubtitle(
        _ index: Int?, in streams: [MediaStream], of copy: PlayableCopy, from client: JellyfinClient,
        for session: PlaybackSession, converted: Bool
    ) async -> Bool {
        guard let index, let stream = PlayerPolicy.track(index, type: .subtitle, in: streams),
            let url = PlaybackDecision.servedSubtitle(stream, itemID: copy.itemID, sourceID: PlayerPolicy.sourceID(copy),
                baseURL: await session.route(to: client), token: client.token)
        else { return false }
        if await addSubtitle(index, from: url) { return true }
        guard converted, !Task.isCancelled,
            await client.hasSubtitle(itemID: copy.itemID, sourceID: PlayerPolicy.sourceID(copy), index: index),
            !Task.isCancelled
        else { return false }
        return await addSubtitle(index, from: url)
    }

    /// The picked text track inside a server's stream, or none, for AVPlayer: it holds the picture until the lines of a
    /// track it was told to show are there, and the server reads the whole film to take them out. With lines 45 s late
    /// nothing played for 45 s, and with lines the server couldn't make the film never did (Mac, an HDR film with
    /// built-in subtitles, 2026-12-24). So it is told once the server has them, and the player doesn't say so, as above;
    /// `missing`: the server hasn't got them.
    /// `asked`: the one the stream was asked for with.
    package func showServedSubtitle(
        _ index: Int?, asked: Int?, in streams: [MediaStream], of copy: PlayableCopy, from client: JellyfinClient,
        missing: @escaping @MainActor () -> Void
    ) {
        showServedSubtitle(index != nil, named: index == asked ? nil : PlayerPolicy.servedName(index, in: streams)) {
            guard let index else { return true }
            let has = await client.hasSubtitle(itemID: copy.itemID, sourceID: PlayerPolicy.sourceID(copy), index: index)
            if !has, !Task.isCancelled { missing() }
            return has
        }
    }

    public var transferred: (bytes: Int64, seconds: Double)? { nil }
    public var failure: String? { nil }

    /// Nothing at all has come of this stream, and its server answers: it is slow to begin, as one converting a film from
    /// disks that were asleep. Asked for again the server begins again too, and on one that needed 20 s a film never
    /// played. AVPlayer ends such a stream by itself, after 68 s when measured. mpv doesn't count what comes in.
    package func waitsToBegin(on client: JellyfinClient) async -> Bool {
        guard transferred?.bytes == 0 else { return false }
        return (try? await client.publicInfo()) != nil
    }
    public func addSubtitle(_ index: Int, from url: URL) async -> Bool { false }
    public func showServedSubtitle(
        _ shown: Bool, named name: String?, once ready: @escaping @MainActor () async -> Bool
    ) {}
    public var servedSubtitles: Set<String> { [] }
    public func setSubtitleStyle(_ style: SubtitleStyle) {}
    public func setSubtitlePosition(_ fractionFromBottom: Double) {}
    public func setDelays(audio: Double, subtitle: Double) {}
    public func setReduceLoudSounds(_ on: Bool) {}
    public func setNightAudio(_ on: Bool) {}
    public func setVolumeBoost(_ boost: VolumeBoost) {}
}

public enum EngineState: Equatable, Sendable {
    case playing
    case paused
    case waiting(String?)

    package var waits: Bool {
        if case .waiting = self { true } else { false }
    }
}

public enum EngineEvent: Equatable, Sendable {
    case time(Double, duration: Double?, buffered: Double)
    case state(EngineState)
    case landed, jumped, ended, failed
    #if os(iOS)
    case audioReconfigured
    #endif
    /// Bytes are still arriving during a wait: the link is slow, not gone.
    case loading
    /// AVPlayer, until a new stream first plays: how fast it comes in, bits per second (`OpeningPace`).
    case arriving(Int)
    /// mpv, back from the background: whether the picture dropped there is up again. The sound plays on without it.
    case picture(Bool)
}

/// What mpv is made with.
public struct MPVMedia: Sendable {
    public var url: URL
    /// Jellyfin index → URL of an external subtitle, loaded with each file.
    public var sidecars: [Int: URL] = [:]
    public var itemID: String?
    /// Whether the title's file is an MP4 (`MediaSource.isMP4`), which mpv reads with more room. The address doesn't
    /// say.
    public var isMP4: Bool
    /// Opened ahead of its time: the most it loads before it is told to play, in bytes. nil: all it has room for.
    public var loadsAhead: Int?
    /// Nobody hears it yet: its sound opens with `play()`. mpv takes the app's sound for itself with it, and turns it off as
    /// it ends, under a film that is still playing (`closeAndWait`).
    public var opensSilently = false
    /// The tracks to open with, by Jellyfin's index, for a file played as it is. mpv would open with others, and one
    /// changed once the film has landed makes it throw away all it has loaded and read it again: from a server 60 ms
    /// away, a film with a subtitle inside took 5.4 s to start instead of 1.3.
    public var picked: (audio: Int?, subtitle: Int?, streams: [MediaStream])?
    /// The segments of a stream the server converts, out of the app's memory: they are there sooner than mpv has fetched
    /// their list. What it opens to start at `seconds` is in `folder`. nil from it, and mpv asks the server.
    public var segments: (@Sendable (_ stream: URL, _ seconds: Double, _ folder: URL) async -> Data?)?
    /// Opens on the keyframe before its place, not at the very frame (`PlaybackClock.opensOnKeyframe`).
    public var onKeyframe = false
    /// A TV channel. A dropped line is given up on soon, and the model asks for the channel again: what mpv would redial
    /// is a stream the server has ended.
    public var isLive = false

    public init(url: URL, sidecars: [Int: URL] = [:], itemID: String? = nil, isMP4: Bool = false) {
        (self.url, self.sidecars, self.itemID, self.isMP4) = (url, sidecars, itemID, isMP4)
    }

    /// For a title nobody has asked for yet. Six seconds of film: enough to play on from, and little to have fetched for
    /// somebody who stops at the credits. Closed again beside the film that plays, it would take that one's sound along.
    package mutating func opensAhead(of source: MediaSource) {
        loadsAhead = min(max((source.bitrate ?? 0) / 8 * 6, 4 << 20), 32 << 20)
        opensSilently = true
    }

    /// `segments` for `source`'s streams, unless it has no end. `refused`: the server says that it can't make them. mpv
    /// then asks by itself, but wouldn't say why they don't come, and Jellyfin 12.4 gives a second question no answer.
    package mutating func takeSegments(
        from client: JellyfinClient, of source: MediaSource, refused: @escaping @MainActor (URL) -> Void
    ) {
        guard let ticks = source.runTimeTicks else { return }
        segments = { stream, seconds, folder in
            do {
                return try await client.segments(of: stream, lasting: ticks, from: seconds, in: folder)
            } catch {
                // Given up on, its conversion may have been ended: no word that the server can't.
                if case JellyfinError.server(status: 500) = error, !Task.isCancelled { await refused(stream) }
                return nil
            }
        }
    }
}

@MainActor public enum Engines {
    /// Registered by the app at launch; nil (tests, builds without KinofinMPV) means mpv isn't available.
    public static var mpv: (@MainActor (MPVMedia) -> any PlaybackEngine)?
}
