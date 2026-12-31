import AppKit
import KinofinKit
import KinofinModels
import SwiftUI

/// What the player shows over the video besides its controls.
enum PlayerPanel: Equatable {
    case tracks, episodes
}

/// The player's controls, as the Player board draws them: Back and the title at the top left, the timeline with its
/// times above one row of buttons (volume left, seeking centred, the rest right), on scrims top and bottom.
struct PlayerControls: View {
    @Bindable var model: PlayerModel
    let host: PlayerLayerHost
    let fullScreen: Bool
    @Binding var panel: PlayerPanel?
    let seekStep: Int
    let close: () -> Void
    let toggleFullScreen: () -> Void
    /// Hidden, they keep their place, and the timeline stands still.
    var shown = true

    /// Everything over the video keeps this far from the window's sides: the heading, the timeline, the panels and
    /// the cards.
    static let margin: CGFloat = 24
    /// And this far from its top: Back, and whatever shows at the top right, on one line, just under the title bar's
    /// band and on the timeline's left edge. In the band, past the traffic lights, it sat "too high up and far from the
    /// left" (owner, 2026-12-06).
    static let top: CGFloat = 40
    private static let bottom: CGFloat = 14
    private static let buttonHeight: CGFloat = 44
    private static let buttonSpacing: CGFloat = 5
    /// Keep the timeline and its labels below the glass.
    static let panelBottom = bottom + buttonHeight + buttonSpacing + Timeline.thumbTop + 8

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom).frame(height: 120)
                Spacer(minLength: 0)
                LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom).frame(height: 220)
                    .opacity(host.hasPicture ? 1 : 0)
            }
            .allowsHitTesting(false)
            VStack(spacing: 0) {
                heading
                    .padding(.leading, Self.margin)
                    .padding(.top, Self.top)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 0)
                VStack(spacing: 0) {
                    if let live = model.live {
                        LiveTimeline(model: model, live: live)
                    } else {
                        PlayingTimeline(model: model, shown: shown, step: Double(seekStep))
                    }
                    // The symbols sit in 36 pt circles that only show under the pointer: pulled out 8 pt, the first
                    // and last symbols start and end where the timeline does.
                    buttons.frame(height: Self.buttonHeight).padding(.top, Self.buttonSpacing).padding(.horizontal, -8)
                }
                .padding(.horizontal, Self.margin)
                // Lower than the sides' margin: the bar sits near the bottom edge, as in the TV app (owner, 2026-12-06).
                .padding(.bottom, Self.bottom)
                // Nothing to scrub or pause until a frame is up: opening, a stream that broke off, a seek that
                // hasn't drawn.
                .opacity(host.hasPicture ? 1 : 0)
                .allowsHitTesting(host.hasPicture)
            }
        }
        .animation(Motion.easeOut(Motion.controlsIn), value: host.hasPicture)
        .foregroundStyle(Palette.onMedia)
    }

    private var heading: some View {
        HStack(spacing: 16) {
            Button(action: close) { Image(systemName: "chevron.left") }
                .buttonStyle(GlassCapsuleStyle(circle: true))
                .help("Back")
                .accessibilityLabel(
                    model.item.flatMap { model.isLive ? nil : "Back to \(Self.heading($0).title)" } ?? "Back")
            if let live = model.live {
                VStack(alignment: .leading, spacing: 2) {
                    Text(live.title).font(.system(size: 15, weight: .semibold))
                    if let channel = live.line { Text(channel).font(.system(size: 12)) }
                }
                .lineLimit(1)
                // A guide's names are long.
                .padding(.trailing, Self.margin)
            } else if let item = model.item {
                let heading = Self.heading(item)
                VStack(alignment: .leading, spacing: 2) {
                    Text(heading.title).font(.system(size: 15, weight: .semibold))
                    if let number = heading.number {
                        HStack(spacing: 8) {
                            Text(number).foregroundStyle(Palette.onMediaSecondary)
                            Text(heading.episode ?? "")
                        }
                        .font(.system(size: 12))
                    }
                }
                .lineLimit(1)
            }
            // Said while it isn't normal: a film that sounds wrong has its reason on screen.
            if model.speed != 1 {
                Text(PlaybackClock.speedLabel(model.speed))
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .glassEffect(.regular, in: .capsule)
                    .transition(.opacity)
                    .accessibilityLabel("Speed \(PlaybackClock.speedLabel(model.speed))")
            }
        }
        .animation(Motion.easeOut(Motion.fade), value: model.speed != 1)
    }

    /// The show and "S4, E7" with the episode's title, or the movie's title alone.
    static func heading(_ item: BaseItem) -> (title: String, number: String?, episode: String?) {
        guard item.type == .episode else { return (item.name, nil, nil) }
        let number = Spoilers.number(item)
        return (item.seriesName ?? item.name, number.isEmpty ? nil : number, item.name)
    }

    private var buttons: some View {
        HStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { model.muted.toggle() } label: {
                    Image(systemName: model.muted || model.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 15))
                        .frame(width: 22)
                }
                .buttonStyle(PlayerIconStyle())
                .named(model.muted ? "Unmute" : "Mute")
                VolumeSlider(volume: $model.shownVolume)
                    .animation(Motion.easeOut(0.15), value: model.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 20) {
                if !model.isLive {
                    Button {
                        model.seek(by: -Double(seekStep))
                    } label: {
                        Image(systemName: Self.symbol("gobackward", seekStep)).font(.system(size: 21))
                    }
                    .buttonStyle(PlayerIconStyle())
                    .named("Back \(seekStep) Seconds")
                }
                Button { model.togglePlayback() } label: {
                    PlayPauseIcon(playing: model.showsPlaying)
                }
                .buttonStyle(PlayerIconStyle(size: 44))
                .named(model.showsPlaying ? "Pause" : "Play")
                if !model.isLive {
                    Button {
                        model.seek(by: Double(seekStep))
                    } label: {
                        Image(systemName: Self.symbol("goforward", seekStep)).font(.system(size: 21))
                    }
                    .buttonStyle(PlayerIconStyle())
                    .named("Forward \(seekStep) Seconds")
                }
            }

            HStack(spacing: 6) {
                if model.item?.type == .episode {
                    panelButton(.episodes, symbol: "play.rectangle.on.rectangle", name: "Episodes")
                }
                if let next = model.next {
                    Button { model.session.play(next) } label: {
                        Image(systemName: "forward.end.fill").font(.system(size: 17))
                    }
                    .buttonStyle(PlayerIconStyle())
                    .named(SkipLabels.next(next))
                }
                if !model.isLive { panelButton(.tracks, symbol: "captions.bubble", name: "Subtitles and Audio") }
                // A film can be switched to the player that has it, a channel can't.
                if !model.isLive || model.engineKind != .mpv {
                    Button {
                        host.togglePictureInPicture()
                    } label: {
                        Image(systemName: host.inPictureInPicture ? "pip.exit" : "pip.enter").font(.system(size: 17))
                    }
                    .buttonStyle(PlayerIconStyle())
                    .disabled(model.engineKind == .mpv)
                    .accessibilityLabel(host.inPictureInPicture ? "Exit Picture in Picture" : "Picture in Picture")
                    .help(
                        model.engineKind == .mpv
                            ? PlayerModel.mpvLimits
                            : host.inPictureInPicture ? "Exit Picture in Picture" : "Picture in Picture")
                }
                // mpv's audio follows the system's output, so there is nothing here to route. Nor is there where the
                // picture can't go: Playback Info says so.
                if model.engineKind != .mpv, model.airPlaysVideo {
                    AirPlayButton(player: model.player) { model.airPlayOpens() }
                        .frame(width: 36, height: 36)
                        .help("AirPlay")
                        .accessibilityLabel("AirPlay")
                }
                Button(action: toggleFullScreen) {
                    Image(systemName: fullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 16))
                }
                .buttonStyle(PlayerIconStyle())
                .named(fullScreen ? "Exit Full Screen" : "Enter Full Screen")
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func panelButton(_ which: PlayerPanel, symbol: String, name: String) -> some View {
        Button {
            withAnimation(Motion.easeOut(Motion.fade)) { panel = panel == which ? nil : which }
        } label: {
            Image(systemName: symbol).font(.system(size: 17))
        }
        .buttonStyle(PlayerIconStyle(active: panel == which))
        .help(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(panel == which ? .isSelected : [])
    }

    /// "gobackward.5"; a step with no numbered symbol gets the plain arrow.
    static func symbol(_ base: String, _ step: Int) -> String {
        let numbered = "\(base).\(step)"
        return NSImage(systemSymbolName: numbered, accessibilityDescription: nil) == nil ? base : numbered
    }

    /// "−20:40", with a real minus sign.
    static func remaining(_ seconds: Double) -> String { "\u{2212}" + PlaybackClock.text(seconds) }
}

