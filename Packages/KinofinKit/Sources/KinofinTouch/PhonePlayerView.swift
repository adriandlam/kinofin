#if os(iOS)
import AVFoundation
import AVKit
import KinofinKit
import KinofinModels
import SwiftUI
import UIKit

/// The playback state read by the controls, independently of the actions they send to the player.
@MainActor protocol PhonePlaybackReading {
    var time: Double { get }
    var duration: Double { get }
    var buffered: Double { get }
    var chapterStarts: [Double] { get }
    func chapterName(at seconds: Double) -> String?
    var showsPlaying: Bool { get }
    var showsSpinner: Bool { get }
    var isSwitching: Bool { get }
    var cues: [SubtitleCue] { get }
    var offer: SegmentAction? { get }
    var skipLeft: Double? { get }
    var skipped: MediaSegment.Kind? { get }
    var keepUp: KeepUpOffer? { get }
    var run: SeekRun? { get }
    var holding: Bool { get }
    var episodes: [BaseItem] { get }
    var nextEpisode: BaseItem? { get }
    var streams: [MediaStream] { get }
    var audioIndex: Int? { get }
    var subtitleIndex: Int? { get }
    var method: PlayMethod? { get }
    var engineKind: Engine { get }
    var engineReason: String? { get }
    var upNext: BaseItem? { get }
    var asksStillWatching: Bool { get }
    var countingDown: Bool { get }
    var countdownSeconds: Int { get }
    var countdownDeadline: Date? { get }
}

extension TouchPlayerModel: PhonePlaybackReading {}

struct PhonePlayerOverlayActions {
    let showDevices: () -> Void
    let showPlaybackInfo: () -> Void
    let lockScreen: () -> Void
}

struct PhonePlayerOverlay {
    var tracksSelected = false
    let close: () -> Void
    let content: (EdgeInsets, PhonePlayerOverlayActions) -> AnyView
}

/// The phone's player (`Player.png`): the picture full screen in landscape, and over it the Mac's controls in the
/// phone's size. A tap shows them; double taps, a hold, drags and a pinch act on the picture itself.
struct PhonePlayerView: View {
    let model: TouchPlayerModel
    let surface: PlayerSurfaceHandle?
    let close: () -> Void
    /// What the iPad's menu bar can do here. A cover can't tell the menu bar itself: its focus is another one's.
    let commands: (TouchPlayerCommands?) -> Void
    var scrubbingAt: Double?
    var level: (target: PlayerGestures.DragTarget, value: Double)?
    var notice: String?
    var airPlay: String?
    var cable = false
    let display: any PhonePlaybackReading
    let pictureContent: ((Bool) -> AnyView)?
    let optionsOverlay: PhonePlayerOverlay?
    let canStartPiP: Bool?
    let unlockHintDuration: Duration?
    @State private var controls: TouchControlsVisibility
    enum PlayerSheet: String, Identifiable {
        case subtitleSearch, playbackInfo
        var id: Self { self }
    }

    /// The controls can start hidden or be held on screen.
    init(
        model: TouchPlayerModel, surface: PlayerSurfaceHandle?, close: @escaping () -> Void,
        commands: @escaping (TouchPlayerCommands?) -> Void = { _ in }, controlsShown: Bool = true,
        keepsControls: Bool = false, scrubbingAt: Double? = nil, level: (target: PlayerGestures.DragTarget, value: Double)? = nil,
        notice: String? = nil, airPlay: String? = nil, cable: Bool = false, fills: Bool = false, panel: PhonePlayerPanel? = nil,
        display: (any PhonePlaybackReading)? = nil, pictureContent: ((Bool) -> AnyView)? = nil,
        optionsOverlay: PhonePlayerOverlay? = nil, sheet: PlayerSheet? = nil, locked: Binding<Bool> = .constant(false),
        brightnessBefore: Binding<CGFloat?> = .constant(nil), showsUnlock: Bool = false,
        unlockHintDuration: Duration? = .seconds(3), canStartPiP: Bool? = nil
    ) {
        self.commands = commands
        self.cable = cable
        self.display = display ?? model
        self.pictureContent = pictureContent
        self.optionsOverlay = optionsOverlay
        self.canStartPiP = canStartPiP
        self.unlockHintDuration = unlockHintDuration
        _panel = State(initialValue: panel)
        _presentedSheet = State(initialValue: sheet)
        _pictureFills = State(initialValue: fills)
        _locked = locked
        _brightnessBefore = brightnessBefore
        _unlockReveal = State(initialValue: showsUnlock ? UUID() : nil)
        (self.model, self.surface, self.close) = (model, surface, close)
        (self.scrubbingAt, self.level, self.notice, self.airPlay) = (scrubbingAt, level, notice, airPlay)
        let controls = TouchControlsVisibility(shown: controlsShown)
        if keepsControls { controls.pin(true) }
        _controls = State(initialValue: controls)
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @Environment(\.horizontalSizeClass) private var horizontalSize
    @Environment(\.verticalSizeClass) private var verticalSize
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .footnote) private var timesLine: CGFloat = 16
    @ScaledMetric(relativeTo: .headline) private var noticeClearance: CGFloat = 52
    /// The presenter's: this view is made anew for every title, and the lock was gone when the next episode began.
    @Binding private var locked: Bool
    @State private var unlockReveal: UUID?
    @State private var unlocked = 0
    @State private var panel: PhonePlayerPanel?
    @State private var episodePanelTaps = 0
    @State private var trackRowTop: CGFloat?
    @State private var presentedSheet: PlayerSheet?
    /// Its keys are the menu's own then: Escape closed the player under it.
    @State private var menuOpen = false
    @State private var showingDevices = false
    @State private var scrub: Double?
    @State private var dragLevel: (target: PlayerGestures.DragTarget, start: Double, value: Double)?
    @GestureState private var pictureDragging = false
    @State private var volume = SystemVolume()
    @State private var buttonVolume: (level: Double, change: UUID)?
    /// The presenter's too: put back between two episodes, the screen went bright in a dark room.
    @Binding private var brightnessBefore: CGFloat?
    @State private var pictureFills = false
    @State private var taps = PictureTaps()
    @State private var waitingTap: Task<Void, Never>?
    @State private var skips = 0
    @State private var holdFeedback = false
    @GestureState private var fingerHolding = false
    @State private var snapped = 0
    @State private var levelEdge = 0
    @State private var skipPressed = 0
    /// A drag down the middle: the player follows the finger and leaves past the threshold.
    @State private var pull: CGFloat = 0
    @State private var upNextHeight: CGFloat = 0
    /// The clock's room over the controls, kept while they fade: it goes at once, and Back slid up over the clock.
    @State private var clockHeight: CGFloat = 0

    private var seekStep: Double { Double(max(Preferences.shared.seekStep, 1)) }
    private var heldAt: Double? { scrub ?? scrubbingAt }
    private var external: String? { airPlay ?? surface?.externalName }
    private var shown: Bool { !locked && (controls.shown || heldAt != nil) }
    private var accessibilityKeepsControls: Bool { voiceOver || switchControl }
    private var optionsOpen: Bool { panel != nil || optionsOverlay != nil || presentedSheet != nil || showingDevices }
    private var fills: Bool { surface == nil ? pictureFills : model.fills }
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private var usesPadBars: Bool { PadLayout.wide(horizontalSize) && verticalSize == .regular }
    /// The iPad's black bars above and below the picture; the phone's controls lie over it.
    private var bars: EdgeInsets { usesPadBars && shown ? EdgeInsets(top: PadPlayerBars.top, leading: 0, bottom: PadPlayerBars.bottom, trailing: 0) : EdgeInsets() }
    private var pictureEdges: Edge.Set { usesPadBars && shown ? .horizontal : .all }
    private var showsLoading: Bool { display.showsSpinner && model.error == nil }
    /// A stream change loading while the old one plays on, a picture not back yet, or the next title looked for, when
    /// the last frame may stand still. Only with the controls away: over them it would take Pause's place on the phone,
    /// and a playing picture needs a Pause that can be seen (HIG: a control you can't see).
    // ponytail: the owner hasn't ruled on a spinner in Pause's place during a switch; this keeps Pause.
    private var showsSwitching: Bool {
        !shown && (model.session.findsNext || (display.isSwitching || model.lacksPicture) && model.error == nil)
    }

    var body: some View {
        keyboard(feel(screen))
    }

