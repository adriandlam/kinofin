#if os(iOS)
import Foundation
import KinofinKit
import KinofinModels
import SwiftUI

struct TitlePageView: View {
    let values: PagePresentation
    let targets: [RemoteTarget]
    let action: @MainActor (TitlePageAction) -> Void
    let playOn: @MainActor (RemoteTarget) -> Void
    let retry: @MainActor () async -> Void
    /// Play's menu: This iPhone and every device, the chosen one checked. Choosing one plays there and stays chosen.
    var devices: [DeviceSheetRow] = []
    var chooseDevice: @MainActor (RemoteModel.Destination) -> Void = { _ in }
    /// The line under Play: what it starts with, nil with nothing to choose, and whether that is still to come.
    var tracks: PageTracks? = nil
    var tracksLoading = false
    var download: ((CGFloat) -> AnyView)? = nil
    var seasonDownloads: TitleSeasonDownloadMenu? = nil
    var keepingEpisodes = false
    var downloaded = false
    var downloadLoading = false
    /// With no server in reach a film's download can still be added, to wait for its own.
    var queuesDownload = false
    var downloadQueued = false
    var seasonCompletion: TouchDownloads.Completion? = nil
    var activeDownloadCount = 0
    var activeDownload: (status: String, progress: Double, stopped: Bool, outOfSpace: Bool)? = nil
    var toggleDownload: () -> Void = {}
    /// Asked before a pause that loses what has downloaded.
    var pauseWords: DestructiveWords? = nil
    /// nil where Download Next would do nothing.
    var downloadNext: (() -> Void)? = nil
    var stopDownload: () -> Void = {}
    /// Trakt connected: the person's rating (nil when unrated), and Rate on Trakt in the ellipsis menu. nil without Trakt.
    var trakt: PageTraktRating? = nil
    var rate: @MainActor (Int?) -> Void = { _ in }
    /// More's entries from the shared title menu rules.
    var menuGroups: [ItemMenuGroup] = []
    /// An episode and everything before it, for its hold menu.
    var markUpTo: @MainActor (MergedItem) -> EpisodesMark? = { _ in nil }
    /// A cast face's page: what they're in. nil leaves the faces as pictures.
    var personPage: (@MainActor (MergedItem) -> AnyView)? = nil
    var related: [LibraryPoster] = []
    var relatedPlay: @MainActor (MergedItem, RemoteTarget?) -> Void = { _, _ in }
    var relatedPage: (@MainActor (MergedItem) -> AnyView)? = nil
    /// The More Like This shelf's place came into view: its titles can be looked for.
    var relatedWanted: @MainActor () -> Void = {}
    /// Request More Seasons…'s choices, opened from More so the iPad's popover points at it.
    var requestMoreSeasons: (() -> AnyView)? = nil
    /// Every episode request failed: the Episodes heading says so, with Try Again.
    var episodesFailed = false
    /// One episode, or a season, opened its show: the page starts with the episodes in view, not at its top.
    var opensAtEpisodes = false
    /// Once: coming back from an actor or a similar title, the page is where it was left.
    @State private var stoodAtEpisodes = false
    @State private var relatedSelection: ZoomPush<MergedItem>?
    @ScaledMetric(relativeTo: .body) private var posterScale = 1.0
    @AppStorage(Preferences.Key.posterSize.rawValue) private var posterSize = Preferences.Default.posterSize
    var playOverlay: AnyView? = nil
    var downloadOverlay: AnyView? = nil
    var seasonOverlay: AnyView? = nil
    var initialScrollY: ((CGFloat) -> CGFloat)? = nil
    var overviewExpanded = false
    var episodeAnchor: String? = nil
    @State private var scrollPosition = ScrollPosition(edge: .top)
    @Environment(\.horizontalSizeClass) private var width
    @State var stopQuestion: DestructiveQuestion? = nil
    /// Download Seasons… open, from the show's download menu.
    @State var choosingSeasons = false
    @State private var finishedSeasonDownloads: TouchDownloads.Completion?
    @State var showingInfo = false
    @State var showingRating = false
    @State private var requestingSeasons = false
    /// The season chosen last lies after the one shown: its row comes in from the right, else from the left.
    @State private var seasonForward = true
    /// Get Info's picked copy; nil is the one the page plays.
    @State private var infoCopy: String?
    /// The copy Get Info describes: the picked one, else the one the page plays, else the first; never a blank picker.
    private var infoCopyShown: String? { values.infoCopies.first { $0.id == infoCopy }?.id ?? values.infoCopyID }
    private var shownInfo: [PageFact] { values.infoCopies.first { $0.id == infoCopyShown }?.info ?? values.info }
    @State private var naming: MergedItem?
    /// The backdrop still under the bar.
    @State private var backdropShown = true
    /// Artwork from the shared table, scaled with Dynamic Type.
    @ScaledMetric(relativeTo: .body) private var scaledExtraWidth = Artwork.extraWidth
    private var extraWidth: CGFloat { min(scaledExtraWidth, Artwork.extraWidth * Artwork.maxTileScale) }
    @ScaledMetric(relativeTo: .body) private var faceSize = Artwork.face
    /// The title's box: a logo at its largest, or two lines of Large Title. Fixed, so a logo arriving moves nothing.
    @ScaledMetric(relativeTo: .largeTitle) private var headingHeight: CGFloat = 96
    /// Every circle's symbol box and Play's label height, so the row's buttons stand one height whatever the glyph.
    @ScaledMetric(relativeTo: .body) private var symbolSize: CGFloat = 24
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var plays = 0
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The resume caption and its time side by side, or stacked at accessibility sizes, where one line can't hold both.
    private var captionLayout: AnyLayout {
        typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
    }

