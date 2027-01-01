#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

/// One title open in the player: its model, its picture (which outlives the screen in Picture in Picture), and its
/// Now Playing.
@MainActor final class PlayerSession {
    let model: TouchPlayerModel
    let surface = PlayerSurfaceHandle()
    let nowPlaying: PlayerNowPlaying

    init(model: TouchPlayerModel) {
        self.model = model
        surface.fills = model.fills
        surface.isLive = model.isLive
        nowPlaying = PlayerNowPlaying(model: model)
        model.onPlayer = { [weak surface, weak model] in surface?.attach($0, airPlays: model?.airPlaysVideo == true) }
        model.onWarmUp = { [weak surface] in surface?.fit($0) }
        model.onNowPlayingChange = { [weak nowPlaying, weak surface] reactivate in
            nowPlaying?.update(reactivatingAudio: reactivate)
            surface?.refreshPictureInPictureState()
        }
    }
}

/// Opens the player full screen when Play picks This iPhone, and closes it: with Close, a swipe down, the end of the
/// title, or Picture in Picture's own close. Picture in Picture closes the screen and plays on; coming back opens it.
struct PhonePlayerPresenter: ViewModifier {
    let playback: TouchPlayback
    /// After the last report: Home's Continue Watching shows where playback got to.
    let closed: @MainActor () async -> Void
    @Environment(HomeModel.self) private var home: HomeModel?
    @Environment(SignedInAccounts.self) private var accounts: SignedInAccounts?
    @State private var session: PlayerSession?
    @State private var presented = false
    @State private var coverVisible = false
    /// The cover starts black, and turns fully black again as it closes.
    @State private var sideways = false
    @State private var rotationRequest: UUID?
    @State private var portraitControls = false
    /// Lock Screen, and the screen's own brightness before a drag changed it: both from the first title to the last.
    @State private var locked = false
    @State private var brightnessBefore: CGFloat?
    @State private var dismissing = false
    /// Black over the page as the iPhone's cover opens: the page turns with the screen a moment before the cover is drawn.
    /// And as it closes: the page turns upright under it, then it fades off.
    @State private var curtain = false
    /// Where the pages' scroll views stood before the iPhone turned. The pages turn with the screen under the player and
    /// are laid out again for it: a grid came back a row further, a large title scrolled away.
    @State private var places: [ScrollPlace] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var closeDelay: Task<Void, Never>?
    @State private var requestingCover = false
    @State private var restores: [(Bool) -> Void] = []
    /// Picture in Picture began with the app in the background: the cover stays up, still on its side, until the app
    /// is active again. Turning upright back there was deferred by UIKit and played, animated, as the app came
    /// forward, right before the restore turned it back: "horizontal, then vertical, then horizontal" (owner,
    /// 2026-12-18). The PiP window's return button now finds the player as it left it, and no turn is needed.
    @State private var hidesCoverWhenActive = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingProblem = false
    /// What Share Diagnostics shares, made while the alert is read. Its button waits for it.
    @State private var report: String?
    @State private var commands: TouchPlayerCommands?
    @AppStorage(Preferences.Key.nightAudio.rawValue) private var nightAudio = Preferences.Default.nightAudio
    @AppStorage(Preferences.Key.volumeBoost.rawValue) private var volumeBoost = Preferences.Default.volumeBoost

