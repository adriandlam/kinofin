import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Observation
import Testing

private let now = Date(timeIntervalSince1970: 1_796_000_000)

private func title(_ name: String, _ type: SeerrMediaType = .movie, status: SeerrStatus = .notRequested, inMinutes: Double? = nil,
    fraction: Double = 0.72) -> SeerrTitle {
    SeerrTitle(tmdbID: name.count, mediaType: type, title: name, year: 2025, posterPath: nil, backdropPath: nil, overview: nil,
        status: status, download: inMinutes.map { SeerrDownload(finishes: now.addingTimeInterval($0 * 60), fraction: fraction) })
}

private func utcDay(_ year: Int, _ month: Int, _ day: Int) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar.date(from: DateComponents(year: year, month: month, day: day))!
}

private func server(_ name: String, profiles: [String] = ["HD-1080p"]) -> SeerrQualityServer {
    SeerrQualityServer(serverID: name.count, profileID: 1, profiles: profiles.enumerated().map { SeerrProfile(id: $0.offset + 1, name: $0.element) },
        name: name)
}

@Suite struct RequestsSectionTests {
    private let titles = [title("Low Tide", status: .downloading, inMinutes: 20), title("Glass Coast", status: .searching),
        title("Kestrel", .tv, status: .needsApproval), title("Ninth Wave", .tv, status: .declined),
        title("Quiet Orbit", status: .comingSoon(utcDay(2027, 6, 1))), title("Harbour", status: .available)]

    @Test func declinedRequestsWait() {
        let rows = RequestsRules.sections(titles, filter: .all)
        #expect(rows.map(\.0) == [.downloading, .waiting, .comingSoon, .ready])
        #expect(rows[1].1.map(\.title) == ["Glass Coast", "Kestrel", "Ninth Wave"])
        #expect(rows.map(\.0.title) == ["Downloading", "Waiting", "Coming Soon", "Ready to Watch"])
    }

    @Test func moviesAndShowsSplit() {
        let shows = RequestsRules.sections(titles, filter: .shows)
        #expect(shows.map(\.0) == [.waiting] && shows[0].1.map(\.title) == ["Kestrel", "Ninth Wave"])
        #expect(RequestsRules.sections(titles, filter: .movies).flatMap(\.1).allSatisfy { $0.mediaType == .movie })
    }

    @Test func aPhoneTileSaysWhichWaitAndWhenItsReady() {
        #expect(titles.prefix(4).map { RequestsRules.tileLine($0, now: now) } == ["Ready in 20 min", "Searching", "Needs Approval", "Declined"])
        #expect(RequestsRules.tileLine(title("Tidewater", status: .downloading, inMinutes: 120), now: now) == "Ready in 2 hr")
        // The Mac's line is written the same way.
        #expect(RequestsRules.tileLine(titles[0], now: now) == "Ready in 20 min")
        #expect(RequestsRules.line(titles[4], now: now) == "In Theaters 1 Jun")
    }

    @Test func spansWrittenAndSpoken() {
        #expect(RequestsRules.span(1200) == "20 min" && RequestsRules.span(7800) == "2 hr 10 min")
        #expect(RequestsRules.spokenSpan(1200) == "20 minutes" && RequestsRules.spokenSpan(3660) == "1 hour 1 minute")
    }
}

@Suite struct SeerrPosterTests {
    @Test func discoverOffersRequestOrSaysWhereItIs() {
        let open = SeerrPoster(title("North Light"), now: now)
        #expect(open.foot == .request && open.line == "2025" && open.accessibilityLabel == "North Light, 2025")
        let asked = SeerrPoster(title("Glass Coast", status: .searching), now: now)
        #expect(asked.foot == .requested && asked.line == "Requested" && asked.accessibilityLabel == "Glass Coast, 2025, Requested")
        let downloading = SeerrPoster(title("Low Tide", status: .downloading, inMinutes: 20), now: now)
        #expect(downloading.foot == .downloading(0.72) && downloading.line == "Downloading")
        #expect(downloading.accessibilityLabel == "Low Tide, 2025, Downloading, ready in 20 minutes")
        // What's already here says so under the poster, as VoiceOver does.
        let here = SeerrPoster(title("Signal Hill", status: .available), now: now)
        #expect(here.line == "In Library" && here.accessibilityLabel == "Signal Hill, 2025, In Library")
        var partly = title("Harbour Lights", .tv, status: .available)
        partly.partiallyAvailableHD = true
        #expect(SeerrPoster(partly, now: now).line == "Partly in Library")
    }

    @Test func anUnreleasedMovieSaysWhenItsInTheaters() {
        var upcoming = title("Far Shore")
        upcoming.released = utcDay(2027, 12, 18)
        #expect(SeerrPoster(upcoming, now: now).line == "18 Dec")
        #expect(SeerrPoster(upcoming, now: now).accessibilityLabel == "Far Shore, 2025, In Theaters 18 Dec")
        // Asked for, it says so instead: one status, never two.
        #expect(SeerrPoster(upcoming.with(status: .searching), now: now).line == "Requested")
        upcoming.released = utcDay(2020, 12, 18)
        #expect(SeerrPoster(upcoming, now: now).line == "2025")
    }

    @Test func aRequestsTileHasOnlyItsBar() {
        let waiting = SeerrPoster(title("Kestrel", status: .needsApproval), onRequests: true, now: now)
        #expect(waiting.foot == .none && waiting.line == "Needs Approval" && waiting.accessibilityLabel == "Kestrel, Needs Approval")
        let declined = SeerrPoster(title("Ninth Wave", status: .declined), onRequests: true, now: now)
        #expect(declined.foot == .none && declined.line == "Declined")
        #expect(SeerrPoster(title("Low Tide", status: .downloading, inMinutes: 20), onRequests: true, now: now).foot == .downloading(0.72))
    }
}

@Suite struct RequestOffersTests {
    private func rows(_ title: SeerrTitle, _ options: SeerrRequestOptions?) -> [RequestChoiceRow] {
        RequestPagePresentation(title: title, choices: RequestRules.choices(title, options: options, profiles: [:]), options: options,
            canRequest: true, now: now).choices
    }

    @Test func eachQualityItsServerThenBoth() {
        let offered = rows(title("Far Shore"), SeerrRequestOptions(hd: server("Bristol"), uhd: server("Edinburgh"), choosesProfile: false))
        #expect(offered.map(\.title) == ["1080p", "4K", "1080p and 4K"])
        #expect(offered.map(\.detail) == ["Bristol", "Edinburgh", nil] && offered.allSatisfy { $0.profiles == nil })
    }

    @Test func without4KPermissionOnly1080p() {
        let offered = rows(title("Far Shore"), SeerrRequestOptions(hd: server("Bristol"), uhd: nil, choosesProfile: false))
        #expect(offered.map(\.title) == ["1080p"])
    }

    @Test func aPersonWhoMayChooseProfilesGetsThemWhereThereIsAChoice() {
        let options = SeerrRequestOptions(hd: server("Bristol", profiles: ["HD-1080p", "Any"]), uhd: server("Edinburgh"), choosesProfile: true)
        let offered = rows(title("Far Shore"), options)
        #expect(offered[0].profiles?.profiles.map(\.name) == ["HD-1080p", "Any"] && offered[0].detail == "HD-1080p")
        #expect(offered[1].profiles == nil && offered[1].detail == "Edinburgh")
        let notAllowed = rows(title("Far Shore"), SeerrRequestOptions(hd: options.hd, uhd: options.uhd, choosesProfile: false))
        #expect(notAllowed.allSatisfy { $0.profiles == nil })
    }