    var body: some View {
        GeometryReader { geometry in
            page(lift: PadLayout.wide(width) ? 0 : PhoneHero.lift(geometry.screenHeight))
        }
        .ignoresSafeArea(edges: .top)
    }

    private static let episodesID = "episodes"
    private func page(lift: CGFloat) -> some View {
        let wide = PadLayout.wide(width)
        let heroTop = wide ? 170 : 176 + lift
        let contents = ScrollView {
            VStack(alignment: .leading) {
                hero(top: heroTop, backdropHeight: wide ? 600 : 500 + lift, wide: wide)
                // 36 pt between sections, as the TV app and App Store space theirs: 8 ran them together (owner, 2026-12-14).
                VStack(alignment: .leading, spacing: 36) {
                    if showsEpisodes { episodeSection.id(Self.episodesID) }
                    if values.isWhole {
                        details.transition(.opacity)
                    } else {
                        // A place and no more: Information's heading, alone here, moved as the cast came in above it.
                        Group { if castSpins { LoadingIndicator() } else { Color.clear } }
                            .frame(maxWidth: .infinity, minHeight: faceSize + 80)
                    }
                    // Extras, then More Like This, arrive after the page: at its end, nothing above them moves. Each fades
                    // by its own transition, as neither comes with `loaded`.
                    if !values.extras.isEmpty { extras.transition(.opacity.animation(reduceMotion ? nil : TouchMotion.easeOut(0.2))) }
                    if !related.isEmpty { relatedShelf.transition(.opacity.animation(reduceMotion ? nil : TouchMotion.easeOut(0.2))) }
                }
                .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: values.isWhole)
                .padding(.top)
            }
            .padding(.bottom)
            .refreshSpinnerBelowBar()
        }
        return Group {
            if let initialScrollY {
                contents.scrollPosition($scrollPosition)
                    .task {
                        await Task.yield()
                        scrollPosition.scrollTo(y: initialScrollY(lift))
                    }
            } else if opensAtEpisodes {
                ScrollViewReader { proxy in
                    contents.onAppear {
                        if !stoodAtEpisodes { proxy.scrollTo(Self.episodesID, anchor: .bottom) }
                        stoodAtEpisodes = true
                    }
                }
            } else {
                contents
            }
        }
        .animation(reduceMotion ? nil : TouchMotion.toggle, value: values.downNote)
        .animation(reduceMotion ? nil : TouchMotion.toggle, value: values.watchBar != nil)
        .animation(TouchMotion.easeOut(0.4), value: unavailableSaturation)
        // No dark band over the artwork; once the title nears the bar, the system's edge keeps the words off the back
        // button and the clock.
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top < heroTop - 120
        } action: { _, shown in backdropShown = shown }
        .scrollEdgeEffectHidden(backdropShown, for: .top)
        .background(Color(.systemBackground)).preferredColorScheme(.dark)
        // The hero says the title; the bar keeps it for the way back.
        .navigationTitle(values.item.name).navigationBarTitleDisplayMode(.inline).toolbar(removing: .title)
        .navigationDestination(item: $relatedSelection) { opened in
            relatedPage?(opened.page).zoomDestination(opened.zoom).environment(\.playWidths, nil)
        }
        .newPlaylistAlert(for: $naming) { name, _ in action(.newPlaylist(name)) }
        // Stop Download asks first on iPhone and iPad alike, in Downloads' words.
        .asksFirst($stopQuestion)
    }

    private func hero(top: CGFloat, backdropHeight: CGFloat, wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            heroContent
            notes
        }
        .frame(maxWidth: wide ? 520 : .infinity, alignment: .leading)
        .browseMargins().padding(.top, top).padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .top) { backdrop(height: backdropHeight, wide: wide).saturation(unavailableSaturation) }
        .overlay(alignment: .topLeading) {
            playOverlay?.padding(.leading, 16).offset(y: top + headingHeight + metadataHeight + 32)
        }
        .overlay(alignment: .bottomTrailing) { downloadOverlay }
        .zIndex(playOverlay != nil || downloadOverlay != nil ? 1 : 0)
    }

    /// What went wrong, with Try Again; or, when every server answered and there's nothing to play, just that.
    @ViewBuilder private var notes: some View {
        if values.downNote != nil { EmptyView() }
        else if let note = values.emptyNote { Text(note).font(.subheadline).foregroundStyle(.secondary).frame(minHeight: 44) }
    }

    @ViewBuilder private var heroContent: some View {
        if values.item.type == .episode {
            Text(" ").font(.subheadline.weight(.semibold)).hidden().accessibilityHidden(true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .leading) {
                    if let show = values.item.seriesName {
                        CaptionFactsView(facts: CaptionFacts([show, Spoilers.number(values.item)]))
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.overArtworkSecondary).lineLimit(1)
                    }
                }
        }
        heading.saturation(unavailableSaturation)
        let line = values.metadata.line
        MetadataLineView(line: line, showsScore: false, watched: values.watched,
            reservesRows: true, reservesRatings: values.reservesRatingsRow, showsRatings: values.reservesRatingsRow)
        buttons
        if showsTracksLine {
            PageTracksLine(tracks: tracks, loading: tracksLoading, item: values.resumeItem, action: action).transition(.opacity)
        }
        // Under the Play it turns off, in place of the glass banner over the tab bar (owner, 2026-12-19).
        if let note = values.downNote { ServerStatusLine(text: note, online: values.online, signIn: values.signIn, retry: retry).transition(.opacity) }
        if !values.reservesRatingsRow, !line.badges.isEmpty {
            MetadataLineView(line: MetadataLine([], badges: line.badges), showsScore: false)
        }
        // The resume caption and overview come after Play: what they do never moves the controls.
        resume

        PageOverview(text: values.item.overview ?? "", loading: !values.isWhole, spins: !values.isShow, expanded: overviewExpanded)
    }

    @ScaledMetric(relativeTo: .subheadline) private var metadataHeight: CGFloat = 20

    /// The artwork at a height of its own, not the hero's: what loads under it can't stretch or re-crop it.
    @ViewBuilder private func backdrop(height: CGFloat, wide: Bool) -> some View {
        Group {
            if wide { picture(values.backdrop, keepsUntilReplaced: true).shadedUnderBar(leading: true) }
            else { TallBackdrop { picture(values.backdrop, keepsUntilReplaced: true) } }
        }
            .frame(height: height)
            .overlay { LinearGradient.heroScrim }
    }

    /// A title that can't play right now loses most of its colour, artwork and title alike (owner, 2026-12-13).
    private var unavailableSaturation: Double { values.downNote == nil ? 1 : 0.15 }

    private var heading: some View {
        TitleLogo(request: values.logo, title: values.item.name, height: headingHeight, settled: values.isWhole)
    }

    @Environment(\.playWidths) private var playWidths

    private var buttons: some View {
        TitleActionRow(playWidths: playWidths) { mainButton } circles: { secondaryButtons }
    }

    private var downloadGlyph: TitleDownloadGlyph.Phase {
        if let activeDownload {
            if activeDownload.outOfSpace { return .outOfSpace(activeDownload.progress) }
            return downloadQueued ? .waiting : .progress(activeDownload.progress, paused: activeDownload.stopped)
        }
        if downloaded { return .downloaded }
        if downloadLoading { return .waiting }
        if finishedSeasonDownloads != nil { return .downloaded }
        return keepingEpisodes ? .keeping : .idle
    }

    @ViewBuilder private var secondaryButtons: some View {
        TouchHeartButton(on: values.merged.isFavorite, toggle: { action(.favorite) }, symbolSize: symbolSize, floating: true)
        if let seasonDownloads {
            Menu {
                seasonDownloads.choosing { choosingSeasons = true }
                if let activeDownload { downloadMenu(activeDownload) }
            } label: {
                TitleDownloadGlyph(state: downloadGlyph, size: symbolSize)
            }
            .menuOrder(.fixed)
            .menuIndicator(.hidden)
            .circleButton(floating: true)
            // Nothing downloads while the show's servers are out of reach; a running download can still be stopped.
            .disabled(values.downNote != nil && activeDownload == nil)
            .accessibilityLabel("Download Episodes")
            .accessibilityValue(seasonDownloadStatus)
            .onChange(of: seasonCompletion) { _, completion in
                if activeDownload == nil { finishedSeasonDownloads = completion }
            }
            .onChange(of: downloadLoading || activeDownload != nil) { _, running in
                if running { finishedSeasonDownloads = nil }
            }
            .task(id: finishedSeasonDownloads) {
                guard finishedSeasonDownloads != nil else { return }
                // Keep the season menu's usual glyph available for another batch.
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                finishedSeasonDownloads = nil
            }
            .touchOptions(isPresented: $choosingSeasons, idealHeight: seasonDownloads.listHeight) {
                DownloadSeasonsSheet(servers: seasonDownloads.seasonLists, season: seasonDownloads.season, download: seasonDownloads.downloadSeasons)
            }
        } else if activeDownload != nil || download != nil {
            ZStack {
                if let activeDownload {
                    Menu {
                        downloadMenu(activeDownload)
                    } label: {
                        TitleDownloadLabel(size: symbolSize)
                    }
                    .menuOrder(.fixed)
                    .menuIndicator(.hidden)
                    .accessibilityLabel("Download")
                    .accessibilityValue(activeDownload.status)
                } else if let download {
                    download(symbolSize)
                }
            }
            .environment(\.titleDownloadPhase, downloadGlyph)
            .circleButton(floating: true)
            // Dimmed with Play while no server can be reached and nothing here knows its file; a finished download can
            // still be deleted. Outside the button's look, which reads it: inside, the arrow stayed as bright as ever.
            .disabled(values.downNote != nil && activeDownload == nil && !downloaded && !queuesDownload)
        }
        Menu { menuContents } label: { Image(systemName: "ellipsis").frame(width: symbolSize, height: symbolSize) }
            .menuIndicator(.hidden).circleButton(floating: true).accessibilityLabel("More")
            // Taller than the usual: Copy, the file and Information; UIKit fits it to the screen.
            .touchOptions(isPresented: $showingInfo, idealHeight: nil) { infoSheet }
            // Its own anchor: two popovers on one view don't present reliably.
            .background {
                Color.clear.touchOptions(isPresented: $requestingSeasons,
                    idealHeight: RequestSeasonsSheet.popoverHeight(seasons: values.seasons.count)) { requestMoreSeasons?() }
            }
            .background {
                Color.clear.popover(isPresented: $showingRating) {
                    TraktRatingPopover(title: values.item.name, rating: trakt?.rating, rate: rate)
                }
            }
    }

    private func askToStopDownload() {
        DestructiveQuestion.perform(.stopDownload, question: $stopQuestion,
            words: .stop(values.item.name, episodes: activeDownloadCount)) { stopDownload() }
    }

    private var seasonDownloadStatus: String {
        if let activeDownload { return activeDownload.status }
        if downloadLoading { return "Starting Download" }
        if finishedSeasonDownloads != nil || downloaded { return "Downloaded" }
        return keepingEpisodes ? "Keeping unwatched episodes" : ""
    }

    @ViewBuilder private func downloadMenu(_ active: (status: String, progress: Double, stopped: Bool, outOfSpace: Bool)) -> some View {
        // How far it is, or why it waits or stopped, as a finished one's menu says what is here.
        Section(active.status) {
            if let downloadNext {
                Button(TouchItemMenu.title(.downloadNext), systemImage: TouchItemMenu.symbol(.downloadNext),
                    action: downloadNext)
            }
            Button(TouchItemMenu.title(active.stopped ? .resumeDownload : .pauseDownload), systemImage: active.stopped ? "arrow.down.circle" : "pause.circle") {
                if !active.stopped, let pauseWords { stopQuestion = DestructiveQuestion(pauseWords) { toggleDownload() } } else { toggleDownload() }
            }
            Button(TouchItemMenu.title(.stopDownload), systemImage: TouchItemMenu.symbol(.stopDownload), role: .destructive) {
                askToStopDownload()
            }
        }
    }

    /// Its room is kept while the page loads. Not with nothing to play, nor with nothing to say: no choice and no length.
    private var showsTracksLine: Bool {
        values.downNote == nil && values.emptyNote == nil
            && (tracks != nil || tracksLoading || values.resumeItem?.representative.runTimeTicks != nil)
    }

    /// One control, as the TV app's: a tap plays where the destination is; a long press opens where to play. Playing on
    /// another device, its glyph is that device's.
    private var mainButton: some View {
        let glyph = values.destinationName == nil ? "play.fill" : devices.first(where: \.isSelected)?.glyph ?? "airplayvideo"
        return Menu { playContents } label: {
            Label("Resume", systemImage: glyph).hidden()
                .overlay {
                    Label(values.playLabel, systemImage: glyph).contentTransition(.opacity)
                        .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: values.playLabel)
                }
                .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                // No minimum: growing from the spotlight's Play, it starts narrower than the room kept for "Resume".
                .frame(minWidth: PadLayout.wide(width) ? nil : 0, maxWidth: PadLayout.wide(width) ? nil : .infinity, minHeight: symbolSize)
        } primaryAction: { plays += 1; action(.play) }
        .holdHaptic()
        // A Menu's primary action plays none of its own: the light tap Home's Play gives.
        .touchHaptic(.impact(weight: .light), trigger: plays)
        .primaryButton(floating: true)
        .accessibilityLabel(values.mainAccessibilityLabel)
        .accessibilityHint("Touch and hold to choose where it plays")
        .disabled(!values.canPlay)
    }

    @ViewBuilder private var playContents: some View {
        if !devices.isEmpty {
            Section("Play On") {
                ForEach(devices) { row in
                    // A toggle so the menu checks the chosen device; either way, choosing plays.
                    // No device symbol (owner, 2026-12-12).
                    Toggle(isOn: Binding(get: { row.isSelected }, set: { _ in chooseDevice(row.destination) })) {
                        Text(row.name)
                        if !row.isEnabled, let status = row.status { Text(status) }
                    }
                    .disabled(!row.isEnabled || !values.canPlay)
                }
            }
        }
    }

    /// Every entry of the title's menu, in its groups, the destructive last; Play On with the other ways to play.
    @ViewBuilder private var menuContents: some View {
        let hasPlayGroup = menuGroups.contains { $0.kind == .play }
        let hasStateGroup = menuGroups.contains { $0.kind == .state }
        let resumeItem = values.resumeItem.flatMap { TouchItemMenu.resumeCopy(for: $0) == nil ? nil : $0 }
        if !hasPlayGroup, offersPlayOn { Section { playOnMenu } }
        if !hasStateGroup, let resumeItem { Section { RemoveFromContinueWatchingButton(item: resumeItem) } }
        ForEach(Array(menuGroups.enumerated()), id: \.offset) { _, group in
            Section {
                ForEach(group.entries, id: \.self) { menuEntry($0) }
                if group.kind == .play, offersPlayOn { playOnMenu }
                // With the watched mark: both say where you are in it.
                if group.kind == .state, let resumeItem { RemoveFromContinueWatchingButton(item: resumeItem) }
                if group.kind == .lists || (group.kind == .info && !menuGroups.contains { $0.kind == .lists }) {
                    if requestMoreSeasons != nil {
                        Button("Request More Seasons…", systemImage: "plus") { requestingSeasons = true }
                    }
                }
            }
        }
    }
    /// Play's own menu lists the devices when there are any: More doesn't offer a second, different list.
    private var offersPlayOn: Bool { devices.isEmpty && !targets.isEmpty }
    private var playOnMenu: some View {
        Menu("Play On", systemImage: "play.tv") {
            PlayOnTargets(targets: targets, play: playOn)
        }
    }
    @ViewBuilder private func menuEntry(_ entry: ItemMenuEntry) -> some View {
        switch entry {
        case .addToPlaylist:
            AddToPlaylistMenu(rows: values.playlists, newPlaylist: { naming = values.merged }) { action(.playlist($0.id)) }
        case .rateOnTrakt:
            if let trakt {
                Button(TouchItemMenu.title(entry), systemImage: trakt.rating == nil ? "star" : "star.fill") {
                    showingRating = true
                }
            }
        default:
            Button(TouchItemMenu.title(entry), systemImage: TouchItemMenu.symbol(entry), role: entry.isDestructive ? .destructive : nil) {
                if entry == .getInfo { showingInfo = true } else { action(.menu(entry)) }
            }
            // As in a tile's menu (`ItemMenuItems.entry`).
            .accessibilityRemoveTraits(.isSelected)
        }
    }

    /// Home and the lists know how far a title was watched, so its bar is here from the first frame. Room held for one
    /// while the page loaded closed up on a title nobody had started, and the words under it jumped (owner,
    /// 2026-12-21). A bar that does come late, or goes, moves them gently: the page's animation. Every show has the line
    /// over it, for the episode Play starts, so that one's room is held and stays.
    @ViewBuilder private var resume: some View {
        if values.watchBar != nil || values.isShow && values.emptyNote == nil { watchBar.transition(.opacity) }
    }

    private var watchBar: some View {
        // One line above the bar: what plays (a show's number and episode, together), then the time left trailing; a
        // movie has only the time left.
        VStack(spacing: 8) {
            captionLayout {
                if values.isShow {
                    let caption = values.touchWatchCaption
                    Text(caption.parts.isEmpty ? " " : caption.parts.joined(separator: ", "))
                        .fontWeight(.semibold).foregroundStyle(.white).lineLimit(1)
                        .accessibilityLabel(caption.text).accessibilityHidden(caption.parts.isEmpty)
                }
                if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
                if values.watchBar != nil {
                    Text(values.watchTrailing).foregroundStyle(.overArtworkSecondary).monospacedDigit().fixedSize()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let bar = values.watchBar { ProgressCapsule(fraction: bar.fraction).transition(.opacity) }
        }
        .font(.subheadline)
    }
    /// The cast and Information, in together once the page is whole.
    private var details: some View {
        VStack(alignment: .leading, spacing: 36) {
            if !values.cast.isEmpty { cast }
            PageInformation(rows: values.facts + [TraktRatingPopover.fact(trakt?.rating)])
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // More Like This is asked for once the page's end, where it goes, first scrolls into view. The end has its own
        // mark: Information isn't there for a title with nothing to put in it, as many shows are.
        .overlay(alignment: .bottom) {
            Color.clear.frame(height: 1).onScrollVisibilityChange { if $0 { relatedWanted() } }
        }
    }
    /// One spinner while the page loads, the others only keep their places (HIG progress indicators): the episode
    /// strip's on a show; on a movie the description's while it has none, else the cast's.
    private var castSpins: Bool { !values.isShow && !(values.item.overview ?? "").isEmpty }

    /// Not for a show whose servers are away and whose page was never kept: a heading with nothing under it.
    private var showsEpisodes: Bool {
        values.isShow && values.emptyNote == nil && !(values.loaded && values.seasons.isEmpty && !episodesFailed)
    }

    private var episodeSection: some View {
        VStack(alignment: .leading) {
            // One heading, a section title's size and 44 pt tall, from loading to the season menu.
            if !values.loaded && values.seasons.isEmpty {
                SectionTitle("Episodes").frame(minHeight: 44).browseMargins()
                PageEpisodeStrip.Loading()
            } else if values.seasons.isEmpty && episodesFailed {
                SectionTitle("Episodes").frame(minHeight: 44).browseMargins()
                VStack(spacing: 12) {
                    Text("Couldn’t Load Episodes").font(.headline)
                    // The hero's own Try Again stands when the whole title failed.
                    if values.downNote == nil {
                        TryAgainButton(retry: retry)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 150)
            } else {
                // Nothing to choose among: no episodes, or none of them numbered.
                if values.seasons.allSatisfy({ $0 == EpisodesPresentation.unknownSeason }) {
                    SectionTitle("Episodes").frame(minHeight: 44).browseMargins()
                } else {
                    SeasonMenu(seasons: values.seasons, selected: values.season, select: { season in
                        seasonForward = (values.seasons.firstIndex(of: season) ?? 0) >= (values.seasons.firstIndex { $0 == values.season } ?? 0)
                        action(.season(season))
                    }, alignsLeading: true)
                        .font(.title2.bold()).frame(minHeight: 44).browseMargins()
                }
                PageEpisodeStrip(rows: values.episodes, stand: EpisodeStand(opened: episodeAnchor, next: values.scrollID, answered: values.loaded),
                    select: { plays += 1; action(.episode($0)) }, targets: targets,
                    playOn: { action(.episodeOn($0, $1)) }, playHere: { action(.episodeHere($0)) },
                    playFromStart: { action(.episodeFromStart($0)) }, markUpTo: markUpTo)
                    .id(values.season).transition(TouchMotion.seasonRow(forward: seasonForward, reduceMotion: reduceMotion))
            }
        }
        // A season's row comes in from its side, as the Mac's show page does.
        .animation(reduceMotion ? TouchMotion.easeOut(0.2) : TouchMotion.move, value: values.season)
        .overlay(alignment: .topLeading) { seasonOverlay }
        .zIndex(seasonOverlay != nil ? 1 : 0)
    }

    private var extras: some View {
        VStack(alignment: .leading) {
            SectionTitle("Extras").browseMargins()
            ScrollView(.horizontal) {
                // The episode strip's type and rhythm, the shelf of stills above it.
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(values.extras) { tile in
                        Button { plays += 1; action(.extra(tile.id)) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                picture(tile.picture).frame(width: extraWidth, height: extraWidth * 9 / 16)
                                    .clipShape(.rect(cornerRadius: Artwork.cornerRadius))
                                    .padding(.bottom, 2)
                                Text(tile.title).font(.headline).lineLimit(1)
                                Text(tile.trailing).font(.subheadline).foregroundStyle(.secondary)
                            }.frame(width: extraWidth, alignment: .leading)
                        }.buttonStyle(TilePress()).hoverEffect(.lift)
                    }
                }
                .browseMargins().scrollTargetLayout()
            }.scrollTargetBehavior(.viewAligned).scrollClipDisabled().scrollIndicators(.hidden)
        }
    }

    private var relatedShelf: some View {
        VStack(alignment: .leading) {
            SectionTitle("More Like This").browseMargins()
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top) {
                    ForEach(related) { poster in
                        let zoom = "related/\(values.merged.id)/\(poster.id)"
                        Button { relatedSelection = .init(page: poster.item, zoom: zoom) } label: {
                            LibraryPosterView(value: poster, zoom: zoom)
                        }
                        .frame(width: Artwork.homeTile(landscape: false, wide: PadLayout.wide(width), scale: posterScale, posterSize: posterSize).width)
                        .buttonStyle(TilePress(title: poster.item))
                        .itemMenu(poster.item, targets: targets, play: relatedPlay,
                            open: { relatedSelection = .init(page: $0, zoom: zoom) },
                            preview: ItemMenuPreview(request: poster.picture, item: poster.item, title: poster.title))
                    }
                }
                .browseMargins().scrollTargetLayout()
            }.scrollTargetBehavior(.viewAligned).scrollClipDisabled().scrollIndicators(.hidden)
        }
    }

    private var cast: some View {
        VStack(alignment: .leading) {
            SectionTitle("Cast").browseMargins()
            ZStack(alignment: .topLeading) {
                // The lazy row is as tall as its first face: two lines of name and the longest role hold their room.
                castTile(picture: nil, name: " \n ", role: values.cast.map(\.role).max { $0.count < $1.count } ?? "").hidden()
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        // Asked here and not for each face, which would make them all to count them.
                        if let personPage {
                            ForEach(values.cast) { person in
                                // A face opens what they're in, pushed on this page's stack.
                                NavigationLink { personPage(person.person) } label: {
                                    castTile(picture: person.picture, name: person.title, role: person.role)
                                }
                                .buttonStyle(TilePress()).hoverEffect(.lift)
                                .accessibilityLabel(person.accessibilityLabel)
                            }
                        } else {
                            ForEach(values.cast) { castTile(picture: $0.picture, name: $0.title, role: $0.role) }
                        }
                    }
                    .browseMargins().scrollTargetLayout()
                }.scrollTargetBehavior(.viewAligned).scrollClipDisabled().scrollIndicators(.hidden)
            }
        }
    }
    private func castTile(picture request: URLRequest?, name: String, role: String) -> some View {
        VStack {
            picture(request).frame(width: faceSize, height: faceSize).clipShape(.circle)
                .overlay { if request == nil { Image(systemName: "person.fill").font(.title2).foregroundStyle(.secondary) } }
            VStack(spacing: 2) {
                Text(name).font(.subheadline).lineLimit(2)
                if !role.isEmpty { Text(role).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
            }
            .multilineTextAlignment(.center)
            // Up to two lines each, whatever the first face's took.
            .fixedSize(horizontal: false, vertical: true)
        }.frame(width: faceSize).contentShape(.rect)
            .accessibilityElement(children: .ignore).accessibilityLabel(PersonPresentation.faceLabel(name: name, role: role))
    }
    private var infoSheet: some View {
        NavigationStack {
            Form {
                // Several copies: the Mac's Copy picker, which only changes what this sheet describes.
                if !values.infoCopies.isEmpty {
                    Picker("Copy", selection: Binding(get: { infoCopyShown }, set: { infoCopy = $0 })) {
                        ForEach(values.infoCopies) { copy in
                            // Two lines in one item: the menu shows the warning as its subtitle.
                            VStack {
                                Text(copy.title)
                                if let warning = copy.warning { Text(warning) }
                            }
                            .tag(Optional(copy.id))
                        }
                    }
                }
                Section {
                    // Values select and copy with the system's edit menu; the labels, as controls' are, don't.
                    ForEach(shownInfo, content: infoRow)
                }
                ForEach(values.infoSections(copyID: infoCopyShown)) { section in
                    Section(section.title) {
                        if let path = section.location {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Location")
                                Text(path).font(.footnote.monospaced()).foregroundStyle(.secondary)
                                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        ForEach(section.rows, content: infoRow)
                    }
                }
            }
                .fitsSheet()
                .navigationTitle("Get Info").navigationBarTitleDisplayMode(.inline)
                .touchOptionsClose { showingInfo = false }
        }
        .fittedSheet().preferredColorScheme(.dark)
        // Opaque, so the values' secondary grey doesn't sit on the artwork showing through the glass.
        .presentationBackground(Color(.systemGroupedBackground))
    }
    @ViewBuilder private func infoRow(_ row: PageFact) -> some View {
        // A track can have a language but no codec or other details.
        if row.value.isEmpty { Text(row.label) }
        else { LabeledContent { Text(row.value).textSelection(.enabled) } label: { Text(row.label) } }
    }
    private func picture(_ request: URLRequest?, keepsUntilReplaced: Bool = false) -> some View {
        HomePicture(request: request, keepsUntilReplaced: keepsUntilReplaced, artwork: .backdrop)
    }
}

extension LinearGradient {
    /// Under a title page's or Request page's words: clear at the top, dark enough by the title and facts that they read
    /// on bright artwork, then the page's background.
    static var heroScrim: LinearGradient {
        LinearGradient(stops: [.init(color: .clear, location: 0.15), .init(color: Color(.systemBackground).opacity(0.55), location: 0.5),
            .init(color: Color(.systemBackground), location: 1)], startPoint: .top, endPoint: .bottom)
    }
}

/// Trakt on a title page: whether the person has rated it.
struct PageTraktRating: Equatable {
    var rating: Int?
}


struct PageInformation: View {
    let rows: [PageFact]
    var loading = false
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let present = rows.filter { !$0.value.isEmpty }
        if loading || !present.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("Information")
                ForEach(present) { row in
                    let value = Text(row.value).contentTransition(.opacity)
                    Group {
                        // Only in a list does it stack by itself: beside its label, the largest text broke a name in
                        // two.
                        if typeSize.isAccessibilitySize {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(row.label)
                                value.foregroundStyle(.secondary)
                            }
                        } else {
                            LabeledContent(row.label) { value.multilineTextAlignment(.trailing) }
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(Text(row.accessibilityLabel ?? "\(row.label), \(row.value)"),
                        isEnabled: row.accessibilityLabel != nil)
                }
                .font(.subheadline)
                // No spinner: the cast's stands for the page.
                if loading { Color.clear.frame(height: 56) }
            }
            // Your Rating comes and goes, and changes, when the rating popover closes.
            .animation(reduceMotion ? nil : TouchMotion.toggle, value: present.map { [$0.label, $0.value] })
            // iPad: a readable width, so a label stays near its value.
            .frame(maxWidth: PadLayout.wide(width) ? 520 : nil, alignment: .leading)
            .browseMargins()
        }
    }
}

