#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

struct EpisodesSheetView: View {
    let values: EpisodesPresentation
    let selectSeason: @MainActor (Int) -> Void
    let selectEpisode: @MainActor (EpisodeRow) -> Void
    var playFromStart: @MainActor (EpisodeRow) -> Void = { _ in }
    let retry: @MainActor () -> Void
    @State private var plays = 0
    /// The season chosen last lies after the one shown: its row comes in from the right, else from the left.
    @State private var seasonForward = true
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The strip's height (`EpisodeStripView`), which loading and failing keep too, so the sheet has one size.
    @ScaledMetric(relativeTo: .subheadline) private var stripHeight: CGFloat = 112.5 + 54
    /// The season row and the strip, with the bar, the grabber and the home indicator's room round them; a popover has
    /// only the bar.
    private var sheetHeight: CGFloat { 44 + 8 + stripHeight + (typeSize.isAccessibilitySize ? titleLine : 0) + (inPopover ? 84 : 130) }
    @Environment(\.touchOptionsIsPopover) private var inPopover
    /// The strip's titles take a second line at the accessibility sizes.
    @ScaledMetric(relativeTo: .headline) private var titleLine: CGFloat = 22
    @Environment(\.dynamicTypeSize) private var typeSize

    // The season is a menu, which plays its own feedback; an episode is a Play, with every Play's light tap.
    var body: some View {
        NavigationStack {
            VStack(alignment: .leading) {
                // The strip's own margin, so the menu's label and the stills share one leading edge.
                seasonMenu.padding(.horizontal, 16)
                episodeContent
                Spacer(minLength: 0)
            }
            .animation(reduceMotion ? TouchMotion.easeOut(0.2) : TouchMotion.move, value: values.season)
            .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: values.state)
            .touchHaptic(.impact(weight: .light), trigger: plays)
            .navigationTitle("Episodes").navigationBarTitleDisplayMode(.inline)
            // No Close in the iPad's popover from Now Playing's Episodes button: a tap outside closes it.
            .touchOptionsClose { dismiss() }
        }
        // Sized to its one row of episodes, not half the screen of empty glass; the iPad's form sheet too.
        .frame(idealHeight: sheetHeight)
        .presentationDetents([.height(sheetHeight), .large])
        .presentationSizing(.form.fitted(horizontal: false, vertical: true))
        .presentationDragIndicator(.visible).preferredColorScheme(.dark)
    }

    private var seasonMenu: some View {
        SeasonMenu(seasons: values.seasons, selected: values.season, select: { season in
            seasonForward = (values.seasons.firstIndex(of: season) ?? 0) >= (values.seasons.firstIndex(of: values.season) ?? 0)
            selectSeason(season)
        }, alignsLeading: true)
            .font(.headline)
    }

    @ViewBuilder private var episodeContent: some View {
        switch values.state {
        case .loading:
            LoadingIndicator().frame(maxWidth: .infinity, minHeight: stripHeight).accessibilityLabel("Loading episodes")
        case .failed:
            // As the player's own Episodes panel says it.
            VStack {
                Text(values.failure).font(.headline)
                Button("Try Again", action: retry).primaryButton()
            }
            .frame(maxWidth: .infinity, minHeight: stripHeight)
        case .ready:
            strip
        }
    }

    private var strip: some View {
        EpisodeStripView(rows: values.rows, scrollID: values.scrollID, animateScroll: values.animateScroll,
            select: { row in
                if !row.playing { plays += 1 }
                selectEpisode(row)
            }, playFromStart: playFromStart)
            .id(values.season).transition(TouchMotion.seasonRow(forward: seasonForward, reduceMotion: reduceMotion))
    }
}

struct RemoteEpisodesSheet: View {
    @Environment(HomeModel.self) private var home
    @Environment(TouchBrowsePreferences.self) private var browsePreferences: TouchBrowsePreferences?
    @Environment(RemoteModel.self) private var remote
    @Environment(\.dismiss) private var dismiss
    let target: RemoteTarget
    let model: EpisodesModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            EpisodesSheetView(values: model.presentation(position: remote.position(for: target, at: context.date), hideSpoilers: remote.hideSpoilers,
                episodeArtwork: browsePreferences?.values.episodeArtwork ?? .still,
                project: { home.projectWatched($0, server: $0.serverID) }),
                selectSeason: { number in Task { await model.selectSeason(number) } },
                selectEpisode: { row in
                    if !row.playing { remote.playEpisode(row.item, on: target) }
                    dismiss()
                }, playFromStart: { row in
                    remote.playEpisode(row.item, on: target, fromStart: true)
                    dismiss()
                }, retry: { if let source { Task { await model.retry(source) } } })
        }
        .task(id: source?.key) { if let source { await model.prepare(source) } }
    }

    private var source: EpisodesSource? { remote.episodesSource(for: target) }
}
#endif
