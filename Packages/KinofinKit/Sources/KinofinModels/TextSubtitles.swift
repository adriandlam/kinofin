import AVFoundation
import KinofinKit
import Observation

/// Text subtitles over AVPlayer. It hands each line over ahead of its time and the app draws it when it is due, on the
/// Mac as on the phone (`SubtitleDrawing`). AVPlayer's own drawing can't be late or early, keeps a chosen style only
/// where System Settings › Captions lets video override it (its default doesn't, for the box; macOS 26, 2026-12-05) and
/// reads out the codes Jellyfin 10.11 leaves in the words, so it draws only where the app can't.
///
/// Lines are asked for a minute ahead (the delay's limit) from the start, and only who draws ever changes while a
/// title plays: changing that and how far ahead in the same breath made AVPlayer hand over nothing more (macOS 26.0,
/// 2026-12-02). A stream hands over every line it has loaded; a file played as it is, about a second's worth, so an
/// earlier delay than that shows its lines as early as they are known.
@MainActor @Observable package final class TextSubtitles: NSObject, AVPlayerItemLegibleOutputPushDelegate {
    /// What is on screen now; empty while AVPlayer draws.
    package private(set) var cues: [SubtitleCue] = []
    /// The picture's size as it is shown, for where the lines go; zero until the item knows it.
    package private(set) var videoSize: CGSize = .zero
    @ObservationIgnored private var sizeWatch: NSKeyValueObservation?
    /// Seconds late; early when negative.
    package var offset: Double = 0 {
        didSet { if offset != oldValue { refresh() } }
    }
    /// Seconds the server's own stamps are off by, moved back on top of `offset` (`SubtitleSync.servedShift`): never
    /// the person's delay, which is remembered for the show.
    package var serverShift: Double = 0 {
        didSet { if serverShift != oldValue { drawingChanged() } }
    }
    private var moved: Double { offset + serverShift }
    @ObservationIgnored private var shiftLoad: Task<Void, Never>?
    /// Settings' style; nil follows the system's.
    package var style: SubtitleStyle? {
        didSet {
            guard style != oldValue else { return }
            item?.textStyleRules = rules
            // The lines already handed over, up to a minute of them, wear the style that was chosen.
            guard style == nil else { return }
            timeline.restyle { $0.inSystemStyle() }
            refresh()
        }
    }
    /// Only AVPlayer draws in the Picture in Picture window, so there it draws the style from its rules. A TV over
    /// AirPlay counts as one.
    package var pictureInPicture = false {
        didSet { if pictureInPicture != oldValue { drawingChanged() } }
    }
    /// The lines of a downloaded title's own subtitle file, drawn in place of the stream's; nil draws the stream's.
    package var file: [OfflineSubtitle]? {
        didSet {
            timeline.flush()
            refresh()
        }
    }
    @ObservationIgnored private let scale: Double
    @ObservationIgnored private var timeline = CueTimeline<SubtitleCue>()
    @ObservationIgnored private var output: AVPlayerItemLegibleOutput?
    @ObservationIgnored private weak var item: AVPlayerItem?
    @ObservationIgnored private weak var player: AVPlayer?
    @ObservationIgnored private var boundary: Any?

    /// `scale`: how much larger than the Mac's the lines are (`SubtitleStyle.touchScale`).
    package init(scale: Double = 1) {
        self.scale = scale
        super.init()
    }

    /// How late the server stamps the stream's subtitles, from its master playlist (asking again starts nothing on the
    /// server). Until it is read, the last stream's holds: the same server stamps the same. A file played as it is has
    /// no such stamps.
    package func readServerShift(of decision: PlaybackDecision, from client: JellyfinClient) {
        shiftLoad?.cancel()
        guard decision.method != .directPlay else {
            serverShift = 0
            return
        }
        shiftLoad = Task { [weak self] in
            guard let playlist = try? await client.playlist(at: decision.url), !Task.isCancelled else { return }
            self?.serverShift = SubtitleSync.servedShift(masterPlaylist: playlist)
        }
    }

    /// The title closed: nothing more is asked of the server.
    package func stop() { shiftLoad?.cancel() }

    /// Listens to `item`'s subtitles as `player` plays it; the last item's are let go. A player with no item yet still
    /// gives the clock a file's own lines are drawn by.
    package func attach(to item: AVPlayerItem?, of player: AVPlayer) {
        detach()
        self.player = player
        // A file's own lines show from here, as they did when the phone's model drew them: not at the clock's next tick.
        defer { clockMoved() }
        guard let item else { return }
        let output = AVPlayerItemLegibleOutput()
        output.advanceIntervalForDelegateInvocation = SubtitleSync.limit + 0.25
        output.suppressesPlayerRendering = !playerDraws
        output.setDelegate(self, queue: .main)
        item.add(output)
        item.textStyleRules = rules
        (self.output, self.item) = (output, item)
        // @Sendable: key-value changes can arrive off the main thread.
        sizeWatch = item.observe(\.presentationSize, options: [.initial, .new]) { @Sendable [weak self] item, change in
            guard let size = change.newValue, size.width > 0 else { return }
            Task { @MainActor [weak item] in
                if let self, let item, self.item === item { self.videoSize = size }
            }
        }
    }

    package func detach() {
        if let boundary { player?.removeTimeObserver(boundary) }
        if let output { item?.remove(output) }
        (boundary, output, item, player, sizeWatch) = (nil, nil, nil, nil, nil)
        videoSize = .zero
        timeline.flush()
        cues = []
    }

    /// Never by the server's own stamps: a line ten seconds late is worse than none.
    // ponytail: none there on a server without jellyfin#17299; a relay on the device could correct the stamps instead.
    private var playerDraws: Bool { pictureInPicture && serverShift == 0 }

    private func drawingChanged() {
        output?.suppressesPlayerRendering = !playerDraws
        refresh()
    }

    private var rules: [AVTextStyleRule]? {
        style.flatMap { AVTextStyleRule(textMarkupAttributes: $0.textMarkupAttributes(scale: scale)) }.map { [$0] }
    }

    /// A seek: nothing from before it shows after it. AVPlayer hands over what is on screen where it lands; a file's
    /// own lines come back with the clock.
    package func flush() {
        timeline.flush()
        forgetBoundary()
        if !cues.isEmpty { cues = [] }
    }

    /// The clock's tick. AVPlayer says nothing about a file's own lines, so they are looked up. Nor does it call at a
    /// moment that passes while the main thread is busy: a line picked while it was spoken, or one right after another,
    /// stayed away until the next (measured 2026-12-25: 40 ms ahead and 30 ms of work, missed 14 times in 24).
    package func clockMoved() { if file != nil || isBehind { refresh() } }

    private var isBehind: Bool {
        guard !pictureInPicture, let player else { return false }
        return timeline.shown(at: Self.now(player), offset: moved) != cues
    }

    package nonisolated func legibleOutput(
        _ output: AVPlayerItemLegibleOutput, didOutputAttributedStrings strings: [NSAttributedString],
        nativeSampleBuffers: [Any], forItemTime itemTime: CMTime
    ) {
        let cues = strings.map(SubtitleCue.init)
        let time = itemTime.seconds
        // The delegate's queue is the main one.
        MainActor.assumeIsolated {
            guard output === self.output, time.isFinite else { return }
            timeline.add(at: time, cues)
            refresh()
        }
    }

    /// A hair on: the observer fires at its time, and the clock read then can be a frame short of it.
    private static func now(_ player: AVPlayer) -> Double { player.currentTime().seconds + 0.01 }

    /// Shows what is due now, and asks to be told at the next moment that changes.
    private func refresh() {
        forgetBoundary()
        guard !pictureInPicture, let player else {
            if !cues.isEmpty { cues = [] }
            return
        }
        let now = Self.now(player)
        if let file {
            // By the person's delay alone: the server never stamped these.
            let at = now - offset
            let due = file.filter { $0.start <= at && at < $0.end }.map(\.cue)
            if due != cues { cues = due }
            return
        }
        let due = timeline.shown(at: now, offset: moved)
        if due != cues { cues = due }
        let next = timeline.changes(after: now, offset: moved).map { NSValue(time: CMTime(seconds: $0, preferredTimescale: 600)) }
        guard !next.isEmpty else { return }
        boundary = player.addBoundaryTimeObserver(forTimes: next, queue: .main) { [weak self] in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    private func forgetBoundary() {
        if let boundary { player?.removeTimeObserver(boundary) }
        boundary = nil
    }
}
