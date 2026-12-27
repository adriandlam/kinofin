import Foundation
import KinofinKit
import KinofinModels
import Testing

private func movie(_ name: String, genre: String? = "Drama", year: Int? = 2026, minutes: Int64? = 112) -> MergedItem {
    var item = BaseItem(id: name, name: name, serverID: "s1", type: "Movie")
    item.genres = genre.map { [$0] }; item.productionYear = year; item.runTimeTicks = minutes.map { $0 * 600_000_000 }
    item.officialRating = "TV-14"; item.communityRating = 7.3
    return MergedItem(id: name, copies: [ItemCopy(serverID: "s1", item: item)])
}

@Suite struct MetadataLineTests {
    @Test func metadataKeepsItsFactsAndUsesCommasForSpokenText() {
        #expect(MetadataLine(["Drama", "2026", "1 hr 52 min"]).text == "Drama, 2026, 1 hr 52 min")
        #expect(MetadataLine([nil, "2026", "", " "]).parts == ["2026"])
        #expect(MetadataLine([], rating: "", score: nil) == MetadataLine([]))
    }

    @Test func homesHeroAndATitlePageWriteTheSameLine() {
        let item = movie("The Long Way Home")
        let hero = HomeHero(item: item, servers: []).line
        let page = PageMetadata(item: item.representative).line
        #expect(hero.parts == ["Drama", "2026", "1 hr 52 min"] && page.parts == hero.parts)
        #expect(hero.text == "Drama, 2026, 1 hr 52 min" && page.text == hero.text)
        #expect(hero.rating == "TV-14" && page.rating == "TV-14" && hero.score == "7.3" && page.score == "7.3")
        #expect(PageMetadata(item: movie("Unknown", genre: nil, year: nil, minutes: nil).representative).line.text.isEmpty)
    }

    @Test func aShowsPageCountsItsSeasons() {
        var show = BaseItem(id: "show", name: "Harbour Lights", serverID: "s1", type: "Series")
        show.genres = ["Drama"]; show.productionYear = 2019
        #expect(PageMetadata(item: show, seasons: 4).line.text == "Drama, 2019, 4 Seasons")
        #expect(PageMetadata(item: show).line.text == "Drama, 2019")
    }

    @Test func aRequestPageWritesTheSameLine() {
        var title = SeerrTitle(tmdbID: 1, mediaType: .movie, title: "Far Shore", year: 2027, posterPath: nil, backdropPath: nil, overview: nil,
            status: .notRequested, download: nil)
        title.genres = ["Science Fiction"]; title.runtime = 157; title.rating = 7.9
        let line = RequestPagePresentation(title: title, choices: [], options: nil, canRequest: true).line
        #expect(line.text == "Science Fiction, 2027, 2 hr 37 min" && line.score == "7.9" && line.rating == nil)
    }

    @Test func aCollectionWritesTheSameLine() {
        let items = [movie("One", year: 2019, minutes: 100), movie("Two", year: 2022, minutes: 140), movie("Three", year: 2026, minutes: 161)]
        let values = LibraryGridPresentation(kind: .collection(movie("Fleet")), choice: GridChoice(), items: items, servers: [], down: [])
        #expect(values.collectionLine.text == "3 Movies, 2019 to 2026, 6 hr 41 min")
    }
}