struct PageOverview: View {
    let text: String
    var loading = false
    /// False where another section's spinner stands for the page.
    var spins = true
    var reservesSpace = false
    @State var expanded = false
    @State private var fullHeight: CGFloat = 0
    @State private var collapsedHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var truncated: Bool { fullHeight > collapsedHeight + 1 }
    /// A space holds the lines; an empty text held none, and what stands under it dropped as the overview came in.
    private var summaryText: String { text.isEmpty ? " " : text }
    /// Three lines held only while there's no text yet (or when asked): a two-line overview doesn't leave a blank line.
    private var reservesLines: Bool { reservesSpace || text.isEmpty }

    var body: some View {
        if reservesSpace || loading || !text.isEmpty {
            Group {
                if truncated || expanded {
                    Button {
                        withAnimation(reduceMotion ? nil : TouchMotion.reveal) { expanded.toggle() }
                    } label: { summary.contentShape(.rect) }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(text)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint(expanded ? "Collapses the description" : "Shows the full description")
                } else {
                    summary.accessibilityHidden(text.isEmpty)
                }
            }
            .background(alignment: .topLeading) {
                Text(summaryText).lineLimit(3, reservesSpace: reservesLines).hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { collapsedHeight = $0 }
                Text(text).fixedSize(horizontal: false, vertical: true).hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
            }
            .overlay { if loading && spins && text.isEmpty { LoadingIndicator() } }
            .font(.callout).foregroundStyle(.overArtworkSecondary)
        }
    }

    // No "more": the system's ellipsis says there's more, and a tap anywhere on the text opens it.
    private var summary: some View {
        Group {
            if expanded { Text(text).fixedSize(horizontal: false, vertical: true) }
            else { Text(summaryText).lineLimit(3, reservesSpace: reservesLines) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif
