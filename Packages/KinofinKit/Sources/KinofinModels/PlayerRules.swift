import Foundation
import KinofinKit

/// When a player's controls leave: after `idle` without a touch or a pointer move; `glance` after something only
/// showed them for a moment (a key, a skip, playback pausing). Paused is not pinned: a paused frame can be seen whole.
public enum PlayerControlsTiming {
    public static let idle: Duration = .seconds(3)
    public static let glance: Duration = .seconds(1.5)
}

public enum PlaybackStart: Equatable, Sendable {
    case exact(Int64)
    case resume(Int64?)
}

/// Where playback starts, seeks and reports: the rules both players keep.
public enum PlaybackClock {
    /// Ticks in a second, as Jellyfin counts them.
    public static let tick: Int64 = 10_000_000

    public static func ticks(_ seconds: Double) -> Int64 {
        Int64(exactly: (seconds * Double(tick)).rounded(.towardZero)) ?? 0
    }

    /// Resume picks up a few seconds back (5 by default), so the scene is found again; near the start,
    /// from the start.
    public static func startTicks(_ start: PlaybackStart, rewind: Int = Preferences.Default.resumeRewind) -> Int64 {
        switch start {
        case .exact(let ticks): max(ticks, 0)
        case .resume(let ticks): max((ticks ?? 0) - Int64(rewind) * tick, 0)
        }
    }

    /// Whether a title may open on the keyframe before its place: resuming goes some seconds back as it is. For the
    /// very frame the player first loads and decodes all since that keyframe, up to ten seconds of film: in mpv one in
    /// 4K at 21 Mbit/s took 0.6 to 2.9 s at home and 2.0 to 7.4 at 60 ms and 40 Mbit/s, from the keyframe 0.4 and 1.4.
    /// Not with Rewind on Resume off, nor at a place that was picked since.
    public static func opensOnKeyframe(_ start: PlaybackStart, at ticks: Int64, rewind: Int) -> Bool {
        guard case .resume = start else { return false }
        return rewind > 0 && ticks > 0 && ticks == startTicks(start, rewind: rewind)
    }

    /// Whether a place picked on the timeline may be up to ten seconds off (`PlaybackEngine.seek(near:)`). A point of it is
    /// 20 s of a two-hour film on a phone, so nobody sees them, and the very frame made a 4K MKV stand still for 0.4 to
    /// 2.6 s at home and 1.3 to 6.5 at 60 ms and 40 Mbit/s, instead of 0.14 and 0.6. A chapter, which the finger holds on
    /// to, and the end stay exact, and so does what is close by: forward could lead back.
    public static func landsNear(_ place: Double, from time: Double, duration: Double, chapters: [Double]) -> Bool {
        abs(place - time) > 30 && place < duration && !chapters.contains(place)
    }

    /// Where playback is, for the server: until the opening seek lands the player still says 0, and reporting that
    /// would wipe the resume point.
    public static func reportTicks(current: Int64, start: Int64, seekLanded: Bool, seekingTo: Double? = nil) -> Int64 {
        if let seekingTo { return ticks(seekingTo) }
        return seekLanded ? current : start
    }

    /// A seek never runs before the start or into the last second, where the end would fire.
    public static func seekTarget(_ seconds: Double, duration: Double) -> Double {
        let start = max(seconds, 0)
        return duration > 1 ? min(start, duration - 1) : start
    }

    /// When a title is over, played from `start` at `speed`. nil with no length known (live TV), and past the end.
    public static func end(runtime: Int64?, from start: Int64?, speed: Double = 1, now: Date) -> Date? {
        guard let runtime, speed > 0, runtime > max(start ?? 0, 0) else { return nil }
        return now.addingTimeInterval(Double(runtime - max(start ?? 0, 0)) / Double(tick) / speed)
    }

    /// "Ends at 9:42 PM", or "Ends at 21:42" where the clock is set so.
    public static func endsAt(_ end: Date) -> String {
        String(localized: "Ends at \(end.formatted(date: .omitted, time: .shortened))")
    }

    /// Previous Chapter within this long of a chapter's start goes to the one before.
    public static let chapterGrace: Double = 3

    /// The next chapter's start, or this chapter's start, or the one before it within `chapterGrace` of that start;
    /// the title's own start counts.
    public static func chapterTarget(from time: Double, chapters: [Double], direction: Int) -> Double? {
        guard !chapters.isEmpty else { return nil }
        if direction > 0 { return chapters.first { $0 > time + 0.5 } }
        return ([0] + chapters).last { $0 < time - chapterGrace } ?? 0
    }