/// The timeline on the player's clock, the one part of the controls that reads it: as all of them did, each tick made
/// every button anew, four to ten times a second. Hidden, it stands where it was, as most of a film plays that way.
private struct PlayingTimeline: View {
    let model: PlayerModel
    let shown: Bool
    let step: Double
    @State private var left: (time: Double, buffered: Double)?

    var body: some View {
        let still = shown ? nil : left
        Timeline(
            time: still?.time ?? model.time, duration: model.duration, buffered: still?.buffered ?? model.buffered,
            chapters: model.chapters, step: step, trickplay: model.extras.trickplay, sheets: model.extras.sheets,
            loadSheet: model.extras.loadSheet, scrubbing: { model.scrubbing = $0 }
        ) { model.seek(onTimeline: $0) }
        .onChange(of: shown, initial: true) { _, shown in left = shown ? nil : (model.time, model.buffered) }
        // Shown again, it is where the film is by now, and doesn't slide there as the controls fade in.
        .animation(nil, value: shown)
    }
}

/// The timeline: buffered and played over a dim track, chapter ticks cut into it, a knob, and the times below.
/// Clicking or dragging anywhere on it seeks. Under the pointer, the scene there and its time rise above it.
struct Timeline: View {
    let time: Double
    let duration: Double
    let buffered: Double
    let chapters: [Double]
    let step: Double
    var trickplay: Trickplay?
    var sheets: [Int: CGImage] = [:]
    var loadSheet: (Int) -> Void = { _ in }
    var scrubbing: (Bool) -> Void = { _ in }
    let seek: (Double) -> Void
    /// Where the pointer drags, as a fraction; the times follow it until it lets go.
    @State private var scrub: Double?
    /// Where the pointer rests over the bar, as a fraction.
    @State var hover: Double?