    private var screen: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let safe = geometry.safeAreaInsets
            let side: CGFloat = usesPadBars ? 24 : PlayerGestures.sidePadding(leading: safe.leading, trailing: safe.trailing)
            let episodesWidth: CGFloat = typeSize.isAccessibilitySize ? 340 : usesPadBars ? 324 : 300
            let episodesHeight = max(0, (trackRowTop ?? 0) - PhonePlayerPanels.phoneTop - 8)
            let tappedPanel = Binding(get: { panel }, set: { value in
                if (value == .episodes) != (panel == .episodes) { episodePanelTaps += 1 }
                panel = value
            })
            ZStack {
                Color.black
                picture.padding(bars).ignoresSafeArea(edges: pictureEdges)
                if SubtitleDrawing.showsOnDevice(externalVideo: external != nil) {
                    Color.black.opacity(0.35).ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
                        .opacity(shown && display.upNext == nil ? 1 : 0)
                    subtitles(clearing: clearance(over: safe.bottom))
                } else if let external {
                    AirPlayPlaceholder(device: external, cable: cable || surface?.physicalDisplay == true, centred: isPad)
                        .padding(bars).allowsHitTesting(false)
                }
                // Not for the moment AVPlayer waits on every resume (`PlayerSpinner`).
                if showsLoading || showsSwitching {
                    LoadingIndicator(colour: .white).allowsHitTesting(false).padding(bars)
                }
                if locked {
                    lockedControls(side: side, top: max(clockHeight - safe.top, 0))
                } else {
                    GeometryReader { screen in touches(size: screen.size) }
                        .ignoresSafeArea()
                    if panel == .episodes {
                        // The Episodes button stays reachable above the tap-to-dismiss surface.
                        PlayerScrim(dims: false) { tappedPanel.wrappedValue = nil }
                    }
                    PlayerControlsOverlay(
                        model: model, display: display, surface: surface, seekStep: seekStep, scrub: $scrub, scrubbingAt: scrubbingAt,
                        external: external != nil, panel: tappedPanel, trackRowTop: $trackRowTop, showDevices: { showingDevices = true },
                        searchSubtitles: { presentedSheet = .subtitleSearch }, showPlaybackInfo: { presentedSheet = .playbackInfo }, close: close,
                        lockScreen: lockScreen, pin: { on, why in
                            if why == .menu { menuOpen = on }
                            controls.pin(on, why)
                        },
                        deviceOptions: { AnyView(PhonePlayerDevices(model: model).tint(.white).onAppear { PlayerOrientation.landscape(true) }) },
                        showingDevices: $showingDevices, usesPadBars: usesPadBars, side: side, showsLoading: showsLoading,
                        canStartPiP: canStartPiP, tracksHighlighted: optionsOverlay?.tracksSelected == true,
                        episodesWidth: episodesWidth,
                        shown: shown && display.upNext == nil
                    )
                    .padding(.top, max(clockHeight - safe.top, 0))
                    .opacity(shown && display.upNext == nil ? 1 : 0)
                    .allowsHitTesting(shown && display.upNext == nil)
                    .accessibilityHidden(!shown || display.upNext != nil)
                    if display.upNext != nil, !optionsOpen {
                        PlayerScrim(dims: false) { model.session.noteInput(); model.session.cancelUpNext() }.transition(.opacity)
                    }
                    messages.padding(.horizontal, side)
                    let panelInsets = usesPadBars
                        ? EdgeInsets(top: bars.top, leading: side, bottom: bars.bottom + 40, trailing: side) : EdgeInsets()
                    if panel == .episodes {
                        PhonePlayerPanels(model: model, panel: tappedPanel, display: display, episodesWidth: episodesWidth,
                            insets: panelInsets, phoneEpisodesHeight: usesPadBars ? nil : episodesHeight)
                            .transition(!reduceMotion
                                ? .asymmetric(insertion: .opacity.combined(with: .offset(y: 6)), removal: .opacity)
                                : .opacity)
                            .zIndex(1)
                    }
                    if let optionsOverlay {
                        optionsOverlay.content(panelInsets, PhonePlayerOverlayActions(
                            showDevices: { showingDevices = true },
                            showPlaybackInfo: { presentedSheet = .playbackInfo }, lockScreen: lockScreen))
                            .transition(.opacity).zIndex(1)
                    }
                }
            }
            .onChange(of: safe.top, initial: true) { _, top in if isPad, top > 0 { clockHeight = top } }
            .onChange(of: external == nil ? clearance(over: safe.bottom) : 0, initial: true) { _, now in model.setSubtitleClearance(now) }
            .frame(width: size.width, height: size.height)
            .coordinateSpace(.named("phonePlayer"))
            .offset(y: pull)
        }
        .background(Color.black.opacity(1 - min(pull / 400, 0.6)).ignoresSafeArea())
        .preferredColorScheme(.dark)
        // The clock and signal come back with the controls, as a tap brings them back in Photos.
        .statusBarHidden(!shown)
        // The home indicator fades with the controls on both devices; hiding it leaves its swipe working.
        .persistentSystemOverlays(locked ? .automatic : .hidden)
        // Reserving the edge drags is phone-only, which keeps iPadOS window and Dock gestures available.
        .defersSystemGestures(on: locked || isPad ? [] : .vertical)
    }

    /// The way back stands where the other top buttons do, and shows once as the screen locks.
    private func lockedControls(side: CGFloat, top: CGFloat) -> some View {
        ZStack(alignment: .topTrailing) {
            Color.clear
                .contentShape(.rect)
                .onTapGesture { unlockReveal = UUID() }
                .accessibilityLabel("Screen Locked")
                .accessibilityAction(named: "Unlock", unlockScreen)
                .accessibilityHidden(unlockReveal != nil)
                .ignoresSafeArea()
            Group { if unlockReveal != nil {
                PlayerNotice(symbol: nil, text: "Screen Locked").frame(maxWidth: .infinity).padding(.top, 4)
                PlayerBarButton(symbol: "lock.fill", label: "Unlock Screen", glass: true, action: unlockScreen)
                    .accessibilityAction(named: "Unlock", unlockScreen)
            } }
            .padding(.top, top + PadPlayerBars.buttonsTop).padding(.horizontal, side)
        }
        .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: unlockReveal == nil)
        .task(id: unlockReveal) {
            guard unlockReveal != nil, let unlockHintDuration else { return }
            do { try await Task.sleep(for: unlockHintDuration) } catch { return }
            unlockReveal = nil
        }
        // "Still watching?" isn't drawn under the lock: the film would stand on its last picture and not say why.
        .onChange(of: display.upNext != nil && display.asksStillWatching, initial: true) { _, asks in
            if asks { unlockScreen() }
        }
    }

    private func lockScreen() {
        panel = nil
        scrub = nil
        model.scrubbing = false
        dragLevel = nil
        pull = 0
        waitingTap?.cancel()
        if display.holding { model.hold(false) }
        controls.hide()
        locked = true
        unlockReveal = UUID()
    }

    private func unlockScreen() {
        unlockReveal = nil
        locked = false
        unlocked += 1
        controls.show()
        AccessibilityNotification.Announcement("Screen unlocked").post()
    }

    private func feel(_ content: some View) -> some View {
        content
        .animation(reduceMotion ? nil : TouchMotion.easeOut(shown ? 0.2 : 0.3), value: shown)
        .animation(reduceMotion ? TouchMotion.easeOut(0.2) : TouchMotion.reveal, value: display.offer)
        .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: display.skipped)
        .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: display.run == nil)
        .animation(reduceMotion ? TouchMotion.easeOut(0.2) : TouchMotion.reveal, value: display.holding)
        .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: model.notice ?? notice)
        .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: display.upNext == nil)
        .animation(reduceMotion ? TouchMotion.easeOut(0.2) : TouchMotion.reveal, value: panel)
        // Double taps are light, snaps and level limits are rigid, and ending a hold is soft.
        .touchHaptic(.impact(weight: .light), trigger: skips)
        .touchHaptic(.impact(flexibility: .rigid), trigger: snapped)
        .touchHaptic(.impact(weight: .light), trigger: unlocked)
        .touchHaptic(.impact(flexibility: .rigid), trigger: levelEdge)
        .touchHaptic(.impact(weight: .light), trigger: skipPressed)
        .touchHaptic(.selection, trigger: episodePanelTaps)
        .touchHaptic(trigger: holdFeedback) { _, held in
            held ? .impact(weight: .medium) : .impact(flexibility: .soft)
        }
        .onChange(of: fingerHolding) { _, held in
            if !held, holdFeedback { model.hold(false); holdFeedback = false }
        }
        .onChange(of: pictureDragging) { _, dragging in
            if !dragging, dragLevel != nil {
                dragLevel = nil
                withAnimation(reduceMotion ? nil : TouchMotion.release) { pull = 0 }
            }
        }
        .background { VolumeHost(volume: volume).frame(width: 1, height: 1) }
        .task {
            for await value in volume.changes() {
                guard !pictureDragging, dragLevel == nil, !model.scrubbing else { continue }
                buttonVolume = (Double(value), UUID())
            }
        }
        .task(id: buttonVolume?.change) {
            guard let change = buttonVolume?.change else { return }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            if buttonVolume?.change == change { buttonVolume = nil }
        }
        .alert(model.question ?? "", isPresented: Binding(get: { model.question != nil }, set: { _ in })) {
            Button(model.confirmPlaybackTitle) { Task { await model.acceptSDR() } }
            Button("Cancel", role: .cancel) { model.declineSDR() }
        }
        .onChange(of: optionsOpen, initial: true) { _, open in model.panelOpen = open; controls.pin(open, .panel) }
        .onChange(of: panel) { model.session.noteInput() }
        .sheet(item: $presentedSheet) { sheet in
            switch sheet {
            case .subtitleSearch:
                PhoneSubtitleSearch(fetch: model.searchSubtitles, save: model.downloadSubtitle)
                    .tint(.white).onAppear { PlayerOrientation.landscape(true) }
            case .playbackInfo: PhonePlaybackInfo(model: model, display: display)
            }
        }
        .onChange(of: accessibilityKeepsControls, initial: true) { _, on in controls.pin(on, .voiceOver) }
        .onChange(of: display.run) { _, run in if run != nil { controls.refreshIfShown() } }
        .onChange(of: display.showsPlaying) { _, _ in controls.refreshIfShown() }
        // Up while the title opened, they stay their time over the picture.
        .onChange(of: showsLoading) { _, loading in if !loading { controls.refreshIfShown() } }
        // One that comes up paused brings them, as on the Mac: they had left meanwhile, and the still picture had nothing
        // on it.
        .onChange(of: model.opening) { _, opening in if !opening, !display.showsPlaying { controls.show() } }
        .onDisappear {
            buttonVolume = nil
            model.scrubbing = false
            model.panelOpen = false
        }
        .simultaneousGesture(TapGesture().onEnded { if !locked { model.session.noteInput() } })
    }

    /// A keyboard's keys reach the player as they do on the Mac.
    private func keyboard(_ content: some View) -> some View {
        content
        .background { PlayerKeys(keys: menuOpen ? [] : keys).accessibilityHidden(true) }
        .onChange(of: padMenus, initial: true) { _, now in commands(now.shown ? padCommands : nil) }
        .onDisappear { commands(nil) }
        .accessibilityAction(.magicTap) { if !locked { model.togglePlayback() } }
        // A pinch fills and chapters are on the timeline. VoiceOver can reach both while unlocked.
        .accessibilityActions {
            if !locked {
                Button(fills ? "Fit to Screen" : "Fill Screen") { zoom(fill: !fills) }
                if !display.chapterStarts.isEmpty {
                    Button("Previous Chapter") { model.chapter(-1) }
                    Button("Next Chapter") { model.chapter(1) }
                }
            }
        }
    }

    /// What the iPad's menu bar shows of the player, so it is told only when that changes.
    private struct PadMenus: Equatable {
        let player: UUID
        let shown, fills, locked: Bool
    }

    private var padMenus: PadMenus {
        PadMenus(player: model.id, shown: isPad && !showingDevices && presentedSheet == nil, fills: fills, locked: locked)
    }

    private var padCommands: TouchPlayerCommands {
        TouchPlayerCommands(player: model, fills: fills, fill: locked ? nil : { zoom(fill: $0) }, info: locked ? nil : { togglePlaybackInfo() })
    }

    private var keys: [PlayerKeys.Key] {
        func arrow(_ input: String, _ direction: Int) -> [PlayerKeys.Key] {
            [[], .shift, [.shift, .command]].map { held in .init(input, held) { keySeek(direction, held) } }
        }
        func level(_ direction: Int) { volume.set(PlayerGestures.adjustedVolume(volume.level, direction: direction)) }
        return arrow(UIKeyCommand.inputLeftArrow, -1) + arrow(UIKeyCommand.inputRightArrow, 1) + [
            .init(" ") { model.togglePlayback() },
            .init(UIKeyCommand.inputUpArrow) { level(1) },
            .init(UIKeyCommand.inputDownArrow) { level(-1) },
            .init(UIKeyCommand.inputEscape, act: escape),
            .init(".", .command, act: escape),
            .init("c") { trackKey(.subtitle, model.toggleSubtitles) },
            .init("s") { trackKey(.subtitle, model.nextSubtitle) },
            .init("a") { trackKey(.audio, model.nextAudio) },
            .init("i", .command) { if !locked { togglePlaybackInfo() } },
        ]
    }

    private func escape() {
        guard !locked else { return }
        switch PlayerEscape.action(sheet: presentedSheet != nil || showingDevices, panel: panel != nil || optionsOverlay != nil, upNext: display.upNext != nil) {
        case .closeSheet: (presentedSheet, showingDevices) = (nil, false)
        case .closePanel: optionsOverlay?.close(); panel = nil
        case .cancelUpNext: model.session.noteInput(); model.session.cancelUpNext()
        case .closePlayer: close()
        }
    }

    private func trackKey(_ type: StreamKind, _ action: () -> Void) {
        guard model.hasTrack(type) else { return }
        model.session.noteInput()
        action()
    }

    private func keySeek(_ direction: Int, _ held: UIKeyModifierFlags) {
        let shift = held.contains(.shift)
        if held.contains(.command) {
            model.chapter(direction)
        } else {
            let step = shift
                ? Double(PlaybackSettingsPresentation.bigStep(Preferences.shared.bigSeekStep, step: Int(seekStep)))
                : seekStep
            model.seek(by: Double(direction) * step)
        }
    }

    /// How much of the subtitles' foot is taken: by the Up Next card, by the timeline on the iPad's picture, or by the
    /// controls over the phone's. The card stands on the safe area, `safeBottom` over the screen's edge.
    private func clearance(over safeBottom: CGFloat) -> CGFloat {
        if display.upNext != nil {
            return upNextHeight + (usesPadBars ? 64 : 28) + (usesPadBars && shown ? 0 : safeBottom) + 8
        }
        guard shown, heldAt == nil else { return 0 }
        // The times under the line grow with the text: 16 pt of the phone's clearance is theirs.
        return (usesPadBars ? 46 : PlayerGestures.controlsClearance - 16) + timesLine
    }

    /// Subtitles follow the picture and stay legible while the controls dim the video.
    private func subtitles(clearing: CGFloat) -> some View {
        Group {
            PhonePGSLines(model: model, fills: fills, clearing: clearing).id(model.subtitleIndex)
            PhoneSubtitleLines(cues: display.cues, video: model.videoSize, fills: fills, clearing: clearing)
            // What mpv draws itself, the model lifts from the same picture these lines use.
            GeometryReader { geometry in
                let picture = PhonePicture.rect(in: geometry.size, video: model.videoSize, fills: fills)
                Color.clear.onChange(of: [picture.height, geometry.size.height - picture.maxY], initial: true) { _, now in
                    model.setPicture(height: now[0], spaceBelow: now[1])
                }
            }
            .allowsHitTesting(false).accessibilityHidden(true)
        }
        // A panel's rows, not a line of dialogue, while one is open.
        .opacity(optionsOpen ? 0 : 1)
        .padding(bars)
        .ignoresSafeArea(edges: pictureEdges)
        .transaction { $0.animation = nil }
    }

    @ViewBuilder private var messages: some View {
        Group {
            pills
            hud
            if display.upNext != nil {
                PhoneUpNextCard(model: model, display: display)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { upNextHeight = $0 }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.bottom, usesPadBars ? bars.bottom + 64 : 28)
            }
        }
    }

    @ViewBuilder private var picture: some View {
        if let surface {
            PlayerSurfaceView(handle: surface).accessibilityHidden(true)
        } else if external == nil {
            pictureContent?(fills)
        }
    }

    // MARK: Touches

    private func touches(size: CGSize) -> some View {
        Color.clear
            .contentShape(.rect)
            .gesture(
                SpatialTapGesture().onEnded { tap in
                    waitingTap?.cancel()
                    // No second tap to wait for: nothing skips.
                    guard !model.isLive else { return controls.toggle() }
                    switch taps.tap(x: tap.location.x, width: size.width) {
                    case .controls: controls.toggle()
                    case .skip(let direction):
                        skips += 1
                        model.seek(by: Double(direction) * seekStep)
                    case .wait:
                        // Hiding by themselves in the meantime, they would come back with this tap.
                        controls.refreshIfShown()
                        waitingTap = Task {
                            do { try await Task.sleep(for: PictureTaps.wait) } catch { return }
                            controls.toggle()
                        }
                    case nil: break
                    }
                }
            )
            .simultaneousGesture(
                LongPressGesture(minimumDuration: PlayerGestures.holdDelay)
                    .sequenced(before: DragGesture(minimumDistance: 0))
                    .updating($fingerHolding) { value, holding, _ in
                        if case .second(true, _) = value { holding = true }
                    }
                    .onChanged { value in
                        if case .second(true, _) = value, !display.holding {
                            model.hold(true)
                            holdFeedback = model.holding
                        }
                    }
                    .onEnded { _ in model.hold(false); holdFeedback = false }
            )
            .simultaneousGesture(
                // In the screen's own points: this view moves with the pull, and measured in it the picture shook.
                DragGesture(minimumDistance: 12, coordinateSpace: .global)
                    .updating($pictureDragging) { _, dragging, _ in dragging = true }
                    .onChanged { drag in levelDrag(drag, size: size) }
                    .onEnded { drag in
                        defer { dragLevel = nil }
                        guard dragLevel?.target == .close else { return }
                        if PlayerGestures.closes(dragged: drag.translation.height, predicted: drag.predictedEndTranslation.height) {
                            close()
                        } else {
                            withAnimation(TouchMotion.release) { pull = 0 }
                        }
                    }
            )
            .simultaneousGesture(
                MagnifyGesture().onEnded { pinch in
                    zoom(fill: PlayerGestures.zoomsToFill(magnification: pinch.magnification, fills: fills))
                }
            )
            .accessibilityHidden(true)
    }

    private func togglePlaybackInfo() {
        model.session.noteInput()
        panel = nil
        presentedSheet = presentedSheet == .playbackInfo ? nil : .playbackInfo
    }

    private func zoom(fill: Bool) {
        guard fill != fills else { return }
        if surface != nil { model.setFills(fill) } else { pictureFills = fill }
        snapped += 1
        model.showNotice(PlayerGestures.zoomNotice(fills: fill), for: .seconds(1.5))
    }

    private func levelDrag(_ drag: DragGesture.Value, size: CGSize) {
        if dragLevel == nil {
            guard PlayerGestures.startsLevelDrag(dx: drag.translation.width, dy: drag.translation.height,
                holding: display.holding || fingerHolding) else { return }
            let target = PlayerGestures.dragTarget(x: drag.startLocation.x, width: size.width)
            let start = target == .brightness ? Double(UIScreen.current?.brightness ?? 0.5) : Double(volume.level)
            if target == .brightness, brightnessBefore == nil { brightnessBefore = CGFloat(start) }
            buttonVolume = nil
            dragLevel = (target, start, start)
        }
        guard var level = dragLevel else { return }
        if level.target == .close {
            // What a finger drags follows it point for point; under Reduce Motion it stays put and closes on letting go.
            if !reduceMotion { pull = max(drag.translation.height, 0) }
            return
        }
        let value = PlayerGestures.level(from: level.start, dragged: drag.translation.height, height: size.height)
        if (value == 0 || value == 1), value != level.value { levelEdge += 1 }
        level.value = value
        dragLevel = level
        if level.target == .brightness { UIScreen.current?.brightness = CGFloat(value) } else { volume.set(Float(value)) }
    }

    // MARK: Pills

    private var pillsReachable: Bool {
        PlayerPills.feedbackVisible(controlsShown: shown, separateBars: usesPadBars, accessibilityKeepsControls: accessibilityKeepsControls)
    }

    /// It waits under what comes first, as on the Mac, and under a notice at the top centre, which it would cover.
    private var keepUpShows: Bool {
        pillsReachable && model.notice == nil && !model.recovering && !display.holding
            && PlayerPills.showsKeepUp(skipOffered: display.offer != nil, upNext: display.upNext != nil,
                panelOpen: optionsOpen, pill: display.skipped != nil)
    }

    private var feedbackTop: CGFloat {
        accessibilityKeepsControls && shown && !usesPadBars ? 68 : bars.top + 16
    }

    @ViewBuilder private var pills: some View {
        GlassEffectContainer(spacing: 24) {
            ZStack {
                if let kind = display.skipped {
                    SkippedPill(kind: kind) { skipPressed += 1; model.session.watchSkipped() }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(.top, feedbackTop)
                        .opacity(pillsReachable ? 1 : 0)
                        .allowsHitTesting(pillsReachable)
                        .accessibilityHidden(!pillsReachable)
                        .transition(.opacity)
                }
                if let offer = display.keepUp, keepUpShows {
                    KeepUpPill(offer: offer) {
                        skipPressed += 1
                        Task { await model.chooseQuality(.original) }
                    } close: { model.closeOffer() }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(.top, feedbackTop)
                        .transition(.opacity)
                }
                if case .offer(_, let kind) = display.offer, heldAt == nil {
                    SkipCapsule(kind: kind, left: display.skipLeft) { skipPressed += 1; model.session.takeOffer() }
                        .glassEffectTransition(reduceMotion ? .identity : .materialize)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(.bottom, PlayerPills.skipBottomPadding(controlsShown: shown,
                            separateBarHeight: usesPadBars ? bars.bottom : nil, timesLine: timesLine))
                        .transition(.opacity)
                }
            }
        }
        .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: display.keepUp)
    }

    @ViewBuilder private var hud: some View {
        GlassEffectContainer(spacing: 24) {
            ZStack {
                if let run = display.run {
                    SkipHint(run: run, forward: run.seconds > 0)
                        .frame(maxWidth: .infinity, alignment: run.seconds > 0 ? .trailing : .leading)
                        .padding(.horizontal, 100)
                        // Each side's own. As one, back and then forward turned one arrow into the other and slid the
                        // seconds across the film (owner, 2026-12-23).
                        .id(run.seconds > 0)
                        .transition(.opacity)
                }
                Group {
                    if model.recovering {
                        PlayerNotice(symbol: "arrow.clockwise", text: NowPlayingPresentation.reconnecting)
                    } else if display.holding {
                        PlayerNotice(symbol: "forward.fill", text: "\(Int(PlayerGestures.holdRate))×")
                            .glassEffectTransition(reduceMotion ? .identity : .materialize)
                    } else if let text = model.notice {
                        PlayerNotice(symbol: nil, text: text).id(model.noticeRevision)
                    } else if let text = notice {
                        PlayerNotice(symbol: nil, text: text)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(.top, shown && !usesPadBars && heldAt == nil ? 16 + max(52, noticeClearance) : bars.top + 16)
                .transition(.opacity)
                Group {
                    if let shown = dragLevel.map({ ($0.target, $0.value) }) ?? level
                        ?? buttonVolume.map({ (PlayerGestures.DragTarget.volume, $0.level) }), shown.0 != .close
                    {
                        LevelBar(target: shown.0, value: shown.1)
                            .frame(maxWidth: .infinity, alignment: shown.0 == .brightness ? .leading : .trailing)
                            .padding(.horizontal, 26)
                            .transition(.opacity)
                    }
                }
                .animation(reduceMotion ? nil : TouchMotion.easeOut(0.18), value: buttonVolume != nil)
            }
        }
        .allowsHitTesting(false)
    }
}

extension UIScreen {
    /// The screen the app is on; `UIScreen.main` is going away.
    @MainActor static var current: UIScreen? {
        PlayerOrientation.appScene?.screen
    }
}

// MARK: - Controls

/// The bar's controls (`Player.png`): close and the title top left; AirPlay, Picture in Picture and More top right;
/// skip back, play and skip forward in the middle; the timeline with its chapters at the bottom, Subtitles and
/// Episodes over it. While the timeline is held only it shows, with the scene under the finger (`Player-Scrub.png`).
struct PlayerControlsOverlay: View {
    let model: TouchPlayerModel
    let display: any PhonePlaybackReading
    let surface: PlayerSurfaceHandle?
    let seekStep: Double
    @Binding var scrub: Double?
    var scrubbingAt: Double?
    var external = false
    @Binding var panel: PhonePlayerPanel?
    @Binding var trackRowTop: CGFloat?
    let showDevices: () -> Void
    let searchSubtitles: () -> Void
    let showPlaybackInfo: () -> Void
    let close: () -> Void
    let lockScreen: () -> Void
    let pin: (Bool, TouchControlsVisibility.Pin) -> Void
    let deviceOptions: () -> AnyView
    @Binding var showingDevices: Bool
    let usesPadBars: Bool
    let side: CGFloat
    let showsLoading: Bool
    var canStartPiP: Bool?
    var tracksHighlighted = false
    let episodesWidth: CGFloat
    /// Hidden, they keep their place, and the timeline stands still.
    let shown: Bool
    @State private var pressed = 0
    @State private var stepped = 0
    @State private var delaySteps = 0
    @State private var delayAtZero = false
    /// The iPad's bar shows the button as held down while its menu is open.
    @State private var tracksMenuOpen = false
    @AppStorage(Preferences.Key.subtitlePosition.rawValue) private var subtitlePosition = Preferences.Default.subtitlePosition
    @AppStorage(Preferences.Key.subtitleStyle.rawValue) private var subtitleStyle: Data?
    @Namespace private var topGlass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var heldAt: Double? { scrub ?? scrubbingAt }
    private var tracksSelected: Bool {
        guard usesPadBars else { return false }
        return tracksHighlighted || tracksMenuOpen
    }

    /// Where a film has its timeline, a TV channel has the program's.
    @ViewBuilder private var timeline: some View {
        if let live = model.live {
            PhoneLiveLine(live: live, goLive: model.goLive)
        } else {
            PhoneTimeline(
                model: model, display: display, scrub: $scrub, scrubbingAt: scrubbingAt, seekStep: seekStep,
                shown: shown, pin: { pin($0, .timeline) })
        }
    }

    var body: some View {
        Group { if usesPadBars { padBars } else { overlay } }
            .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: heldAt != nil)
            // Play/pause and skip ±10: the player's big physical commits.
            .touchHaptic(.impact(weight: .medium), trigger: pressed)
            .touchHaptic(.impact(weight: .medium), trigger: stepped)
            .touchHaptic(trigger: delaySteps) { _, _ in
                delayAtZero ? .impact(flexibility: .rigid) : .selection
            }
    }

    private var overlay: some View {
        ZStack {
            LinearGradient(colors: [.black.opacity(0.55), .clear, .clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            VStack(spacing: 0) {
                // At the largest text sizes too: a taller title moved Back down from where the loading screen has it.
                topBar.frame(height: 44).opacity(heldAt == nil ? 1 : 0)
                Spacer(minLength: 0)
                HStack(spacing: 12) {
                    Spacer()
                    if heldAt == nil { trackButtons }
                }
                .frame(height: 44)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("phonePlayer")).minY } action: { trackRowTop = $0 }
                // Over the timeline's taller touch band where the two meet.
                .zIndex(1)
                timeline
            }
            .padding(.top, PadPlayerBars.buttonsTop)
            .padding(.bottom, 4)
            .padding(.horizontal, side)
            // The Episodes column lies over Skip Forward: the three leave together, not one of them.
            transport(compact: false)
                .opacity(heldAt == nil && panel != .episodes ? 1 : 0)
                .allowsHitTesting(heldAt == nil && panel != .episodes)
                .accessibilityHidden(panel == .episodes)
                .offset(y: external ? 62 : 0)
        }
    }

    /// The iPad's (`Pad-Player.png`): the title and its buttons in a bar above the picture, the timeline on the
    /// picture's foot, and the transport in a bar below with Subtitles and Episodes at its end.
    private var padBars: some View {
        VStack(spacing: 0) {
            // The title follows Dynamic Type and shrinks to fit the bar's height; the buttons keep their cap.
            topBar
                .frame(height: 44).padding(.horizontal, 24).frame(height: PadPlayerBars.top, alignment: .top).background(.black)
            Spacer(minLength: 0)
            timeline
                .padding(.horizontal, 40)
                .padding(.bottom, 8)
                .background(alignment: .bottom) {
                    LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 140).allowsHitTesting(false)
                }
            ZStack {
                transport(compact: true)
                HStack(spacing: 8) {
                    Spacer()
                    trackButtons
                }
                .padding(.horizontal, 24)
            }
            .frame(maxWidth: .infinity)
            .frame(height: PadPlayerBars.bottom)
            .background(.black)
        }
    }

    @ViewBuilder private var trackButtons: some View {
        if !model.isLive { tracksMenu }
        if model.item.type == .episode {
            PlayerBarButton(symbol: "play.rectangle.on.rectangle", label: "Episodes", selected: panel == .episodes, glass: !usesPadBars) {
                panel = panel == .episodes ? nil : .episodes
            }
        }
        if let next = display.nextEpisode {
            PlayerBarButton(symbol: "forward.end.fill", label: SkipLabels.next(next), glass: !usesPadBars) {
                stepped += 1
                model.session.noteInput()
                model.session.play(next)
            }
        }
    }

    private var tracksMenu: some View {
        PlayerMenu(symbol: "captions.bubble", title: usesPadBars, open: { tracksMenuOpen = $0; pin($0, .menu) }) { [self] menu in trackRows(menu) }
            .frame(width: 44, height: 44)
            .background(.fill.secondary.opacity(tracksSelected ? 1 : 0), in: .circle)
            .barGlass(!usesPadBars)
            .accessibilityAddTraits(tracksSelected ? .isSelected : [])
            .accessibilityLabel("Subtitles and Audio")
            .accessibilityShowsLargeContentViewer { Label("Subtitles and Audio", systemImage: "captions.bubble") }
    }

    private func trackRows(_ menu: PlayerMenu.Holder) -> [UIMenuElement] {
        let subtitles = display.streams.filter { $0.type == .subtitle }
        let audio = display.streams.filter { $0.type == .audio }
        func subtitle(_ title: String, _ index: Int?) -> UIAction {
            row(title, on: index == display.subtitleIndex) { if index != display.subtitleIndex { model.select(subtitle: index) } }
        }
        var subtitleRows: [UIMenuElement] = [subtitle("Off", nil)]
            + subtitles.map { subtitle(TrackLabels.label($0, among: subtitles), $0.index) }
        if model.allowsSubtitleSearch { subtitleRows.append(row(SubtitleSearch.menuTitle, searchSubtitles)) }
        var audioRows: [UIMenuElement] = audio.map { stream in
            row(TrackLabels.label(stream, among: audio), on: stream.index == display.audioIndex) {
                if stream.index != display.audioIndex { model.select(audio: stream.index) }
            }
        }
        if model.engineKind == .mpv {
            audioRows.append(delayMenu("Audio Delay", in: menu, offset: \.audioOffset, by: SubtitleSync.audioStep, set: model.setAudioOffset))
        }
        let speeds = UIMenu(title: "Speed", subtitle: PlaybackClock.speedLabel(model.speed), children: PlayerSessionRules.speeds.map { speed in
            row(PlaybackClock.speedLabel(speed), on: speed == model.speed) { model.setSpeed(speed) }
        })
        // A submenu can't be dimmed; its row stands in for it with no subtitle to delay.
        let delay = display.subtitleIndex == nil
            ? UIAction(title: "Subtitle Delay", subtitle: SubtitleSync.label(model.subtitleOffset), attributes: .disabled) { _ in }
            : delayMenu("Subtitle Delay", in: menu, offset: \.subtitleOffset, by: SubtitleSync.step, set: model.setSubtitleOffset)
        return [UIMenu(title: "Subtitles", options: .displayInline, children: subtitleRows),
            UIMenu(title: "Audio", options: .displayInline, children: audioRows),
            UIMenu(options: .displayInline, children: [speeds, delay, subtitleLayoutMenu])]
    }

    /// A row of a player menu. Whatever is picked, someone is watching.
    private func row(_ title: String, detail: String? = nil, symbol: String? = nil, on: Bool = false, _ act: @escaping () -> Void) -> UIAction {
        UIAction(title: title, subtitle: detail, image: symbol.flatMap { UIImage(systemName: $0) }, state: on ? .on : .off) { _ in
            model.session.noteInput()
            act()
        }
    }

    private func delayMenu(
        _ title: String, in menu: PlayerMenu.Holder, offset: KeyPath<TouchPlayerModel, Double>, by length: Double,
        set: @escaping (Double) -> Void
    ) -> UIMenu {
        let current = model[keyPath: offset]
        // The menu stays open for the next step, with every row in its place: Reset came in only once there was a delay
        // and pushed the others up, so a second tap on Later took the delay away again.
        func to(_ title: String, _ next: Double) -> UIAction {
            let action = row(title) {
                guard next != model[keyPath: offset] else { return }
                set(next)
                delayAtZero = next == 0
                delaySteps += 1
                menu.refresh()
            }
            action.attributes = next == current ? [.keepsMenuPresented, .disabled] : .keepsMenuPresented
            return action
        }
        return UIMenu(title: title, subtitle: SubtitleSync.label(current), identifier: .init(title), children: [
            to("Earlier", SubtitleSync.stepped(current, by: -1, step: length)), to("Later", SubtitleSync.stepped(current, by: 1, step: length)),
            to("Reset", 0),
        ])
    }

    private var subtitleLayoutMenu: UIMenu {
        let size = SubtitleStyle(data: subtitleStyle)?.size
        func style(_ style: SubtitleStyle?) {
            subtitleStyle = style?.data
            model.setSubtitleStyle(style)
        }
        let sizes = SubtitleStyle.Size.allCases.map { choice in
            row(choice.title, on: choice == size) {
                style(SettingsChoices.change(SubtitleStyle(data: subtitleStyle), system: .system()) { $0.size = choice })
            }
        }
        let positions = [("Bottom", 0.05), ("Raised", 0.15), ("Middle", 0.4)].map { title, value in
            row(title, on: value == subtitlePosition) { subtitlePosition = value; model.updateSubtitleLayout() }
        }
        return UIMenu(title: "Size and Position", children: [
            UIMenu(title: "Size", options: .displayInline, children: [row("Follow System", on: size == nil) { style(nil) }] + sizes),
            UIMenu(title: "Position", options: .displayInline, children: positions),
        ])
    }

    private var topBar: some View {
        let hidesTrailing = !usesPadBars && panel == .episodes
        return HStack(alignment: .center, spacing: 12) {
            PlayerTitleBar(
                title: model.live?.title ?? model.title, line: model.live?.line.map { ("", $0) } ?? model.episodeLine,
                close: close)
            Spacer(minLength: 12)
            GlassEffectContainer(spacing: 13) {
                HStack(spacing: 12) { topRight }
            }
            .opacity(hidesTrailing ? 0 : 1)
            .allowsHitTesting(!hidesTrailing)
            .accessibilityHidden(hidesTrailing)
            .frame(minWidth: hidesTrailing ? max(0, episodesWidth - side) : 0, alignment: .trailing)
        }
        // A resized iPad window draws its own controls in that corner, over the content: Back moves clear of them.
        .containerCornerOffset(UIDevice.current.userInterfaceIdiom == .pad ? .leading : [], sizeToFit: true)
    }

    private var topRight: some View {
        let offersPiP = model.offersPictureInPicture(supported: surface == nil || AVPictureInPictureController.isPictureInPictureSupported())
            && surface?.sampleUnavailable != true
        let canStartPiP = surface?.canPictureInPicture ?? self.canStartPiP ?? true
        return Group {
            // No Mute button (the owner's call): the hardware buttons set the level.
            RoutePicker(active: external, video: model.airPlaysVideo)
                .frame(width: 44, height: 44)
                .background(external ? .white : .clear, in: .circle)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityShowsLargeContentViewer { Label("AirPlay", systemImage: "airplay.video") }
            if offersPiP {
                Button { surface?.togglePictureInPicture() } label: {
                    Image(systemName: "pip.enter").font(.body.weight(.semibold)).foregroundStyle(.white).frame(width: 44, height: 44)
                }
                .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .circle)
                .disabled(!canStartPiP).opacity(canStartPiP ? 1 : 0.4)
                .accessibilityLabel("Picture in Picture")
                .accessibilityShowsLargeContentViewer { Label("Picture in Picture", systemImage: "pip.enter") }
                    .glassEffectID("pip", in: topGlass)
                    .glassEffectTransition(reduceMotion ? .identity : .matchedGeometry)
                    .transition(.opacity)
            }
            more.touchOptions(isPresented: $showingDevices, content: deviceOptions)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .animation(reduceMotion ? TouchMotion.easeOut(0.2) : TouchMotion.toggle, value: offersPiP)
    }

    /// More is the system's pull-down (HIG pull-down buttons): Quality, Chapters and Sleep Timer are pickers in it,
    /// which bring their own checkmarks, haptics and dismissal. Zoom is a pinch, so it isn't here (its VoiceOver action
    /// is on the player; on iPad, Fill Screen is in the View menu).
    private var more: some View {
        // The controls stay while the menu is open.
        PlayerMenu(symbol: "ellipsis", open: { pin($0, .menu) }) { [self] _ in moreRows }
            .frame(width: 44, height: 44)
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel("More")
            .accessibilityShowsLargeContentViewer { Label("More", systemImage: "ellipsis") }
    }

    private var moreRows: [UIMenuElement] {
        let movie = model.item.type == .movie
        let timer = model.session.sleepTimer?.choice
        let choices = SleepTimer.choices(live: model.isLive)
        let timerOff = row("Off", on: timer == nil) { model.session.setSleepTimer(nil) }
        let times = choices.map { choice in
            row(choice.title(movie: movie), on: choice == timer) { model.session.setSleepTimer(choice) }
        }
        let timers = [timerOff] + times
        // A downloaded copy plays as it was saved: no Quality to pick, so none shown.
        let quality = !model.allowsQualityChange ? [] : [UIMenu(title: "Quality", image: UIImage(systemName: "4k.tv"),
            children: model.qualityRows.map { choice in
                row(choice.title, detail: choice.quality == .original ? model.copy.source.bitrate.map(KeepUpOffer.bitrateLabel) : nil,
                    on: choice.quality == model.checkedQuality) { Task { await model.chooseQuality(choice.quality) } }
            })]
        // By name, the one playing ticked: picked again, it goes back to its start.
        let chapters = model.chapters.enumerated().map { index, chapter in
            row(chapter.name, detail: PlaybackClock.text(chapter.start), on: index == model.currentChapter) {
                model.seek(to: chapter.start)
            }
        }
        let chapterMenu = chapters.isEmpty ? []
            : [UIMenu(title: "Chapters", image: UIImage(systemName: "list.bullet"), children: chapters)]
        return (model.isLive ? [] : [row("Play On…", symbol: "play.tv", showDevices)]) + quality + chapterMenu + [
            UIMenu(title: "Sleep Timer", subtitle: model.session.sleepLabel(movie: movie), image: UIImage(systemName: "moon.zzz"), children: timers),
            row("Lock Screen", symbol: "lock", lockScreen),
            row("Playback Info", symbol: "info.circle", showPlaybackInfo),
        ]
    }

    /// `compact`: the iPad's bar, with the three closer and smaller.
    private func transport(compact: Bool) -> some View {
        HStack(spacing: compact ? 20 : 64) {
            if !model.isLive { skip(back: true, compact: compact) }
            // The glyph, the haptic and the player all answer in the same frame; the glyph swaps with no animation.
            Button {
                pressed += 1
                model.togglePlayback()
            } label: {
                Image(systemName: display.showsPlaying ? "pause.fill" : "play.fill").font(.largeTitle).imageScale(compact ? .medium : .large)
                    .opacity(PlayerSpinner.showsPlayPause(inSeparateBar: compact, loading: showsLoading) ? 1 : 0)
                    .contentTransition(.identity)
                    .transaction { $0.animation = nil }
                    .frame(width: 64, height: 64).contentShape(.hoverEffect, .circle).hoverEffect(.highlight)
            }
            .accessibilityLabel(display.showsPlaying ? "Pause" : "Play")
            .accessibilityShowsLargeContentViewer {
                Label(display.showsPlaying ? "Pause" : "Play", systemImage: display.showsPlaying ? "pause.fill" : "play.fill")
            }
            if !model.isLive { skip(back: false, compact: compact) }
        }
        // Bare symbols over the picture, as the system player draws them.
        .buttonStyle(.borderless)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.3), radius: 8)
    }

    private func skip(back: Bool, compact: Bool) -> some View {
        let symbol = Self.skipSymbol(back: back, step: Int(seekStep))
        let label: LocalizedStringKey = back ? "Back \(Int(seekStep)) seconds" : "Forward \(Int(seekStep)) seconds"
        return Button {
            stepped += 1
            model.seek(by: back ? -seekStep : seekStep)
        } label: {
            Image(systemName: symbol).font(compact ? .title2 : .title)
                .frame(width: 56, height: 56).contentShape(.hoverEffect, .circle).hoverEffect(.highlight)
        }
        .accessibilityLabel(label)
        .accessibilityShowsLargeContentViewer { Label(label, systemImage: symbol) }
    }

    /// "gobackward.10": SF Symbols draws the steps Settings offers; any other has the plain arrow.
    static func skipSymbol(back: Bool, step: Int) -> String {
        let base = back ? "gobackward" : "goforward"
        return [5, 10, 15, 30, 45, 60, 75, 90].contains(step) ? "\(base).\(step)" : base
    }
}