    /// "1×", "1.25×".
    public static func speedLabel(_ speed: Float) -> String {
        "\(Double(speed).formatted(.number.precision(.fractionLength(0...2))))×"
    }

    /// "1:23:45", "4:05": a timeline's times.
    public static func text(_ seconds: Double) -> String {
        let total = Int(max(seconds, 0).rounded(.down))
        let (h, m, s) = (total / 3600, total / 60 % 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

/// A run of quick skips one way, shown beside the picture: "15s" after three of 5 on the Mac, "30 seconds" after
/// three double taps on the phone. A skip the other way, or `window` without one, starts a new run.
public struct SeekRun: Equatable, Sendable {
    public var seconds: Double
    public var presses: Int

    public init(seconds: Double, presses: Int) {
        self.seconds = seconds
        self.presses = presses
    }

    public static let window: Duration = .seconds(0.9)

    public static func adding(_ seconds: Double, to run: SeekRun?) -> SeekRun {
        let same = run.flatMap { ($0.seconds < 0) == (seconds < 0) ? $0 : nil }
        return SeekRun(seconds: (same?.seconds ?? 0) + seconds, presses: (same?.presses ?? 0) + 1)
    }

    /// The phone's quiet hint under a double tap.
    public var phrase: String {
        let whole = Int(abs(seconds).rounded())
        return whole == 1 ? "1 second" : "\(whole) seconds"
    }
}

/// What each tap on the phone's picture does. On a side it may be the first of a double tap, which only skips, so it waits
/// for a second one before it shows or hides the controls: acting at once, a double tap flashed them up, and a slow one left
/// them there (owner, 2026-12-23). In the middle nothing skips, and a tap acts at once.
package struct PictureTaps {
    package enum Act: Equatable { case controls, wait, skip(Int) }

    // ponytail: stands in for the system's double-tap interval, which SwiftUI doesn't expose.
    package static let wait: Duration = .seconds(0.3)

    private var last: (side: Int?, at: ContinuousClock.Instant, skipped: Bool)?

    package init() {}

    /// nil: nothing. While a skip's seconds stand on screen, one more tap on that side adds to them.
    package mutating func tap(x: Double, width: Double, at now: ContinuousClock.Instant = .now) -> Act? {
        let side = PlayerGestures.doubleTapDirection(x: x, width: width)
        let again = last.map { $0.side == side && now - $0.at < ($0.skipped ? SeekRun.window : Self.wait) } ?? false
        last = (side, now, again && side != nil)
        guard let side else { return again ? nil : .controls }
        return again ? .skip(side) : .wait
    }
}

/// The phone's touches on the picture.
public enum PlayerGestures {
    public static func sidePadding(leading: CGFloat, trailing: CGFloat) -> CGFloat {
        max(0, 16 - min(leading, trailing))
    }

    /// The phone's controls over the picture's foot.
    public static let controlsClearance: CGFloat = 80

    /// How far lines at the picture's bottom go up to clear `clearing` of the screen's foot, with `spaceBelow` under the
    /// picture already.
    public static func subtitleLift(spaceBelow: CGFloat, clearing: CGFloat = controlsClearance) -> CGFloat {
        max(0, clearing - spaceBelow)
    }

    /// The same lift as mpv takes it, a share of the picture's height from its bottom: the 5% the app's own lines sit
    /// above the edge, plus `subtitleLift`. A quarter before the picture's height is known, which is what it comes to
    /// on a phone in landscape.
    public static func subtitleLiftShare(pictureHeight: CGFloat, spaceBelow: CGFloat, clearing: CGFloat = controlsClearance) -> Double {
        pictureHeight > 0 ? 0.05 + subtitleLift(spaceBelow: spaceBelow, clearing: clearing) / pictureHeight : 0.25
    }

    /// A double tap in the left or right part of the picture skips back or on; the middle is left alone, so a tap there
    /// only shows the controls.
    public static func doubleTapDirection(x: Double, width: Double) -> Int? {
        guard width > 0 else { return nil }
        let at = x / width
        return at < 0.4 ? -1 : at > 0.6 ? 1 : nil
    }

    /// Touch and hold plays at this speed until the finger lifts; the speed before it comes back.
    public static let holdRate: Float = 2
    /// How long a touch rests before it counts as a hold.
    public static let holdDelay: Double = 0.4

    public enum DragTarget: Equatable, Sendable { case brightness, volume, close }

    /// A vertical drag on the left sets the brightness; on the right, the volume. Down the middle, the player follows
    /// the finger and leaves past `closeDistance`.
    public static func dragTarget(x: Double, width: Double) -> DragTarget {
        guard width > 0 else { return .close }
        let at = x / width
        return at < 0.4 ? .brightness : at > 0.6 ? .volume : .close
    }

    public static let closeDistance: Double = 120

    /// A drag down the middle that went far enough, or was let go moving fast, closes the player.
    public static func closes(dragged dy: Double, predicted: Double) -> Bool { dy > closeDistance || (dy > 40 && predicted > closeDistance * 2) }

    /// A drag the height of the picture moves the level its whole range; up is more.
    public static func level(from start: Double, dragged dy: Double, height: Double) -> Double {
        guard height > 0 else { return start }
        return min(max(start - dy / height, 0), 1)
    }

    /// A drag counts as one when it has gone this far, and mostly up or down: a sideways one is the person's own.
    public static func isVertical(dx: Double, dy: Double) -> Bool { abs(dy) >= 12 && abs(dy) > abs(dx) * 1.5 }

    public static func startsLevelDrag(dx: Double, dy: Double, holding: Bool) -> Bool {
        !holding && isVertical(dx: dx, dy: dy)
    }

    public static func zoomsToFill(magnification: CGFloat, fills: Bool) -> Bool {
        if magnification > 1.08 { return true }
        if magnification < 0.92 { return false }
        return fills
    }

    public static func zoomNotice(fills: Bool) -> String { fills ? "Fill Screen" : "Fit to Screen" }

    public static func adjustedVolume(_ level: Float, direction: Int) -> Float {
        min(max(level + Float(direction) / 16, 0), 1)
    }
}

public enum PlayerPictureGeometry {
    public static let thumbnailPreviewWidth: CGFloat = 192

    /// The scrub preview's x offset from the timeline's centre: over the finger, held inside the timeline's ends.
    public static func previewOffset(at x: CGFloat, timelineWidth: CGFloat, previewWidth: CGFloat) -> CGFloat {
        let edge = min(timelineWidth, previewWidth) / 2
        return min(max(x, edge), timelineWidth - edge) - timelineWidth / 2
    }
}

public enum PlayerWindowSelection {
    public static func preferredIndex(in windows: [(application: Bool, key: Bool, active: Bool)]) -> Int? {
        windows.firstIndex { $0.application && $0.key && $0.active }
            ?? windows.firstIndex { $0.application && $0.key }
            ?? windows.firstIndex { $0.application }
    }
}

/// Skip Intro, Skip Recap, "Intro skipped": the words on the player's pills.
public enum SkipLabels {
    public static func title(_ kind: MediaSegment.Kind) -> String {
        switch kind {
        case .intro: "Skip Intro"
        case .outro: "Skip Credits"
        case .recap: "Skip Recap"
        case .preview: "Skip Preview"
        case .commercial: "Skip Ad"
        default: "Skip"
        }
    }

    public static func skipped(_ kind: MediaSegment.Kind) -> String {
        switch kind {
        case .outro: "Credits skipped"
        case .recap: "Recap skipped"
        default: "Intro skipped"
        }
    }
    public static func watch(_ kind: MediaSegment.Kind) -> String { kind == .outro ? "Watch Credits" : "Watch Intro" }
    /// The Next button's name: a queue (Shuffle, a playlist) can hold a movie.
    public static func next(_ item: BaseItem) -> String { item.type == .episode ? "Next Episode" : "Play Next" }

    public static func countdownValue(_ seconds: Double?) -> String {
        guard let seconds else { return "" }
        return "skips in \(SeekRun(seconds: seconds.rounded(.up), presses: 1).phrase)"
    }
}

/// Which pill shows: the Skip button, Up Next and a panel come first, and the pill that shares the keep-up card's
/// corner; it waits under them.
public enum PlayerPills {
    public static func feedbackVisible(controlsShown: Bool, separateBars: Bool, accessibilityKeepsControls: Bool) -> Bool {
        !controlsShown || separateBars || accessibilityKeepsControls
    }

    public static func skipBottomPadding(controlsShown: Bool, separateBarHeight: CGFloat?, timesLine: CGFloat = 16) -> CGFloat {
        if let separateBarHeight { return separateBarHeight + 64 }
        return controlsShown ? 84 + timesLine : 13
    }

    /// The Up Next card's title: "8. Don’t Leave Me Hanging Here", or, in another season, "S2, E1 New Paint".
    public static func upNextTitle(_ next: BaseItem, after playing: BaseItem?) -> String {
        guard let number = next.indexNumber else { return next.name }
        if next.seriesID != nil, next.seriesID == playing?.seriesID, next.parentIndexNumber != playing?.parentIndexNumber {
            return "\(Spoilers.number(next)) \(next.name)"
        }
        return "\(number). \(next.name)"
    }

    /// The show's name on an Up Next card: only for an episode that isn't of the show playing, as a playlist may bring.
    public static func upNextShow(_ next: BaseItem, after item: BaseItem?) -> String? {
        next.type == .episode && next.seriesID != item?.seriesID ? next.seriesName : nil
    }

    public static func upNextAnnouncement(title: String, asksStillWatching: Bool, countdown: Int?) -> String {
        if asksStillWatching { return "Still watching?" }
        if let countdown { return "Up Next in \(countdown) seconds, \(title)" }
        return "Up Next, \(title)"
    }

    public static func showsKeepUp(skipOffered: Bool, upNext: Bool, panelOpen: Bool, pill: Bool) -> Bool {
        !skipOffered && !upNext && !panelOpen && !pill
    }

    /// How long "Intro skipped" stays up.
    public static let skippedPill: Duration = .seconds(5)
}

/// The Skip button's segment as it plays: intros and credits skip by themselves when their setting is on; recaps are
/// offered, and with Skip Recaps on they count down `countdown` seconds of play and then skip.
public struct SkipOffers: Sendable {
    public static let countdown: Double = 5

    public enum Step: Equatable, Sendable {
        /// Skipped without asking, from `from`: the player seeks (or rolls into Up Next) and shows the pill.
        case skipped(to: Double, kind: MediaSegment.Kind)
        /// The countdown ran out: the player takes the offer.
        case countdownEnded
        case none
    }

    public var plan: SegmentPlan?
    /// A segment playing now that only skips when asked: the Skip button.
    public private(set) var offer: SegmentAction?
    public var outroStart: Double? { pendingSegments == nil ? plan?.outroStart : nil }
    private var pendingSegments: [MediaSegment]?

    public mutating func use(_ segments: [MediaSegment], duration: Double, skipIntros: Bool, skipCredits: Bool) {
        plan = SegmentPlan(segments, duration: duration, skipIntros: skipIntros, skipCredits: skipCredits)
        pendingSegments = duration > 1 ? nil : segments
    }

    public mutating func updateDuration(_ duration: Double, skipIntros: Bool, skipCredits: Bool) {
        guard duration > 1, let pendingSegments else { return }
        use(pendingSegments, duration: duration, skipIntros: skipIntros, skipCredits: skipCredits)
    }

    /// Seconds of play until a recap skips itself; nil, it waits to be asked.
    public private(set) var left: Double?
    /// Where the clock was at the last check, to tell playing on from a jump.
    private var lastTick: Double?
    /// Recaps that have had their countdown: once each.
    private var counted: Set<Double> = []

    public init(plan: SegmentPlan? = nil) { self.plan = plan }

    /// The Skip button pressed, or the countdown ended: where to seek.
    public mutating func take() -> Double? {
        guard case .offer(let end, _) = offer else { return nil }
        (offer, left) = (nil, nil)
        return end
    }

    /// One clock tick at `time`. `active` false (asleep) checks nothing but the clock; `held` (a panel open, the timeline
    /// held) keeps the countdown where it is; `speed` turns the video's seconds into the watcher's.
    /// `followed`: as `SegmentPlan.action` takes it.
    public mutating func check(
        at time: Double, active: Bool = true, held: Bool, speed: Double, skipRecaps: Bool,
        followed: @autoclosure () -> Bool = true
    ) -> Step {
        // From 0 at first: a resume that lands in a recap is a jump into it.
        let step = time - (lastTick ?? 0)
        lastTick = time
        guard var plan, active else { return .none }
        let action = plan.action(at: time, followed: followed())
        self.plan = plan
        switch action {
        case .skip(let end, let kind):
            if offer != nil { offer = nil }
            return .skipped(to: end, kind: kind)
        case .offer(let end, let kind):
            // A jump (a seek, a key) is not playing on: landing in a recap, or moving inside one, means watching it.
            let played = (-0.5..<2).contains(step)
            if offer != action {
                offer = action
                // A recap that ends within the countdown just plays out: the ring would promise a skip it never makes.
                let counts = skipRecaps && kind == .recap && played
                    && end - time > Self.countdown * speed && counted.insert(end).inserted
                left = counts ? Self.countdown : nil
            } else if let left {
                // The seconds are the watcher's: at 2× the video's clock runs twice as fast as theirs.
                let rest = held ? left : left - max(step, 0) / speed
                // Within a hair of the end is the end: tenths of a second don't add up to 5 exactly.
                self.left = !played ? nil : rest < 0.001 ? 0 : rest
                if self.left == 0 { return .countdownEnded }
            }
        case nil:
            if offer != nil { offer = nil }
            if left != nil { left = nil }
        }
        return .none
    }
}

package struct QualityRow: Hashable {
    package let quality: Quality
    package let title: String

    package init(quality: Quality, title: String) {
        self.quality = quality
        self.title = title
    }

    /// The Playback menu's limits: a few of `LinkSpeed.steps`, from a good 1080p down to a phone's hotspot.
    private static let menuLimits = [40, 20, 12, 8, 4, 2].map { $0 * 1_000_000 }

    /// Original, and the limits under what the copy weighs: one at or over it sends the same stream as Original, so it
    /// isn't offered. Under an HDR copy a limit means the server converts, to SDR, and the row says so. A limit chosen
    /// elsewhere (Settings) keeps a row so it shows checked. `converts`: whether the server may
    /// (`MediaSource.supportsTranscoding`); one that may not has only the original.
    package static func rows(bitrate: Int?, hdr: Bool, converts: Bool = true, current: Quality) -> [Self] {
        func under(_ bits: Int) -> Bool { bitrate.map { bits < $0 } ?? true }
        var limits = converts ? menuLimits.filter(under) : []
        if case .limit(let bits) = current {
            // One fitted to the line can read the same as a step, as 8.005 and 8 do: one row, and that one is checked.
            limits.removeAll { KeepUpOffer.bitrateLabel($0) == KeepUpOffer.bitrateLabel(bits) }
            limits = (limits + [bits]).sorted(by: >)
        }
        return [Self(quality: .original, title: "Original")] + limits.map { bits in
            let title = KeepUpOffer.bitrateLabel(bits) + (hdr && under(bits) ? ", SDR" : "")
            return Self(quality: .limit(bits), title: title)
        }
    }
}

/// A lighter stream on offer, the most the link was seen to carry: when playback keeps stopping to load, or at the
/// start when the server is remembered to stream at less than the title weighs. Or the original back, when a lighter
/// one was picked and the link has room for it. Taking an offer is a manual choice in the Quality menu.
public struct KeepUpOffer: Equatable, Sendable {
    public enum Why: Equatable, Sendable { case stalls, start, roomy }

    /// nil offers the original.
    public let limit: Int?
    public let sdr: Bool
    public var why = Why.stalls

    public init(limit: Int?, sdr: Bool, why: Why = .stalls) {
        self.limit = limit
        self.sdr = sdr
        self.why = why
    }

    public var text: String {
        switch why {
        case .stalls: "Playback keeps stopping to load"
        // A guess: it goes by what the server is remembered to stream at, on any network, and nothing has measured this
        // one yet.
        case .start: String(localized: "Playback may stop to load")
        case .roomy: String(localized: "Your connection is fast enough now")
        }
    }
    /// Good news isn't a warning.
    public var symbol: String { why == .roomy ? "wifi" : "wifi.exclamationmark" }
    public var button: String { limit.map { "Play at \(Self.bitrateLabel($0))" + (sdr ? " in SDR" : "") } ?? "Play in Original" }

    /// "8 Mbps", "1.5 Mbps", "683 kbps".
    public static func bitrateLabel(_ bits: Int) -> String {
        if bits < 1_000_000 { return "\(bits / 1000) kbps" }
        return "\((Double(bits) / 1_000_000).formatted(.number.precision(.fractionLength(0...1)))) Mbps"
    }

    /// How long one wait goes on before a lighter stream is offered, and the time inside which a second wait does the
    /// same. A seek's own wait starts within `seekGrace` of it.
    public static let longStall: Duration = .seconds(5)
    public static let stallWindow: Duration = .seconds(120)
    public static let seekGrace: Duration = .seconds(2)
    /// How long playback may stall with nothing arriving before the player gives up.
    public static let stallLimit: Duration = .seconds(15)

    /// Starved waits inside `stallWindow`, `now`'s included when it ran out: two of them is falling behind.
    public static func starvedWaits(
        _ before: [ContinuousClock.Instant], now: ContinuousClock.Instant, starved: Bool
    ) -> [ContinuousClock.Instant] {
        before.filter { now - $0 < stallWindow } + (starved ? [now] : [])
    }
}

/// When a lighter stream has the original offered back: three samples of the link in a row with room for half as much
/// again as it needs, once a title. Never past `allowed`, Settings' limit: it may be there to save data.
package struct RoomyLink {
    private var inARow = 0
    private var offered = false

    package init() {}

    /// Another stream plays. With the last one's samples counted on, the original was offered back three seconds after
    /// a still lower quality had been picked.
    package mutating func begin() { inARow = 0 }

    package mutating func offer(seen: Int, original: Int?, lighter: Bool, allowed: Quality) -> KeepUpOffer? {
        let cap = if case .limit(let cap) = allowed { cap } else { Int.max }
        inARow = lighter && original.map { seen * 2 > $0 * 3 && $0 <= cap } == true ? inARow + 1 : 0
        guard inARow >= 3, !offered else { return nil }
        offered = true
        return KeepUpOffer(limit: nil, sdr: false, why: .roomy)
    }
}

public enum AutomaticKeepUp {
    /// What a wait says about the link. `start`: nothing, playback hadn't been going (the opening, a resume from pause,
    /// a new stream). `cautious`: it was playing and video is still loaded; only a long one counts. `starved`: it was
    /// playing and ran out.
    public enum Wait: Equatable { case start, cautious, starved }

    public static func wait(afterPlaying: Bool, ahead: Double) -> Wait {
        !afterPlaying ? .start : ahead < 2 ? .starved : .cautious
    }

    /// One seek-related wait is ignored and then the next wait can count.
    public static func record(
        _ wait: Wait, at now: ContinuousClock.Instant, afterSeek seekedAt: inout ContinuousClock.Instant?,
        stalls: inout [ContinuousClock.Instant]
    ) -> Bool {
        defer { seekedAt = nil }
        if let seekedAt, now - seekedAt < KeepUpOffer.seekGrace { return false }
        guard wait != .start else { return false }
        stalls = KeepUpOffer.starvedWaits(stalls, now: now, starved: wait == .starved)
        return true
    }

    public static func current(limit: Int?, quality: Quality, bitrate: Int?) -> Int {
        if let limit { return limit }
        if case .limit(let cap) = quality { return min(bitrate ?? cap, cap) }
        return bitrate ?? LinkSpeed.steps[0]
    }

    public static func rate(from: (bytes: Int64, seconds: Double)?, to: (bytes: Int64, seconds: Double)) -> Int? {
        guard let from, to.seconds > from.seconds, to.bytes >= from.bytes else { return nil }
        return Int(Double(to.bytes - from.bytes) * 8 / (to.seconds - from.seconds))
    }

    public static func stepDown(starvedWaits: Int, longWait: Bool, manual: Bool, downloaded: Bool, current: Int, observed: Int?) -> Int? {
        guard starvedWaits >= 2 || longWait, !manual, !downloaded else { return nil }
        // Under every step, the lowest at once: a step at a time was a wait and a reload each.
        return LinkSpeed.lower(than: current, observed: observed) ?? LinkSpeed.steps.last { $0 < current }
    }
}

/// Who draws text subtitles: the app, so a line looks the same at every quality and can move up over the phone's
/// controls. Its lines can't follow into Picture in Picture or onto a TV over AirPlay: there the player that has the
/// title draws them, on time.
public enum SubtitleDrawing {
    public static func showsOnDevice(externalVideo: Bool) -> Bool { !externalVideo }

    /// Tracks that are pictures, by mpv's names.
    private static let pictures: Set<String?> = ["hdmv_pgs_subtitle", "dvd_subtitle", "dvb_subtitle", "xsub"]

    /// The app draws mpv's text too, so a line looks the same at every quality. mpv draws what the app can't: pictures,
    /// ASS, which keeps the look its maker gave it, and everything in Picture in Picture. `codec` is the shown track's.
    public static func mpvDraws(codec: String?, pictureInPicture: Bool) -> Bool {
        pictureInPicture || codec == "ass" || pictures.contains(codec)
    }

    /// Fill Screen makes the picture larger, never its subtitles. mpv sizes a picture track by the screen's height
    /// there, and a film wider than the screen was shown lower than that. Both shapes are width over height.
    // ponytail: right for PGS, whose shape mpv keeps. A DVD's letters keep their height and are as wide as the screen
    // makes them, 22% wider on an iPhone; mpv has no option for those, so putting it right means drawing them here.
    public static func mpvScale(codec: String?, fills: Bool, screen: Double, film: Double) -> Double {
        fills && pictures.contains(codec) && screen > 0 && film > 0 ? min(1, screen / film) : 1
    }
}

/// When the phone's player shows its loading spinner. AVPlayer passes through "waiting" for a moment on every resume,
/// so a wait alone isn't loading: only the opening, a seek past what's loaded, or a wait that lasts is.
public enum PlayerSpinner {
    public static func showsPlayPause(inSeparateBar: Bool, loading: Bool) -> Bool { inSeparateBar || !loading }

    /// How long a wait goes unremarked before it reads as a stall.
    public static let delay: Duration = .milliseconds(500)
    /// How far past now the loaded video must reach for a wait to be AVPlayer's own pause for breath.
    public static let covered: Double = 1
    /// How long that pause may last. On a line slower than the stream AVPlayer stood for over a minute with a piece
    /// loaded, waiting for more: without a spinner the film looked frozen.
    public static let coveredDelay: Duration = .seconds(2)

    public enum Decision: Equatable, Sendable { case hidden, now, after(Duration) }

    /// `loadedThrough`: where the loaded stretch holding `at` ends, nil when `at` isn't loaded at all.
    public static func decide(waiting: Bool, opening: Bool, seeking: Bool, at: Double, loadedThrough: Double?) -> Decision {
        guard waiting else { return .hidden }
        if opening { return .now }
        let covers = loadedThrough.map { $0 - at >= covered } ?? false
        if seeking { return covers ? .hidden : .now }
        // A resume with the video ahead already loaded never spins; a real stall does, once it's lasted.
        return .after(covers ? coveredDelay : delay)
    }
}

/// What the phone says when a title stops for good: an outage reads as one, a server refusing the file says so, and a
/// second line carries the code, so a screenshot is enough to tell which.
public enum PlaybackFailure {
    /// `at`: where the stream was asked for. The headers or the certificate the person gave that server may have
    /// stopped working, which only they can put right: it says where, as Play does (`HomeModel.whyItCantPlay`).
    public static func opening(_ error: any Error, server: String, at url: URL? = nil) -> String {
        switch error {
        case is JellyfinError where url.map(ServerAccess.refusesHeaders) == true,
            JellyfinError.untrustedCertificate where url.flatMap(ServerAccess.trusted) != nil:
            String(localized: "Can’t reach \(server). See Settings › Servers.")
        case JellyfinError.unauthorized: "Sign in to \(server) again to play this."
        case JellyfinError.unreachable: "Can’t reach \(server)."
        default: "\(server) couldn’t start this title."
        }
    }

    /// A TV channel that won't open or stops for good, for any `JellyfinError.server` and when it took too long; other
    /// errors have `opening`'s words. The server doesn't say which of the two it is.
    /// `name`: the channel's, or nil on the Mac, whose card names it already.
    public static func channel(_ name: String?, server: String) -> String {
        name.map { String(localized: "\($0) has no signal, or \(server) has no free tuner.") }
            ?? String(localized: "No signal, or no free tuner on \(server).")
    }

    /// Another quality, track or player that the server didn't give: the stream plays on as it was.
    public static let change = "Couldn’t make that change. Try again."

    /// A finished download that neither player opens: its server has no part in it.
    package static let download = "Couldn’t play the downloaded file."

    public static func macStream(server: String, landed: Bool) -> String {
        landed ? message(server: server, landed: true, http: nil) : "\(server) couldn’t send this video."
    }

    /// The HTTP status behind AVPlayer's error: the error log's own status, or its comment ("HTTP 404: File Not Found").
    public static func httpStatus(logStatus: Int?, comment: String?) -> Int? {
        if let logStatus, (400..<600).contains(logStatus) { return logStatus }
        guard let comment, let range = comment.range(of: #"HTTP (\d{3})"#, options: .regularExpression) else { return nil }
        return Int(comment[range].dropFirst(5))
    }

    public static func message(server: String, landed: Bool, http: Int?) -> String {
        switch http {
        case 401, 403: "\(server) refused this title."
        case 404, 410: "\(server) couldn’t find this title’s file."
        case let status? where status >= 500: "\(server) had a problem sending this title."
        case _?: "\(server) refused this title."
        case nil: landed ? "Lost the connection to \(server)." : "\(server) couldn’t send this title."
        }
    }

    /// "Error −12938, HTTP 404"; nil with nothing to show.
    public static func detail(code: Int?, http: Int?) -> String? {
        let parts = [code.map { "Error \($0 < 0 ? "\u{2212}\(-$0)" : String($0))" }, http.map { "HTTP \($0)" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// The alert's text: the sentence, then the code on its own line.
    public static func text(server: String, landed: Bool, code: Int?, http: Int?) -> String {
        [message(server: server, landed: landed, http: http), detail(code: code, http: http)].compactMap { $0 }.joined(separator: "\n")
    }

    /// For the diagnostics: the server answered, with no way to play the title in it; and no server had one to play.
    package static let noStream = "no stream offered"
    package static let noCopy = "no copy to play"

    /// For the diagnostics: an error by domain and number, then those beneath it. Never its own words, which can quote
    /// an address or a file's name. Kinofin's has a name where a number says nothing.
    package static func facts(_ error: any Error) -> String {
        if let error = error as? JellyfinError { return "JellyfinError.\(error)" }
        return sequence(first: error as NSError) { $0.underlyingErrors.first.map { $0 as NSError } }
            .map { "\($0.domain) \($0.code)" }.joined(separator: ", ")
    }
}

/// When Share Diagnostics comes up beside Try Again: once the same thing has failed again, with nothing gone right
/// since. The first failure has one thing to do. One rule for the iPhone, the iPad and the Mac.
package struct RepeatedFailure {
    private var before: Set<String> = []

    package init() {}

    /// Whether it had failed before. `names` are all it goes by: a title's copies, as trying again can end on another
    /// server's.
    package mutating func failed(_ names: Set<String>) -> Bool {
        defer { before.formUnion(names) }
        return !before.isDisjoint(with: names)
    }

    package mutating func worked() { before = [] }
}

/// A stream that stopped, asked for again until it plays on: at once, then every `retryInterval` for `recoveryWindow`.
/// A server that keeps answering with streams that stop at the same place can't send the file: three are enough.
package struct StreamOutage {
    private let at: Double
    private let began: ContinuousClock.Instant
    private var asked: ContinuousClock.Instant
    private var asks = 0
    private var streams = 0

    package init(at time: Double, now: ContinuousClock.Instant) { (at, began, asked) = (time, now, now) }

    /// Whether a stop at `time` is this one going on. Not once playback got further, was sought away, or slept through
    /// the asks with the phone.
    package func includes(_ time: Double, now: ContinuousClock.Instant) -> Bool {
        abs(time - at) < 10 && now - asked < PlayerSessionRules.recoveryWindow
    }

    /// Each ask counts for the wait before it too, whatever the clock says.
    package func goesOn(now: ContinuousClock.Instant) -> Bool {
        streams < 3 && max(now - began, PlayerSessionRules.retryInterval * asks) < PlayerSessionRules.recoveryWindow
    }

    /// Asked for since `began`, about ten seconds: enough when another server's copy would play. That is three asks, or
    /// one that heard nothing. An ask that took over a minute was slept through by the phone, and says nothing.
    package func isLong(since began: ContinuousClock.Instant, now: ContinuousClock.Instant) -> Bool {
        asks > 2 || (PlayerSessionRules.retryInterval * 2..<PlayerSessionRules.recoveryWindow).contains(now - began)
    }

    package mutating func noteAsk(answered: Bool, now: ContinuousClock.Instant) {
        (asked, asks, streams) = (now, asks + 1, streams + (answered ? 1 : 0))
    }
}

/// Recovery, unattended playback and remote control thresholds shared by both players.
public enum PlayerSessionRules {
    public static let recoveryWindow: Duration = .seconds(60)
    public static let retryInterval: Duration = .seconds(4)
    /// How long a stream the server said it can't make may still come. AVPlayer asks for it again by itself, and a
    /// converter that was only busy, as with the title before, has it by then.
    public static let refusalWait: Duration = .seconds(3)

    public static let shortEnd: Double = 30
    public static let unattendedLimit = 3
    public static let restartGrace: Double = 5
    /// What VolumeUp and VolumeDown from another device move.
    public static let remoteVolumeStep: Float = 0.05
    public static let speeds: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]
    public static func endsEarly(at time: Double, runtime: Double) -> Bool { runtime > 0 && runtime - time > shortEnd }
}

/// What Escape does in the touch player, innermost first, as on the Mac: HIG says Esc cancels the current action.
public enum PlayerEscape: Equatable, Sendable {
    case closeSheet, closePanel, cancelUpNext, closePlayer

    public static func action(sheet: Bool, panel: Bool, upNext: Bool) -> PlayerEscape {
        sheet ? .closeSheet : panel ? .closePanel : upNext ? .cancelUpNext : .closePlayer
    }
}