    func body(content: Content) -> some View {
        observeSession(content)
            // Opacity, not an `if`: a removal transition can be dropped while the page is laid out again in the turn.
            .overlay { Color.black.ignoresSafeArea().opacity(curtain ? 1 : 0).allowsHitTesting(false) }
            .focusedSceneValue(\.touchPlayer, commands)
            .environment(\.phonePlayerCoverRequested, requestingCover || presented || dismissing)
            .onChange(of: playback.phase, initial: true) { _, _ in synchronize() }
            .onChange(of: scenePhase) { _, phase in
                // A TV channel that is paused already. One that is paused later lets go by itself.
                if phase == .background { session?.model.leaveSoon() }
                guard phase == .active else { return }
                session?.model.cameBack()
                if hidesCoverWhenActive { uncover() }
            }
            .task(id: requestingCover && !presented && !dismissing) { await presentWhenReady() }
            .task(id: playback.problems) { await showProblemWhenReady() }
            .task(id: playback.problems) { await makeReport() }
            // Picture in Picture keeps the session with the cover closed: neither the cover's alert nor the root's
            // (which waits for no player) is up, so a Mark Watched failure while browsing is said here.
            .watchedFailureAlert(home, active: session != nil && !presented && !dismissing && !requestingCover)
            .fullScreenCover(isPresented: $presented, onDismiss: dismissed) { withConnectedDisplay(cover) }
            .alert("Can’t Play", isPresented: $showingProblem) {
                if let retry = playback.retry {
                    Button("Try Again") { playback.problem = nil; retry() }
                }
                if playback.offersDiagnostics {
                    Button(DiagnosticsReport.share, action: shareDiagnostics).disabled(report == nil)
                }
                Button(playback.retry == nil ? "OK" : "Cancel", role: .cancel) { playback.problem = nil }
            } message: {
                Text(playback.problem ?? "")
            }
            .touchHaptic(.error, trigger: showingProblem) { _, new in new }
    }

    private func observeSession(_ content: Content) -> some View {
        content
            .onChange(of: session?.model.fills) { _, value in
                if let value { session?.surface.fills = value }
            }
            .onChange(of: nightAudio) { session?.model.applyPlaybackSettings() }
            .onChange(of: volumeBoost) { session?.model.applyPlaybackSettings() }
            .onChange(of: session?.model.engine.map(ObjectIdentifier.init)) { _, _ in
                if let session { attachPicture(session) }
            }
            .onChange(of: session?.model.showsPlaying) { _, playing in
                // AVPlayer keeps the screen awake itself; mpv doesn't (owner, 2026-12-17: "Screen falls asleep when
                // playing stuff"). Nor does either while a stream opens or is asked for again: locked by itself, the
                // phone stops asking.
                UIApplication.shared.isIdleTimerDisabled = playing == true
                session?.nowPlaying.update()
                session?.surface.refreshPictureInPictureState()
            }
            .onChange(of: session?.model.duration) { _, _ in
                session?.nowPlaying.update()
                session?.surface.refreshPictureInPictureState()
            }
            .onChange(of: session?.model.pictureRuns) { _, _ in session?.nowPlaying.update() }
            .onChange(of: session?.model.speed) { _, _ in session?.nowPlaying.update() }
            .onChange(of: session?.model.holding) { _, _ in session?.nowPlaying.update() }
            .onChange(of: session?.model.ended) { _, ended in if ended == true { end() } }
            // A stream that fails while another title is looked for waits until that one isn't found.
            .onChange(of: session?.model.session.findsNext == true ? nil : session?.model.error) { _, error in
                if let error, playback.gaveUp(error) { end() }
            }
    }

    private var showsPlayerControls: Bool {
        UIDevice.current.userInterfaceIdiom != .phone || sideways || portraitControls
    }