    fileprivate static let trackHeight: CGFloat = 17
    private static let thumbSize: CGFloat = 13
    fileprivate static let timeSpacing: CGFloat = 6
    fileprivate static let timeFontSize: CGFloat = 12
    fileprivate static let timeHeight = ceil(
        NSLayoutManager().defaultLineHeight(
            for: .monospacedDigitSystemFont(ofSize: timeFontSize, weight: .regular)))
    static let thumbTop = timeHeight + timeSpacing + (trackHeight + thumbSize) / 2

    var body: some View {
        let shown = scrub.map { $0 * duration } ?? time
        VStack(spacing: 0) {
            GeometryReader { g in
                let width = g.size.width
                let played = duration > 0 ? min(max(shown / duration, 0), 1) : 0
                ZStack(alignment: .leading) {
                    ZStack(alignment: .leading) {
                        // Buffered reads a clear step above the track (owner: show how much has loaded).
                        Rectangle().fill(.white.opacity(0.2))
                        Rectangle().fill(.white.opacity(0.5))
                            .frame(width: width * (duration > 0 ? min(max(buffered / duration, 0), 1) : 0))
                        Rectangle().fill(.white).frame(width: width * played)
                        ForEach(chapters.filter { duration > 0 && $0 < duration }, id: \.self) { start in
                            Rectangle().fill(.black.opacity(0.55)).frame(width: 2).offset(x: width * start / duration - 1)
                        }
                    }
                    .frame(height: 5)
                    .clipShape(.capsule)
                    Circle().fill(.white)
                        .frame(width: Self.thumbSize, height: Self.thumbSize)
                        .shadow(color: .black.opacity(0.4), radius: 2, y: 1)
                        .offset(x: width * played - Self.thumbSize / 2)
                    if let peek = scrub ?? hover, duration > 0 {
                        let size = Self.previewSize(trickplay)
                        let offset = PlayerPictureGeometry.previewOffset(
                            at: width * peek, timelineWidth: width, previewWidth: size.width)
                        ScenePreview(time: peek * duration, image: image(at: peek * duration), size: size)
                            // Hangs up from the bar's middle, kept inside its ends.
                            .frame(width: size.width, height: 0, alignment: .bottom)
                            // The stack aligns leading, while the clamp measures from centre.
                            .offset(x: offset + max(0, width - size.width) / 2, y: -16)
                            .allowsHitTesting(false)
                    }
                }
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
                .onContinuousHover { phase in
                    if case .active(let point) = phase { hover = min(max(point.x / max(width, 1), 0), 1) } else { hover = nil }
                }
                .onChange(of: scrub != nil) { scrubbing($1) }
                .onChange(of: (scrub ?? hover).flatMap { trickplay?.frame(at: $0 * duration)?.sheet }, initial: true) { _, sheet in
                    if let sheet { loadSheet(sheet) }
                }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { scrub = min(max($0.location.x / max(width, 1), 0), 1) }
                        .onEnded { _ in
                            if let scrub, duration > 0 { seek(scrub * duration) }
                            scrub = nil
                        })
            }
            .frame(height: Self.trackHeight)
            .accessibilityElement()
            .accessibilityLabel("Playback Position")
            .accessibilityValue(Self.spoken(shown, of: duration))
            .accessibilityAdjustableAction { direction in
                seek(time + (direction == .increment ? step : -step))
            }
            HStack {
                Text(PlaybackClock.text(shown))
                Spacer()
                Text(PlayerControls.remaining(max(duration - shown, 0)))
            }
            .font(.system(size: Self.timeFontSize))
            .monospacedDigit()
            .foregroundStyle(Palette.onMediaSecondary)
            .frame(height: Self.timeHeight)
            .padding(.top, Self.timeSpacing)
            .accessibilityHidden(true)
        }
    }

    private func image(at seconds: Double) -> CGImage? {
        guard let frame = trickplay?.frame(at: seconds) else { return nil }
        return sheets[frame.sheet]?.cropping(to: frame.rect)
    }

    /// 192 pt wide at the thumbnails' own shape; without them, room for the time alone.
    static func previewSize(_ trickplay: Trickplay?) -> CGSize {
        guard let trickplay, trickplay.width > 0 else { return CGSize(width: 72, height: 0) }
        let width = PlayerPictureGeometry.thumbnailPreviewWidth
        return CGSize(width: width, height: (width * CGFloat(trickplay.height) / CGFloat(trickplay.width)).rounded())
    }

    static func spoken(_ time: Double, of duration: Double) -> String {
        let style = Duration.UnitsFormatStyle(allowedUnits: [.hours, .minutes, .seconds], width: .wide)
        return "\(Duration.seconds(Int(time)).formatted(style)) of \(Duration.seconds(Int(duration)).formatted(style))"
    }
}

