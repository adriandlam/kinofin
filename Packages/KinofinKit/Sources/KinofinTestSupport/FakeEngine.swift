import Foundation
import KinofinKit
import KinofinModels
import QuartzCore

/// A `PlaybackEngine` for both player models' tests. As made, it only records what the model asks of it and the test
/// plays its part with `send`. With `answers`, it answers as a real engine would: it lands on its own (unless
/// `holdsLanding`), says Playing and Paused back, goes where it is sought, and holds each subtitle file until
/// `subtitleLoads` says how it loaded.
@MainActor public final class FakeEngine: PlaybackEngine {
    public let layer = CALayer()
    public var currentTime: Double?
    public var observedBitrate: Int?
    public var transferred: (bytes: Int64, seconds: Double)?
    public var rate: Float = 1
    public var volume: Float = 1
    public var muted = false
    public var onEvent: (@MainActor (EngineEvent) -> Void)?
    public var cues: [SubtitleCue] = []
    public var videoSize = CGSize.zero
    public var failure: String?

    public let answers: Bool
    public var holdsLanding = false
    /// With `answers`: a seek is taken and not yet landed, until the test sends `.jumped`.
    public var holdsSeeks = false

    public private(set) var started: Double?
    /// The last stream to take the place of its first.
    public private(set) var replacement: URL?
    public private(set) var played = false
    public private(set) var playCount = 0
    public private(set) var closed = false
    public private(set) var seeks: [Double] = []
    /// Those of `seeks` that needn't be exact.
    public private(set) var near: [Double] = []
    public private(set) var fills: Bool?
    public private(set) var delays: (audio: Double, subtitle: Double)?
    public private(set) var style: SubtitleStyle?
    public private(set) var subtitlePosition: Double?
    public private(set) var selected: (audio: Int?, subtitle: Int?)?
    public private(set) var reducesLoudSounds: Bool?
    public private(set) var nightAudio: Bool?
    public private(set) var volumeBoost: VolumeBoost?

    public var startAt: Double? { started }
    public var subtitleDelay: Double { delays?.subtitle ?? 0 }
    public var subtitleStyle: SubtitleStyle? { style }

    /// No subtitle is found (`missesSubtitles`), or only these aren't.
    public var missesSubtitles = false
    public var missingSubtitles: Set<Int> = []
    /// The files asked for, and with `answers` what each request is answered (held while nil).
    public private(set) var addedSubtitles: [Int: URL] = [:]
    public var subtitleLoads: [Int: Bool] = [:]
    /// The subtitle showing after each in-place change of it, and the last of them.
    public var subtitlePicks: [Int?] = []
    public private(set) var selectedSubtitle: Int?

    public init(answers: Bool = false) { self.answers = answers }

    public func send(_ event: EngineEvent) {
        if case .time(let t, _, _) = event { currentTime = t }
        onEvent?(event)
    }

    public func start(at seconds: Double) {
        (started, currentTime) = (seconds, nil)
        guard answers else { return }
        currentTime = seconds
        if !holdsLanding { onEvent?(.landed) }
    }
    public func replace(with url: URL, at seconds: Double, while wanted: @escaping @MainActor () -> Bool) async {
        replacement = url
        start(at: seconds)
    }
    public func play() {
        played = true
        playCount += 1
        if answers { onEvent?(.state(.playing)) }
    }
    public func pause() {
        played = false
        if answers { onEvent?(.state(.paused)) }
    }
    public func seek(near seconds: Double) {
        near.append(seconds)
        seek(to: seconds)
    }
    public func seek(to seconds: Double) {
        seeks.append(seconds)
        guard answers, !holdsSeeks else { return }
        currentTime = seconds
        onEvent?(.jumped)
    }
    public func selectInPlace(audio: Int?, subtitle: Int?, streams: [MediaStream], changed: Set<StreamKind>) async -> Bool {
        selected = (audio, subtitle)
        guard changed.contains(.subtitle) else { return true }
        let found = subtitle.map { !missesSubtitles && !missingSubtitles.contains($0) } ?? true
        selectedSubtitle = found ? subtitle : nil
        subtitlePicks.append(selectedSubtitle)
        return found
    }
    public func addSubtitle(_ index: Int, from url: URL) async -> Bool {
        addedSubtitles[index] = url
        guard answers else { return !missesSubtitles }
        while subtitleLoads[index] == nil, !closed { await Task.yield() }
        return subtitleLoads[index] ?? false
    }
    public func setFills(_ fills: Bool) { self.fills = fills }
    public func setDelays(audio: Double, subtitle: Double) { delays = (audio, subtitle) }
    public func setSubtitleStyle(_ style: SubtitleStyle) { self.style = style }
    public func setSubtitlePosition(_ fractionFromBottom: Double) { subtitlePosition = fractionFromBottom }
    public func setReduceLoudSounds(_ on: Bool) { reducesLoudSounds = on }
    public func setNightAudio(_ on: Bool) { nightAudio = on }
    public func setVolumeBoost(_ boost: VolumeBoost) { volumeBoost = boost }
    public func close() {
        closed = true
        onEvent = nil
    }
    /// What happens while it ends, before `closeAndWait` returns.
    public var whileEnding: (@MainActor () async -> Void)?
    public func closeAndWait() async {
        close()
        await whileEnding?()
    }
}
