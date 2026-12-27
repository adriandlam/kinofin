#if os(iOS)
#if DEBUG
import KinofinKit
import KinofinModels
import SwiftUI

struct EpisodesGallerySheet: View {
    let hideSpoilers: Bool
    let close: () -> Void
    @State private var season = 4
    @State private var changedSeason = false
    @State private var failed: Bool

    init(hideSpoilers: Bool, failed: Bool, close: @escaping () -> Void) {
        self.hideSpoilers = hideSpoilers; self.close = close
        _failed = State(initialValue: failed)
    }

    var body: some View {
        EpisodesSheetView(values: values, selectSeason: { number in season = number; changedSeason = true },
            selectEpisode: { _ in close() }, retry: { failed = false })
            .environment(\.images, GalleryImages(stills: true).source)
    }

    private var values: EpisodesPresentation {
        let items = (5...12).map { episode(season: season, number: $0) }
        let playing = episode(season: 4, number: 7)
        return EpisodesPresentation(seasons: [1, 2, 3, 4, 0], season: season,
            rows: items.map { EpisodeRow(item: $0, current: playing, position: 1_920 * 10_000_000, hideSpoilers: hideSpoilers, client: nil) },
            state: failed ? .failed : .ready,
            scrollID: EpisodesPresentation.scrollTarget(episodes: items, playingID: playing.id, initial: !changedSeason), animateScroll: changedSeason)
    }

    private func episode(season: Int, number: Int) -> BaseItem {
        let names = ["Night Ferry", "The Harbour at Night", "Don't Do Anything Rash", "A Light Offshore", "What the Tide Kept", "The Other Shore", "A Quiet Signal", "Harbour Lights"]
        var item = BaseItem(id: season == 4 && number == 7 ? "episode" : "s\(season)e\(number)", name: names[number - 5], serverID: "gallery", type: "Episode")
        item.seriesID = "show"; item.seriesName = "Harbour Lights"
        item.parentIndexNumber = season; item.indexNumber = number; item.runTimeTicks = 51 * 600_000_000
        item.userData = UserData(played: season == 4 && number < 7)
        return item
    }
}
#endif
#endif
