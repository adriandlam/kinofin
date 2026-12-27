import AVKit
import KinofinKit
import KinofinModels
import SwiftUI

/// The player over the whole window: the video on black, the glass controls over it, a spinner while it buffers.
/// The controls and the pointer fade after 3 s still; a double-click toggles full screen. Esc leaves full screen,
/// then closes; F toggles full screen; Space plays and pauses.
struct PlayerView: View {
    @State private var model: PlayerModel
    @State private var controls: ControlsVisibility
    @State private var host = PlayerLayerHost()
    @State private var panel: PlayerPanel?
    /// The pointer rests on the controls' bars (`restsOnControls`), so they stay.
    @State private var overControls = false
    @State private var size = CGSize.zero
    @State private var fullScreen = false
    /// The key monitor that keeps Space for play and pause (`spacePlays`).
    @State private var spaceKey: Any?
    @State private var showInfo = false
    @State private var showSubtitleSearch = false
    @State private var nowPlaying = NowPlaying()
    @AppStorage(Preferences.Key.floatOnTop.rawValue) private var floatOnTop = Preferences.Default.floatOnTop
    @AppStorage(Preferences.Key.subtitleStyle.rawValue) private var subtitleStyle: Data?
    @AppStorage(Preferences.Key.nightAudio.rawValue) private var nightAudio = Preferences.Default.nightAudio
    @AppStorage(Preferences.Key.volumeBoost.rawValue) private var volumeBoost = Preferences.Default.volumeBoost
    let close: () -> Void
    /// Plays the next episode in this player's place.
    let playNext: (_ episode: BaseItem, _ fromStart: Bool, _ unattended: Int) -> Void
    /// Plays another copy of this title in this player's place, from a position, saying why.
    let fallBack: (PlayerModel.Fallback) -> Void
    @Environment(LibraryModel.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl

    init(
        model: PlayerModel, controls: ControlsVisibility = ControlsVisibility(), close: @escaping () -> Void,
        playNext: @escaping (BaseItem, Bool, Int) -> Void = { _, _, _ in },
        fallBack: @escaping (PlayerModel.Fallback) -> Void = { _ in }
    ) {
        _model = State(initialValue: model)
        _controls = State(initialValue: controls)
        self.close = close
        self.playNext = playNext
        self.fallBack = fallBack
    }

    var body: some View {
        // Two statements: as one chain it took the compiler 6 s in every build of this file, not half a second.
        let screen = ZStack {
            Color.black
            PlayerSurface(host: host, floats: floats)
                .onTapGesture(count: 2) { toggleFullScreen() }
                .gesture(MagnifyGesture().onChanged { host.pinch($0.magnification) }.onEnded { _ in host.endPinch() })
                // A click on the video puts an open panel away.
                .simultaneousGesture(TapGesture().onEnded {
                    if panel != nil { closePanel() }
                    // Since Big Sur a click shows a hidden pointer without a move (IINA works round FB11963121 too).
                    keepPointerHidden()
                })
            // Subtitles never animate: a line that changed as the spinner or a notice did took their fade.
            Group {
                PGSOverlay(model: model).id(model.subtitleIndex)
                TextSubtitleOverlay(model: model, host: host)
            }
            .transaction { $0.animation = nil }
            // Up Next dims the video; the card's ring is the only progress shown.
            Color.black.opacity(model.session.upNext == nil ? 0 : 0.4).allowsHitTesting(false)
            if model.showsSpinner {
                ProgressView().controlSize(.large).transition(.opacity)
            }
            PlayerControls(
                model: model, host: host, fullScreen: fullScreen, panel: $panel,
                seekStep: model.prefs.seekStep, close: back, toggleFullScreen: toggleFullScreen,
                shown: controls.shown && model.session.upNext == nil
            )
            .opacity(controls.shown && model.session.upNext == nil ? 1 : 0)
            .allowsHitTesting(controls.shown && model.session.upNext == nil)
            .animation(Motion.easeOut(controls.shown ? Motion.controlsIn : Motion.controlsOut), value: controls.shown)
            if let next = model.session.upNext {
                UpNextCard(
                    // The show's art for its own next episode (its still would spoil it); a playlist's next title, its own.
                    next: next, playing: model.item, art: (next.seriesID != nil && next.seriesID == model.item?.seriesID ? model.item : next)?.image(.backdrop, maxWidth: 288),
                    countdown: model.prefs.countdown,
                    counting: model.session.countingDown, asks: model.session.asksStillWatching, play: { model.session.play() },
                    cancel: { model.session.cancelUpNext() }
                )
                .padding(.trailing, PlayerControls.margin)
                .padding(.bottom, 48)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .transition(Motion.panel(reduceMotion: reduceMotion))
            }
            if let kind = model.session.skipped {
                SkipPill(kind: kind) { model.session.watchSkipped() }
                    .padding(.top, PlayerControls.top)
                    .padding(.trailing, PlayerControls.margin)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .transition(.opacity)
            }
            if case .offer(_, let kind) = model.session.offer, panel == nil {
                SkipButton(kind: kind, left: model.session.skipLeft) { model.session.takeOffer() }
                    .padding(.trailing, PlayerControls.margin)
                    .padding(.bottom, 140)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .transition(.opacity)
            }
            if let offer = model.keepUp, keepUpShows {
                KeepUpCard(offer: offer) { Task { await model.take(offer) } } close: { model.closeOffer() }
                    .padding(.top, PlayerControls.top)
                    .padding(.trailing, PlayerControls.margin)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .transition(.opacity)
            }
            if showInfo {
                let info = PlaybackInfoPanel(model: model)
                // Short windows can scroll Info within the same clearance as the bottom panels.
                ViewThatFits(in: .vertical) {
                    info.fixedSize(horizontal: false, vertical: true)
                    ScrollView { info }.fixedSize(horizontal: true, vertical: false)
                }
                .padding(.top, Self.infoTop(pill: model.session.skipped != nil, card: keepUpShows))
                .padding(.trailing, PlayerControls.margin)
                .padding(.bottom, PlayerControls.panelBottom)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .transition(.opacity)
            }
            if let notice = model.notice {
                NoticePill(text: notice)
                    .onChange(of: notice, initial: true) { AccessibilityNotification.Announcement($1).post() }
                    .padding(.top, PlayerControls.top)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
            if let nudge = model.nudge {
                SeekNudge(nudge: nudge)
                    .padding(.horizontal, 96)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: nudge.seconds < 0 ? .leading : .trailing)
                    // Each side's own, as the iPhone's `SkipHint`.
                    .id(nudge.seconds < 0)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
            if panel == .episodes {
                EpisodesPanel(model: model) { model.session.play($0) }
                    .padding(.trailing, PlayerControls.margin)
                    .padding(.bottom, PlayerControls.panelBottom)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .transition(Motion.panel(reduceMotion: reduceMotion))
            }
            if panel == .tracks {
                TrackPanel(model: model, searchSubtitles: openSubtitleSearch)
                    .padding(.trailing, PlayerControls.margin)
                    .padding(.bottom, PlayerControls.panelBottom)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .transition(Motion.panel(reduceMotion: reduceMotion))
            }
        }
        // A spinner that shows for a moment and goes reads as a flicker: it fades in only after a short wait.
        .animation(Motion.easeOut(Motion.fade).delay(model.showsSpinner ? 0.4 : 0), value: model.showsSpinner)
        .animation(Motion.easeOut(Motion.fade), value: model.session.skipped)
        .animation(Motion.easeOut(Motion.fade), value: model.keepUp)
        .animation(Motion.easeOut(Motion.fade), value: model.nudge == nil)
        .animation(Motion.easeOut(Motion.fade), value: model.notice == nil)
        .animation(Motion.easeOut(Motion.fade), value: model.session.offer)
        .onChange(of: panel != nil) { model.panelOpen = $1 }
        .animation(Motion.easeOut(0.25), value: model.session.upNext)
        .animation(Motion.easeOut(Motion.fade), value: showInfo)
        .sheet(isPresented: $showSubtitleSearch) { PlayerSubtitleSearch(model: model) }
        .alert(model.question ?? "", isPresented: $model.asking) {
            Button(model.acceptTitle) { Task { await model.acceptSDR() } }
            Button("Cancel", role: .cancel) { model.declineSDR() }
        }
        .onChange(of: fallback) { _, fallback in
            guard let fallback else { return }
            fallBack(fallback)
        }
        .ignoresSafeArea()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .onContinuousHover { phase in
            switch phase {
            case .active(let location):
                controls.pointerMoved(to: location)
                keepPointerHidden()
                overControls = controls.shown && Self.restsOnControls(location, in: size)
            case .ended:
                overControls = false
                // An open panel keeps them, as it does while the pointer is still.
                controls.pointerLeft(panelOpen: panel != nil || assistive)
            }
        }
        // Off while the command bar is open or the player is minimised: the Playback menu's plain keys (Space, the
        // arrows, F, S, A) would otherwise act on a player that isn't in front.
        .focusedSceneValue(\.player, !showSubtitleSearch && Self.takesKeys(commandBarOpen: library.commandBar != nil, minimized: library.playerMinimized) ? focus : nil)
        screen.task {
            model.onPlayNext = playNext
            model.onSleepTimer = { library.sleepTimer = $0 }
            model.onQuality = { library.quality = $0 }
            model.session.currentClient = { [library, id = model.copy.serverID] finding in
                await library.session.servers(finding: finding ? id : nil).first { $0.id == id }?.client
            }
            model.session.onPlayed = { [library] in library.failures.worked() }
            // The next episode's copies, fetched while its card counts down, and an MP4's index: it then opens with nothing
            // to ask.
            model.onUpNext = { next in
                let copy = ItemCopy(serverID: model.copy.serverID, item: next)
                let queued = library.queue?.first { $0.copies.contains { $0.item.id == next.id } }
                let title = queued ?? MergedItem(id: next.id, copies: [copy])
                Task { await library.readAhead(title) }
            }
            controls.onInput = { model.session.noteInput() }
            model.focus = { focus }
            library.activePlayer = model
            host.onRestore = { library.playerMinimized = false }
            host.onPictureInPictureEnd = { if library.playerMinimized { leave() } }
            Self.takeKeys()
            await model.start()
        }
        // Once: a stream swapped for another (a new quality, new tracks) plays in the same engine, not a new title.
        .onChange(of: model.engine.map(ObjectIdentifier.init)) { old, engine in
            if old == nil, engine != nil { nowPlaying.attach(model, images: library.images) }
        }
        .onChange(of: clock) { old, new in
            nowPlaying.update()
            // Paused or resumed, or the title has opened: the controls say so, then leave. Up from the start, they
            // stayed over a title that opened with the pointer elsewhere.
            if old.prefix(2) != new.prefix(2) { controls.flash() }
        }
        .onChange(of: library.playerMinimized) { _, minimized in if minimized { windowButtons(visible: true) } else { Self.takeKeys() } }
        .onAppear { fullScreen = NSApp.keyWindow?.styleMask.contains(.fullScreen) ?? false }
        .onChange(of: model.engine.map(ObjectIdentifier.init)) { _, _ in
            host.attach(model.engine)
            // mpv chose itself, at the start or for a new track: say why, and what it can't do. A pick the person
            // made needs no telling.
            if model.engine != nil, model.player == nil, let reason = model.mpvReason {
                library.cards.show(
                    CornerCard(symbol: "play.rectangle", title: "Playing with mpv", detail: "\(reason) \(PlayerModel.mpvLimits)"))
            }
        }
        .onChange(of: pinned, initial: true) { _, pinned in controls.pin(pinned) }
        // Changed in Settings while a title plays, the lines on screen change with it.
        .onChange(of: subtitleStyle, initial: true) { _, data in model.subtitles.style = SubtitleStyle(data: data) }
        .onChange(of: audioSettings, applyAudioSettings)
        .onChange(of: host.away) { _, away in model.subtitles.pictureInPicture = away }
        .onChange(of: controls.cursorHidden) { _, hidden in
            if hidden, !library.playerMinimized { NSCursor.setHiddenUntilMouseMoves(true) }
        }
        // Minimised, the window is the library's: its buttons stay.
        .onChange(of: controls.shown) { _, shown in windowButtons(visible: shown || library.playerMinimized) }
        .onChange(of: library.playerMinimized) { _, minimized in windowButtons(visible: minimized || controls.shown) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { _ in
            fullScreen = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { _ in
            fullScreen = false
        }
        .onChange(of: error) { _, error in
            guard let error else { return }
            library.playerFailed(model, error)
            leave()
        }
        .onChange(of: model.ended) { _, ended in
            guard ended else { return }
            leave()
        }
        .onAppear {
            // Not this view: the token is kept in its state, and a monitor holding the view held it (and the
            // player) for good.
            spaceKey = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [library, weak model] event in
                let responder = event.window?.firstResponder
                guard event.window === NSApp.keyWindow, event.window?.sheetParent == nil,
                    Self.spacePlays(
                        keyCode: event.keyCode, modifiers: event.modifierFlags,
                        typing: responder is NSText || responder is NSTextField,
                        takesKeys: Self.takesKeys(commandBarOpen: library.commandBar != nil, minimized: library.playerMinimized))
                else { return event }
                model?.session.noteInput()
                model?.perform(.toggle)
                return nil
            }
        }
        .onDisappear {
            if let spaceKey { NSEvent.removeMonitor(spaceKey) }
            windowButtons(visible: true)
            nowPlaying.detach()
            // The closures handed out in .task hold this view, and through its state the model, the controls and the
            // layer: let go, or a closed player is never released.
            (model.onSleepTimer, model.onQuality, model.onUpNext, model.focus) = (nil, nil, nil, nil)
            (controls.onInput, host.onRestore, host.onPictureInPictureEnd) = (nil, nil, nil)
            library.stop(model)
        }
    }

    private var openSubtitleSearch: (() -> Void)? {
        let copies = [model.copy] + model.alternatives
        let downloaded = library.downloads.downloads.contains { download in
            download.state == .done && copies.contains {
                $0.serverID == download.manifest.serverID && $0.itemID == download.manifest.itemID
            }
        }
        guard !downloaded else { return nil }
        return { showSubtitleSearch = true }
    }

    private var focus: PlayerFocus {
        // Out of the initializer: with these inline the type checker gave up on the whole call.
        let next = model.next
        var playNext: (@MainActor () -> Void)?
        if let next { playNext = { model.session.play(next) } }
        var playPrevious: (@MainActor () -> Void)?
        if let item = model.item, let previous = UpNext.previous(before: item, in: model.episodes) {
            playPrevious = { model.session.play(previous) }
        }
        let (chapterList, currentChapter) = (model.extras.chapters, model.extras.currentChapter)
        return PlayerFocus(
            playing: model.showsPlaying, muted: model.muted, step: Double(model.prefs.seekStep),
            bigStep: Double(model.prefs.bigSeekStep), chapters: !model.chapters.isEmpty, chapterList: chapterList,
            currentChapter: currentChapter, subtitles: model.subtitleIndex != nil,
            subtitlesShown: model.streams.contains { $0.index == model.subtitleIndex && $0.type == .subtitle && $0.isForced != true },
            hasSubtitles: model.streams.contains { $0.type == .subtitle }, hasOtherAudio: model.streams.count { $0.type == .audio } > 1,
            searchSubtitles: openSubtitleSearch, sleep: model.session.sleepTimer?.choice, sleepLabel: model.sleepLabel, movie: model.item?.type == .movie,
            quality: model.checkedQuality, qualityRows: model.qualityRows, zoom: host.zoom, fills: host.fills,
            pictureInPicture: host.inPictureInPicture, floatOnTop: floatOnTop, engine: model.engineKind, mpvAvailable: model.mpvAvailable,
            reduceLoudSounds: model.reduceLoudSounds || nightAudio, dolbyAudio: model.dolbyAudio, nightAudio: nightAudio,
            nextTitle: next.map(SkipLabels.next) ?? "Next Episode", playNextEpisode: playNext, playPreviousEpisode: playPrevious,
            perform: perform)
    }

    /// What the system's Now Playing clock runs from, and whether it has a Next: told again when any of it changes. One
    /// value, so the body above stays within what the compiler can type-check.
    private var clock: [Double] {
        [
            model.showsPlaying ? 1 : 0, model.session.played ? 1 : 0, Double(model.jumps), model.duration,
            Double(model.speed), model.pictureRuns ? 1 : 0, model.next == nil ? 0 : 1,
        ]
    }

    /// Why this title stops, and the copy that plays instead: neither while another title is looked for, which takes
    /// its place by itself. When that one can't be played, this one stops after all.
    private var error: String? { model.session.findsNext ? nil : model.error }
    private var fallback: PlayerModel.Fallback? { model.session.findsNext ? nil : model.fallback }

    /// Night Audio and Volume Boost changed in Settings while a title plays: heard at once. One value, as `clock` is.
    private var audioSettings: [Int] { [nightAudio ? 1 : 0, volumeBoost.rawValue] }

    private func applyAudioSettings() {
        if let engine = model.engine { model.applyAudioSettings(to: engine) }
    }

    /// The keep-up card, top right on Back's line, out of the transport's way (owner, 2026-12-06: "should be top
    /// right"): the Skip button, Up Next and a panel come first, and the pill that shares its corner; it waits under them.
    private var keepUpShows: Bool {
        model.keepUp != nil
            && PlayerPills.showsKeepUp(skipOffered: model.session.offer != nil, upNext: model.session.upNext != nil, panelOpen: panel != nil, pill: model.session.skipped != nil)
    }

    /// Playback Info, top right, under the pill (36 pt) or the keep-up card (48 pt) when one shows, 12 pt between.
    static func infoTop(pill: Bool, card: Bool) -> CGFloat {
        PlayerControls.top + (pill ? 48 : card ? 60 : 0)
    }

    /// A panel open or the pointer on a control: the controls stay. Paused, they leave like any other time. Under
    /// VoiceOver and Switch Control they always stay, as on the iPhone: neither can find a control that has gone.
    static func pins(panelOpen: Bool, overControls: Bool, assistive: Bool = false) -> Bool { panelOpen || overControls || assistive }

    private var assistive: Bool { voiceOver || switchControl }

    /// On the bottom bar (timeline, buttons, and the room above for the scene under the pointer) or the heading row,
    /// gaps and all: one area each, so moving between buttons never lets go of them.
    static func restsOnControls(_ location: CGPoint, in size: CGSize) -> Bool {
        location.y < PlayerControls.top + 40 || location.y > size.height - 140
    }

    private var pinned: Bool { Self.pins(panelOpen: panel != nil, overControls: overControls, assistive: assistive) }

    /// Whether the window stays above other apps' windows: asked for in the Playback menu, with the video in this
    /// window (Picture in Picture floats by itself) and not full screen, where there is nothing to float over.
    static func floats(asked: Bool, minimized: Bool, fullScreen: Bool) -> Bool { asked && !minimized && !fullScreen }

    private var floats: Bool {
        Self.floats(asked: floatOnTop, minimized: library.playerMinimized, fullScreen: fullScreen)
    }

    /// Back: during Picture in Picture the floating window keeps playing and the library comes back; otherwise the
    /// player closes.
    private func back() {
        if host.inPictureInPicture {
            library.playerMinimized = true
        } else {
            leave()
        }
    }

    /// Closes at once; the player stops (and reports, however long the server takes) behind it.
    private func leave() {
        close()
        Task { await model.stop() }
    }

    /// The system shows a pointer hidden until it moves on any move, however small; one too small to wake the
    /// controls hides it again.
    private func keepPointerHidden() {
        if controls.cursorHidden, !library.playerMinimized { NSCursor.setHiddenUntilMouseMoves(true) }
    }

    private func closePanel() { withAnimation(Motion.easeOut(Motion.fade)) { panel = nil } }

    private func toggleFullScreen() { NSApp.keyWindow?.toggleFullScreen(nil) }

    /// Whether the Playback menu's keys reach this player.
    static func takesKeys(commandBarOpen: Bool, minimized: Bool) -> Bool { !commandBarOpen && !minimized }

    /// Space plays and pauses whatever holds focus: with the Mac's keyboard navigation on, Back held it and Space
    /// pressed it, closing the player (owner, 2026-12-06). Typed text keeps its spaces.
    static func spacePlays(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, typing: Bool, takesKeys: Bool) -> Bool {
        keyCode == 49 && takesKeys && !typing
            && modifiers.intersection([.command, .option, .control, .shift]).isEmpty
    }

    /// A text field that kept focus under the player (the toolbar's search field takes it when the window opens) ate
    /// Space and the other plain keys before the Playback menu saw them: nothing is focused while the player is up.
    static func takeKeys() {
        guard let window = NSApp.keyWindow, window.firstResponder is NSText || window.firstResponder is NSTextField else { return }
        window.makeFirstResponder(nil)
    }

    /// The traffic lights fade with the controls, so the video stands alone.
    private func windowButtons(visible: Bool) {
        guard let buttons = NSApp.keyWindow?.standardWindowButton(.closeButton)?.superview else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = visible ? Motion.controlsIn : Motion.controlsOut
            buttons.animator().alphaValue = visible ? 1 : 0
        }
    }

    /// A key or a Playback menu item. Seeking and volume show the controls for a moment, so the change can be seen;
    /// the speed has its notice.
    private func perform(_ action: PlayerAction) {
        model.session.noteInput()
        switch action {
        case .fullScreen: toggleFullScreen()
        case .escape:
            if panel != nil {
                closePanel()
            } else if model.session.upNext != nil {
                model.session.cancelUpNext()
            } else if let window = NSApp.keyWindow, window.styleMask.contains(.fullScreen) {
                window.toggleFullScreen(nil)
            } else {
                back()
            }
        case .seek, .volume, .mute, .chapter, .to:
            controls.flash()
            model.perform(action)
        case .toggleSubtitles:
            model.select(subtitle: TrackDefaults.toggled(model.subtitleIndex, in: model.streams, prefs: model.trackPrefs))
        case .cycleSubtitles:
            guard model.streams.contains(where: { $0.type == .subtitle }) else { return }
            model.select(subtitle: TrackDefaults.next(after: model.subtitleIndex, in: model.streams, type: .subtitle))
        case .cycleAudio:
            if let next = TrackDefaults.next(after: model.audioIndex, in: model.streams, type: .audio) {
                model.select(audio: next)
            }
        case .info: showInfo.toggle()
        case .zoom(let steps):
            host.zoom(by: steps)
            model.say(host.zoom.formatted(.percent.precision(.fractionLength(0))))
        case .actualSize:
            host.actualSize()
            model.say(host.zoom.formatted(.percent.precision(.fractionLength(0))))
        case .fill: host.fills.toggle()
        case .pictureInPicture: host.togglePictureInPicture()
        case .close: leave()
        case .episodes: withAnimation(Motion.easeOut(Motion.fade)) { panel = .episodes }
        case .floatOnTop: floatOnTop.toggle()
        default: model.perform(action)
        }
    }
}

/// How far the skips just went, on the side they went: a glass circle with the direction and the seconds, which count
/// up as the presses come.
struct SeekNudge: View {
    let nudge: SeekRun

    var body: some View {
        VStack(spacing: 2) {
            Image(systemName: nudge.seconds < 0 ? "backward.fill" : "forward.fill").font(.system(size: 18))
            Text("\(Int(abs(nudge.seconds)))s")
                .font(.system(size: 15, weight: .semibold))
                .monospacedDigit()
                .contentTransition(.numericText(value: abs(nudge.seconds)))
                .animation(Motion.easeOut(0.15), value: nudge.seconds)
        }
        .foregroundStyle(Palette.onMedia)
        .frame(width: 84, height: 84)
        .glassEffect(.regular, in: .circle)
        .accessibilityHidden(true)
    }
}