/// Back and the title, in one place while the title opens and once it plays.
struct PlayerTitleBar: View {
    let title: String
    var line: (code: String, name: String)?
    let close: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            // Back, as a pushed page's: the player leaves the way it came (a swipe down does too).
            // The same 44 pt glass circle as the player's other top buttons.
            PlayerBarButton(symbol: "chevron.backward", label: "Back", glass: true, action: close)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).lineLimit(1).minimumScaleFactor(0.5)
                if let line {
                    // A TV channel's has no code, only its name.
                    (line.code.isEmpty
                        ? Text(line.name)
                        : Text("\(Text(line.code).foregroundStyle(.overArtworkSecondary))  \(line.name)"))
                        .font(.subheadline).lineLimit(1).minimumScaleFactor(0.5)
                }
            }
            .foregroundStyle(.white)
            .accessibilityElement(children: .combine)
        }
    }
}

/// The iPad's bars above and below the picture (`Pad-Player.png`).
enum PadPlayerBars {
    static let top: CGFloat = 60
    /// Over the top buttons. None on the iPad, where Back then stands where a page's does, in line with a window's own.
    @MainActor static var buttonsTop: CGFloat { UIDevice.current.userInterfaceIdiom == .pad ? 0 : 16 }
    static let bottom: CGFloat = 80
}