    /// A TV on a cable shows the picture alone. From iOS 27 an app has to ask for that, on a view that is on screen, or
    /// the TV mirrors the controls too; before, the display came by itself (`PadExternalDisplay`).
    @ViewBuilder private func withConnectedDisplay(_ player: some View) -> some View {
        if #available(iOS 27.0, *) {
            player.sceneAccessory {
                ExternalNonInteractiveAccessory(isEnabled: .constant(session != nil)) {
                    if let session {
                        PadExternalVideo(model: session.model, surface: session.surface)
                            .onAppear { session.surface.physicalDisplay = true }
                            .onDisappear { session.surface.physicalDisplay = false }
                            .id(ObjectIdentifier(session))
                    }
                }
            }
        } else {
            player
        }
    }

    private var cover: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if coverVisible || UIDevice.current.userInterfaceIdiom != .phone {
                // Only black until it's on its side; if it can't turn, everything shows upright after a second.
                if !showsPlayerControls {
                    EmptyView()
                } else if let title = playback.preparing {
                    PlayerPreparingView(title: title, close: end)
                } else if let session {
                    PhonePlayerView(
                        model: session.model, surface: session.surface, close: end, commands: { commands = $0 },
                        locked: $locked, brightnessBefore: $brightnessBefore
                    )
                    .watchedFailureAlert(home)
                }
            }
        }
        .preferredColorScheme(.dark)
        // Nobody types here. An iPad keeps the room of a keyboard used before it was turned: the film came up at half size,
        // with its controls in the middle of the screen (25 December 2026).
        .ignoresSafeArea(.keyboard)
        // Wide, and the clock's room at the top gone too: the window is wide a moment before the turn is over, and the
        // controls stood that much too low until it was.
        .onGeometryChange(for: Bool.self, of: { $0.size.width > $0.size.height && $0.safeAreaInsets.top < 44 }) { landscape in
            // Once on its side, the player stays: an iPhone Duo opened upright makes the window tall, and the film turned
            // black there with its sound playing on.
            guard landscape, !dismissing else { return }
            sideways = true
            rotationRequest = nil
            if coverVisible { finishRestore(true) }
        }
        .onAppear {
            guard !dismissing else { return }
            coverVisible = true
            let request = UUID()
            if UIDevice.current.userInterfaceIdiom == .phone && !sideways { rotationRequest = request }
            PlayerOrientation.landscape(true)
            if let session { start(session) }
            if showsPlayerControls { finishRestore(true) }
        }
        .task(id: rotationRequest) {
            guard let request = rotationRequest else { return }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            revealPortraitControls(for: request)
        }
    }

    private func revealPortraitControls(for request: UUID) {
        guard coverVisible, rotationRequest == request else { return }
        portraitControls = true
        rotationRequest = nil
        finishRestore(true)
    }

    private func presentWhenReady() async {
        guard requestingCover, !presented, !dismissing else { return }
        // The browsing sheets dismiss before UIKit is asked to present another controller.
        await Task.yield()
        let deadline = ContinuousClock.now + .seconds(2)
        while !Task.isCancelled, hasModal {
            if !restores.isEmpty, ContinuousClock.now >= deadline {
                requestingCover = false
                finishRestore(false)
                return
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard !Task.isCancelled, requestingCover, !presented, !dismissing, playback.phase != .idle else { return }
        // On iPhone the cover appears in place, black and already on its side: a slide up followed by a turn read as
        // two jolts (owner, 2026-12-12). The iPad, which doesn't turn, keeps the system's slide.
        if UIDevice.current.userInterfaceIdiom == .phone {
            curtain = true
            // Two frames, so it's on screen before the turn. Unstoppable: a cancelled wait must still present or uncover.
            await Task { try? await Task.sleep(for: .milliseconds(34)) }.value
            guard requestingCover, !presented, !dismissing, playback.phase != .idle else { curtain = false; return }
            places = PlayerOrientation.appScene?.keyWindow.map(ScrollPlace.all) ?? []
        }
        PlayerOrientation.willPresent()
        withTransaction(Self.phoneCut) { presented = true }
        requestingCover = false
    }

    private var hasModal: Bool {
        PlayerOrientation.appScene?.keyWindow?.rootViewController?.presentedViewController != nil
    }

    private func showProblemWhenReady() async {
        guard playback.problem != nil else {
            // Over without a tap on the alert: something newer plays or was opened.
            showingProblem = false
            return
        }
        while !Task.isCancelled, presented || hasModal {
            try? await Task.sleep(for: .milliseconds(50))
        }
        if !Task.isCancelled { showingProblem = true }
    }

    private func makeReport() async {
        report = nil
        guard playback.offersDiagnostics else { return }
        let made = await RemoteSettingsView.diagnostics(home)
        // Not once another title has failed: its report is on its way.
        if !Task.isCancelled { report = made }
    }

    /// Settings' share sheet, over the page. The problem stays until it closes: a page a link opened comes back when
    /// the problem goes, over whatever is up.
    private func shareDiagnostics() {
        guard let report else { return }
        let shared = playback.problems
        Task {
            // The alert is still leaving, and UIKit presents one thing at a time.
            let deadline = ContinuousClock.now + .seconds(2)
            while hasModal, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
            guard !hasModal, playback.phase == .idle,
                let page = PlayerOrientation.appScene?.keyWindow?.rootViewController
            else {
                // Something else was opened meanwhile: this is over.
                return playback.finish(shared)
            }
            let items = UIActivityItemsConfiguration(objects: [report as NSString])
            // Sendable: UIKit may ask off the main thread.
            items.metadataProvider = { @Sendable key in key == .title ? DiagnosticsReport.name : nil }
            let sheet = UIActivityViewController(activityItemsConfiguration: items)
            sheet.completionWithItemsHandler = { _, _, _, _ in playback.finish(shared) }
            // The iPad's popover has no button left to point at: it stands where the alert stood.
            sheet.popoverPresentationController?.sourceView = page.view
            sheet.popoverPresentationController?.sourceRect = CGRect(
                x: page.view.bounds.midX, y: page.view.bounds.midY, width: 0, height: 0)
            sheet.popoverPresentationController?.permittedArrowDirections = []
            page.present(sheet, animated: true)
        }
    }

    private func synchronize() {
        if let accounts { playback.currentServers = { await accounts.servers(finding: $0) } }
        // Another title was tapped while one is in Picture in Picture: that one goes, though its player is still there
        // until the new title's server is found. It left its small window behind, empty, and nothing said it loads.
        if playback.preparing == nil, let model = playback.player {
            guard model !== session?.model else { return }
            releaseSession()
            open(model)
        } else if playback.preparing != nil {
            releaseSession()
            requestCover()
        } else if session != nil || requestingCover || (presented && !dismissing) {
            end()
        }
    }

    private func open(_ model: TouchPlayerModel) {
        let session = PlayerSession(model: model)
        self.session = session
        PadExternalDisplay.shared.show(model: model, surface: session.surface)
        session.surface.onPictureInPicture = { [weak session] active in
            guard let session, session === self.session else { return }
            session.model.pictureInPicture = active
            // Not scenePhase: this closure keeps the value from when the title opened.
            let appActive = UIApplication.shared.applicationState == .active
            hidesCoverWhenActive = active && presented && !appActive
            if active, presented, appActive { uncover() }
        }
        session.surface.onRestore = { done in
            hidesCoverWhenActive = false
            if coverVisible && showsPlayerControls { done(true); return }
            restores.append(done)
            requestCover()
        }
        session.surface.onClosedInPictureInPicture = end
        session.surface.onVideoRoute = { [weak model] active in
            Task { await model?.setAirPlayVideo(active) }
        }
        if coverVisible { start(session) } else { requestCover() }
    }

    private func start(_ session: PlayerSession) {
        session.nowPlaying.update(reactivatingAudio: true)
        Task {
            await session.model.start()
            guard session === self.session else { return }
            attachPicture(session)
            session.nowPlaying.update()
        }
    }

    /// AVPlayer's picture goes in the surface's own layer; mpv brings its layer. Both are no-ops for the one showing.
    private func attachPicture(_ session: PlayerSession) {
        if let player = session.model.avPlayer {
            session.surface.attach(player, airPlays: session.model.airPlaysVideo)
        } else if let engine = session.model.engine {
            session.surface.attachMPV(engine, model: session.model)
        }
    }

    private func requestCover() {
        if !presented || dismissing { requestingCover = true }
    }

    private func finishRestore(_ success: Bool) {
        let callbacks = restores
        restores = []
        for done in callbacks { done(success) }
    }

    private static var phoneCut: Transaction {
        var t = Transaction()
        t.disablesAnimations = UIDevice.current.userInterfaceIdiom == .phone
        return t
    }

    /// Picture in Picture leaves the page in view, as a close does. An episode may have ended under the player since, and
    /// Home still had it in Continue Watching. The title's own page said Play, not Resume.
    private func uncover() {
        hideCover()
        home?.titlePages.expire()
        Task { await home?.refresh() }
    }

    private func hideCover() {
        hidesCoverWhenActive = false
        guard !dismissing, coverVisible || presented else { return }
        locked = false
        if let brightnessBefore { UIScreen.current?.brightness = brightnessBefore }
        brightnessBefore = nil
        dismissing = presented
        coverVisible = false
        // iPhone: the page is black under the cover before the turn, so the cut below uncovers black, not the page.
        curtain = dismissing && UIDevice.current.userInterfaceIdiom == .phone
        rotationRequest = nil
        portraitControls = false
        sideways = false
        PlayerOrientation.landscape(false)
        guard dismissing else { return }
        guard UIDevice.current.userInterfaceIdiom == .phone else { presented = false; return }
        // Turn upright first, with the black cover still up, then take it away in place. The page then fades up from
        // the curtain: cut straight to the upright page, the close read as "immediately goes back to vertical".
        closeDelay = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            closeDelay = nil
            places.forEach { $0.restore() }
            withTransaction(Self.phoneCut) { presented = false }
            withAnimation(reduceMotion ? nil : TouchMotion.reveal) { curtain = false }
        }
    }

    /// An interactive dismissal closes the title. Programmatic dismissals already updated the session.
    private func dismissed() {
        closeDelay?.cancel()
        closeDelay = nil
        if coverVisible { end() }
        curtain = false
        dismissing = false
        // Again, for a turn that took longer than the wait above. Not sideways: the servers may have answered by now, and
        // the episodes moved on to the next one.
        places.forEach { $0.restore(sideways: false) }
        places = []
    }

    private func releaseSession() {
        // The surface's last onPictureInPicture(false) no longer finds its session, and the next title keeps the cover.
        hidesCoverWhenActive = false
        let old = session
        session = nil
        old?.model.onNowPlayingChange = nil
        old?.surface.end()
        old?.nowPlaying.end()
    }

    private func end() {
        let phase = playback.phase
        requestingCover = false
        finishRestore(false)
        releaseSession()
        PlayerNowPlaying.clear()
        hideCover()
        Task {
            guard playback.phase == phase else { return }
            await playback.close()
            if playback.player == nil, playback.preparing == nil { PlayerAudio.deactivate() }
            await closed()
        }
    }
}

