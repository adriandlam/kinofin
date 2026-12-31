#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

/// Corner panels share the player's glass surface.
enum PhonePlayerPanel: String {
    case episodes
}

/// A panel's surface: Liquid Glass, or a solid one under Reduce Transparency.
private struct PanelSurface<S: Shape>: ViewModifier {
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(Color(.secondarySystemBackground), in: shape)
        } else {
            content.glassEffect(.regular, in: shape)
        }
    }
}

extension View {
    func panelSurface(_ shape: some Shape) -> some View { modifier(PanelSurface(shape: shape)) }
}

/// The player's two panels, Episodes and Up Next, share a corner and a margin. The Mac's panel is squarer (16), and its
/// smaller margins put the season's name into this corner's curve (owner, 2026-12-21: "padding looks weird").
private enum PanelLayout {
    static let corner: CGFloat = 28
    static let margin: CGFloat = 16
    /// How far the playing row's fill reaches past its words and still, and its corner, which follows the panel's.
    static let fill: CGFloat = 8
}

/// A tap outside closes what's open. Panels dim the video unless Reduce Transparency is on.
struct PlayerScrim: View {
    var dims = true
    let close: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var body: some View {
        (dims && !reduceTransparency ? Color.black.opacity(0.4) : Color.clear)
            .contentShape(.rect)
            .ignoresSafeArea()
            .onTapGesture(perform: close)
            .accessibilityHidden(true)
    }
}

struct PhonePlayerPanels: View {
    let model: TouchPlayerModel
    @Binding var panel: PhonePlayerPanel?
    let display: any PhonePlaybackReading
    let episodesWidth: CGFloat
    var insets = EdgeInsets()
    var phoneEpisodesHeight: CGFloat?
    @State private var season: Int?
    /// The season's row and each season's episodes as laid out: large text and titles on two lines make them taller.
    @State private var headerHeight: CGFloat = 48
    @State private var rowsHeights: [Int: CGFloat] = [:]
    @AppStorage(Preferences.Key.hideSpoilers.rawValue) private var hideSpoilers = Preferences.Default.hideSpoilers
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(HomeModel.self) private var home: HomeModel?
    @Environment(TouchBrowsePreferences.self) private var browsePreferences: TouchBrowsePreferences?

    static let phoneTop: CGFloat = 12