extension View {
    @ViewBuilder func barGlass(_ on: Bool) -> some View {
        if on { glassEffect(.regular.interactive(), in: .circle) } else { self }
    }
}

/// A pull-down of the player's own controls. UIKit's, because it says when it opens and closes: SwiftUI's `Menu` tells
/// only through its rows' `onAppear` and `onDisappear`, which on iOS 27 came and went while the menu stood open and not at
/// all when a row was picked, so the controls faded under it or never left. And its rows are made once, as it opens:
/// a `Menu` made over by what plays scrolled back to its top and folded its submenus.
struct PlayerMenu: UIViewRepresentable {
    let symbol: String
    /// The iPad's bare symbol in its bar, a step larger than one in a glass circle.
    var title = false
    let open: (Bool) -> Void
    let rows: (Holder) -> [UIMenuElement]

    final class Holder: UIButton {
        var open: (Bool) -> Void = { _ in }
        var rows: (Holder) -> [UIMenuElement] = { _ in [] }

        override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint)
            -> UIContextMenuConfiguration? {
            menu = UIMenu(children: rows(self))
            return super.contextMenuInteraction(interaction, configurationForMenuAtLocation: location)
        }
        override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willDisplayMenuFor configuration: UIContextMenuConfiguration,
            animator: (any UIContextMenuInteractionAnimating)?) {
            super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
            open(true)
        }
        override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration,
            animator: (any UIContextMenuInteractionAnimating)?) {
            super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
            open(false)
        }

        /// The open menu with its values as they are now: a delay's rows stay up between steps.
        func refresh() {
            let now = UIMenu(children: rows(self))
            func find(_ id: UIMenu.Identifier, in menu: UIMenu) -> UIMenu? {
                menu.identifier == id ? menu : menu.children.lazy.compactMap { ($0 as? UIMenu).flatMap { find(id, in: $0) } }.first
            }
            contextMenuInteraction?.updateVisibleMenu { find($0.identifier, in: now) ?? now }
        }
    }

    func makeUIView(context: Context) -> Holder {
        let button = Holder(type: .system)
        button.tintColor = .white
        button.showsMenuAsPrimaryAction = true
        button.preferredMenuElementOrder = .fixed
        button.isPointerInteractionEnabled = true
        button.menu = UIMenu()
        return button
    }

    func updateUIView(_ button: Holder, context: Context) {
        (button.open, button.rows) = (open, rows)
        // No larger than the player's other buttons: it outgrows its circle.
        let size = UITraitCollection(preferredContentSizeCategory: .init(min(context.environment.dynamicTypeSize, .xxxLarge)))
        let font = UIImage.SymbolConfiguration(
            pointSize: UIFont.preferredFont(forTextStyle: title ? .title3 : .body, compatibleWith: size).pointSize,
            weight: title ? .regular : .semibold)
        button.setImage(UIImage(systemName: symbol, withConfiguration: font), for: .normal)
    }
}

