import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit
@testable import KinofinModels

private func channel(_ name: String, _ number: String?, id: String? = nil) -> LiveChannel {
    LiveChannel(item: BaseItem(id: id ?? name, name: name, serverID: "", type: .channel), number: number)
}
private func row(_ channel: LiveChannel, on server: String = "films", serverName: String? = nil) -> LiveTVRow {
    LiveTVRow(section: "all", serverID: server, serverName: serverName, channel: channel)
}
/// Today at this hour and minute, wherever the test runs.
private func at(_ hour: Int, _ minute: Int, day: Int = 12) -> Date {
    Calendar.current.date(from: DateComponents(year: 2026, month: 6, day: day, hour: hour, minute: minute))!
}
private func time(_ hour: Int, _ minute: Int) -> String {
    at(hour, minute).formatted(date: .omitted, time: .shortened)
}
private func program(_ name: String, _ start: Date, _ end: Date, on channel: String = "news") -> LiveProgram {
    LiveProgram(channelID: channel, name: name, start: start, end: end)
}

/// A server with channels, whose guide says one program for each. `status` answers for the channels, `guide` for the
/// programs; nil, the server is away.
private final class TVServer: Sendable {
    let count: Locked<Int>
    let status = Locked<Int?>(200)
    let guide = Locked<Int?>(200)
    let says: Locked<String?>
    /// The first so many channels have no guide.
    let bare = Locked(0)
    let transport: FakeTransport
    let server: SignedInServer

    init(_ id: String = "films", name: String = "Open Films", channels: Int = 3, says: String? = "News at Eight") {
        (count, self.says) = (Locked(channels), Locked(says))
        let transport = FakeTransport { [count, status, guide, bare, says = self.says] request in
            let isGuide = request.url?.path == "/LiveTv/Programs"
            guard let answer = (isGuide ? guide : status).value else { throw JellyfinError.unreachable }
            guard answer == 200 else { return (answer, Data()) }
            var items: [[String: Any]] = []
            if isGuide {
                let ids = try asked(request)
                if let name = says.value {
                    items = ids.filter { Int($0.dropFirst()) ?? 0 >= bare.value }.map {
                        [
                            "ChannelId": $0, "Name": name, "StartDate": at(20, 0).formatted(.iso8601),
                            "EndDate": at(20, 30).formatted(.iso8601),
                        ]
                    }
                }
            } else {
                items = (0..<count.value).map {
                    [
                        "Id": "c\($0)", "Name": "Channel \($0)", "ServerId": "S", "Type": "TvChannel",
                        "ChannelNumber": "\($0 + 1)",
                    ]
                }
            }
            let json: [String: Any] = ["Items": items, "TotalRecordCount": items.count]
            return (200, try JSONSerialization.data(withJSONObject: json))
        }
        self.transport = transport
        server = SignedInServer(
            id: id, name: name,
            client: JellyfinClient(
                baseURL: URL(string: "https://\(id).example.com")!,
                identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "t", userID: "alex",
                transport: transport))
    }

    var lists: Int { transport.requests.count { $0.url?.path == "/LiveTv/Channels" } }
    var guides: [URLRequest] { transport.requests.filter { $0.url?.path == "/LiveTv/Programs" } }
}
private func asked(_ request: URLRequest) throws -> [String] {
    let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
    return body?["ChannelIds"] as? [String] ?? []
}

@MainActor @Suite struct LiveTVModelTests {
    private let films = SignedInServer(id: "films", name: "Open Films", client: TVServer().server.client)
    private let house = SignedInServer(id: "house", name: "Harbour House", client: TVServer().server.client)
    private let clock = Locked(at(20, 18))