    var body: some View {
        ZStack {
            if let phoneEpisodesHeight {
                if phoneEpisodesHeight > 0 {
                    // From the top, where it takes the hidden buttons' place: a short season ends the panel sooner, and
                    // the season's menu stays under the finger.
                    episodes.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(.top, Self.phoneTop)
                }
            } else {
                episodes.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.bottom, 12)
                    .padding(insets)
            }
        }
        .foregroundStyle(.white).buttonStyle(.plain)
    }

    // MARK: Episodes

    private var episodes: some View {
        let (seasons, shown, items) = EpisodesPresentation.panel(display.episodes, playing: model.item, picked: season)
        let room = phoneEpisodesHeight ?? headerHeight + 5.5 * Self.rowHeight
        let height = model.episodesLoading || model.episodesFailed ? (phoneEpisodesHeight ?? headerHeight + 152)
            : min(headerHeight + (rowsHeights[shown] ?? CGFloat(items.count) * Self.rowHeight) + PanelLayout.fill, room)
        // The list starts inside the season's row, in the space under its name, where the rows fade out as they scroll.
        return VStack(alignment: .leading, spacing: -PanelLayout.fill) {
            seasonBar(seasons, shown: shown).zIndex(1)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(items) { episode in episodeRow(episode).id(episode.id) }
                    }
                }
                .contentMargins(PanelLayout.fill, for: .scrollContent)
                .scrollBounceBehavior(.basedOnSize)
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, height in
                    if !items.isEmpty { rowsHeights[shown] = height }
                }
                // On the playing episode, as the Mac's list: when it opens, when the episodes arrive, and at every step
                // of a change of height: the player still turning to landscape, or a longer season growing the panel.
                .onChange(of: items.map(\.id), initial: true) { _, _ in centre(proxy, on: items) }
                .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.height } action: { _, _ in
                    centre(proxy, on: items)
                }
            }
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: PanelLayout.fill)
                    Color.black
                }
            }
            // A season's own scroll view, so the one left behind fades out where it was scrolled to.
            .id(shown).transition(.opacity)
        }
        .overlay {
            if model.episodesLoading { LoadingIndicator() }
            else if model.episodesFailed {
                // What went wrong, then what to do about it, each in its own words.
                VStack(spacing: 10) {
                    Text("Couldn’t Load Episodes").font(.headline)
                    Button("Try Again") { model.session.noteInput(); Task { await model.loadEpisodes() } }.primaryButton(floating: true)
                }
                .padding(.horizontal, PanelLayout.margin)
            }
        }
        .frame(maxWidth: episodesWidth)
        .frame(height: max(0, height))
        .clipShape(.rect(cornerRadius: PanelLayout.corner))
        .panelSurface(.rect(cornerRadius: PanelLayout.corner))
        .animation(reduceMotion ? TouchMotion.easeOut(0.2) : TouchMotion.move, value: season)
    }
    private func seasonBar(_ seasons: [Int], shown: Int) -> some View {
        Group {
            if !seasons.isEmpty {
                SeasonMenu(seasons: seasons, selected: shown, select: { season = $0 }, alignsLeading: true)
            } else if model.episodesLoading {
                // Hold the season row's place while the list loads.
                Text(EpisodesPresentation.seasonLabel(shown)).frame(minHeight: 44)
            }
        }
        // The 4 above put the season's name as far from the panel's top as from the still below it.
        .font(.headline).padding(.horizontal, PanelLayout.margin).padding(.top, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private static let rowHeight: CGFloat = 54 + 2 * PanelLayout.fill
    private func centre(_ proxy: ScrollViewProxy, on items: [BaseItem]) {
        guard let id = Self.centred(items, playing: model.item.id) else { return }
        // In the largest text a row can be taller than the panel: its first line shows, not its middle.
        proxy.scrollTo(id, anchor: typeSize.isAccessibilitySize ? .top : .center)
    }
    /// The playing episode, else the first one not watched.
    private static func centred(_ items: [BaseItem], playing: String) -> String? {
        items.first { $0.id == playing }?.id ?? items.first { $0.userData?.played != true }?.id ?? items.first?.id
    }

    private func episodeRow(_ episode: BaseItem) -> some View {
        let episode = home?.projectWatched(episode, server: model.copy.serverID) ?? episode
        let row = EpisodeRow(
            item: episode, current: model.item, position: nil, hideSpoilers: hideSpoilers,
            client: model.artworkClient, episodeArtwork: browsePreferences?.values.episodeArtwork ?? .still)
        // The largest text sizes need the still's room for the words, and the panel is only a row or two tall.
        let wordsOnly = typeSize.isAccessibilitySize
        return Button { model.session.noteInput(); if row.playing { panel = nil } else { model.session.play(episode) } } label: {
            HStack(spacing: 12) {
                if !wordsOnly {
                    episodePicture(row).frame(width: 96, height: 54).clipped()
                        .watchedArtwork(row.watched && !row.hidden, episode: true)
                        .overlay(alignment: .bottom) {
                            if !row.hidden && !row.watched {
                                if row.playing {
                                    PlayingProgress(display: display, duration: episode.runTimeTicks)
                                } else {
                                    HomeTileProgress(progress: row.progress)
                                }
                            }
                        }.clipShape(.rect(cornerRadius: Artwork.cornerRadius))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.title).font(.subheadline.weight(.semibold)).lineLimit(wordsOnly ? nil : 2)
                    HStack(spacing: 6) {
                        if wordsOnly && row.watched { Image(systemName: "checkmark.circle.fill") }
                        Text(row.detail)
                    }.font(.footnote).foregroundStyle(.overArtworkSecondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(PanelLayout.fill)
            .frame(maxWidth: .infinity, minHeight: Self.rowHeight, alignment: .leading)
            .background(.white.opacity(row.playing ? 0.08 : 0), in: .rect(cornerRadius: PanelLayout.corner - PanelLayout.fill))
            .contentShape(.rect)
        }.buttonStyle(TilePress()).contentShape(.hoverEffect, .rect(cornerRadius: Artwork.cornerRadius))
            .hoverEffect(.lift).accessibilityLabel(row.accessibilityLabel)
            // The menu every episode has; Play and Play from Beginning stay in this player.
            .itemMenu(
                MergedItem(id: episode.id, copies: [ItemCopy(serverID: model.copy.serverID, item: episode)]),
                play: { _, _ in if !row.playing { model.session.play(episode) } },
                playFromStart: { _ in
                    if row.playing {
                        model.seek(to: 0)
                        panel = nil
                    } else {
                        model.session.play(episode, fromStart: true)
                    }
                }, opensShow: false,
                preview: ItemMenuPreview(
                    request: row.picture, landscape: true,
                    title: row.title, detail: row.detail, overview: row.menuSynopsis, hidden: row.hidden))
    }
    private func episodePicture(_ row: EpisodeRow) -> some View {
        PlayerStill(title: nil, request: row.picture).spoilerHidden(row.hidden)
    }
}

/// The bar of the episode playing, all that follows the clock here. Read by the rows, the clock had an open list make
/// every one of them anew at each tick, up to ten times a second.
private struct PlayingProgress: View {
    let display: any PhonePlaybackReading
    let duration: Int64?

    var body: some View {
        HomeTileProgress(
            progress: ScrubPosition.fraction(
                ticks: Int64(display.time * Double(PlaybackClock.tick)), duration: duration))
    }
}

struct PhonePlaybackInfo: View {
    let model: TouchPlayerModel
    let display: any PhonePlaybackReading
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        Group {
            if PadLayout.wide(width) {
                details.presentationSizing(.form.fitted(horizontal: false, vertical: true))
            } else {
                details.fittedSheet()
            }
        }
        .preferredColorScheme(.dark)
    }

    private var details: some View {
        NavigationStack {
            infoForm
                // The note's room under it: iPadOS 27 fits the sheet to its last line.
                .contentMargins(.bottom, 12, for: .scrollContent)
                .fitsSheet()
                .navigationTitle("Playback Info")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() }.keyboardShortcut(.cancelAction) }
                }
        }
    }

    private var infoForm: some View {
        Form {
            Section {
                LabeledContent("Player", value: PlayerInfoWords.engine(display.engineKind))
                LabeledContent("Playback", value: DiagnosticsReport.method(display.method))
                // Without a reason the words are about a file, which a channel doesn't have.
                if !model.isLive || !PlaybackDecision.reasonText(model.reasons).isEmpty {
                    LabeledContent(
                        "Why",
                        value: PlayerInfoWords.why(
                            method: display.method, reasons: model.reasons, idiom: model.deviceIdiom))
                }
                let kind = model.isLive ? "" : model.copy.touchQuality + ", "
                LabeledContent("Copy", value: kind + model.copy.serverName)
                LabeledContent("Quality", value: quality)
                // A channel's are only in its stream, and nobody here knows them.
                if !model.isLive {
                    LabeledContent("Audio", value: track(.audio, index: display.audioIndex) ?? "—")
                    LabeledContent("Subtitles", value: track(.subtitle, index: display.subtitleIndex) ?? "Off")
                }
            } footer: {
                // Under Why "The quality limit", "Using the playback quality limit." said it twice.
                if let reason = display.engineReason, reason != TouchPlayerModel.limited || model.reasons.isEmpty { Text(reason) }
                if !model.airPlaysVideo { Text(ServerAccessWords.airPlay) }
                else if display.engineKind == .mpv { Text("AirPlay video uses Apple’s player.") }
                if model.keepsHDRInMPV { Text("Picture in Picture isn’t available for this HDR title.") }
            }
        }
    }

    private var quality: String {
        if case .limit(let cap) = model.checkedQuality { return KeepUpOffer.bitrateLabel(cap) }
        return "Original" + (model.copy.source.bitrate.map { ", " + KeepUpOffer.bitrateLabel($0) } ?? "")
    }

    private func track(_ type: StreamKind, index: Int?) -> String? {
        display.streams.first { $0.type == type && $0.index == index }.map { PlayerInfoWords.track($0) }
    }
}