/// The keys of a keyboard, heard by a view of the player's own that types nothing. SwiftUI's `focusable` had iOS raise its
/// keyboard over the film with every menu, and its shortcuts lose the arrows and Escape to the iPad's focus system, which
/// `wantsPriorityOverSystemBehavior` wins back.
struct PlayerKeys: UIViewRepresentable {
    struct Key {
        let input: String
        let held: UIKeyModifierFlags
        let act: () -> Void
        init(_ input: String, _ held: UIKeyModifierFlags = [], act: @escaping () -> Void) {
            (self.input, self.held, self.act) = (input, held, act)
        }
    }
    let keys: [Key]

    final class Listener: UIView {
        var keys: [Key] = []
        override var canBecomeFirstResponder: Bool { true }
        /// Nothing where the on-screen keyboard would be: as a menu opens, iOS 27.2 shows one for whatever has the keys.
        override var inputView: UIView? { nothing }
        private let nothing = UIView()
        override var keyCommands: [UIKeyCommand]? {
            keys.enumerated().map { index, key in
                let command = UIKeyCommand(action: #selector(press), input: key.input, modifierFlags: key.held, propertyList: index)
                command.wantsPriorityOverSystemBehavior = true
                return command
            }
        }
        @objc private func press(_ command: UIKeyCommand) {
            if let index = command.propertyList as? Int, keys.indices.contains(index) { keys[index].act() }
        }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            listen()
        }
        /// Again after a sheet or an alert, which take the keys while they are up.
        func listen() { if window != nil, !isFirstResponder { becomeFirstResponder() } }
    }