/// A TV channel's program in the timeline's place, on its lines and in its type: how far the broadcast has got, when the
/// program started and ends, and LIVE. Behind the broadcast that is the button back to it. Nothing here seeks.
private struct LiveTimeline: View {
    let model: PlayerModel
    let live: LivePlayback

    var body: some View {
        TimelineView(.everyMinute) { _ in
            let now = Date.now
            HStack(alignment: .top, spacing: 12) {
                VStack(spacing: 0) {
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.2))
                            Capsule().fill(.white)
                                .frame(width: g.size.width * (live.program?.fraction(at: now) ?? 0))
                        }
                    }
                    .frame(height: 3)
                    .frame(height: Timeline.trackHeight)
                    HStack {
                        Text(live.program.map { LiveWords.time($0.start) } ?? "")
                        Spacer()
                        Text(live.program.map { LiveWords.time($0.end) } ?? "")
                    }
                    .font(.system(size: Timeline.timeFontSize))
                    .monospacedDigit()
                    .foregroundStyle(Palette.onMediaSecondary)
                    .frame(height: Timeline.timeHeight)
                    .padding(.top, Timeline.timeSpacing)
                }
                // Without a guide it keeps its place, so nothing moves when a program comes.
                .opacity(live.program == nil ? 0 : 1)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(live.spoken(at: now))
                // Both are always here: as wide as the button, LIVE makes way for it without moving the line.
                ZStack(alignment: .trailing) {
                    Text(String(localized: "LIVE"))
                        .font(.system(size: Timeline.timeFontSize, weight: .semibold))
                        .opacity(live.isShown && !live.isBehind ? 1 : 0)
                        .accessibilityHidden(true)
                    Button(String(localized: "Go to Live")) { model.goLive() }
                        .buttonStyle(GoToLiveStyle())
                        // Space is the player's, also with a button focused (`PlayerView.spacePlays`).
                        .onKeyPress(.return) {
                            model.goLive()
                            return .handled
                        }
                        .opacity(live.isBehind ? 1 : 0)
                        .disabled(!live.isBehind)
                        .accessibilityHidden(!live.isBehind)
                }
                .fixedSize()
                .frame(height: Timeline.trackHeight)
                .animation(Motion.easeOut(Motion.fade), value: live.isBehind)
                .animation(Motion.easeOut(Motion.fade), value: live.isShown)
            }
        }
    }
}

