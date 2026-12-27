#if os(iOS)
#if DEBUG
import Foundation
import KinofinKit
import KinofinModels
import SwiftUI
import UIKit

/// Search's states with sample data. `search-open` is the whole shell on Home, choosing the search tab a moment later as
/// a tap does; the rest show where it settles.
struct SearchGalleryView: View {
    /// `search-empty`: nothing searched yet and no Recent, so an empty page. `search-unreachable`: no server answered.
    static let names: Set<String> = ["search", "search-empty", "search-results", "search-results-typing", "search-no-results", "search-unreachable", "search-open", "search-loading", "search-opened", "search-returned"]
    let name: String
    /// Inside another gallery's shell (`tab-bar`'s, `search-open`'s).
    var embedded = false
    @State private var text: String
    @State private var recent: [String]
    @State private var opened: SearchLink?
    /// `search-opened`: a result's page open over the results, the field still holding what was typed.
    private var resultsGallery: Bool { ["search-results", "search-results-typing", "search-opened", "search-returned"].contains(name) }

    init(name: String, embedded: Bool = false) {
        self.name = name
        self.embedded = embedded
        _text = State(initialValue: SearchGallerySamples.term(name))
        _recent = State(initialValue: name == "search-empty" ? [] : SearchGallerySamples.recent)
    }

    var body: some View {
        if embedded {
            page
        } else if name == "search-open" {
            LibraryGalleryView(name: "tab-bar", opensSearchAfter: .seconds(1))
        } else {
            let focuses = name == "search-results-typing"
                || (UIDevice.current.userInterfaceIdiom == .phone && SearchGallerySamples.term(name).isEmpty)
            TouchShell(hasMiniPlayer: false, homePage: AnyView(GalleryShellHome()), searchPage: AnyView(page), searchText: $text,
                navigation: TouchShellNavigation(tab: .search, searchFocusRequest: focuses ? 1 : 0)) { EmptyView() }
        }
    }

    private var page: some View {
        SearchScreen(values: values, text: $text, submit: {},
            removeRecent: { term in recent.removeAll { $0 == term } }, clearRecent: { recent = [] }, request: { _, _, _ in true },
            selection: { RequestMenuSelection(title: $0, options: RequestSamples.profileOptions) },
            open: { opened = $0 }, targets: [TitlePageSamples.target], serverNames: ["Bristol"])
            .environment(\.images, GalleryImages(posters: true).source)
            .navigationDestination(item: $opened) { destination($0) }
            // `search-opened`: a result tapped two seconds in, as a person would after typing.
            .modifier(OpensResult(link: name == "search-opened" || name == "search-returned" ? SearchGallerySamples.results(name).top.first.map { .item($0, zoom: "Top/\($0.id)") } : nil, returns: name == "search-returned", opened: $opened))
    }

    @ViewBuilder private func destination(_ link: SearchLink) -> some View {
        switch link {
        case .item(let item, let zoom): TitleGalleryPage(item: PageRules.show(from: item) ?? item).zoomDestination(zoom)
        case .seerr(let title, let zoom): RequestGalleryView.page(title, name: "request").zoomDestination(zoom)
        }
    }

    private var values: SearchPresentation {
        let typed = text == SearchGallerySamples.term(name)
        let results = typed ? SearchGallerySamples.results(name) : SearchResults()
        return SearchPresentation(term: text, results: results, nothingFound: typed && ["search-no-results", "search-unreachable"].contains(name), recent: recent,
            seerr: typed && resultsGallery ? SearchGallerySamples.seerr : nil, hasSeerr: true,
            seerrSettled: true, servers: TitlePageSamples.servers)
    }
}

private struct OpensResult: ViewModifier {
    @Environment(\.touchSearchResultOpen) private var resultOpen
    let link: SearchLink?
    var returns = false
    @Binding var opened: SearchLink?
    @State private var ran = false

    func body(content: Content) -> some View {
        content.onChange(of: opened != nil) { _, open in resultOpen(open) }.task {
            guard let link, !ran else { return }
            ran = true
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            opened = link
            guard returns else { return }
            // Its own task: this one ends as the results page leaves the screen.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                opened = nil
            }
        }
    }
}

@MainActor private enum SearchGallerySamples {
    static let recent = ["harbour", "night ferry"]

    static func term(_ name: String) -> String {
        switch name {
        case "search-results", "search-results-typing", "search-loading", "search-opened", "search-returned": "har"
        case "search-no-results": "harbr"
        case "search-unreachable": "dune"
        default: ""
        }
    }

    static func results(_ name: String) -> SearchResults {
        var results = SearchResults()
        switch name {
        case "search-results", "search-results-typing", "search-opened", "search-returned":
            results.top = [title("Harbour Lights", type: "Series", year: 2024), title("Second Harbour", type: "Movie", year: 2023).updatingUserData { $0.played = true },
                title("Harbour Nights", type: "Movie", year: 2021), title("The Harbourmaster", type: "Series", year: 2019),
                title("Hard Harbour", type: "Movie", year: 2026), title("Harbour Bells", type: "Movie", year: 2018),
                // Past the top six: Movies and TV Shows follow with these.
                title("Harbour Lights Revisited", type: "Series", year: 2025), title("North Harbour", type: "Movie", year: 2016)]
            results.episodes = [episode("The Harbour Master", show: "Night Ferry", season: 2, number: 4, played: true),
                episode("Harbour Day", show: "Harbour Lights", season: 1, number: 9, played: false),
                episode("Harbour Fog", show: "Harbour Lights", season: 3, number: 2, played: false)]
            results.videos = [title("Harbour Festival", type: "Video", year: 2024),
                title("Slow Harbour", type: "MusicVideo", year: 2021)]
            results.collections = [title("Harbour Collection", type: "BoxSet", year: nil)]
            results.playlists = [title("Harbour Weekend", type: "Playlist", year: nil)]
            results.people = [title("Ines Harborough", type: "Person", year: nil), title("Hart Harbin", type: "Person", year: nil),
                title("Mara Harlow", type: "Person", year: nil)]
        case "search-unreachable": results.answered = false
        default: break
        }
        return results
    }

    /// Not in the library: one to request, one asked for already.
    static var seerr: [SeerrTitle] {
        [SeerrTitle(tmdbID: 501, mediaType: .movie, title: "Safe Harbour", year: 2025, posterPath: nil, backdropPath: nil, overview: nil,
            status: .notRequested, download: nil),
         SeerrTitle(tmdbID: 502, mediaType: .movie, title: "Harbour of Glass", year: 2024, posterPath: nil, backdropPath: nil, overview: nil,
            status: .requested, download: nil)]
    }

    private static func title(_ name: String, type: ItemKind, year: Int?) -> MergedItem {
        var item = BaseItem(id: name, name: name, serverID: "bristol", type: type)
        item.productionYear = year
        return MergedItem(id: "bristol/\(name)", copies: [ItemCopy(serverID: "bristol", item: item)])
    }

    private static func episode(_ name: String, show: String, season: Int, number: Int, played: Bool) -> MergedItem {
        var item = BaseItem(id: name, name: name, serverID: "bristol", type: "Episode")
        item.seriesName = show; item.parentIndexNumber = season; item.indexNumber = number
        item.userData = UserData(played: played)
        return MergedItem(id: "bristol/\(name)", copies: [ItemCopy(serverID: "bristol", item: item)])
    }
}
#endif
#endif