    func makeUIView(context: Context) -> Listener { Listener() }
    func updateUIView(_ view: Listener, context: Context) {
        view.keys = keys
        if view.window?.rootViewController?.presentedViewController?.presentedViewController == nil { view.listen() }
    }
}

struct PlayerBarButton: View {
    let symbol: String
    let label: String
    /// A selected button can close its panel.
    var selected = false
    /// Over the picture (iPhone) the button is a glass circle, as the top row's are; on the iPad's bar it is bare.
    var glass = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(glass ? .body.weight(.semibold) : .title3).foregroundStyle(.white).frame(width: 44, height: 44)
                .background(.fill.secondary.opacity(selected ? 1 : 0), in: .circle)
                .barGlass(glass)
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .buttonStyle(.borderless).hoverEffect(.highlight)
        .accessibilityLabel(label)
        .accessibilityShowsLargeContentViewer { Label(label, systemImage: symbol) }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

/// The timeline: played, loaded and to come, with a gap at each chapter, and the times under it. Held, it follows the
/// finger and raises the scene there with its chapter's name; the seek lands on letting go.
struct PhoneTimeline: View {
    let model: TouchPlayerModel
    let display: any PhonePlaybackReading
    @Binding var scrub: Double?
    var scrubbingAt: Double?
    /// The skip buttons' step, so VoiceOver's swipe moves as far as they do.
    let seekStep: Double
    let shown: Bool
    let pin: (Bool) -> Void
    /// Where the clock and the loaded part stood as the controls went. Most of a film plays with them hidden, and the
    /// timeline was drawn anew up to ten times a second all the while.
    @State private var left: (time: Double, buffered: Double)?
    @State private var detents = ScrubDetents()
    @State private var markFeedback = 0
    @State private var edgeFeedback = 0
    @GestureState private var dragging = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var still: (time: Double, buffered: Double)? { shown ? nil : left }
    private var at: Double { scrub ?? scrubbingAt ?? still?.time ?? display.time }
    /// The touch band (HIG: 44 pt), with the 5 pt track drawn in its middle.
    private static let band: CGFloat = 44
    /// How far the band reaches past the 24 pt the timeline takes in the layout, above and below.
    private static let overhang: CGFloat = 10

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { geometry in
                let width = geometry.size.width
                let held = scrub != nil || scrubbingAt != nil
                let duration = max(display.duration, 1)
                let x = width * min(max(at / duration, 0), 1)
                ZStack(alignment: .leading) {
                    Capsule().fill(.fill.tertiary).frame(height: 5)
                    Capsule().fill(.fill).frame(
                        width: width * min(max((still?.buffered ?? display.buffered) / duration, 0), 1), height: 5)
                    Capsule().fill(.white).frame(width: x, height: 5)
                    ForEach(display.chapterStarts.filter { $0 < duration }, id: \.self) { start in
                        Rectangle().fill(.black.opacity(0.55)).frame(width: 2, height: 5).offset(x: width * start / duration - 1)
                    }
                    Circle().fill(.white).frame(width: held ? 22 : 16, height: held ? 22 : 16)
                        .shadow(color: .black.opacity(0.3), radius: 3)
                        .offset(x: x - (held ? 11 : 8))
                }
                .animation(reduceMotion ? nil : TouchMotion.press, value: held)
                .frame(height: Self.band)
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
                .overlay(alignment: .bottom) {
                    if held {
                        let previewWidth = min(width, 220)
                        ScenePreview(model: model, display: display, at: at).frame(width: previewWidth).fixedSize(horizontal: false, vertical: true)
                            .offset(x: PlayerPictureGeometry.previewOffset(at: x, timelineWidth: width, previewWidth: previewWidth),
                                y: -Self.band - 3)
                            .transition(.opacity)
                            .allowsHitTesting(false)
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($dragging) { _, active, _ in active = true }
                        .onChanged { drag in
                            guard width > 0 else { return }
                            if scrub == nil { pin(true); model.scrubbing = true }
                            let next = min(max(drag.location.x / width, 0), 1) * duration
                            let mark = detents.position(next, duration: duration, width: width, chapters: display.chapterStarts)
                            if mark.tap {
                                if ScrubDetents.isEdge(mark.value, duration: duration) { edgeFeedback += 1 } else { markFeedback += 1 }
                            }
                            scrub = mark.value
                        }
                        .onEnded { _ in finishScrub(at: scrub) }
                )
            }
            // A finger's 44 pt to grab, laid out in the 24 the bar always had: the band reaches over the times and
            // under the buttons above, which stay on top where the two meet.
            .frame(height: Self.band)
            .padding(.vertical, -Self.overhang)
            HStack {
                Text(PlaybackClock.text(at))
                Spacer()
                Text("\u{2212}" + PlaybackClock.text(max(display.duration - at, 0)))
            }
            .font(.footnote.monospacedDigit())
            .foregroundStyle(.overArtworkSecondary)
            .allowsHitTesting(false)
        }
        .onChange(of: dragging) { _, active in if !active { finishScrub(at: nil) } }
        .onDisappear { finishScrub(at: nil) }
        .onChange(of: shown, initial: true) { _, shown in left = shown ? nil : (display.time, display.buffered) }
        // Shown again, it is where the film is by now, and doesn't slide there as the controls fade in.
        .animation(nil, value: shown)
        // A chapter ticks; either end stops hard.
        .touchHaptic(.selection, trigger: markFeedback)
        .touchHaptic(.impact(flexibility: .rigid), trigger: edgeFeedback)
        .accessibilityElement()
        .accessibilityLabel("Timeline")
        .accessibilityValue("\(PlaybackClock.text(at)) of \(PlaybackClock.text(display.duration))")
        .accessibilityAdjustableAction { direction in
            model.seek(by: direction == .increment ? seekStep : -seekStep)
        }
    }