/// Go to Live: a small capsule, firmer under the pointer, as the symbols below it are.
private struct GoToLiveStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Hover { hovering in
            configuration.label
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(.white.opacity(configuration.isPressed ? 0.36 : hovering ? 0.28 : 0.2), in: .capsule)
                .contentShape(.capsule)
        }
    }
}

/// The scene under the timeline's pointer, with its time below it; the time alone while the thumbnails load, or
/// when the server made none.
private struct ScenePreview: View {
    let time: Double
    let image: CGImage?
    let size: CGSize

    var body: some View {
        VStack(spacing: 6) {
            if size.height > 0 {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(.black.opacity(0.6))
                    if let image { Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill) }
                }
                .frame(width: size.width, height: size.height)
                .clipShape(.rect(cornerRadius: 8))
                .shadow(color: .black.opacity(0.35), radius: 8, y: 2)
            }
            Text(PlaybackClock.text(time))
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Palette.onMedia)
                .shadow(color: .black.opacity(0.6), radius: 3)
        }
    }
}

/// Volume: a thin white bar the pointer drags.
private struct VolumeSlider: View {
    @Binding var volume: Float

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.28))
                Capsule().fill(.white).frame(width: g.size.width * CGFloat(volume))
            }
            .frame(height: 4)
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0).onChanged {
                    volume = Float(min(max($0.location.x / max(g.size.width, 1), 0), 1))
                })
        }
        .frame(width: 88, height: 16)
        .accessibilityElement()
        .accessibilityLabel("Volume")
        .accessibilityValue("\(Int(volume * 100))%")
        .accessibilityAdjustableAction { direction in
            volume = min(max(volume + (direction == .increment ? 0.1 : -0.1), 0), 1)
        }
    }
}

/// The centre button's glyph swaps at once, in place, as QuickTime's does. A cross-fade drew both glyphs over each
/// other on the way (owner, 2026-12-06: "looks kinda weird / off"), and the system's replace scales with a spring.
struct PlayPauseIcon: View {
    let playing: Bool

    var body: some View {
        Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: 26))
            .contentTransition(.identity)
            .transaction { $0.animation = nil }
    }
}

/// A white symbol over the video: a faint circle under the pointer, a firmer one pressed or while its panel is open;
/// dimmed when it can't be used. Colour only.
struct PlayerIconStyle: ButtonStyle {
    var size: CGFloat = 36
    var active = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        Hover { hovering in
            configuration.label
                .foregroundStyle(Palette.onMedia.opacity(isEnabled ? 1 : 0.35))
                .frame(width: size, height: size)
                .background(
                    Circle().fill(.white.opacity(active || configuration.isPressed ? 0.2 : hovering && isEnabled ? 0.12 : 0)))
                .contentShape(.circle)
        }
    }
}