    @Test func whatsAskedForIsTakenAndTheRestStaysOpen() {
        var asked = title("Far Shore", status: .requested)
        asked.hdStatus = .requested
        let offered = rows(asked, SeerrRequestOptions(hd: server("Bristol"), uhd: server("Edinburgh"), choosesProfile: false))
        #expect(offered.map(\.title) == ["1080p", "4K"] && offered[0].taken == "Requested" && offered[0].detail == "Requested")
        #expect(RequestRules.defaultQuality(RequestRules.choices(asked, options: SeerrRequestOptions(hd: server("Bristol"),
            uhd: server("Edinburgh"), choosesProfile: false), profiles: [:]).filter(\.open), last: .hd) == .uhd)
    }

    /// Seerr without Radarr takes requests too, and a person who may not ask hears it from Seerr.
    @Test func withNothingToChooseRequestStillAsksSeerr() {
        let none = SeerrRequestOptions(hd: nil, uhd: nil, choosesProfile: false)
        #expect(rows(title("Far Shore"), none).count == 1)
        #expect(RequestRules.oneClick(title("Far Shore"), options: none) == .hd)
        var asked = title("Far Shore", status: .requested)
        asked.hdStatus = .requested
        #expect(RequestRules.oneClick(asked, options: none) == nil)
    }

    @Test func withoutSeerrsAnswerTheThreeThereAlwaysWere() {
        #expect(rows(title("Far Shore"), nil).map(\.title) == ["1080p", "4K", "1080p and 4K"])
    }

    @Test func requestInformationNamesOnlyTheCreditsSeerrSent() {
        var show = title("Glass Coast", .tv)
        #expect(RequestPagePresentation.information(show).isEmpty)
        show.released = utcDay(2027, 12, 18)
        show.language = "en"
        show.studios = ["Harbour Films"]
        show.writers = ["J. Smith"]
        let facts = RequestPagePresentation.information(show)
        #expect(facts.map(\.label) == ["First Aired", "Language", "Studio", "Writer"])
        #expect(facts.first?.value == "18 Dec 2027" && facts.last?.value == "J. Smith")
        show.studios = ["Harbour Films", "Glass"]
        show.writers.append("A. May")
        #expect(RequestPagePresentation.information(show).suffix(2).map(\.label) == ["Studios", "Writers"])
    }

    @Test func thePageSaysItsFactsAndOnceAskedItsStatus() {
        var upcoming = title("Far Shore")
        (upcoming.directors, upcoming.released, upcoming.runtime, upcoming.rating) = (["Tomas Okoro"], utcDay(2027, 12, 18), 157, 7.9)
        let page = RequestPagePresentation(title: upcoming, choices: [], options: nil, canRequest: true, now: now)
        #expect(RequestPagePresentation.information(upcoming) == [PageFact("In Theaters", "18 Dec 2027")])
        // The director under the overview, as the Mac's page has it.
        #expect(page.directedBy == "Directed by Tomas Okoro")
        #expect(page.length == "2 hr 37 min" && page.score == "7.9" && page.status == nil)
        #expect(page.accessibilityLabel == "Request Far Shore")
        func downloading(until finishes: TimeInterval) -> (headline: String, detail: String?, bar: Double?)? {
            let download = SeerrDownload(finishes: now.addingTimeInterval(finishes), fraction: 0.72)
            return RequestPagePresentation(
                title: upcoming.with(status: .downloading, download: download), choices: [], options: nil,
                canRequest: false, now: now
            ).status
        }
        let soon = downloading(until: 720)
        #expect(soon?.headline == "Downloading" && soon?.detail == "12 min left" && soon?.bar == 0.72)
        #expect(downloading(until: 432 * 60)?.detail == "7 hr 12 min left")
        // Overdue: the word alone.
        let late = downloading(until: -60)
        #expect(late?.headline == "Downloading" && late?.detail == nil && late?.bar == 0.72)
        // Paused, whatever time Seerr still has for it: the word alone, and how much of it is there over its menu.
        let paused = RequestPagePresentation(
            title: upcoming.with(
                status: .downloading,
                download: SeerrDownload(
                    finishes: now.addingTimeInterval(720), fraction: 0.3, size: 7_800_000_000, paused: true)),
            choices: [], options: nil, canRequest: false, now: now)
        #expect(paused.status?.headline == "Paused" && paused.status?.detail == nil && paused.status?.bar == 0.3)
        #expect(paused.amount == "2.3 of 7.8 GB" && page.amount == nil)
        // The approval wait has the Requests tile's name.
        let waiting = RequestPagePresentation(title: upcoming.with(status: .needsApproval), choices: [], options: nil, canRequest: false, now: now)
        #expect(waiting.status?.headline == "Requested" && waiting.status?.detail == "Needs Approval")
        #expect(waiting.statusSymbol == "clock")
        // There: the way to its own page, by what it is.
        let there = RequestPagePresentation(
            title: upcoming.with(status: .available), choices: [], options: nil, canRequest: false, now: now)
        #expect(there.status?.headline == "In Library" && there.statusSymbol == "checkmark")
        #expect(RequestPagePresentation.way(to: upcoming).title == "Go to Movie")
        #expect(RequestPagePresentation.way(to: title("Signal Hill", .tv)).title == "Go to Show")
    }

    /// A title not in the library shows its ratings as a library title does (owner, 2026-12-17): the Tomatometer
    /// when Seerr gave one, then TMDB's score; each only when it exists. A refreshed copy keeps the Tomatometer.
    @Test func thePagesLineHasItsRatingBadges() {
        var rated = title("Far Shore")
        (rated.rating, rated.criticsScore) = (7.9, 88)
        let both = RequestPagePresentation(title: rated.with(status: .requested), choices: [], options: nil, canRequest: false, now: now)
        #expect(both.badges.map(\.glyph) == [.tomato, .star] && both.badges.map(\.value) == ["88%", "7.9"])
        #expect(both.badges.map(\.accessibilityLabel) == ["Rotten Tomatoes, 88 percent", "TMDB, 7.9 out of 10"])
        #expect(both.line.badges == both.badges && both.critics?.fact.label == "Critics")
        rated.criticsScore = 41
        #expect(RequestPagePresentation(title: rated, choices: [], options: nil, canRequest: true, now: now).badges.first?.glyph == .splat)
        rated.criticsScore = nil
        let scoreOnly = RequestPagePresentation(title: rated, choices: [], options: nil, canRequest: true, now: now)
        #expect(scoreOnly.badges.map(\.glyph) == [.star] && scoreOnly.critics == nil)
        rated.rating = nil
        #expect(RequestPagePresentation(title: rated, choices: [], options: nil, canRequest: true, now: now).badges.isEmpty)
    }
}

@Suite struct RequestSeasonsTests {
    private var show: SeerrTitle {
        var show = title("Tidewater", .tv)
        (show.seasons, show.librarySeasons, show.requestedSeasons) = ([1, 2, 3, 4, 5], [1, 2], [3])
        return show
    }

    @Test func seasonsInTheLibraryOrAskedForAreTaken() {
        #expect(RequestRules.requestableSeasons(show) == [4, 5])
        #expect(RequestPagePresentation.seasons(show).map(\.taken) == ["In Library", "In Library", "Requested", nil, nil])
        #expect(RequestRules.requestableSeasons(title("New", .tv)) == [])
    }

    @Test func fourKKeepsItsOwnSeasonsAndBothTakesNeitherSidesSeason() {
        var both = show
        (both.librarySeasons4K, both.requestedSeasons4K) = ([4], [])
        #expect(RequestPagePresentation.seasons(both, quality: .uhd).map(\.taken) == [nil, nil, nil, "In Library", nil])
        #expect(RequestPagePresentation.seasons(both, quality: .both).map(\.taken) == ["In Library", "In Library", "Requested", "In Library", nil])
        #expect(RequestPagePresentation.seasons(both).map(\.taken) == ["In Library", "In Library", "Requested", nil, nil])
    }

    @Test func theButtonCountsWhatItSends() {
        #expect(RequestPagePresentation.seasonsButton(2) == "Request 2 Seasons" && RequestPagePresentation.seasonsButton(1) == "Request 1 Season")
    }