    private func finishScrub(at target: Double?) {
        guard scrub != nil else { return }
        model.finishTimelineScrub(at: target)
        scrub = nil
        detents = ScrubDetents()
        pin(false)
    }
}

/// A TV channel's place for the timeline, in the same room: how far the program has got with its start and end, and LIVE
/// at the line's end, or the way back there. LIVE has the button's width, and the times their line without a guide:
/// nothing moves as one takes the other's place.
struct PhoneLiveLine: View {
    let live: LivePlayback
    let goLive: () -> Void
    @State private var pressed = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.everyMinute) { _ in
            let now = Date.now
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 6) {
                    ProgressCapsule(fraction: live.program?.fraction(at: now) ?? 0).frame(height: 24)
                    HStack {
                        Text(live.program.map { LiveWords.time($0.start) } ?? " ")
                        Spacer()
                        Text(live.program.map { LiveWords.time($0.end) } ?? " ")
                    }
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.overArtworkSecondary)
                    .lineLimit(1).minimumScaleFactor(0.5)
                }
                .opacity(live.program == nil ? 0 : 1)
                .accessibilityHidden(true)
                ZStack(alignment: .trailing) {
                    label.hidden()
                    if live.isBehind {
                        Button {
                            pressed += 1
                            goLive()
                        } label: {
                            label.glassEffect(.regular.interactive(), in: .capsule)
                                .frame(minHeight: 44).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityShowsLargeContentViewer { Text("Go to Live") }
                        .transition(.opacity)
                    } else if live.isShown {
                        Text("LIVE").accessibilityHidden(true).transition(.opacity)
                    }
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                // On the thin line's middle, reaching over it as the timeline's touch band does.
                .frame(height: 24)
            }
            .background {
                Color.clear.accessibilityElement().accessibilityLabel(live.spoken(at: now))
            }
        }
        .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: live.isBehind)
        .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: live.isShown)
        .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: live.program == nil)
        .touchHaptic(.impact(weight: .light), trigger: pressed)
    }

    private var label: some View {
        Text("Go to Live").lineLimit(1).fixedSize().padding(.horizontal, 12).frame(height: 32)
    }
}

/// The scene under the finger, its chapter and its time, over the timeline.
struct ScenePreview: View {
    let model: TouchPlayerModel
    let display: any PhonePlaybackReading
    let at: Double

    var body: some View {
        VStack(spacing: 6) {
            if let frame = model.extras.trickplay?.frame(at: at) {
                thumbnail(frame)
                    .frame(maxWidth: PlayerPictureGeometry.thumbnailPreviewWidth).frame(height: 108)
                    .clipShape(.rect(cornerRadius: Artwork.cornerRadius))
                    .overlay { RoundedRectangle(cornerRadius: Artwork.cornerRadius).strokeBorder(.white.opacity(0.25), lineWidth: 1) }
                    .shadow(color: .black.opacity(0.4), radius: 10)
            }
            if let name = display.chapterName(at: at) {
                Text(name).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
            }
            Text(PlaybackClock.text(at)).font(.footnote.monospacedDigit()).foregroundStyle(.overArtworkSecondary)
        }
    }

    @ViewBuilder private func thumbnail(_ frame: (sheet: Int, rect: CGRect)) -> some View {
        if let sheet = model.extras.sheets[frame.sheet], let tile = sheet.cropping(to: frame.rect) {
            Image(decorative: tile, scale: 1).resizable().scaledToFill()
        } else {
            Rectangle().fill(.fill.tertiary).task(id: frame.sheet) { model.extras.loadSheet(frame.sheet) }
        }
    }
}

// MARK: - Pills

/// "Skip Intro", "Skip Recap": white, bottom right, for as long as the segment plays. Counting down, a ring after the
/// title fills over the seconds left, the seconds inside it, as the Mac's (owner, 2026-12-06).
struct SkipCapsule: View {
    let kind: MediaSegment.Kind
    let left: Double?
    let skip: () -> Void

    var body: some View {
        Button(action: skip) {
            HStack(spacing: 8) {
                Text(SkipLabels.title(kind))
                if let left {
                    ZStack {
                        Circle().stroke(.black.opacity(0.2), lineWidth: 2)
                        Circle().trim(from: 0, to: 1 - left / SkipOffers.countdown)
                            .stroke(.black.opacity(0.75), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .animation(.linear(duration: 0.25), value: left)
                        Text("\(Int(left.rounded(.up)))").font(.system(size: 10, weight: .semibold).monospacedDigit())
                    }
                    .frame(width: 20, height: 20)
                    // The button's value says the seconds.
                    .accessibilityHidden(true)
                }
            }
            .font(.subheadline.weight(.semibold))
        }
        .primaryButton(floating: true).controlSize(.large)
        .accessibilityValue(SkipLabels.countdownValue(left))
        .onChange(of: kind, initial: true) { _, kind in AccessibilityNotification.Announcement(SkipLabels.title(kind)).post() }
    }
}

/// "Intro skipped" with Watch Intro, top right for 5 s after a skip (`Player-Skipped.png`).
struct SkippedPill: View {
    let kind: MediaSegment.Kind
    let watch: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Label(SkipLabels.skipped(kind), systemImage: "forward.end.fill")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.overArtworkSecondary)
            Button(SkipLabels.watch(kind), action: watch)
                .font(.subheadline)
                .secondaryButton(floating: true)
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .frame(minHeight: 48)
        .glassEffect(.regular, in: .capsule)
        .onChange(of: kind, initial: true) { _, kind in AccessibilityNotification.Announcement(SkipLabels.skipped(kind)).post() }
    }
}

