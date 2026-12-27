#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

struct OfflineHomeView: View {
    let model: any DownloadLibraryReading
    var play: (Download) -> Void = { _ in }
    var playFromStart: (Download) -> Void = { _ in }
    var retry: @MainActor () async -> Void = {}
    var serverNames: [String] = []
    var online = true
    /// When one of those servers last answered.
    var lastReached: Date? = nil
    var connecting = false
    @Environment(HomeModel.self) private var home: HomeModel?
    @Environment(\.openTitle) private var openTitle
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var tileScale = 1.0
    /// A light tap says a Play took, as on online Home.
    @State private var plays = 0
    /// Home's still size, wide on an iPad.
    private var still: CGSize { Artwork.homeTile(landscape: true, wide: PadLayout.wide(width), scale: tileScale) }
    var body: some View {
        Group {
            if model.finished.isEmpty {
                ServersUnreachableView(serverNames: serverNames, retry: retry)
            } else {
                ScrollView {
                    VStack(alignment: .leading) {
                        if let away = home?.awayLine {
                            ServerStatusLine(text: away.text, online: online, lastReached: away.canRetry ? lastReached : nil, connecting: connecting, signIn: away.signIn, retry: retry).padding(.bottom)
                        } else if let status = PageRules.downNote(servers: serverNames, down: Dictionary(uniqueKeysWithValues: serverNames.map { ($0, $0) }),
                            online: online) {
                            ServerStatusLine(text: status, online: online, lastReached: lastReached, connecting: connecting, retry: retry).padding(.bottom)
                        }
                        if !resuming.isEmpty { continueWatching.padding(.bottom) }
                        DownloadShelf(model: model, play: { plays += 1; play($0) }, playFromStart: { plays += 1; playFromStart($0) }, offline: true,
                            serverNames: home?.servers.names ?? [:])
                    }.browseMargins().padding(.top)
                    // A tile taken off Continue Watching fades, as online Home's.
                    .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: resuming.map(\.id))
                }
            }
        }.background(Color(.systemBackground))
        .touchHaptic(.impact(weight: .light), trigger: plays)
    }
    private var resuming: [Download] { SavedFile.underWay(model.finished, item: model.item) }
    private var continueWatching: some View {
        VStack(alignment: .leading) {
            // Online Home's name for the same row.
            SectionTitle(HomeShelfKind.upNext.title)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(resuming) { d in
                        let item = model.item(d)
                        let title = item?.seriesName ?? item?.name ?? "Download"
                        // Online Home's tile, built from the download: its words and its bar.
                        let tile = model.merged(d).map { HomeTile(item: $0, landscape: true, servers: []) }
                        Button { plays += 1; play(d) } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                DownloadArtwork(item: item, title: title, landscape: true, store: model.store).frame(width: still.width, height: still.height)
                                    .overlay(alignment: .bottom) { HomeTileProgress(progress: tile?.progress ?? 0) }
                                    .clipShape(.rect(cornerRadius: Artwork.cornerRadius))
                                if let tile { HomeTileCaption(tile: tile) }
                                else { Text(title).font(.subheadline.weight(.semibold)).lineLimit(1) }
                            }.frame(width: still.width, alignment: .leading)
                        }.buttonStyle(TilePress()).contentShape(.hoverEffect, .rect(cornerRadius: Artwork.cornerRadius)).hoverEffect(.lift)
                        .accessibilityLabel(tile?.accessibilityLabel ?? title)
                        .itemMenu(model.merged(d), play: { _, _ in plays += 1; play(d) }, playFromStart: { _ in plays += 1; playFromStart(d) },
                            open: openTitle, offersOpen: true, preview: ItemMenuPreview(request: nil, landscape: true, title: title,
                                detail: item?.runTimeTicks.map(EpisodeLabels.runtime), overview: item?.overview,
                                store: model.store, localItem: item))
                    }
                }.scrollTargetLayout()
            }.scrollTargetBehavior(.viewAligned).scrollClipDisabled().scrollIndicators(.hidden)
        }
    }
}
#endif
