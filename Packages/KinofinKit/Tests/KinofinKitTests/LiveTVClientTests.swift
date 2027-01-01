import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit

private func client(_ transport: FakeTransport) -> JellyfinClient {
    JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!,
        identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T", userID: "u1", transport: transport)
}

/// What the app before live TV sent for films (`livetv-films-before.json`, written by that code), a name for each.
/// JSON has no order of keys, and Foundation writes another one each time: they are sorted on both sides.
private func filmsRequests() async throws -> [String: Data] {
    let transport = FakeTransport { request in
        Fixture.isPlaybackInfo(request) ? (200, Fixture.data("playbackinfo-direct.json")) : (204, Data())
    }
    let client = client(transport)
    _ = try await client.playbackInfo(
        itemID: "i1", mediaSourceID: "m1", audioIndex: 2, subtitleIndex: 3, startTicks: 50, profile: .mpv())
    _ = try await client.playbackInfo(
        itemID: "i1", mediaSourceID: "m1", audioIndex: nil, startTicks: 0,
        profile: .standard(av1: true, rangeType: "HDR10", maxBitrate: 8_000_000), converting: true)
    var report = PlaybackReport(
        itemID: "i1", mediaSourceID: "m1", playSessionID: "ps1", positionTicks: 7, isPaused: true,
        playMethod: .directStream, audioStreamIndex: 1, subtitleStreamIndex: 2)
    try await client.report(.started(report))
    (report.audioStreamIndex, report.subtitleStreamIndex) = (nil, nil)
    try await client.report(.progress(report))
    report.failed = true
    try await client.report(.stopped(report))
    let names = ["info", "info converting", "started", "progress", "stopped"]
    try #require(transport.requests.count == names.count)
    var sent = Dictionary(uniqueKeysWithValues: zip(names, transport.requests.map { $0.httpBody ?? Data() }))
    let profiles: [String: DeviceProfile] = [
        "standard": .standard(av1: false), "standard av1": .standard(av1: true, maxBitrate: 20_000_000),
        "standard dovi": .standard(av1: true, rangeType: "DOVI", drawsText: false),
        "airplay": .airPlay(), "airplay limit": .airPlay(maxBitrate: 8_000_000),
        "mpv": .mpv(), "mpv limit": .mpv(maxBitrate: 8_000_000),
    ]
    for (name, profile) in profiles { sent["profile " + name] = try JSONEncoder().encode(profile) }
    // Downloads keep one on disk.
    sent["source"] = try JSONEncoder().encode(MediaSource(id: "m1", container: "mkv", path: "/films/a.mkv"))
    return sent
}

/// Those of `filmsRequests` whose name starts so are what they were, to the byte.
private func expectAsBefore(_ start: String, count: Int) async throws {
    func sorted(_ value: Any) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: value, options: .sortedKeys), as: UTF8.self)
    }
    let file = try JSONSerialization.jsonObject(with: Fixture.data("livetv-films-before.json"))
    let before = try #require(file as? [String: Any]).filter { $0.key.hasPrefix(start) }
    let now = try await filmsRequests().filter { $0.key.hasPrefix(start) }
    #expect(before.count == count && now.count == count)
    for (name, data) in now {
        #expect(try sorted(JSONSerialization.jsonObject(with: data)) == sorted(try #require(before[name])), "\(name)")
    }
}

private func body(_ request: URLRequest) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
}