    @Test func seasonsShowTheirEpisodesAndAllSeasonsTheOpenTotal() {
        var counted = show
        counted.seasonEpisodes = [1: 10, 2: 10, 3: 8, 4: 8, 5: 1]
        let rows = RequestPagePresentation.seasons(counted)
        #expect(RequestPagePresentation.episodes(rows.last?.episodes) == "1 Episode")
        // Seasons 1 to 3 are in the library or asked for: only 4 and 5 can be sent.
        #expect(RequestPagePresentation.allEpisodes(rows) == "9 Episodes")
        #expect(RequestPagePresentation.allEpisodes(RequestPagePresentation.seasons(show)) == nil)
    }

    @Test(arguments: [Int.max, -1]) func invalidOpenEpisodeTotalsAreOmitted(_ count: Int) {
        var counted = show
        counted.seasonEpisodes = [4: count, 5: 1]
        #expect(RequestPagePresentation.allEpisodes(RequestPagePresentation.seasons(counted)) == nil)
        #expect(RequestPagePresentation.episodes(-1) == nil)
    }
}

@MainActor @Suite struct SeerrModelTests {
    private func seerr(_ answer: @escaping @Sendable (URLRequest) throws -> (Int, Data)) -> SeerrClient {
        SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("key"), transport: FakeTransport(answer))
    }

    @Test func withoutSeerrDiscoverAndRequestsSayItIsNotSetUp() async {
        let model = SeerrModel(client: { nil })
        #expect(model.discoverReach == .loading)
        await model.loadDiscover()
        await model.loadRequests()
        #expect(model.discoverReach == .notSetUp && model.requestsReach == .notSetUp && model.hasSeerr == false)
    }

    @Test func seerrDownSaysSoAndTryAgainBringsItBack() async {
        let up = Flag()
        let client = seerr { request in
            guard up.on else { return (503, Data()) }
            return (200, Fixture.data(request.url!.path.contains("discover") ? "seerr-trending.json" : "seerr-requests.json"))
        }
        let model = SeerrModel(client: { client })
        await model.loadDiscover()
        await model.loadRequests()
        #expect(model.discoverReach == .down && model.requestsReach == .down)
        up.on = true
        await model.loadDiscover()
        // One fixture answers both lists, so Upcoming Movies repeats Trending entirely and goes.
        #expect(model.discoverReach == .ready && model.discover?.map(\.0) == ["Trending"])
    }

    @Test func tilesShowAnInFlightRequestAndRevertOnRefusal() async {
        let gate = GatedTransport(FakeTransport { _ in (503, Data()) })
        gate.hold { $0.httpMethod == "POST" }
        let client = SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("key"), transport: gate)
        let model = SeerrModel(client: { client })
        let fleet = title(603, "The Paper Fleet", .notRequested)
        let observed = Flag()
        withObservationTracking { _ = model.shown(fleet) } onChange: { observed.on = true }
        let request = Task { await model.page(fleet).request(.hd) }
        await gate.untilHeld()
        #expect(observed.on && model.shown(fleet).status == .requested)
        gate.open()
        #expect(await request.value == false)
        #expect(model.shown(fleet).status == .notRequested)
    }

    @Test func aRequestStaysVisibleUntilSeerrReportsProgress() async throws {
        let reply = Locked(#"{"id":603,"title":"The Paper Fleet"}"#)
        let client = seerr { request in
            if request.httpMethod == "POST" { return (201, Data("{}".utf8)) }
            if request.url!.path.hasSuffix("/movie/603") { return (200, Data(reply.value.utf8)) }
            return (503, Data())
        }
        let model = SeerrModel(client: { client })
        let fleet = title(603, "The Paper Fleet", .notRequested)
        let page = model.page(fleet)
        #expect(await page.request(.hd))
        // The old five-second grace period would have expired before this refresh.
        try await Task.sleep(for: .seconds(5))
        await page.load()
        #expect(page.title.status == .requested && page.title.hdStatus == .requested)
        #expect(model.shown(fleet).status == .requested)
        reply.value = #"{"id":603,"title":"The Paper Fleet","mediaInfo":{"status":5}}"#
        await page.load()
        #expect(page.title.status == .available && model.shown(fleet).status == .available)
        reply.value = #"{"id":603,"title":"The Paper Fleet"}"#
        await page.load()
        #expect(page.title.status == .notRequested && model.shown(fleet).status == .notRequested)
    }

    @Test func failedOptionsBackOffUntilExplicitRetry() async {
        let transport = FakeTransport { _ in (503, Data()) }
        let client = SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("key"), transport: transport)
        let model = SeerrModel(client: { client })
        #expect(await model.loadRequestOptions() == nil)
        #expect(await model.loadRequestOptions() == nil)
        #expect(transport.requests.count == 1)
        await model.retryRequestOptions()
        #expect(transport.requests.count == 2)
    }

    /// After a request made here the page asks Seerr again by itself and learns the request's ID, so Cancel Request
    /// shows. Nothing here loads the page: the request must bring it.
    @Test func aRequestMadeHereLearnsSeerrsRequestSoCancelShows() async {
        let client = seerr { request in
            let path = request.url!.path
            if request.httpMethod == "POST" { return (201, Data("{}".utf8)) }
            if path.hasSuffix("/auth/me") { return (200, Data(#"{"permissions":2,"id":9}"#.utf8)) }
            if path.hasSuffix("/movie/603") {
                return (200, Data(#"{"id":603,"title":"The Paper Fleet","mediaInfo":{"status":2,"requests":[{"id":31,"status":2,"requestedBy":{"id":9}}]}}"#.utf8))
            }
            return (503, Data())
        }
        let model = SeerrModel(client: { client })
        let page = model.page(title(603, "The Paper Fleet", .notRequested))
        #expect(await page.request(.hd))
        await waitUntil { page.cancellable == [31] }
        #expect(page.canCancel && page.title.status == .requested)
    }

    @Test func aRequestShowsEverywhereAndARefusalIsSaid() async {
        let refuse = Flag()
        let client = seerr { request in
            if request.httpMethod == "POST" { return refuse.on ? (500, Data()) : (201, Data("{}".utf8)) }
            return (503, Data())
        }
        let model = SeerrModel(client: { client })
        let fleet = title("The Paper Fleet")
        let page = model.page(fleet)
        #expect(await page.request(.hd))
        #expect(model.shown(fleet).status == .requested && model.page(fleet) === page && !page.canRequest)
        refuse.on = true
        let other = model.page(title("Low Tide"))
        #expect(!(await other.request(.hd)))
        #expect(other.refusal == RequestRefusal(title: "Couldn’t Request", message: SeerrError.server(status: 500).message)
            && model.shown(title("Low Tide")).status == .notRequested)
    }
}

@MainActor @Suite struct RequestPageRatingsTests {
    /// Radarr's profiles are for Request's menu: a Radarr that is asleep holds up that, not the page.
    @Test func thePageDoesNotWaitForRadarr() async throws {
        let gate = GatedTransport(FakeTransport { request in
            let path = request.url!.path
            if path.hasSuffix("/auth/me") { return (200, Data(#"{"permissions":2,"id":9}"#.utf8)) }
            if path.contains("/service/") { return (200, Data("[]".utf8)) }
            return path.hasSuffix("/movie/603") ? (200, Fixture.data("seerr-movie.json")) : (404, Data())
        })
        gate.hold { $0.url!.path.contains("/service/") }
        let client = SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("key"), transport: gate)
        let model = SeerrModel(client: { client })
        let page = model.page(SeerrTitle(tmdbID: 603, mediaType: .movie, title: "The Paper Fleet", year: 2019, posterPath: nil,
            backdropPath: nil, overview: nil, status: .notRequested, download: nil))
        let load = Task { await page.load() }
        await waitUntil { page.loaded }
        #expect(page.loaded && page.title.runtime == 118 && !page.profilesSettled)
        gate.open()
        await load.value
        #expect(page.profilesSettled)
    }

    /// The Tomatometer is asked for beside the page and never holds it back: the page is loaded with or without it,
    /// the score lands when Seerr answers, and a refreshed page keeps it.
    @Test func thePageGetsItsTomatometerWithoutWaitingForIt() async throws {
        let slow = Flag()
        let client = SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("key"), transport: FakeTransport { request in
            let path = request.url!.path
            if path.hasSuffix("/auth/me") { return (200, Data(#"{"permissions":2,"id":9}"#.utf8)) }
            if path.contains("/service/") { return (200, Data("[]".utf8)) }
            if path.hasSuffix("/movie/603/ratings") {
                while slow.on { Thread.sleep(forTimeInterval: 0.01) }
                return (200, Fixture.data("seerr-movie-ratings.json"))
            }
            return path.hasSuffix("/movie/603") ? (200, Fixture.data("seerr-movie.json")) : (404, Data())
        })
        let model = SeerrModel(client: { client })
        let page = model.page(SeerrTitle(tmdbID: 603, mediaType: .movie, title: "The Paper Fleet", year: 2019, posterPath: nil,
            backdropPath: nil, overview: nil, status: .notRequested, download: nil))
        slow.on = true
        await page.load()
        #expect(page.loaded && page.title.runtime == 118 && page.title.criticsScore == nil)
        slow.on = false
        await waitUntil { page.title.criticsScore != nil }
        #expect(page.title.criticsScore == 88)
        let values = RequestPagePresentation(title: page.title, choices: page.choices, options: page.options, canRequest: page.canRequest)
        #expect(values.badges.map(\.value) == ["88%", "7.4"])
        await page.load()
        #expect(page.title.criticsScore == 88 && model.critics.score(.movie, tmdbID: 603) == 88)
    }
}

@MainActor @Suite struct SeerrRequestsListTests {
    /// A refused key is no "Can’t Reach Seerr": Requests says what Seerr said.
    @Test func requestsWithARefusedKeySayTheKeyWasRefused() async {
        let status = Locked(401)
        let client = SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("key"),
            transport: FakeTransport { _ in (status.value, Data()) })
        let model = SeerrModel(client: { client })
        await model.loadRequests()
        #expect(model.requestsReach == .down && model.requestsRefused == .keyRejected)
        status.value = 503
        await model.loadRequests()
        #expect(model.requestsReach == .down && model.requestsRefused == nil)
    }

    /// Seerr gives the list, but none of its titles' pages: not "No Requests".
    @Test func requestsWhosePagesAllFailAreAFailureNotAnEmptyList() async {
        let client = SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("key"), transport: FakeTransport { request in
            let path = request.url!.path
            if path.hasSuffix("/auth/me") { return (200, Data(#"{"permissions":2,"id":9}"#.utf8)) }
            if path.contains("/service/") { return (200, Data("[]".utf8)) }
            return path.hasSuffix("/request") ? (200, Fixture.data("seerr-requests.json")) : (503, Data())
        })
        let model = SeerrModel(client: { client })
        await model.loadRequests()
        #expect(model.requests == nil && model.requestsReach == .down)
    }

    @Test func aManagersRequestsListAsksOnlyForTheSignedInPerson() async {
        let transport = FakeTransport { request in
            let path = request.url!.path
            if path.hasSuffix("/auth/me") { return (200, Data(#"{"permissions":2,"id":9}"#.utf8)) }
            if path.hasSuffix("/request") {
                let mine = #"{"id":1,"status":2,"media":{"tmdbId":603,"mediaType":"movie","status":2}}"#
                let other = #"{"id":2,"status":2,"media":{"tmdbId":604,"mediaType":"movie","status":2}}"#
                let filtered = request.url?.query()?.contains("requestedBy=9") == true
                return (200, Data("{\"results\":[\(filtered ? mine : mine + "," + other)]}".utf8))
            }
            let id = request.url!.lastPathComponent
            return (200, Data(#"{"id":\#(id),"title":"A Movie"}"#.utf8))
        }
        let client = SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("key"), transport: transport)
        let model = SeerrModel(client: { client })
        await model.loadRequests()
        #expect(model.shownRequests.map(\.tmdbID) == [603])
        #expect(transport.requests.contains { $0.url?.path.hasSuffix("/movie/604") == true } == false)
    }

    @Test func aRefreshKeepsKnownPagesWhenSeerrStopsAnswering() async {
        let pagesFail = Flag(), listFails = Flag()
        let transport = FakeTransport { request in
            let path = request.url!.path
            if path.hasSuffix("/auth/me") { return (200, Data(#"{"permissions":2,"id":9}"#.utf8)) }
            if path.hasSuffix("/request") {
                return listFails.on ? (503, Data()) : (200, Fixture.data("seerr-requests.json"))
            }
            if pagesFail.on { return (503, Data()) }
            return (200, Data(#"{"id":\#(request.url!.lastPathComponent),"title":"A Movie"}"#.utf8))
        }
        let client = SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("key"), transport: transport)
        let seerr = SeerrModel(client: { client })
        await seerr.loadRequests()
        let shown = seerr.shownRequests
        #expect(!shown.isEmpty)
        pagesFail.on = true
        await seerr.loadRequests()
        #expect(seerr.shownRequests == shown)
        listFails.on = true
        await seerr.loadRequests()
        #expect(seerr.shownRequests == shown && seerr.requestsReach == .ready)
    }

    /// Opening a title cancels what the page behind it was asking (Home's Watchlist shelf, Requests): no answer from Seerr.
    @Test func anAskCancelledByLeavingThePageChangesNothing() async {
        let gate = GatedTransport(FakeTransport { request in
            try Task.checkCancellation()
            let path = request.url!.path
            if path.hasSuffix("/auth/me") { return (200, Data(#"{"permissions":2,"id":9}"#.utf8)) }
            if path.hasSuffix("/request") { return (200, Fixture.data("seerr-requests.json")) }
            return (200, Data(#"{"id":\#(request.url!.lastPathComponent),"title":"A Movie"}"#.utf8))
        })
        let client = SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("key"), transport: gate)
        let seerr = SeerrModel(client: { client })
        func askCancelled(at path: String) async {
            gate.hold { $0.url!.path.hasSuffix(path) }
            let ask = Task { await seerr.loadRequests() }
            await gate.untilHeld()
            ask.cancel()
            gate.open()
            await ask.value
        }
        await askCancelled(at: "/request")
        #expect(seerr.requestsReach == .loading)
        await seerr.loadRequests()
        let shown = seerr.shownRequests
        #expect(!shown.isEmpty)
        await askCancelled(at: "/auth/me")
        #expect(seerr.requestsReach == .ready && seerr.shownRequests == shown)
    }

    @Test func aWithdrawnRequestLeavesTheListAtOnce() async throws {
        let client = SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("key"), transport: FakeTransport { request in
            let path = request.url!.path
            if request.httpMethod == "DELETE" { return (204, Data()) }
            if path.hasSuffix("/auth/me") { return (200, Data(#"{"permissions":32,"id":9}"#.utf8)) }
            if path.contains("/service/") { return (200, Data("[]".utf8)) }
            if path.hasSuffix("/request") { return (200, Fixture.data("seerr-requests.json")) }
            let id = request.url!.lastPathComponent
            return (200, Data(#"{"id":\#(id),"title":"A Movie","mediaInfo":{"status":2,"requests":[{"id":40,"status":2,"requestedBy":{"id":9}}]}}"#.utf8))
        })
        let model = SeerrModel(client: { client })
        await model.loadRequests()
        let first = try #require(model.requests?.first)
        #expect(await model.page(first).cancel())
        #expect(model.requests?.contains { $0.id == first.id } == false)
    }
}

/// The owner's "Requested shows don't show in requests" (2026-12-17).
@MainActor @Suite struct RequestsListLoadTests {
    nonisolated private static func request(_ id: Int, _ type: String, tmdb: Int, status: Int = 2, media: Int, downloads: String = "[]") -> String {
        #"{"id":\#(id),"status":\#(status),"is4k":false,"createdAt":"2026-11-30T18:00:00.000Z","media":{"tmdbId":\#(tmdb),"mediaType":"\#(type)","status":\#(media),"downloadStatus":\#(downloads)}}"#
    }

    /// A show whose first season is in the library (5) and whose second is on its way (3), unless `arrived`.
    nonisolated private static func showPage(_ id: Int, arrived: Bool = false) -> Data {
        Data(#"{"id":\#(id),"name":"Signal Hill \#(id)","firstAirDate":"2021-03-01","seasons":[{"seasonNumber":1},{"seasonNumber":2}],"mediaInfo":{"status":4,"requests":[{"id":50,"status":2}],"seasons":[{"seasonNumber":1,"status":5},{"seasonNumber":2,"status":\#(arrived ? 1 : 3)}]}}"#.utf8)
    }

    private func client(_ requests: [String], page: @escaping @Sendable (String) -> (Int, Data)) -> SeerrClient {
        SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("key"), transport: FakeTransport { request in
            let path = request.url!.path
            if path.hasSuffix("/auth/me") { return (200, Data(#"{"permissions":2,"id":9}"#.utf8)) }
            if path.hasSuffix("/request") { return (200, Data(#"{"results":[\#(requests.joined(separator: ","))]}"#.utf8)) }
            return page(path)
        })
    }

    /// A page that fails once is asked for again and kept; one that fails twice is counted, not hidden, and the count
    /// reaches the screen.
    @Test func aFailedPageIsAskedOnceMoreAndWhatStaysMissingIsCounted() async throws {
        let asked = Hits()
        let client = client([Self.request(40, "movie", tmdb: 812, media: 3), Self.request(41, "movie", tmdb: 900, media: 3),
            Self.request(42, "tv", tmdb: 1399, media: 3)]) { path in
            let count = asked.hit(path)
            if path.hasSuffix("/movie/812") { return (200, Data(#"{"id":812,"title":"Low Tide"}"#.utf8)) }
            // A show's page, the heavier call, times out the first time.
            if path.hasSuffix("/tv/1399") { return count == 1 ? (504, Data()) : (200, Data(#"{"id":1399,"name":"Signal Hill"}"#.utf8)) }
            return (504, Data())
        }
        let found = try #require(await RequestsRules.titles(client, known: [], requestedBy: 9))
        #expect(found.titles.map(\.title) == ["Low Tide", "Signal Hill"] && found.missing == 1)
        #expect(asked.count("/api/v1/tv/1399") == 2 && asked.count("/api/v1/movie/900") == 2 && asked.count("/api/v1/movie/812") == 1)
        #expect(RequestsRules.missingLine(found.missing) == "1 request couldn’t be loaded")
        #expect(RequestsRules.missingLine(2) == "2 requests couldn’t be loaded" && RequestsRules.missingLine(0) == nil)
        // One the list already had stands in for a page that didn't come: not counted.
        let known = SeerrTitle(tmdbID: 900, mediaType: .movie, title: "Glass Coast", year: 2025, posterPath: nil, backdropPath: nil,
            overview: nil, status: .searching, download: nil)
        let again = try #require(await RequestsRules.titles(client, known: [known], requestedBy: 9))
        #expect(again.titles.map(\.title) == ["Low Tide", "Glass Coast", "Signal Hill"] && again.missing == 0)
        let model = SeerrModel(client: { client })
        await model.loadRequests()
        #expect(model.requests?.count == 2 && model.requestsMissing == 1 && model.requestsReach == .ready)
    }

    /// More requests than are asked for at once still all come, in Seerr's order.
    @Test func everyRequestsPageComesHoweverMany() async throws {
        let client = client((1...20).map { Self.request($0, "movie", tmdb: 800 + $0, media: 3) }) { path in
            (200, Data(#"{"id":\#(path.split(separator: "/").last ?? "0"),"title":"Title \#(path.split(separator: "/").last ?? "")"}"#.utf8))
        }
        let found = try #require(await RequestsRules.titles(client, known: [], requestedBy: 9))
        #expect(found.titles.map(\.tmdbID) == (1...20).map { 800 + $0 } && found.missing == 0)
    }

    /// A show partly in the library with a season still on its way is a request in progress in the list, not Ready to
    /// Watch; with nothing more on its way it stays there, and a movie is as it was.
    @Test func aPartlyAvailableShowWithSeasonsOnTheirWayIsInProgress() async throws {
        let downloads = #"[{"estimatedCompletionTime":"2026-12-01T20:15:00.000Z","size":8000000000,"sizeLeft":2000000000},{"size":2000000000,"sizeLeft":2000000000}]"#
        let client = client([
            Self.request(50, "tv", tmdb: 1, media: 4), Self.request(51, "tv", tmdb: 2, status: 1, media: 4),
            Self.request(52, "tv", tmdb: 3, media: 4, downloads: downloads), Self.request(53, "tv", tmdb: 4, media: 4),
            Self.request(54, "movie", tmdb: 5, media: 5),
        ]) { path in
            if path.hasSuffix("/movie/5") { return (200, Data(#"{"id":5,"title":"Low Tide","mediaInfo":{"status":5}}"#.utf8)) }
            return (200, Self.showPage(Int(path.split(separator: "/").last ?? "") ?? 0, arrived: path.hasSuffix("/tv/4")))
        }
        let found = try #require(await RequestsRules.titles(client, known: [], requestedBy: 9))
        #expect(found.titles.map(\.status) == [.searching, .needsApproval, .downloading, .available, .available])
        // 6 of 10 GB are down over the two downloads, the dated one deciding when it's ready.
        #expect(found.titles[2].download?.fraction == 0.6 && found.titles[2].download?.finishes != nil)
        let sections = RequestsRules.sections(found.titles, filter: .all)
        #expect(sections.map(\.0) == [.downloading, .waiting, .ready])
        #expect(sections.map { $0.1.map(\.tmdbID) } == [[3], [1, 2], [4, 5]])
        // The tile's own words; the show still opens the library's page, where it is In Library.
        #expect(RequestsRules.tileLine(found.titles[0]) == "Searching" && RequestsRules.tileLine(found.titles[1]) == "Needs Approval")
        #expect(found.titles.prefix(4).allSatisfy { $0.isPartiallyAvailable && SeerrInLibrary.looks($0) })
        // The rule alone: nothing asked for, or not a show, is left as it is.
        var movie = title("Low Tide", status: .available)
        movie.requestedSeasons = [1]
        #expect(RequestsRules.inProgress(movie, requests: []).status == .available)
        var show = title("Tidewater", .tv, status: .available)
        #expect(RequestsRules.inProgress(show, requests: []).status == .available)
        show.requestedSeasons = [2]
        #expect(RequestsRules.inProgress(show, requests: []).status == .searching)
        #expect(RequestsRules.inProgress(show.with(status: .downloading), requests: []).status == .downloading)
    }
}

private final class Hits: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]
    func hit(_ path: String) -> Int { lock.withLock { counts[path, default: 0] += 1; return counts[path]! } }
    func count(_ path: String) -> Int { lock.withLock { counts[path] ?? 0 } }
}

@MainActor @Suite struct RequestPageCancelTests {
    @Test func ownershipDoesNotDependOnServicesAndNeverCarriesAcrossCredentials() async {
        let unknown = Flag(), cancelled = Flag()
        let transport = FakeTransport { request in
            let path = request.url!.path
            if path.hasSuffix("/auth/me") { return unknown.on ? (503, Data()) : (200, Data(#"{"id":9,"permissions":2}"#.utf8)) }
            if path.contains("/service/") { return (503, Data()) }
            if path.hasSuffix("/request") {
                #expect(request.url?.query()?.contains("requestedBy=9") == true)
                return (200, Data(#"{"results":[]}"#.utf8))
            }
            return (200, Data((cancelled.on ? #"{"id":603,"title":"The Paper Fleet"}"# : Self.page).utf8))
        }
        let key = Locked("one")
        let model = SeerrModel(client: {
            SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey(key.value), transport: transport)
        })
        let movie = SeerrTitle(tmdbID: 603, mediaType: .movie, title: "The Paper Fleet", year: nil, posterPath: nil,
            backdropPath: nil, overview: nil, status: .notRequested, download: nil)
        let page = model.page(movie)
        await page.load(); await model.loadRequests()
        #expect(model.requestOptions == nil && page.cancellable == [1] && model.requestsReach == .ready)
        #expect(RequestRules.cancellable(page.title, userID: nil).isEmpty)
        #expect(model.shown(movie).status == .notRequested)
        cancelled.on = true
        await page.load()
        #expect(page.title.status == .notRequested)
        key.value = "two"; unknown.on = true
        await model.loadRequests()
        #expect(model.requests == nil && model.requestsReach == .down && model.page(movie) !== page)
        #expect(transport.requests.filter { $0.url?.path.hasSuffix("/request") == true }.count == 1)
    }

    /// Seerr's page for a movie someone else has asked for in 4K, the person in 1080p, and an old finished request.
    nonisolated private static let page = #"{"id":603,"title":"The Paper Fleet","mediaInfo":{"status":2,"status4k":2,"requests":[{"id":1,"status":2,"is4k":false,"requestedBy":{"id":9}},{"id":2,"status":1,"is4k":true,"requestedBy":{"id":4}},{"id":3,"status":5,"requestedBy":{"id":9}}]}}"#

    private func model() -> (SeerrModel, FakeTransport) {
        let transport = FakeTransport { request in
            let path = request.url!.path
            if request.httpMethod != "GET" { return (201, Data("{}".utf8)) }
            if path.hasSuffix("/auth/me") { return (200, Data(#"{"permissions":2,"id":9}"#.utf8)) }
            if path.contains("/service/") { return (200, Data("[]".utf8)) }
            return (200, Data(Self.page.utf8))
        }
        let client = SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("key"), transport: transport)
        return (SeerrModel(client: { client }), transport)
    }

    @Test func cancelWithdrawsOnlyThePersonsOwnOpenRequestAndReopensRequest() async {
        let (seerr, transport) = model()
        let page = seerr.page(SeerrTitle(tmdbID: 603, mediaType: .movie, title: "The Paper Fleet", year: nil, posterPath: nil,
            backdropPath: nil, overview: nil, status: .notRequested, download: nil))
        await page.load()
        #expect(page.cancellable == [1] && page.canCancel && !page.failed)
        var othersOnly = page.title
        othersOnly.openRequests = [SeerrOpenRequest(id: 2, requestedBy: 4)]
        #expect(!seerr.canCancel(othersOnly) && seerr.canCancel(page.title))
        #expect(await page.cancel())
        #expect(transport.requests.filter { $0.httpMethod == "DELETE" }.compactMap(\.url?.path) == ["/api/v1/request/1"])
        #expect(page.title.hdStatus == .notRequested && page.title.uhdStatus == .notRequested && page.title.requestedSeasons == nil)
    }

    /// Cancel Request shows on the tap, as Request does: the button read Requested until Seerr answered. Seerr saying
    /// no puts the request back and says so.
    @Test func cancelShowsOnTheClick() async {
        let refuse = Flag()
        let gone = Flag()
        let anew = Flag()
        let seerrServer = FakeTransport { request in
            let path = request.url!.path
            if request.httpMethod == "DELETE" {
                if refuse.on { return (500, Data()) }
                gone.on = true
                return (204, Data())
            }
            if path.hasSuffix("/auth/me") { return (200, Data(#"{"permissions":2,"id":9}"#.utf8)) }
            if path.contains("/service/") { return (200, Data("[]".utf8)) }
            let page = anew.on ? Self.page.replacing(#"{"id":1,"#, with: #"{"id":5,"#) : Self.page
            return (200, Data((gone.on ? #"{"id":603,"title":"The Paper Fleet"}"# : page).utf8))
        }
        let gate = GatedTransport(seerrServer)
        let client = SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("key"), transport: gate)
        let seerr = SeerrModel(client: { client })
        let page = seerr.page(title(603, "The Paper Fleet", .requested))
        await page.load()
        gate.hold { $0.httpMethod == "DELETE" }
        let cancel = Task { await page.cancel() }
        await gate.untilHeld()
        #expect(page.title.status == .notRequested && page.canRequest, "the button waited on Seerr")
        // Drawn, but a Request does not go out beside the cancel it would race.
        #expect(!(await page.request(.hd)) && !seerrServer.requests.contains { $0.httpMethod == "POST" })
        gate.open()
        #expect(await cancel.value)
        #expect(page.title.status == .notRequested)
        // Discover's own copy, asked for before: its poster went on saying Requested.
        var tile = title(603, "The Paper Fleet", .requested)
        tile.hdStatus = .requested
        #expect(seerr.shown(tile).status == .notRequested)
        #expect(seerr.shown(tile).hdStatus == .notRequested, "its menu offered no Request")
        // Asked for once more, on Seerr's own page or on another device: a request of its own.
        tile.openRequests = [SeerrOpenRequest(id: 90, requestedBy: 9)]
        #expect(seerr.shown(tile).status == .requested)
        // Requested again. Discover, which names no requests, says since then that it is on its way.
        (gone.on, anew.on) = (false, true)
        await page.load()
        #expect(page.title.openRequests?.first?.id == 5)
        tile.openRequests = nil
        #expect(seerr.shown(tile.with(status: .downloading)).status == .downloading)
        // Cancelled again: a copy from before the first time still names that request.
        #expect(await page.cancel())
        #expect(seerr.shown(tile).status == .notRequested)
        tile.openRequests = [SeerrOpenRequest(id: 1, requestedBy: 9)]
        #expect(seerr.shown(tile).status == .notRequested)
        anew.on = false

        refuse.on = true
        gone.on = false
        let other = SeerrModel(client: { client })
        let again = other.page(title(603, "The Paper Fleet", .requested))
        await again.load()
        #expect(!(await again.cancel()))
        // Back as Seerr's page had it (this one still waits for approval), with Cancel Request offered again.
        #expect(again.title.status == .needsApproval && again.canCancel && !again.canRequest)
        #expect(again.refusal?.title == "Couldn’t Cancel")
        #expect(other.shown(title(603, "The Paper Fleet", .requested)).status == .requested)
    }

    /// Done meanwhile on Seerr's own page, or by somebody else: a request that is there is said to be there, one that is
    /// gone is gone. Both said to refresh and try again, and each try ended the same.
    @Test func whatSeerrHasAlreadyIsNoFailure() async {
        let there = Flag()
        let transport = FakeTransport { request in
            let path = request.url!.path
            switch request.httpMethod {
            case "POST":
                there.on = true
                return (409, Data())
            case "DELETE":
                there.on = false
                return (404, Data())
            default: break
            }
            if path.hasSuffix("/auth/me") { return (200, Data(#"{"permissions":2,"id":9}"#.utf8)) }
            if path.hasSuffix("/service/radarr") {
                return (200, Data(#"[{"id":1,"isDefault":true,"is4k":false}]"#.utf8))
            }
            if path.contains("/service/") { return (200, Data("[]".utf8)) }
            return (200, Data((there.on ? Self.page : #"{"id":603,"title":"The Paper Fleet"}"#).utf8))
        }
        let client = SeerrClient(
            baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("key"), transport: transport)
        let seerr = SeerrModel(client: { client })
        let found = title(603, "The Paper Fleet", .notRequested)
        let page = seerr.page(found)
        await page.load()
        #expect(!(await page.request(.hd)))
        #expect(page.refusal?.message == "This title has already been requested.")
        #expect(seerr.shown(found).status == .requested, "its poster offered Request again")
        await waitUntil { page.canCancel }
        #expect(await page.cancel())
        #expect(page.title.status == .notRequested && seerr.shown(found).status == .notRequested)
    }

    /// A title marked by the Seerr before has that one's request numbers: another title's here, whoever's ID is the same.
    @Test func nothingIsCancelledBeforeThisSeerrHasGivenThePage() async {
        let (seerr, transport) = model()
        _ = await seerr.loadRequestOptions()
        var marked = title(603, "The Paper Fleet", .requested)
        marked.openRequests = [SeerrOpenRequest(id: 77, requestedBy: 9)]
        let page = seerr.page(marked)
        #expect(seerr.userID == 9 && page.title.status == .requested && !page.canCancel)
        #expect(!(await page.cancel()) && !transport.requests.contains { $0.httpMethod == "DELETE" })
        await page.load()
        #expect(page.cancellable == [1] && page.canCancel)
    }

    @Test func aFailedRefreshShowsAnErrorAndDisablesTheOldPagesActions() async {
        let failing = Flag()
        let transport = FakeTransport { request in
            if request.url!.path.hasSuffix("/auth/me") { return (200, Data(#"{"id":9,"permissions":2}"#.utf8)) }
            if request.url!.path.contains("/service/") { return (200, Data("[]".utf8)) }
            return failing.on ? (503, Data()) : (200, Data(Self.page.utf8))
        }
        let client = SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("key"), transport: transport)
        let seerr = SeerrModel(client: { client })
        let page = seerr.page(title(603, "The Paper Fleet", .requested))
        await page.load()
        #expect(page.canCancel && !page.failed)
        failing.on = true
        await page.load()
        #expect(page.loaded && page.loadFailure == .server(status: 503) && !page.canCancel && !page.canRequest)
        failing.on = false
        await page.load()
        #expect(page.canCancel && page.loadFailure == nil)
    }

    /// How much of it had arrived and the time left stood still for as long as its page was open.
    @Test func anOpenPageFollowsItsDownload() async {
        let media = Locked(#""status":2"#)
        let transport = FakeTransport { request in
            if request.url!.path.hasSuffix("/auth/me") { return (200, Data(#"{"id":9,"permissions":2}"#.utf8)) }
            if request.url!.path.contains("/service/") { return (200, Data("[]".utf8)) }
            let info = media.value
            let answer = #"{"id":603,"title":"The Paper Fleet","mediaInfo":{\#(info)}}"#
            return info.isEmpty ? (503, Data()) : (200, Data(answer.utf8))
        }
        let client = SeerrClient(
            baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("key"), transport: transport)
        let seerr = SeerrModel(client: { client })
        let page = seerr.page(title(603, "The Paper Fleet", .requested))
        func asks() -> Int { transport.requests.count { $0.url!.path.hasSuffix("/movie/603") } }
        await page.load()
        let open = Task { await page.follow(every: .milliseconds(20)) }
        defer { open.cancel() }
        media.value = #""status":3,"downloadStatus":[{"size":8,"sizeLeft":2}]"#
        await waitUntil { page.title.download?.fraction == 0.75 }
        // Seerr is away for a moment: what the page shows stays, without an error nobody asked for.
        media.value = ""
        let before = asks()
        await waitUntil { asks() > before + 1 }
        #expect(page.title.download?.fraction == 0.75 && !page.failed)
        media.value = #""status":5"#
        await waitUntil { page.title.status == .available }
        // It is here: nothing left to ask about.
        let last = asks()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(asks() == last)
    }

    @Test func bothQualitiesWhere4KIsRefusedKeep1080pAsRequested() async {
        let refusing = FakeTransport { request in
            guard request.httpMethod == "POST" else { return (503, Data()) }
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            return body?["is4k"] as? Bool == true ? (500, Data()) : (201, Data("{}".utf8))
        }
        let client = SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("key"), transport: refusing)
        let seerr = SeerrModel(client: { client })
        let other = seerr.page(title("Low Tide"))
        #expect(!(await other.request(.both)))
        #expect(other.title.hdStatus == .requested && other.title.status == .requested)
        #expect(other.refusal?.title == "Couldn’t Request 4K")
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var on: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

struct ShelvesOnceTests {
    @Test func aTitleShowsOnTheFirstShelfThatHasItAndAnEmptiedShelfGoes() {
        let shelves = ShelvesOnce.apply([("Trending", ["a", "b"]), ("Upcoming Movies", ["b", "c", "a"]), ("More", ["c"])]) { $0 }
        #expect(shelves.map(\.0) == ["Trending", "Upcoming Movies"])
        #expect(shelves.map(\.1) == [["a", "b"], ["c"]])
    }
}

@MainActor struct SeerrInLibraryTests {
    @Test func onlyAnAvailableTitleLooksForTheLibrarysPage() {
        #expect(SeerrInLibrary.looks(title("Signal Hill", status: .available)))
        #expect(!SeerrInLibrary.looks(title("Low Tide", status: .downloading)))
        #expect(!SeerrInLibrary.looks(title("Far Shore")))
    }
    @Test func theLibrarysCopyIsMatchedByItsTMDBNumber() {
        var same = BaseItem(id: "a", name: "Signal Hill", serverID: "s", type: "Movie"); same.providerIDs = ["Tmdb": "11"]
        var other = BaseItem(id: "b", name: "Signal Hill", serverID: "s", type: "Movie"); other.providerIDs = ["Tmdb": "12"]
        let none = BaseItem(id: "c", name: "Signal Hill", serverID: "s", type: "Movie")
        #expect(SeerrInLibrary.matching([same, other, none], tmdbID: 11).map(\.id) == ["a"])
    }
    @Test func nothingFoundWhenNoServerAnswers() async {
        let library = SeerrInLibrary()
        #expect(await library.item(for: title("Signal Hill", status: .available), servers: [], down: []) == nil)
        #expect(library.remembered(title("Signal Hill", status: .available), servers: []) == nil)
    }
}

@Test @MainActor func partiallyAvailableShowsOfferOnlyRemainingSeasonsInAnAvailableQuality() {
    var show = SeerrTitle(tmdbID: 887, mediaType: .tv, title: "Harbour Lights", year: nil,
        posterPath: nil, backdropPath: nil, overview: nil, status: .available, download: nil)
    show.partiallyAvailableHD = true
    show.hdStatus = .available
    show.uhdStatus = .available
    show.seasons = [1, 2, 3]
    show.librarySeasons = [1]
    show.requestedSeasons = [2]
    let request = RequestPageModel.remainingSeasonChoices(for: show)
    let seerr = SeerrModel(client: { nil })
    #expect(seerr.page(show).canRequest)
    #expect(SeerrInLibrary.looks(show))
    #expect(request.hdStatus == .notRequested && request.uhdStatus == .available)
    #expect(RequestPagePresentation.seasons(request).filter { $0.taken == nil }.map(\.number) == [3])
}

@Test @MainActor func aPartialShowCanBeFoundBySeerrsJellyfinIDWhenTheLibraryUsesAnotherName() async {
    let json = Data(#"{"Items":[{"Id":"jellyfin-id","Name":"Luces del Puerto","ServerId":"s","Type":"Series","ProviderIds":{"Tmdb":"887"}}],"TotalRecordCount":1,"StartIndex":0}"#.utf8)
    let transport = FakeTransport { _ in (200, json) }
    let client = JellyfinClient(baseURL: URL(string: "https://example.com")!, identity: ClientIdentity(deviceID: "test", deviceName: "test"),
        token: "token", userID: "user", transport: transport)
    var show = SeerrTitle(tmdbID: 887, mediaType: .tv, title: "Harbour Lights", year: nil,
        posterPath: nil, backdropPath: nil, overview: nil, status: .available, download: nil)
    show.partiallyAvailableHD = true
    show.jellyfinItemIDs = ["jellyfin-id"]
    let model = SeerrInLibrary()
    let servers = [SignedInServer(id: "s", name: "Bristol", client: client)]
    let item = await model.item(for: show, servers: servers, down: [])
    #expect(item?.title == "Luces del Puerto")
    #expect(transport.requests.count == 1 && transport.requests.first?.url?.query()?.contains("ids=jellyfin-id") == true)
    #expect(model.remembered(show, servers: []) == nil)
}

/// One server asleep held the page up for as long as it took to say nothing, twice.
@Test(.timeLimit(.minutes(1))) @MainActor func aServerThatIsAsleepDoesNotHoldUpATitleAnotherHas() async {
    struct Slow: HTTPTransport {
        let after: Duration, answer: Data
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            try await Task.sleep(for: after)
            return (answer, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }
    func page(_ id: String?) -> Data {
        Data(
            #"{"Items":[\#(id.map { #"{"Id":"\#($0)","Name":"Signal Hill","ServerId":"s","Type":"Movie","ProviderIds":{"Tmdb":"11"}}"# } ?? "")],"TotalRecordCount":1,"StartIndex":0}"#
                .utf8)
    }
    func server(_ id: String, after: Duration, has item: String?) -> SignedInServer {
        SignedInServer(
            id: id, name: id,
            client: JellyfinClient(
                baseURL: URL(string: "https://\(id).example.com")!,
                identity: ClientIdentity(deviceID: "test", deviceName: "test"), token: "token", userID: "user",
                transport: Slow(after: after, answer: page(item))))
    }
    let wanted = title(11, "Signal Hill", .available)
    let library = SeerrInLibrary()
    let servers = [
        server("cardiff", after: .seconds(3600), has: "never"), server("bristol", after: .zero, has: "here"),
    ]
    let quick = await library.item(for: wanted, servers: servers, down: [])
    #expect(quick?.copies.map(\.serverID) == ["bristol"])
    // Cardiff may have it too: the next tap asks again. Known to be away, it isn't asked, and the title is kept.
    #expect(library.remembered(wanted, servers: servers) == nil)
    _ = await library.item(for: wanted, servers: servers, down: ["cardiff"])
    #expect(library.remembered(wanted, servers: servers) != nil)
    // With nothing on the server that answered, the slow one is waited for: the title may be there.
    let slow = await SeerrInLibrary().item(
        for: wanted,
        servers: [server("bristol", after: .zero, has: nil), server("leeds", after: .seconds(1.8), has: "there")],
        down: [])
    #expect(slow?.copies.map(\.serverID) == ["leeds"])
    // Both in time: both copies, in the servers' order.
    let both = await SeerrInLibrary().item(
        for: wanted,
        servers: [
            server("leeds", after: .milliseconds(50), has: "there"), server("bristol", after: .zero, has: "here"),
        ], down: [])
    #expect(both?.copies.map(\.serverID) == ["leeds", "bristol"])
}

private let wordingDate = ISO8601DateFormatter().date(from: "2026-12-01T19:00:00Z")!

private func title(_ id: Int, _ name: String, _ status: SeerrStatus, type: SeerrMediaType = .movie, download: SeerrDownload? = nil) -> SeerrTitle {
    SeerrTitle(tmdbID: id, mediaType: type, title: name, year: 2026, posterPath: nil, backdropPath: nil, overview: nil, status: status, download: download)
}

/// Downloading, Waiting, Coming Soon, Ready to Watch; a row with nothing in it isn't drawn.
@Test func rowOrderAndHiding() {
    let titles = [
        title(1, "Ready", .available), title(2, "Soon", .comingSoon(wordingDate.addingTimeInterval(86_400 * 17))),
        title(3, "Down", .downloading, download: SeerrDownload(finishes: wordingDate.addingTimeInterval(1200), fraction: 0.5)),
        title(4, "Show Ready", .available, type: .tv),
    ]
    #expect(RequestsRules.sections(titles, filter: .all).map(\.0) == [.downloading, .comingSoon, .ready])
    #expect(RequestsRules.sections(titles, filter: .all).last?.1.map(\.title) == ["Ready", "Show Ready"])
    #expect(RequestsRules.sections(titles, filter: .shows).map(\.0) == [.ready])
    #expect(RequestsRules.sections([title(5, "Wait", .searching), title(6, "Ask", .needsApproval)], filter: .movies).map(\.0) == [.waiting])
}

/// The line under each tile: what's happening, in the app's own words and times.
@Test func downloadingLine() {
    let down = title(3, "Down", .downloading, download: SeerrDownload(finishes: wordingDate.addingTimeInterval(20 * 60), fraction: 0.5))
    #expect(RequestsRules.line(down, now: wordingDate) == "Ready in 20 min")
    #expect(RequestsRules.bar(down) == 0.5)
    #expect(RequestsRules.line(title(1, "Soon", .comingSoon(ISO8601DateFormatter().date(from: "2026-12-18T00:00:00Z"))), now: wordingDate) == "In Theaters 18 Dec")
    #expect(RequestsRules.line(title(1, "Soon", .comingSoon(ISO8601DateFormatter().date(from: "2026-12-18T00:00:00Z")), type: .tv), now: wordingDate) == "Premieres 18 Dec")
    #expect(RequestsRules.line(title(5, "Wait", .searching), now: wordingDate) == "Searching")
    #expect(RequestsRules.line(title(6, "Ask", .needsApproval), now: wordingDate) == "Needs Approval")
    #expect(RequestsRules.bar(title(5, "Wait", .searching)) == nil)
}

/// Under a Requests tile, only what its row's heading doesn't say: when it's ready, when it comes out, that it waits
/// on an approval. "Downloading" under Downloading, "Searching" under Waiting and "Added Tuesday" under Ready to
/// Watch said it twice (owner, 2026-12-02); those tiles carry the year, as every poster does.
@Test func aRequestsTileSaysOnlyWhatItsRowDoesNot() {
    let soon = ISO8601DateFormatter().date(from: "2026-12-18T00:00:00Z")
    let down = title(3, "Down", .downloading, download: SeerrDownload(finishes: wordingDate.addingTimeInterval(20 * 60), fraction: 0.5))
    #expect(RequestsRules.tileLine(down, now: wordingDate) == "Ready in 20 min")
    #expect(RequestsRules.tileLine(title(3, "Down", .downloading, download: SeerrDownload(finishes: nil, fraction: 1)), now: wordingDate) == "2026")
    let paused = title(
        3, "Down", .downloading,
        download: SeerrDownload(finishes: wordingDate.addingTimeInterval(20 * 60), fraction: 0.5, paused: true))
    #expect(RequestsRules.tileLine(paused, now: wordingDate) == "Paused")
    #expect(SeerrPoster(paused, now: wordingDate).line == "Paused")
    #expect(SeerrPoster(paused, now: wordingDate).accessibilityLabel == "Down, 2026, Paused")
    #expect(RequestsRules.tileLine(title(1, "Soon", .comingSoon(soon)), now: wordingDate) == "In Theaters 18 Dec")
    #expect(RequestsRules.tileLine(title(1, "Soon", .comingSoon(nil)), now: wordingDate) == "2026")
    #expect(RequestsRules.tileLine(title(6, "Ask", .needsApproval), now: wordingDate) == "Needs Approval")
    #expect(RequestsRules.tileLine(title(5, "Wait", .searching), now: wordingDate) == "Searching")
    #expect(RequestsRules.tileLine(title(7, "Asked", .requested), now: wordingDate) == "Requested")
    var ready = title(8, "Ready", .available)
    ready.addedAt = wordingDate
    #expect(RequestsRules.tileLine(ready, now: wordingDate) == "2026")
}