    private func model(
        sleep: @escaping @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .seconds(3600)) }
    )
        -> LiveTVModel
    {
        LiveTVModel(now: { [clock] in clock.value }, sleep: sleep)
    }
    private func rows(_ model: LiveTVModel, _ servers: [SignedInServer]) -> [LiveTVRow] {
        LiveTVRules.sections(model.channels, servers: servers, isFavorite: { _ in false }, find: "").flatMap(\.rows)
    }

    @Test func sections() {
        let list = [channel("Harbour News", "1"), channel("Weather", "2")]
        func made(_ channels: [String: [LiveChannel]], _ servers: [SignedInServer], favorites: Set<String> = [])
            -> [LiveTVSection]
        {
            LiveTVRules.sections(
                channels, servers: servers, isFavorite: { favorites.contains("\($0.serverID)/\($0.channel.id)") },
                find: " ")
        }
        #expect(made([:], [films]).isEmpty)
        #expect(made(["films": list], [films]).map(\.title) == [nil])

        let one = made(["films": list], [films], favorites: ["films/Weather"])
        #expect(one.map(\.title) == ["Favorites", "Channels"])
        #expect(
            one.map { $0.rows.map(\.id) } == [
                ["favorites/films/Weather"], ["all/films/Harbour News", "all/films/Weather"],
            ])

        let two = made(
            ["films": list, "house": list], [films, house],
            favorites: ["films/Harbour News", "house/Harbour News", "house/Weather"])
        #expect(two.map(\.title) == ["Favorites", "Open Films", "Harbour House"])
        #expect(
            two[0].rows.map(\.title) == ["Harbour News (Open Films)", "Harbour News (Harbour House)", "Weather"])
        #expect(two[1].rows.map(\.title) == ["Harbour News", "Weather"])
        #expect(Set(two.flatMap(\.rows).map(\.id)).count == 7)
    }

    /// One provider's list on two servers gives their channels the same IDs.
    @Test func theSameIDOnTwoServers() async {
        let (one, other) = (TVServer(), TVServer("house", name: "Harbour House", says: "Tides"))
        let servers = [one.server, other.server]
        let model = model()
        await model.load(servers: servers, failing: [])
        let rows = rows(model, servers).filter { $0.channel.id == "c0" }
        #expect(rows.map(\.serverID) == ["films", "house"])
        for row in rows { await model.want(row) }
        #expect(rows.map { model.programs($0)?.map(\.name) } == [["News at Eight"], ["Tides"]])
        #expect(rows[0].merged.id != rows[1].merged.id, "one heart would be both's")
    }

    @Test func aHeartShowsAtOnce() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let tv = TVServer()
        let gate = GatedTransport(tv.transport)
        let slow = SignedInServer(
            id: "films", name: "Open Films",
            client: JellyfinClient(
                baseURL: tv.server.client.baseURL, identity: tv.server.client.identity, token: "t", userID: "alex",
                transport: gate))
        let model = model()
        let log = TitleStateLog(folder: folder)
        log.replaceServers([slow])
        await model.load(servers: [slow], failing: [])
        gate.hold { _ in true }
        func sections() -> [LiveTVSection] {
            LiveTVRules.sections(
                model.channels, servers: [slow],
                isFavorite: { log.shown($0.channel.item, server: $0.serverID).userData?.isFavorite == true }, find: "")
        }
        let row = sections()[0].rows[1]
        let change = Task { await log.change(row.merged, .favorite(true)) }
        await gate.untilHeld()
        #expect(sections().first?.rows.map(\.channel.id) == ["c1"], "it waited for the server")
        gate.open()
        _ = await change.value
    }

    @Test func finding() {
        let list = [
            channel("Café du Port", "101"), channel("Harbour News", "10"), channel("Island 10", "3"),
            channel("Late News", "2.1"), channel("No Number", nil),
        ]
        func found(_ text: String) -> [String] {
            LiveTVRules.sections(["films": list], servers: [films], isFavorite: { _ in true }, find: text)
                .flatMap(\.rows).map(\.title)
        }
        #expect(found("10") == ["Harbour News", "Café du Port"])
        #expect(found("news") == ["Harbour News", "Late News"])
        #expect(found("cafe") == ["Café du Port"])
        #expect(found("2.") == ["Late News"])
        #expect(found("island 1") == ["Island 10"])
        #expect(found("nothing").isEmpty)
        #expect(
            LiveTVRules.sections(["films": list], servers: [films], isFavorite: { _ in true }, find: "news").map(
                \.title) == [nil])
    }

    /// Whose channel it is, where two servers have the name. A list that has it twice is no such place.
    @Test(arguments: ["news", ""]) func aNameOnTwoServersSaysWhose(find: String) {
        let twice = [channel("Harbour News", "1"), channel("Harbour News", "2", id: "backup")]
        func first(_ lists: [String: [LiveChannel]], _ servers: [SignedInServer]) -> [String]? {
            let sections = LiveTVRules.sections(lists, servers: servers, isFavorite: { _ in true }, find: find)
            return sections.first?.rows.map(\.title)
        }
        #expect(first(["films": twice], [films]) == ["Harbour News", "Harbour News"])
        #expect(
            first(["films": twice, "house": [channel("Harbour News", "7")]], [films, house]) == [
                "Harbour News (Open Films)", "Harbour News (Open Films)", "Harbour News (Harbour House)",
            ])
    }

    @Test func lines() {
        let news = row(channel("Harbour News", "1", id: "news"))
        func line(_ programs: [LiveProgram]?, _ now: Date) -> LiveLine {
            LiveTVRules.line(news, programs: programs, isFavorite: false, at: now)
        }
        let eight = program("News at Eight", at(20, 0), at(20, 30))
        let weather = program("Weather", at(20, 30), at(20, 40))
        let both = line([eight, weather], at(20, 18))
        #expect(both.on == "News at Eight" && both.fraction == 0.6)
        #expect(both.last == "\(time(20, 30))  Weather" && both.time == time(20, 30) && both.next == "Weather")
        #expect(line([eight, weather], at(20, 30)).on == "Weather")
        #expect(line([eight], at(20, 18)).last == "Ends at \(time(20, 30))")
        // A gap: what comes next, and no thin line.
        let gap = line([eight, program("Tides", at(21, 0), at(22, 0))], at(20, 45))
        #expect(gap.on == nil && gap.fraction == nil && gap.last == "\(time(21, 0))  Tides")
        for none in [line(nil, at(20, 18)), line([], at(20, 18)), line([eight], at(23, 0))] {
            #expect(none.on == nil && none.fraction == nil && none.last == nil)
        }
        let late = program("Night Pictures", at(23, 30), at(0, 30, day: 13))
        let midnight = line([late, program("Tides", at(0, 30, day: 13), at(1, 0, day: 13))], at(0, 0, day: 13))
        #expect(midnight.on == "Night Pictures" && midnight.fraction == 0.5 && midnight.last == "\(time(0, 30))  Tides")
    }

    @Test func spokenWordForWord() {
        let programs = [program("News at Eight", at(20, 0), at(20, 30)), program("Weather", at(20, 30), at(22, 0))]
        let news = channel("Harbour News", "1", id: "news")
        func spoken(_ row: LiveTVRow, _ programs: [LiveProgram]?, favorite: Bool = false, now: Date = at(20, 18))
            -> String
        {
            LiveTVRules.line(row, programs: programs, isFavorite: favorite, at: now).spoken
        }
        #expect(
            spoken(row(news), programs, favorite: true)
                == "Harbour News, channel 1. News at Eight, \(time(20, 0)) to \(time(20, 30)), 12 minutes left. "
                + "Next at \(time(20, 30)), Weather. Favorite.")
        #expect(
            spoken(row(news), programs, now: at(20, 29).addingTimeInterval(30))
                == "Harbour News, channel 1. News at Eight, \(time(20, 0)) to \(time(20, 30)), 1 minute left. "
                + "Next at \(time(20, 30)), Weather.")
        #expect(
            LiveWords.program(programs[1], at: at(20, 45))
                == "Weather, \(time(20, 30)) to \(time(22, 0)), 1 hour, 15 minutes left")
        #expect(spoken(row(news, serverName: "Open Films"), []) == "Harbour News (Open Films), channel 1.")
        #expect(spoken(row(channel("Harbour News", nil)), nil) == "Harbour News.")
    }

    @Test func aHundredAtATime() async throws {
        let tv = TVServer(channels: 250)
        let model = model()
        await model.load(servers: [tv.server], failing: [])
        let rows = rows(model, [tv.server])
        func wantAll() async {
            await withTaskGroup(of: Void.self) { group in
                for row in rows { group.addTask { await model.want(row) } }
            }
        }
        await wantAll()
        #expect(try tv.guides.map { try asked($0).count }.sorted() == [50, 100, 100])
        #expect(rows.allSatisfy { model.programs($0)?.count == 1 })
        clock.value += 3599
        await wantAll()
        #expect(tv.guides.count == 3)
        clock.value += 1
        await wantAll()
        #expect(tv.guides.count == 6)
        // The clock was a day ahead, and is put right: the row named tomorrow's program for a day.
        clock.value -= 86_400
        await wantAll()
        #expect(tv.guides.count == 9)
    }

    @Test func threeHoursAreAsked() async throws {
        let tv = TVServer()
        let model = model()
        await model.load(servers: [tv.server], failing: [])
        await model.want(rows(model, [tv.server])[0])
        let body = try #require(tv.guides.first?.httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["MinEndDate"] as? String == at(20, 18).formatted(.iso8601))
        #expect(json["MaxStartDate"] as? String == at(23, 18).formatted(.iso8601))
    }

    @Test func aFailedGuideIsAskedForAgain() async {
        let tv = TVServer(channels: 250)
        let naps = Locked<[Duration]>([])
        let wake = Locked(false)
        let model = model {
            naps.value.append($0)
            while !wake.value { await Task.yield() }
        }
        tv.guide.value = nil
        await model.load(servers: [tv.server], failing: [])
        let rows = rows(model, [tv.server])
        for row in [rows[0], rows[1], rows[100], rows[1]] { await model.want(row) }
        #expect(tv.guides.count == 2 && model.programs(rows[0]) == nil, "each row that comes in asked again")
        await waitUntil { !naps.value.isEmpty }
        #expect(naps.value == [.seconds(300)] && model.round == 0)
        tv.guide.value = 200
        wake.value = true
        await waitUntil { model.round == 1 }
        await model.want(rows[1])
        #expect(tv.guides.count == 3 && model.programs(rows[0])?.count == 1)
    }

    @Test func aPullKeepsTheOldPrograms() async {
        let tv = TVServer()
        let model = model()
        await model.load(servers: [tv.server], failing: [])
        let row = rows(model, [tv.server])[0]
        await model.want(row)
        tv.says.value = "Weather"
        await model.load(servers: [tv.server], failing: [], force: true)
        #expect(model.programs(row)?.map(\.name) == ["News at Eight"] && model.round == 1)
        await model.want(row)
        #expect(model.programs(row)?.map(\.name) == ["Weather"])
    }

    @Test func anEmptyGuideIsntAskedAgain() async {
        let tv = TVServer(says: nil)
        let model = model()
        await model.load(servers: [tv.server], failing: [])
        let rows = rows(model, [tv.server])
        #expect(model.keepsRoom(rows[0]))
        for row in rows { await model.want(row) }
        #expect(tv.guides.count == 1 && model.programs(rows[2]) == [] && !model.keepsRoom(rows[2]))
        // A guide set up since: its rows have room for it again.
        tv.says.value = "Weather"
        await model.load(servers: [tv.server], failing: [], force: true)
        await model.want(rows[0])
        #expect(model.keepsRoom(rows[0]))
    }

    /// Further down there is a guide: the rows above kept growing and shrinking under the finger.
    @Test func aGuideFurtherDownMovesNoRowAbove() async {
        let tv = TVServer(channels: 250)
        tv.bare.value = 100
        let model = model()
        await model.load(servers: [tv.server], failing: [])
        let rows = rows(model, [tv.server])
        #expect(model.keepsRoom(rows[0]) && model.keepsRoom(rows[100]))
        await model.want(rows[0])
        #expect(!model.keepsRoom(rows[0]) && !model.keepsRoom(rows[100]))
        await model.want(rows[100])
        #expect(!model.keepsRoom(rows[0]) && model.keepsRoom(rows[100]) && model.keepsRoom(rows[200]))
    }

    @Test func aSilentServerKeepsItsChannels() async {
        let (one, other) = (TVServer(), TVServer("house", name: "Harbour House"))
        let servers = [one.server, other.server]
        let model = model()
        await model.load(servers: servers, failing: [])
        other.status.value = nil
        await model.load(servers: servers, failing: [], force: true)
        #expect(model.channels.mapValues(\.count) == ["films": 3, "house": 3] && !model.failed)
        // Known to be away it isn't asked, and once back it is, with its rows.
        await model.load(servers: servers, failing: ["house"], force: true)
        let (asked, round) = (other.lists, model.round)
        other.status.value = 200
        other.count.value = 4
        await model.load(servers: servers, failing: [])
        #expect(other.lists == asked + 1 && model.round == round + 1 && model.channels["house"]?.count == 4)
    }

    /// The model kept its client from the load before, whose sign-in had ended: the names came, and no programs.
    @Test func signedInAgainItAsksWithTheNewClient() async throws {
        let tv = TVServer()
        let model = model()
        await model.load(servers: [tv.server], failing: [])
        let row = row(try #require(model.channels["films"]?.first))
        tv.guide.value = 401
        await model.want(row)
        tv.guide.value = 200
        let old = tv.server.client
        let again = SignedInServer(
            id: "films", name: "Open Films",
            client: JellyfinClient(
                baseURL: old.baseURL, identity: old.identity, token: "new", userID: "alex", transport: tv.transport))
        let (lists, round) = (tv.lists, model.round)
        await model.load(servers: [again], failing: [])
        #expect(tv.lists == lists + 1 && model.round == round + 1)
        await model.want(row)
        #expect(model.programs(row)?.count == 1)
        #expect(tv.guides.last?.value(forHTTPHeaderField: "Authorization")?.contains("new") == true)
        await model.load(servers: [again], failing: [])
        #expect(tv.lists == lists + 1, "the same client is no news")
    }

    @Test func noServerAnswers() async {
        let tv = TVServer()
        let model = model()
        tv.status.value = nil
        await model.load(servers: [tv.server], failing: [])
        #expect(model.failed && model.loaded && model.channels.isEmpty)
        tv.status.value = 200
        await model.load(servers: [tv.server], failing: [])
        #expect(!model.failed && model.channels["films"]?.count == 3)
    }

    @Test func signedOutGoesAtOnce() async {
        let (one, other) = (TVServer(), TVServer("house", name: "Harbour House"))
        let model = model()
        await model.load(servers: [one.server, other.server], failing: [])
        let asked = one.lists
        await model.load(servers: [one.server], failing: [])
        #expect(Array(model.channels.keys) == ["films"] && one.lists == asked)
    }

    /// Its sign-in had ended and was made anew, within five minutes: its channels were gone until those were over.
    @Test func signedInAgainIsAskedAgain() async {
        let (one, other) = (TVServer(), TVServer("house", name: "Harbour House"))
        for before in [[one.server, other.server], [other.server]] {
            let model = model()
            await model.load(servers: before, failing: [])
            await model.load(servers: before.filter { $0.id != "house" }, failing: [])
            let (asked, round) = (other.lists, model.round)
            await model.load(servers: before, failing: [])
            #expect(other.lists == asked + 1 && model.channels["house"]?.count == 3 && model.round == round + 1)
        }
    }

    @Test func refusedIsEmpty() async {
        let (one, other) = (TVServer(), TVServer("house", name: "Harbour House"))
        let servers = [one.server, other.server]
        let model = model()
        #expect(await !model.load(servers: servers, failing: []))
        other.status.value = 403
        #expect(await model.load(servers: servers, failing: [], force: true), "Home has to hear of it")
        #expect(model.channels.mapValues(\.count) == ["films": 3, "house": 0] && !model.failed)
        #expect(await !model.load(servers: servers, failing: []), "said once")
    }

    @Test func openedAgainAsksNothing() async {
        let tv = TVServer()
        let model = model()
        await model.load(servers: [tv.server], failing: [])
        clock.value += 299
        await model.load(servers: [tv.server], failing: [])
        #expect(tv.lists == 1)
        clock.value += 1
        await model.load(servers: [tv.server], failing: [])
        #expect(tv.lists == 2)
    }

    /// The server is still looking for its channels: "No Channels" stayed for five minutes.
    @Test func noChannelsYetIsAskedAgain() async {
        let tv = TVServer(channels: 0)
        let model = model()
        await model.load(servers: [tv.server], failing: [])
        tv.count.value = 3
        await model.load(servers: [tv.server], failing: [])
        #expect(tv.lists == 2 && model.channels["films"]?.count == 3)
        await model.load(servers: [tv.server], failing: [])
        #expect(tv.lists == 2)
    }

    /// With no channel to show, the page is about the server that is away, not about "No Channels".
    @Test func theServerThatIsAwayIsNamed() async {
        let (one, other) = (TVServer(channels: 0), TVServer("house", name: "Harbour House"))
        let servers = [one.server, other.server]
        let model = model()
        await model.load(servers: servers, failing: ["house"])
        #expect(!model.failed && LiveTVRules.silent(model.channels, servers: servers) == "house")
        other.count.value = 0
        await model.load(servers: servers, failing: [])
        #expect(LiveTVRules.silent(model.channels, servers: servers) == nil)
    }

    @Test func wideFrom700() {
        #expect(!LiveTVRules.isWide(699, accessibilitySize: false) && LiveTVRules.isWide(700, accessibilitySize: false))
        #expect(!LiveTVRules.isWide(1300, accessibilitySize: true))
    }
}
