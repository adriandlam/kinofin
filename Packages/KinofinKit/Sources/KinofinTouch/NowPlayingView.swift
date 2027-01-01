#if os(iOS)
import CoreGraphics
import KinofinKit
import KinofinModels
import SwiftUI

struct NowPlayingView: View {
    let presentation: NowPlayingPresentation
    let showDevices: () -> Void
    var showingEpisodes: Binding<Bool> = .constant(false)
    /// Presented from the Episodes button as Play On is from the device button: a popover anchored to it on iPad.
    var episodes: (() -> AnyView)? = nil
    let command: (RemoteCommand) -> Void
    let close: () -> Void
    var setPlayed: (Bool) -> Void = { _ in }
    var previewFrame: CGImage? = nil
    var scrubbing: (Int64?) -> Void = { _ in }
    var watchSkipped: () -> Void = {}
    var playHere: (() -> Void)? = nil
    var retryCommand: (() -> Void)? = nil
    var inspector = false
    var deviceOptions: ((@escaping () -> Void) -> AnyView)? = nil
    @State private var showingDeviceOptions = false
    @State private var pillFeedback = 0
    var transportAccessory: AnyView? = nil
    var scrubFrame: AnyView? = nil
    @State var scrubPosition: Int64? = nil
    @State var scrubRate: ScrubRate = .full
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var playFeedback = 0

