#if os(iOS)
#if DEBUG
import Foundation
import KinofinKit
import KinofinModels
import SwiftUI

/// Sample Library shelves, Genres states and Discover pages under the original Explore gallery names.
struct ExploreGalleryView: View {
    static let names: Set<String> = ["explore", "explore-loading", "explore-discover", "explore-no-seerr", "explore-empty",
        "explore-unreachable", "explore-discover-down", "explore-discover-in-library"]
    let name: String

    var body: some View {
        if name.hasPrefix("explore-discover") {
            RequestGalleryView(name: name == "explore-discover-down" ? "discover-no-seerr"
                : name == "explore-discover-in-library" ? "discover-in-library" : "discover")
        } else {
            LibraryGalleryView(name: UIDevice.current.userInterfaceIdiom == .phone ? "library" : name)
        }
    }
}

/// Library's sample Genres and recommendation shelves.
struct ExploreGalleryPage: View {
    let name: String
    let part: ExploreScreen.Part
    var openPage: ((ExplorePage) -> Void)? = nil

    var body: some View {
        ExploreScreen(values: values, part: part, openPage: openPage,
            serverNames: ["Bristol", "Edinburgh"], targets: [TitlePageSamples.target], play: { _, _ in }, destination: Self.destination,
            refresh: {})
            .environment(\.images, GalleryImages(posters: true).source)
    }

    private var values: ExplorePresentation {
        let servers = LibrarySamples.servers
        switch name {
        case "explore-loading":
            return ExplorePresentation(genres: nil, decades: [], because: [], failed: false, allServersDown: false, servers: servers, down: [])
        case "explore-empty":
            return ExplorePresentation(genres: [], decades: [], because: [], failed: false, allServersDown: false, servers: servers, down: [])
        case "explore-unreachable":
            return ExplorePresentation(genres: nil, decades: [], because: [], failed: true, allServersDown: true, servers: servers, down: [])
        default:
            return ExplorePresentation(genres: ExploreSamples.genres, decades: ExploreRules.decades(ExploreSamples.movies),
                because: ExploreSamples.because, failed: false, allServersDown: false, servers: servers, down: [])
        }
    }

    static func destination(_ page: ExplorePage) -> AnyView {
        switch page {
        case .library(let destination, let zoom):
            AnyView(LibraryGalleryDestination(destination: destination, screen: "", zoom: zoom))
        case .because(let title):
            AnyView(HomeShelfScreen(values: ExplorePresentation.becausePage(ExploreSamples.because.first { $0.title == title }
                    ?? ExploreRules.Because(title: title, items: []), servers: LibrarySamples.servers),
                targets: [TitlePageSamples.target], play: { _, _ in }, titlePage: { AnyView(TitleGalleryPage(item: $0)) })
                .environment(\.images, GalleryImages(posters: true).source))
        }
    }
}

@MainActor private enum ExploreSamples {
    static var genres: [ExploreRules.GenreTile] {
        ["Adventure", "Animation", "Comedy", "Crime", "Documentary", "Drama", "Family", "Science Fiction"].map { ExploreRules.GenreTile(name: $0, art: nil) }
    }

    /// The Library samples' movies (the 2020s), and enough older ones for a 2010s shelf.
    static var movies: [MergedItem] {
        let older = ["Ferry Season", "The Quiet Year", "Paper Lanterns", "Undertow", "Winter Rooms", "Harbour Master"].enumerated().map { index, name in
            var item = BaseItem(id: "older\(index)", name: name, serverID: "bristol", type: "Movie")
            item.productionYear = 2012 + index; item.runTimeTicks = 104 * 600_000_000
            item.dateCreated = Date(timeIntervalSince1970: Double(5_000 - index))
            return MergedItem(id: "bristol/older\(index)", copies: [ItemCopy(serverID: "bristol", item: item)])
        }
        return LibrarySamples.movies + older
    }

    static var because: [ExploreRules.Because] {
        let movies = LibrarySamples.movies
        return [ExploreRules.Because(title: "Low Tide", items: [movies[5], movies[8], movies[2], movies[10], movies[6]]),
            ExploreRules.Because(title: "Harbour Lights", items: Array(LibrarySamples.shows.dropFirst()))]
    }
}
#endif
#endif