/// Where one scroll view stood.
private struct ScrollPlace {
    weak var view: UIScrollView?
    let offset: CGPoint

    @MainActor static func all(in view: UIView) -> [ScrollPlace] {
        ((view as? UIScrollView).map { [ScrollPlace(view: $0, offset: $0.contentOffset)] } ?? []) + view.subviews.flatMap(all)
    }
    @MainActor func restore(sideways: Bool = true) {
        guard let view else { return }
        let place = CGPoint(x: sideways ? offset.x : view.contentOffset.x, y: offset.y)
        if view.contentOffset != place { view.contentOffset = place }
    }
}

extension EnvironmentValues {
    @Entry var phonePlayerCoverRequested = false
}

/// The player before its title is ready: the system's spinner over black, with Back and the title where they stay.
struct PlayerPreparingView: View {
    let title: String
    let close: () -> Void
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.verticalSizeClass) private var height

    var body: some View {
        GeometryReader { geometry in
            let usesPadBars = PadLayout.wide(width) && height == .regular
            let safe = geometry.safeAreaInsets
            let side: CGFloat = usesPadBars ? 24 : PlayerGestures.sidePadding(leading: safe.leading, trailing: safe.trailing)
            ZStack(alignment: .topLeading) {
                Color.black.ignoresSafeArea()
                LoadingIndicator(colour: .white).accessibilityLabel("Loading \(title)")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.top, usesPadBars ? PadPlayerBars.top : 0)
                    .padding(.bottom, usesPadBars ? PadPlayerBars.bottom : 0)
                // Escape leaves the loading screen too; the player itself has its own Escape handler.
                // Clear of a resized iPad window's own controls, as the player's is.
                let bar = PlayerTitleBar(title: title, close: close)
                    .background { Button("", action: close).keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true) }
                    .containerCornerOffset(UIDevice.current.userInterfaceIdiom == .pad ? .leading : [], sizeToFit: true)
                    .padding(.horizontal, side)
                bar.frame(height: 44).padding(.top, PadPlayerBars.buttonsTop)
            }
        }
        .preferredColorScheme(.dark)
    }
}

extension View {
    /// The phone's own player, over everything.
    public func phonePlayer(_ playback: TouchPlayback, closed: @escaping @MainActor () async -> Void) -> some View {
        modifier(PhonePlayerPresenter(playback: playback, closed: closed))
    }
}
#endif