    var body: some View {
        // Always a scroll view at least the sheet's height: the Spacer still sets the bottom row at the foot, and a
        // column taller than the sheet (a version or Watched line more) scrolls rather than losing its controls.
        // (ViewThatFits measured the aspect-fit artwork at its small ideal height and picked the column that didn't fit.)
        GeometryReader { proxy in
            ScrollView { column.frame(minHeight: proxy.size.height) }
                .scrollIndicators(.visible)
                .scrollBounceBehavior(.basedOnSize)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.secondarySystemBackground))
        .preferredColorScheme(.dark)
        .environment(\.inInspector, inspector)
        .presentationDetents([.large])
        // The iPad's page size: the whole column, transport and Episodes and More under it, fits without scrolling.
        .presentationSizing(.page)
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(.secondarySystemBackground))
        .touchHaptic(.impact(weight: .medium), trigger: playFeedback)
        .onChange(of: presentation.itemID) { _, _ in scrubPosition = nil; scrubbing(nil) }
        // The status line changes by opacity, so a device that stops answering is said as well as shown.
        .onChange(of: presentation.issue) { _, issue in
            if let issue { AccessibilityNotification.Announcement(NowPlayingPresentation.issueLine(issue)).post() }
        }
        // Two-finger double tap plays or pauses, as in the player.
        .accessibilityAction(.magicTap) {
            guard presentation.controls.contains(.playPause) else { return }
            playFeedback += 1
            command(.playPause)
        }
    }

    private var shownPill: NowPlayingPill? { scrubPosition == nil ? presentation.pill : nil }

    private var column: some View {
        VStack(spacing: 20) {
            header.fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                // The iPad's inspector and sheet close from the top left, as Get Info does; the phone's sheet by its drag.
                .overlay(alignment: .topLeading) {
                    if inspector || UIDevice.current.userInterfaceIdiom == .pad {
                        // The device button's size, beside it.
                        Button("Close Now Playing", systemImage: "xmark", action: close).labelStyle(.iconOnly).circleButton()
                            .controlSize(.large)
                    }
                }
            if presentation.playing {
                // The slack shared above and below the picture and transport, not left in one band over the bottom row.
                Spacer(minLength: 0)
                playback.fixedSize(horizontal: false, vertical: true)
                    .disabled(presentation.isMoving).allowsHitTesting(!presentation.isMoving)
                    .opacity(presentation.isMoving ? 0.5 : 1)
                transport.fixedSize(horizontal: false, vertical: true)
                    .disabled(presentation.isMoving).allowsHitTesting(!presentation.isMoving)
                    .opacity(presentation.isMoving ? 0.5 : 1)
                if inspector {
                    pillView.frame(minHeight: 44)
                        .animation(reduceMotion ? TouchMotion.easeOut(0.2) : TouchMotion.reveal, value: shownPill)
                        .disabled(presentation.isMoving)
                }
                // Not while moving: it would be the old device's volume under the new device's name.
                if presentation.controls.contains(.volume), !presentation.isMoving, let volume = presentation.volume {
                    // At the scrubber's edges.
                    PlaybackVolume(value: volume) { command(.setVolume($0)) }
                        .disabled(presentation.isMoving).allowsHitTesting(!presentation.isMoving)
                        .opacity(presentation.isMoving ? 0.5 : 1)
                }
                transportAccessory
                Spacer(minLength: 0)
                bottomRow
                    .disabled(presentation.isMoving).allowsHitTesting(!presentation.isMoving)
                    .opacity(presentation.isMoving ? 0.5 : 1)
            } else {
                Spacer(minLength: 0)
                ContentUnavailableView(NowPlayingPresentation.idleMessage, systemImage: "play.slash",
                    description: Text(NowPlayingPresentation.idleDetail))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        }
        // The status line, Try Again under it and what a move dims come and go together.
        .animation(reduceMotion ? nil : TouchMotion.toggle, value: presentation.statusLine)
        .padding(.horizontal, 16)
        .padding(.vertical, 16)
        .frame(maxWidth: 600)
        .frame(maxWidth: .infinity)
    }

    private var header: some View {
        VStack(spacing: 8) {
            Button { if deviceOptions == nil { showDevices() } else { showingDeviceOptions = true } } label: {
                HStack(spacing: 8) {
                    Image(systemName: presentation.glyph)
                    Text(presentation.deviceName).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                }
                .font(.subheadline.weight(.semibold))
            }
            .secondaryButton().controlSize(.large)
            .accessibilityLabel("Playing on \(presentation.deviceName). Choose device")
            .touchOptions(isPresented: $showingDeviceOptions) { deviceOptions? { showingDeviceOptions = false } }
            // Clear of the Close in the corner, a long device name cut rather than run under it. The narrow inspector
            // gives the name the room at the right too.
            .padding(.leading, inspector || UIDevice.current.userInterfaceIdiom == .pad ? 52 : 0)
            .padding(.trailing, !inspector && UIDevice.current.userInterfaceIdiom == .pad ? 52 : 0)

            statusLine
            if let retryCommand, presentation.issue != nil {
                Button("Try Again", action: retryCommand).secondaryButton().controlSize(.small)
            }
        }
    }

    /// Under the chip, in its reserved line: a move or reconnect under way with a spinner, a failure with its mark.
    private var statusLine: some View {
        let line = presentation.statusLine
        let failed = presentation.issue.map { if case .reconnecting = $0 { false } else { true } } ?? false
        return HStack(spacing: 6) {
            if line != nil {
                if failed { Image(systemName: "exclamationmark.triangle.fill") } else { LoadingIndicator(small: true) }
            }
            Text(line ?? " ").lineLimit(1).contentTransition(.opacity)
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .frame(minHeight: 22)
        .opacity(line == nil ? 0 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityHidden(line == nil)
    }

    private var playback: some View {
        VStack(alignment: .leading, spacing: 16) {
            scrubPicture
                .overlay(alignment: .bottomTrailing) { if !inspector { pillView } }
                .animation(reduceMotion ? TouchMotion.easeOut(0.2) : TouchMotion.reveal, value: shownPill)
                .touchHaptic(.impact(weight: .light), trigger: pillFeedback)

            VStack(alignment: .leading, spacing: 6) {
                Text(presentation.title).font(.title2.bold()).contentTransition(.opacity)
                if let episode = presentation.episodeName {
                    // A new Text for each episode: the content transition kept the number in the name's place.
                    Text("\(Text(presentation.episodeNumber.map { "\($0)  " } ?? "").foregroundStyle(.secondary))\(Text(episode))")
                        .font(.subheadline).id(presentation.itemID).transition(.opacity)
                }
                if presentation.watched {
                    Label("Watched", systemImage: "checkmark").font(.subheadline).foregroundStyle(.secondary)
                }
                if let version = presentation.version {
                    CaptionFactsView(facts: version).font(.subheadline).foregroundStyle(.secondary).transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: presentation.version)
            .animation(reduceMotion ? nil : TouchMotion.toggle, value: presentation.watched)
            // The next episode's words fade as its artwork does.
            .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: presentation.itemID)

            if !presentation.isLive {
                PlaybackScrubber(
                    position: presentation.position, duration: presentation.duration,
                    step: presentation.step, canSeek: presentation.controls.contains(.seek),
                    chapters: presentation.chapters,
                    seek: { command(.seek(ticks: $0)) }, heldPosition: scrubPosition, heldRate: scrubRate,
                    scrubbing: { ticks, rate in
                        scrubPosition = ticks
                        scrubRate = rate
                        scrubbing(ticks)
                    }
                )
                .id(presentation.itemID)
            }
        }
    }

    /// Skip Intro and its kind: over the artwork on the phone, under the transport in the iPad's inspector (`Pad-Show.png`).
    @ViewBuilder private var pillView: some View {
        if let pill = shownPill {
            if let watch = pill.watchLabel {
                skippedPill(pill, watch: watch)
            } else {
                Button(pill.title) {
                    pillFeedback += 1
                    command(pill.command)
                }
                // The player's Skip capsule's type (SkipCapsule), so the same pill reads the same on both screens.
                .font(.subheadline.weight(.semibold))
                // Over the artwork on the phone, as the player's notices float over video.
                .primaryButton(floating: !inspector)
                // 44 pt or more: the artwork's main action, often tapped from the couch.
                .controlSize(.large)
                .padding(inspector ? 0 : 12)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
                .onChange(of: pill.title, initial: true) { _, title in AccessibilityNotification.Announcement(title).post() }
            }
        }
    }

    private var scrubPicture: some View {
        NowPlayingScrubPicture(ticks: scrubPosition,
            chapter: scrubPosition.flatMap { ScrubPreview.chapter(at: $0, in: presentation.chapters) }, frame: previewFrame,
            picture: { picture }, frameContent: scrubFrame)
    }

    private func skippedPill(_ pill: NowPlayingPill, watch: String) -> some View {
        HStack(spacing: 10) {
            Label(pill.title, systemImage: "forward.end.fill").font(.subheadline.weight(.medium)).foregroundStyle(.overArtworkSecondary)
            Button(watch) {
                pillFeedback += 1
                watchSkipped()
            }
            .font(.subheadline)
            .secondaryButton(floating: true)
        }
        // The player's SkippedPill, inset for inset.
        .padding(.leading, 16).padding(.trailing, 8).frame(minHeight: 48)
        .glassEffect(.regular, in: .capsule).padding(12)
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
    }

    private var picture: some View {
        // No title in the blank: it's under the picture already.
        NowPlayingPicture(
            title: presentation.title, request: presentation.picture, hidesTitle: true, isLogo: presentation.isLive)
    }

    private var transport: some View {
        // At 44 the row is wider than the inspector's 300 pt, and pushed the whole column past the screen's edge.
        HStack(spacing: inspector ? 36 : 44) {
            if presentation.controls.contains(.seek) {
                StepButton(forward: false, seconds: presentation.step) { command(.rewind) }
            }
            if presentation.starting { LoadingIndicator().frame(width: 76, height: 76) }
            if presentation.controls.contains(.playPause) {
                Button {
                    playFeedback += 1
                    command(.playPause)
                } label: {
                    Image(systemName: presentation.paused ? "play.fill" : "pause.fill")
                        .font(.largeTitle).imageScale(.large).contentTransition(.identity).transaction { $0.animation = nil }.frame(width: 76, height: 76)
                }
                .accessibilityLabel(presentation.paused ? "Play" : "Pause")
                .accessibilityShowsLargeContentViewer()
            }
            if presentation.controls.contains(.seek) {
                StepButton(forward: true, seconds: presentation.step) { command(.fastForward) }
            }
        }
        // Bare symbols, as the system's own Now Playing draws its transport; held inside their fixed circles, the
        // large content viewer shows them bigger.
        .buttonStyle(.borderless).foregroundStyle(.primary)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    /// Each button in an equal share of the content width, its symbol centred there, as Music's row under its controls:
    /// two, three or one, the row stays balanced.
    private var bottomRow: some View {
        HStack(spacing: 0) {
            if presentation.tracks.available {
                // A system menu, as the player's captions button: no second sheet over this one (guidelines, sheets).
                Menu {
                    if let subtitles = presentation.allTracks.subtitles { trackSection(subtitles) }
                    if let audio = presentation.allTracks.audio { trackSection(audio) }
                } label: {
                    Image(systemName: "captions.bubble").font(.title2).frame(width: 44, height: 44)
                }
                .menuOrder(.fixed)
                .menuIndicator(.hidden)
                .accessibilityLabel(presentation.tracks.title)
                .accessibilityShowsLargeContentViewer()
                .frame(maxWidth: .infinity)
            }
            if presentation.hasEpisodes {
                Button { showingEpisodes.wrappedValue = true } label: {
                    // The player's Episodes symbol, on the phone and the iPad alike.
                    Image(systemName: "play.rectangle.on.rectangle").font(.title2).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Episodes")
                .accessibilityShowsLargeContentViewer()
                // Three stills wide, so the one playing now is whole.
                .touchOptions(isPresented: showingEpisodes, idealWidth: 656) { episodes?() }
                .frame(maxWidth: .infinity)
            }
            if !presentation.menu.isEmpty {
                Menu {
                    // The handoff card's name for the same move.
                    // Only what the device reports can move.
                    if let playHere, !presentation.starting {
                        Button("Play Here", systemImage: DeviceIdiom.current.glyph, action: playHere)
                    }
                    // The version line as the commands' section header, not a greyed row that reads as unavailable.
                    Section {
                        ForEach(presentation.menu, id: \.self) { item in
                            if item == .stop { Divider() }
                            // Stop loses nothing (the server keeps the place), so it acts at once and isn't red.
                            Button {
                                if case .watched(let played) = item { setPlayed(!played) }
                                else if let action = item.command(itemID: presentation.itemID) { command(action) }
                                if item == .stop { close() }
                            } label: { Label(item.label, systemImage: item.symbol) }
                        }
                    } header: {
                        if let header = presentation.menuHeader { Text(header) }
                    }
                } label: {
                    Image(systemName: "ellipsis").font(.title2).frame(width: 44, height: 44)
                }
                .accessibilityLabel("More")
                .accessibilityShowsLargeContentViewer()
                .frame(maxWidth: .infinity)
            }
        }
        .buttonStyle(.borderless).foregroundStyle(.primary)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

extension NowPlayingView {
    /// A choice each: the language you'd most likely want first, then the rest, as the menu scrolls. Toggles, as on a
    /// title's page: an inline picker is a section of the menu itself, and no heading showed over it.
    fileprivate func trackSection(_ column: NowPlayingTrackColumn) -> some View {
        Section(column.title) {
            ForEach(column.rows) { row in
                Toggle(row.label, isOn: Binding(get: { row.selected }, set: { _ in pick(row, in: column) }))
            }
        }
    }

    private func pick(_ row: NowPlayingTrackRow, in column: NowPlayingTrackColumn) {
        guard !row.selected else { return }
        if column.subtitle {
            command(.subtitle(row.index))
        } else if let index = row.index {
            command(.audio(index))
        }
    }

}

private struct PlaybackVolume: View {
    let value: Int
    let change: (Int) -> Void

    var body: some View {
        Slider(value: Binding(
            get: { Double(value) }, set: { change(Int($0.rounded())) }), in: 0...100,
            minimumValueLabel: Image(systemName: "speaker.fill").foregroundStyle(.secondary),
            maximumValueLabel: Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)) { Text("Volume") }
            .tint(.white)
            .accessibilityValue("\(value) percent")
    }
}

private struct StepButton: View {
    @Environment(\.scenePhase) private var scenePhase
    @GestureState private var pressing = false
    let forward: Bool
    let seconds: Int
    let action: () -> Void
    @State private var repeating: Task<Void, Never>?
    @State private var repeated = false
    @State private var feedback = 0

    var body: some View {
        Button {
            if !repeated { fire() }
        } label: {
            Image(systemName: NowPlayingPresentation.stepSymbol(forward: forward, seconds: seconds))
                .font(.title).frame(width: 60, height: 60)
        }
        .accessibilityLabel(NowPlayingPresentation.stepLabel(forward: forward, seconds: seconds))
        .accessibilityShowsLargeContentViewer()
        .accessibilityAction { fire() }
        .simultaneousGesture(DragGesture(minimumDistance: 0)
            .updating($pressing) { _, state, _ in state = true }
            .onChanged { _ in
                guard repeating == nil else { return }
                repeated = false
                repeating = Task { @MainActor in
                    do {
                        while !Task.isCancelled {
                            try await Task.sleep(for: .milliseconds(400))
                            try Task.checkCancellation()
                            // A hold buzzes as it starts repeating, not on every step after.
                            if !repeated { feedback += 1 }
                            repeated = true
                            action()
                        }
                    } catch {}
                }
            }
            .onEnded { _ in repeating?.cancel(); repeating = nil })
        .onChange(of: pressing) { _, pressed in
            if !pressed { repeating?.cancel(); repeating = nil }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { repeating?.cancel(); repeating = nil }
        }
        .onDisappear { repeating?.cancel(); repeating = nil }
        // A remote's step is light, play and pause medium.
        .touchHaptic(.impact(weight: .light), trigger: feedback)
    }

    private func fire() { feedback += 1; action() }
}
#endif