/// The original back on offer after the quality was lowered, where "Intro skipped" comes. It leaves by itself after
/// 15 s, as the Mac's card does, and 20 s with VoiceOver.
struct KeepUpPill: View {
    let offer: KeepUpOffer
    let take: () -> Void
    let close: () -> Void
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    var body: some View {
        HStack(spacing: 10) {
            Label(offer.text, systemImage: offer.symbol)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.overArtworkSecondary)
            Button(offer.button, action: take)
                .font(.subheadline)
                .secondaryButton(floating: true)
            Button("Close", systemImage: "xmark", action: close)
                .labelStyle(.iconOnly)
                .circleButton(floating: true)
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .frame(minHeight: 48)
        .glassEffect(.regular, in: .capsule)
        .onAppear { AccessibilityNotification.Announcement(offer.text).post() }
        .task {
            do { try await Task.sleep(for: .seconds(voiceOver ? 20 : 15)) } catch { return }
            close()
        }
    }
}

/// The quiet hint under a double tap: the arrow, and the seconds counting up on that side (`Player-DoubleTap.png`).
struct SkipHint: View {
    let run: SeekRun
    let forward: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: forward ? "goforward" : "gobackward")
                .font(.title2.weight(.medium))
                .frame(width: 52, height: 52)
                .glassEffect(.regular, in: .circle)
            Text(run.phrase)
                .font(.subheadline.weight(.semibold))
                .contentTransition(.numericText(value: abs(run.seconds)))
                .animation(reduceMotion ? nil : TouchMotion.easeOut(0.15), value: run.seconds)
        }
        .foregroundStyle(.white)
    }
}

/// "2×", "Fill Screen": top centre for a moment.
struct PlayerNotice: View {
    let symbol: String?
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol) }
            Text(text)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .frame(minHeight: 36)
        .glassEffect(.regular, in: .capsule)
        .onChange(of: text, initial: true) { _, text in AccessibilityNotification.Announcement(text).post() }
    }
}

/// Brightness on the left, volume on the right, as a drag sets them (`Player-Drag.png`).
struct LevelBar: View {
    let target: PlayerGestures.DragTarget
    let value: Double

    /// The shape of Control Center's brightness and volume sliders: a glass capsule that fills from the bottom, its
    /// symbol inside and drawn to the level.
    var body: some View {
        let height: CGFloat = 148
        ZStack(alignment: .bottom) {
            Rectangle().fill(.white).frame(height: height * value)
            Image(systemName: target == .brightness ? "sun.max.fill" : value == 0 ? "speaker.slash.fill" : "speaker.wave.3.fill",
                variableValue: value)
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .blendMode(.difference)
                .padding(.bottom, 14)
        }
        .frame(width: 46, height: height, alignment: .bottom)
        .compositingGroup()
        .clipShape(.capsule)
        .glassEffect(.regular, in: .capsule)
    }
}

/// AirPlay showing the picture on another screen (`Player-AirPlay.png`).
struct AirPlayPlaceholder: View {
    let device: String
    /// An iPad's cable to a display, not AirPlay.
    var cable = false
    var centred = false

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: cable ? "tv" : "airplayvideo").font(.largeTitle.weight(.light)).imageScale(.large).foregroundStyle(.white.opacity(0.75))
            Text(cable ? "External Display" : "AirPlay").font(.headline).foregroundStyle(.primary)
            Text(cable ? "Playing on the connected display" : "Playing on \(device)").font(.subheadline).foregroundStyle(.white.opacity(0.75))
        }
        .padding(.top, centred ? 0 : 82)
        .frame(maxHeight: .infinity, alignment: centred ? .center : .top)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Subtitles

/// Where the picture sits on the screen: fitted, or filling it. Subtitles go on the part that shows and are sized by the
/// fitted picture, so Fill Screen never changes their size.
enum PhonePicture {
    static func rect(in size: CGSize, video: CGSize, fills: Bool) -> CGRect {
        let video = video.width > 0 && video.height > 0 ? video : CGSize(width: 16, height: 9)
        let scale = fills ? max(size.width / video.width, size.height / video.height) : min(size.width / video.width, size.height / video.height)
        let shown = CGSize(width: video.width * scale, height: video.height * scale)
        return CGRect(x: (size.width - shown.width) / 2, y: (size.height - shown.height) / 2, width: shown.width, height: shown.height)
            .intersection(CGRect(origin: .zero, size: size))
    }

    /// How far up the lines at the bottom go: Settings' position, or clear of what covers the screen's foot.
    static func lift(_ picture: CGRect, in size: CGSize, position: Double, clearing: CGFloat) -> CGFloat {
        max(picture.height * (position - 0.05), PlayerGestures.subtitleLift(spaceBelow: size.height - picture.maxY, clearing: clearing))
    }
}

/// Text subtitles as the Mac draws them, in Settings' style, near the bottom of the picture; moved up clear of the
/// controls while they show.
struct PhoneSubtitleLines: View {
    let cues: [SubtitleCue]
    let video: CGSize
    let fills: Bool
    let clearing: CGFloat
    @AppStorage(Preferences.Key.subtitlePosition.rawValue) private var subtitlePosition = Preferences.Default.subtitlePosition
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(Preferences.Key.subtitleStyle.rawValue) private var styleData: Data?
    @State private var systemStyle: SubtitleStyle?

    var body: some View {
        GeometryReader { geometry in
            let picture = PhonePicture.rect(in: geometry.size, video: video, fills: fills)
            let height = PhonePicture.rect(in: geometry.size, video: video, fills: false).height
            let style = SubtitleStyle(data: styleData) ?? systemStyle
            let shown = cues.map { $0.styled(style) }
            ZStack {
                lines(shown.filter(\.top), height: height).frame(maxHeight: .infinity, alignment: .top)
                lines(shown.filter { !$0.top }, height: height).frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, PhonePicture.lift(picture, in: geometry.size, position: subtitlePosition, clearing: clearing))
            }
            .padding(.vertical, picture.height * 0.05)
            .frame(width: picture.width, height: picture.height)
            .position(x: picture.midX, y: picture.midY)
        }
        .animation(reduceMotion ? nil : TouchMotion.move, value: clearing)
        .onChange(of: scenePhase, initial: true) { _, _ in systemStyle = .system() }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func lines(_ cues: [SubtitleCue], height: CGFloat) -> some View {
        VStack(spacing: 4) {
            ForEach(cues) { cue in
                let points = SubtitleLook.touchPoints(size: cue.size, pictureHeight: height, custom: styleData != nil)
                ZStack {
                    if cue.outlined {
                        let w = max(points * 0.045, 1)
                        ForEach(0..<8, id: \.self) { n in
                            let angle = Double(n) * .pi / 4
                            Text(cue.text).foregroundStyle(.black).offset(x: w * cos(angle), y: w * sin(angle))
                        }
                    }
                    Text(cue.text).foregroundStyle(Self.color(cue.color))
                }
                .font(cue.font.map { Font($0.ctFont(size: points)) } ?? .system(size: points, weight: .semibold))
                .multilineTextAlignment(.center)
                .shadow(color: .black.opacity(cue.shadowed ? 0.9 : 0), radius: points * 0.06, y: points * 0.04)
                .padding(.horizontal, points * 0.4)
                .padding(.vertical, points * 0.12)
                .background(Self.color(cue.background), in: .rect(cornerRadius: 6))
            }
        }
        .frame(maxWidth: .infinity)
    }

    static func color(_ argb: [Double]) -> Color {
        argb.count == 4 ? Color(.sRGB, red: argb[1], green: argb[2], blue: argb[3], opacity: argb[0]) : .white
    }
}

/// Picture subtitles (PGS) over the picture, on the player's clock; moved as the text ones are.
struct PhonePGSLines: View {
    let model: TouchPlayerModel
    let fills: Bool
    let clearing: CGFloat
    @AppStorage(Preferences.Key.subtitlePosition.rawValue) private var subtitlePosition = Preferences.Default.subtitlePosition
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var images = PGSImageCache()

    var body: some View {
        GeometryReader { geometry in lines(size: geometry.size) }
            .animation(reduceMotion ? nil : TouchMotion.move, value: clearing)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func lines(size: CGSize) -> some View {
        let sets = model.extras.pgs
        // With no lines the clock isn't read, or each of its ticks would come here.
        let time = sets.isEmpty ? 0 : model.time - model.subtitleOffset
        let picture = PhonePicture.rect(in: size, video: model.videoSize, fills: fills)
        let height = PhonePicture.rect(in: size, video: model.videoSize, fills: false).height
        let lift = PhonePicture.lift(picture, in: size, position: subtitlePosition, clearing: clearing)
        return ZStack(alignment: .topLeading) {
            if let at = sets.lastIndex(where: { $0.start <= time }), sets[at].end.map({ time < $0 }) ?? true {
                ForEach(Array(sets[at].images.enumerated()), id: \.offset) { n, image in
                    if let bitmap = images.image(set: at, index: n, image) {
                        let frame = sets[at].frame(of: image, on: picture, fitted: height, lift: lift)
                        Image(decorative: bitmap, scale: 1).resizable().interpolation(.high)
                            .frame(width: frame.width, height: frame.height).position(x: frame.midX, y: frame.midY)
                    }
                }
            }
        }
        .frame(width: size.width, height: size.height)
    }
}
#endif