struct PhoneUpNextCard: View {
    let model: TouchPlayerModel
    let display: any PhonePlaybackReading
    @State private var pressed = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if let next = display.upNext {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    header.font(.subheadline.weight(.semibold)).foregroundStyle(.overArtworkSecondary)
                    Spacer()
                    Button("Cancel") { pressed += 1; model.session.noteInput(); model.session.cancelUpNext() }.font(.subheadline).secondaryButton(floating: true).fixedSize()
                }
                HStack(spacing: 12) {
                    // The next title's own, but the show's for an episode: its still would spoil it.
                    // At the largest text sizes the words need its room: the title came out as "3.…".
                    if !typeSize.isAccessibilitySize {
                        PlayerStill(title: next.seriesName ?? next.name, request: model.artworkRequest(for: next))
                            .frame(width: 128, height: 72).clipped().clipShape(.rect(cornerRadius: Artwork.cornerRadius))
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        if let show = PlayerPills.upNextShow(next, after: model.item) {
                            Text(show).font(.subheadline).foregroundStyle(.overArtworkSecondary).lineLimit(1)
                        }
                        Text(PlayerPills.upNextTitle(next, after: model.item)).font(.headline).lineLimit(2)
                        if let length = EpisodeLabels.length(next) { Text(length).font(.subheadline).foregroundStyle(.overArtworkSecondary) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Button("Play") {
                        pressed += 1; model.session.noteInput(); model.session.play()
                    }
                    .font(.subheadline).primaryButton(floating: true).fixedSize()
                    .accessibilityLabel(model.queue == nil ? "Play next episode, \(next.name)" : "Play next, \(next.name)")
                }
            }.padding(PanelLayout.margin).frame(maxWidth: 376).foregroundStyle(.white)
                .panelSurface(.rect(cornerRadius: PanelLayout.corner))
                // Larger, the card is taller than a phone on its side.
                .dynamicTypeSize(...DynamicTypeSize.accessibility3)
                .touchHaptic(.impact(weight: .light), trigger: pressed)
                .onChange(of: announcement(next.name), initial: true) { _, text in
                    AccessibilityNotification.Announcement(text).post()
                }
        }
    }

    private func announcement(_ title: String) -> String {
        PlayerPills.upNextAnnouncement(title: title, asksStillWatching: display.asksStillWatching,
            countdown: display.countingDown ? display.countdownSeconds : nil)
    }

    @ViewBuilder private var header: some View {
        if display.asksStillWatching {
            Text("Still watching?")
        } else if let deadline = display.countdownDeadline {
            TimelineView(.periodic(from: deadline - Double(display.countdownSeconds), by: 1)) { context in
                let seconds = max(0, Int(deadline.timeIntervalSince(context.date).rounded(.up)))
                Text("Up Next in \(seconds)").monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: seconds)
            }
        } else if display.countingDown {
            Text("Up Next in \(display.countdownSeconds)").monospacedDigit()
        } else {
            Text("Up Next")
        }
    }
}
#endif