private func page(_ entries: [String], total: Int) -> Data {
    Data(#"{"Items":[\#(entries.joined(separator: ","))],"TotalRecordCount":\#(total),"StartIndex":0}"#.utf8)
}

private func channel(_ id: String, type: String = "TV") -> String {
    #"{"Id":"\#(id)","Name":"Harbour News","ServerId":"s1","Type":"TvChannel","ChannelNumber":"1""#
        + #","ChannelType":"\#(type)"}"#
}

private let start = Date(timeIntervalSince1970: 1_798_678_800)

/// A program from one minute to another after `start`.
private func program(_ name: String, _ from: Double, _ to: Double) -> LiveProgram {
    LiveProgram(channelID: "c1", name: name, start: start + from * 60, end: start + to * 60)
}

@Suite struct LiveTVClientTests {
    @Test func channelsComeInTheServersOrder() async throws {
        let transport = FakeTransport { request in
            let isFirst = request.url?.query()?.contains("startIndex=0") == true
            return (200, Fixture.data(isFirst ? "livetv-channels.json" : "livetv-channels-empty-page.json"))
        }
        let channels = try await client(transport).channels()
        #expect(channels.prefix(5).map(\.number) == ["1", "2", "2.1", "3", "4"])
        #expect(channels.count == 20 && channels.last?.number == "17.1")
        let first = try #require(channels.first)
        #expect(first.item.name == "Harbour News" && first.item.type == .channel && first.id == first.item.id)
        #expect(first.item.imageTags?["Primary"] == "72c24d747e1488a4a865e6c80b19fbb8")
        #expect(
            channels.filter { $0.item.userData?.isFavorite == true }.map(\.item.name) == [
                "Classic Films", "Open Harbour",
            ])
        let address = try #require(transport.requests.first?.url)
        #expect(address.path() == "/LiveTv/Channels")
        let asked = [
            "userId=u1", "addCurrentProgram=false", "enableImageTypes=Primary", "imageTypeLimit=1", "startIndex=0",
            "limit=500",
        ]
        #expect(address.query()?.split(separator: "&").map(String.init) == asked)
    }

    @Test func everyPageIsAskedFor() async throws {
        /// `held` channels on a server that says it has `total`.
        func ask(held: Int, total: Int) async throws -> (channels: [LiveChannel], from: [Int]) {
            @Sendable func from(_ request: URLRequest) -> Int {
                let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
                return items?.first { $0.name == "startIndex" }?.value.flatMap(Int.init) ?? -1
            }
            let transport = FakeTransport { request in
                let start = from(request)
                return (200, page((start..<max(start, min(start + 500, held))).map { channel("c\($0)") }, total: total))
            }
            return (try await client(transport).channels(), transport.requests.map(from))
        }
        let all = try await ask(held: 1_100, total: 1_100)
        #expect(all.channels.map(\.id) == (0..<1_100).map { "c\($0)" } && all.from == [0, 500, 1_000])
        let fewer = try await ask(held: 700, total: 1_100)
        #expect(fewer.channels.count == 700 && fewer.from == [0, 500, 700], "an empty page ends it")
        let none = try await ask(held: 0, total: 0)
        #expect(none.channels.isEmpty && none.from == [0])
    }

    @Test func radioIsLeftOut() async throws {
        let transport = FakeTransport { _ in
            (200, page([channel("tv"), channel("radio", type: "Radio"), channel("next")], total: 3))
        }
        #expect(try await client(transport).channels().map(\.id) == ["tv", "next"])
        #expect(transport.requests.count == 1, "it counts as sent")
    }

    @Test func aChannelThatCantBeReadIsSkipped() async throws {
        let nameless = #"{"Id":"c2","ServerId":"s1","Type":"TvChannel","ChannelType":"TV"}"#
        let numberless = #"{"Id":"c3","Name":"Quiet Coast","ServerId":"s1","Type":"TvChannel"}"#
        let some = FakeTransport { _ in (200, page([channel("c1"), nameless, "null", numberless], total: 4)) }
        let channels = try await client(some).channels()
        #expect(channels.map(\.id) == ["c1", "c3"] && channels.map(\.number) == ["1", nil])
        #expect(some.requests.count == 1, "it counts as sent")
        let none = FakeTransport { _ in (200, page([nameless], total: 1)) }
        await #expect(throws: JellyfinError.decoding) { try await client(none).channels() }
        // Alone on the last page.
        let last = FakeTransport { request in
            let isFirst = request.url?.query()?.contains("startIndex=0") == true
            return (200, page(isFirst ? (1...500).map { channel("c\($0)") } : [nameless], total: 501))
        }
        #expect(try await client(last).channels().count == 500 && last.requests.count == 2)
    }

    @Test func programsArePosted() async throws {
        let transport = FakeTransport { _ in (200, Fixture.data("livetv-programs-now-and-next.json")) }
        let news = "0016a5e7c2562f3ff79e8f70af5e3914"
        let noGuide = "37b84687a38fb07ae58c232c4c922815"
        let programs = try await client(transport).programs(
            channelIDs: [news, noGuide], from: start, to: start + 3 * 3_600)
        #expect(programs[noGuide] == [], "asked, and it has none")
        let shown = try #require(programs[news])
        #expect(
            shown.prefix(3).map(\.name).last == "Harbour News at the Hour"
                && shown.map(\.start) == shown.map(\.start).sorted())
        #expect(
            shown[1]
                == LiveProgram(
                    channelID: news, name: "Weather", start: start + 115 * 60, end: start + 120 * 60))
        let request = try #require(transport.requests.first)
        #expect(transport.requests.count == 1 && request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://jellyfin.example.com/LiveTv/Programs")
        let sent = try body(request) as NSDictionary
        #expect(
            sent == [
                "UserId": "u1", "ChannelIds": [news, noGuide], "MinEndDate": "2026-12-31T01:00:00Z",
                "MaxStartDate": "2026-12-31T04:00:00Z", "SortBy": ["StartDate"], "EnableImages": false,
                "EnableUserData": false, "EnableTotalRecordCount": false,
            ])
    }

    @Test func aProgramWithoutAnEndIsLeftOut() async throws {
        @Sendable func entry(_ name: String, _ dates: String) -> String {
            #"{"ChannelId":"c1","Name":"\#(name)"\#(dates)}"#
        }
        let from = #","StartDate":"2026-12-31T01:00:00.0000000Z""#
        let to = #","EndDate":"2026-12-31T01:30:00.0000000Z""#
        let transport = FakeTransport { _ in
            (200, page([entry("No End", from), "null", entry("Weather", from + to), entry("No Start", to)], total: 0))
        }
        let programs = try await client(transport).programs(channelIDs: ["c1"], from: start, to: start + 60)
        #expect(programs == ["c1": [program("Weather", 0, 30)]])
    }

    @Test func anEmptyGuideIsAnAnswer() async throws {
        let transport = FakeTransport { _ in (200, Fixture.data("livetv-programs-channel-empty.json")) }
        #expect(try await client(transport).programs(channelIDs: ["c1"], from: start, to: start + 60) == ["c1": []])
        #expect(try await client(transport).programs(channelIDs: [], from: start, to: start + 60).isEmpty)
        #expect(transport.requests.count == 1, "with no IDs the server would send every channel's")
    }

    @Test func onAndNext() {
        func names(_ programs: [LiveProgram], _ minute: Double) -> [String?] {
            let (on, next) = LiveProgram.onAndNext(programs, at: start + minute * 60)
            return [on?.name, next?.name]
        }
        let evening = [program("News", 0, 30), program("Weather", 30, 40), program("Film", 60, 120)]
        #expect(names(evening, 0) == ["News", "Weather"], "its first second")
        #expect(names(evening, 30 - 1 / 60) == ["News", "Weather"], "its last")
        #expect(names(evening, 30) == ["Weather", "Film"])
        #expect(names(evening, 45) == [nil, "Film"], "a gap")
        #expect(names(evening, -5) == [nil, "News"])
        #expect(names(evening, 90) == ["Film", nil])
        #expect(names(evening, 120) == [nil, nil])
        #expect(names([], 0) == [nil, nil])
        #expect(names([program("Long", 0, 60), program("Late", 20, 50)], 30) == ["Late", nil], "an overlap")
        // Midnight in UTC is 23 hours after `start`.
        #expect(
            names([program("Late Film", 1_330, 1_420), program("Night", 1_420, 1_500)], 1_385) == [
                "Late Film", "Night",
            ])
        #expect(evening[0].fraction(at: start - 60) == 0 && evening[0].fraction(at: start + 900) == 0.5)
        #expect(evening[0].fraction(at: start + 7_200) == 1 && program("None", 0, 0).fraction(at: start) == 1)
    }

    @Test func aFilmsQuestionIsAsItWas() async throws {
        try await expectAsBefore("info", count: 2)
        try await expectAsBefore("source", count: 1)
    }

    @Test func aFilmsReportIsAsItWas() async throws {
        for name in ["started", "progress", "stopped"] { try await expectAsBefore(name, count: 1) }
    }

    @Test func filmsProfilesAreAsTheyWere() async throws { try await expectAsBefore("profile", count: 7) }

    @Test func aChannelsReportCarriesItsID() throws {
        var report = PlaybackReport(
            itemID: "c1", mediaSourceID: "m1", playSessionID: "p", positionTicks: 0, isPaused: false,
            playMethod: .directPlay, audioStreamIndex: nil)
        report.liveStreamID = "live"
        let sent = try JSONSerialization.jsonObject(with: JSONEncoder().encode(report)) as? [String: Any]
        #expect(sent?["LiveStreamId"] as? String == "live")
    }

    @Test func aChannelsProfiles() throws {
        func parts(_ profile: DeviceProfile) throws -> (all: [String: Any], conversion: NSDictionary, codecs: [String])
        {
            let all = try #require(
                try JSONSerialization.jsonObject(with: JSONEncoder().encode(profile)) as? [String: Any])
            let conversions = try #require(all["TranscodingProfiles"] as? [NSDictionary])
            #expect(conversions.count == 1)
            let codecs = try #require(all["CodecProfiles"] as? [[String: Any]])
            return (all, try #require(conversions.first), codecs.compactMap { $0["Codec"] as? String })
        }
        func conversion(video: String, audio: String, pieces: Int) -> NSDictionary {
            [
                "Type": "Video", "Container": "ts", "Protocol": "hls", "VideoCodec": video, "AudioCodec": audio,
                "Context": "Streaming", "BreakOnNonKeyFrames": true, "MaxAudioChannels": "6", "SegmentLength": 3,
                "MinSegments": pieces,
            ]
        }
        let mpv = try parts(.channel(for: .mpv, maxBitrate: 4_000_000))
        #expect(mpv.conversion == conversion(video: "h264,hevc", audio: "aac,ac3,eac3,mp3", pieces: 1))
        #expect(mpv.codecs.isEmpty && mpv.all["MaxStreamingBitrate"] as? Int == 4_000_000)
        #expect((mpv.all["DirectPlayProfiles"] as? [NSDictionary]) == [["Type": "Video"]])
        let apple = try parts(.channel(for: .avPlayer))
        #expect(apple.conversion == conversion(video: "h264", audio: "aac,ac3,eac3,mp3", pieces: 2))
        #expect(apple.codecs == ["hevc", "h264"] && apple.all["MaxStreamingBitrate"] as? Int == 120_000_000)
        let interlaced = (apple.all["CodecProfiles"] as? [[String: Any]])?.last?["Conditions"] as? [NSDictionary]
        #expect(
            interlaced == [
                ["Condition": "NotEquals", "Property": "IsInterlaced", "Value": "true", "IsRequired": false]
            ])
        for engine in [Engine.avPlayer, .mpv] {
            let airPlay = try parts(.channel(for: engine, airPlay: true, maxBitrate: 4_000_000))
            #expect(airPlay.conversion == conversion(video: "h264", audio: "aac", pieces: 2))
            #expect(airPlay.codecs == ["hevc", "h264"] && airPlay.all["MaxStreamingBitrate"] as? Int == 4_000_000)
        }
    }

    @Test func aChannelsQuestion() async throws {
        let transport = FakeTransport { request in
            Fixture.isPlaybackInfo(request)
                ? (200, Fixture.data("livetv-playbackinfo-h264-aac-mpv.json")) : (204, Data())
        }
        let client = client(transport)
        let info = try await client.channelInfo(channelID: "c/1", profile: .channel(for: .mpv), converting: false)
        let id = try #require(info.mediaSources.first?.liveStreamID)
        #expect(id.hasSuffix("_00954dc80c776cafd70e8404b961d3fb"))
        _ = try await client.channelInfo(
            channelID: "c/1", liveStreamID: id, profile: .channel(for: .avPlayer), converting: true)
        try await client.closeLiveStream(id)

        let (opening, again, close) = (transport.requests[0], transport.requests[1], transport.requests[2])
        #expect(transport.requests.count == 3 && transport.patient.count == 3)
        #expect(opening.httpMethod == "POST" && opening.url?.path(percentEncoded: true) == "/Items/c%2F1/PlaybackInfo")
        #expect(opening.timeoutInterval == 300 && again.timeoutInterval == 300 && close.timeoutInterval == 300)
        var (first, second) = (try body(opening), try body(again))
        #expect(first.removeValue(forKey: "DeviceProfile") != nil && second.removeValue(forKey: "DeviceProfile") != nil)
        #expect(
            first as NSDictionary == [
                "UserId": "u1", "SubtitleStreamIndex": -1, "StartTimeTicks": 0, "EnableDirectPlay": true,
                "EnableDirectStream": true, "EnableTranscoding": true, "AutoOpenLiveStream": true,
            ])
        #expect(
            second as NSDictionary == [
                "UserId": "u1", "SubtitleStreamIndex": -1, "StartTimeTicks": 0, "EnableDirectPlay": false,
                "EnableDirectStream": false, "EnableTranscoding": true, "AutoOpenLiveStream": false, "LiveStreamId": id,
            ])
        #expect(close.httpMethod == "POST")
        #expect(close.url?.absoluteString == "https://jellyfin.example.com/LiveStreams/Close?liveStreamId=\(id)")
    }

    @Test func theProvidersAddressIsDropped() async throws {
        let answer = Fixture.data("livetv-playbackinfo-h264-aac-closed.json")
        #expect(String(decoding: answer, as: UTF8.self).contains("/ch/news.ts"))
        let transport = FakeTransport { _ in (200, answer) }
        let info = try await client(transport).channelInfo(
            channelID: "c1", profile: .channel(for: .mpv), converting: false)
        #expect(info.playSessionID == "936bc50ba14f41f588b81382dd6497b5" && info.mediaSources.count == 1)
        #expect(info.mediaSources.allSatisfy { $0.path == nil && $0.liveStreamID == nil && !$0.mediaStreams.isEmpty })
    }
}
