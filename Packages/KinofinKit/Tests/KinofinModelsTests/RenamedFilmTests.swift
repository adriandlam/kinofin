import AVFoundation
import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit
@testable import KinofinModels

@Suite struct FilmBoxesTests {
    @Test func itsNameIsFoundWithFewQuestions() async throws {
        let film = try Hev1Film()
        let asked = Locked<[Int64]>([])
        #expect(await FilmBoxes.tag(read: film.parts(asked)) == Int64(film.tag))
        #expect(asked.value.count <= 4 && asked.value.first == 0)
        // Behind the picture: one more, to where it is.
        var last = film
        last.data = film.indexLast
        let tag = try #require(await FilmBoxes.tag(read: last.parts(asked)))
        #expect(last.data[Int(tag)..<Int(tag) + 4] == Data("hev1".utf8) && Int(tag) > film.tag)
        #expect(asked.value.count <= 9)
    }

    /// Its description may give its length in eight bytes, behind the name.
    @Test func itsNameIsFoundInFrontOfALongLength() async throws {
        let film = try Hev1Film()
        var data = film.data
        func number(_ at: Int) -> UInt32 { data[at..<at + 4].reduce(0) { $0 << 8 | UInt32($1) } }
        func bytes(_ number: UInt32) -> Data { withUnsafeBytes(of: number.bigEndian) { Data($0) } }
        for box in ["moov", "trak", "mdia", "minf", "stbl", "stsd"] {
            let at = try #require(data.range(of: Data(box.utf8), options: .backwards, in: 0..<film.tag)).lowerBound - 4
            data.replaceSubrange(at..<at + 4, with: bytes(number(at) + 8))
        }
        let length = bytes(0) + bytes(number(film.tag - 4) + 8)
        data.replaceSubrange(film.tag - 4..<film.tag + 4, with: bytes(1) + Data("hev1".utf8) + length)
        var long = film
        long.data = data
        #expect(await FilmBoxes.tag(read: long.parts()) == Int64(film.tag))
    }

    /// Whatever is not quite as expected plays as it did. Each is the film with one thing changed.
    @Test func anythingOddStaysAsItWas() async throws {
        let film = try Hev1Film()
        let settings = film.settings
        let media = try #require(film.data.range(of: Data("mdat".utf8), in: film.tag..<film.data.count))
        let forms = try #require(FilmBoxes.forms(in: Data(film.data[settings...].prefix(200))))
        var odd: [(String, Hev1Film)] = [
            ("the name Apple's player takes", film.with(Array("hvc1".utf8), at: film.tag)),
            ("Dolby Vision by name", film.with(Array("dvhe".utf8), at: film.tag)),
            ("Dolby Vision by Apple's name", film.with(Array("dvh1".utf8), at: film.tag)),
            ("locked by name", film.with(Array("encv".utf8), at: film.tag)),
            ("two descriptions", film.with([0, 0, 0, 2], at: film.tag - 8)),
            ("no settings in the index", film.with([0], at: settings + 22)),
            ("settings in the stream too", film.with(Array(forms[0]), at: media.upperBound + 40)),
            ("in fragments", film.with("udta", called: "mvex")),
            ("locked", film.with("udta", called: "pssh")),
            ("a fragment in front", film.with("ftyp", called: "moof")),
            ("a second picture", film.with("soun", called: "vide")),
            ("an index longer than the film", film.with([0x7F], at: 32)),
        ]
        for box in ["dvcC", "dvvC", "dvwC", "hvcE", "sinf", "vexu", "hvcC"] {
            odd.append((box, film.with("btrt", called: box, after: film.tag)))
        }
        for (what, film) in odd { #expect(await FilmBoxes.tag(read: film.parts()) == nil, "\(what)") }
        // One set of each kind has to be there, with something in it: VPS, SPS and PPS follow each other.
        var at = settings + 23
        for _ in 0..<3 {
            #expect(await FilmBoxes.tag(read: film.with([0, 0], at: at + 1).parts()) == nil)
            #expect(await FilmBoxes.tag(read: film.with([0, 0], at: at + 3).parts()) == nil)
            at += 5 + Int(film.data[at + 3]) << 8 + Int(film.data[at + 4])
        }
    }

    @Test func partsThatDoNotComeLeaveItAsItWas() async throws {
        let film = try Hev1Film()
        let read = film.parts()
        #expect(await FilmBoxes.tag(read: { _ in nil }) == nil)
        #expect(await FilmBoxes.tag(read: { $0 == 0 ? await read(0) : nil }) == nil)
        // Another file by now.
        #expect(
            await FilmBoxes.tag(read: { place in await read(place).map { ($0.data, place == 0 ? $0.size : 7) } }) == nil
        )
        // Nobody goes on asking a film made of a thousand small boxes.
        let asked = Locked(0)
        let free = Data([0, 0, 0x20, 0]) + Data("free".utf8) + Data(count: 8184)
        #expect(
            await FilmBoxes.tag(read: { _ in
                asked.value += 1
                return (free, 1 << 30)
            }) == nil && asked.value == 12)
    }
}

/// A film called "hev1" on a server in the house, over real connections.
@MainActor @Suite(.serialized) struct RenamedFilmTests {
    private let item = BaseItem(id: "movie", name: "The Long Voyage", serverID: "s", type: "Movie")
    private let index = "stream?static=true&mediaSourceId=src"
    private let plain = Hev1Film.source(Hev1Film.streams(range: "HDR10"))

    private func client(_ url: URL) -> JellyfinClient {
        JellyfinClient(
            baseURL: url, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "T1", userID: "u",
            transport: URLSessionTransport(timeout: 5))
    }

    private func copy(_ source: String) throws -> PlayableCopy {
        PlayableCopy(
            serverID: "s", serverName: "Bristol", itemID: item.id,
            source: try JSONDecoder().decode(MediaSource.self, from: Data(source.utf8)))
    }

    private struct Phone { let model: TouchPlayerModel, engines: Locked<[MPVMedia]> }

    private func phone(_ server: SecureStubServer, _ source: String) throws -> Phone {
        let engines = Locked<[MPVMedia]>([])
        return Phone(
            model: TouchPlayerModel(
                copy: try copy(source), item: item, client: client(server.url), start: .resume(nil),
                prefs: Preferences(defaults: try #require(testDefaults(suiteName: "renamed-\(UUID())"))),
                makePlayer: {
                    let player = AVPlayer.opening($0)
                    player.isMuted = true
                    return player
                },
                makeMPV: { media in
                    engines.value.append(media)
                    return FakeEngine(answers: true)
                }), engines: engines)
    }

    private func address(_ model: TouchPlayerModel) throws -> URL {
        try #require((model.avPlayer?.currentItem?.asset as? AVURLAsset)?.url)
    }
    private func ready(_ model: TouchPlayerModel) async {
        await waitUntil {
            model.avPlayer?.currentItem?.status == .readyToPlay
                && model.avPlayer?.currentItem?.presentationSize != .zero
        }
    }

    private func picture(_ asset: AVURLAsset, at seconds: Double) async throws -> Data {
        let maker = AVAssetImageGenerator(asset: asset)
        (maker.requestedTimeToleranceBefore, maker.requestedTimeToleranceAfter) = (.zero, .zero)
        let image = try await maker.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
        return try #require(image.dataProvider?.data) as Data
    }

    /// It plays in Apple's player as the file it is, and its pictures are those of the film under the other name: near,
    /// far on, and back again. The server is told what it always was, and repackages nothing.
    @Test(.timeLimit(.minutes(3))) func itPlaysInApplesPlayer() async throws {
        let film = try Hev1Film()
        let server = try await film.server(plain)
        let phone = try phone(server, plain)
        let model = phone.model
        await model.start()
        await ready(model)
        let url = try address(model)
        #expect(ServerRelay.made(url) && url.port != server.url.port && url.lastPathComponent == "stream")
        #expect(model.engineKind == .avPlayer && model.method == .directPlay && phone.engines.value.isEmpty)
        #expect(model.avPlayer?.currentItem?.presentationSize == CGSize(width: 128, height: 72))
        let local = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).mp4")
        try film.renamed.write(to: local)
        defer { try? FileManager.default.removeItem(at: local) }
        // Playing, it was past its place by the time a busy main actor looked.
        model.pause()
        for place in [2.0, 3.5, 51.25, 4.0] {
            model.seek(to: place)
            await waitUntil { abs((model.avPlayer?.currentTime().seconds ?? 0) - place) < 0.3 }
            #expect(
                try await picture(AVURLAsset(url: url), at: place) == picture(AVURLAsset(url: local), at: place),
                "at \(place) s")
        }
        #expect(!server.requests.contains { $0.path.contains("m3u8") } && model.error == nil)
        await model.stop()
    }

    /// The sound track picked in the middle, and a subtitle inside the film and one beside it.
    @Test(.timeLimit(.minutes(3)), arguments: [false, true]) func itsTracksArePicked(beside: Bool) async throws {
        let source = Hev1Film.source(Hev1Film.streams(range: "HDR10", beside: beside))
        let server = try await Hev1Film().server(source)
        let model = try phone(server, source).model
        await model.start()
        await ready(model)
        let item = try #require(model.avPlayer?.currentItem)
        let url = try address(model)
        let sounds = try #require(try await item.asset.loadMediaSelectionGroup(for: .audible))
        let words = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
        model.seek(to: 20)
        model.select(audio: 2)
        await waitUntil { item.currentMediaSelection.selectedMediaOption(in: sounds)?.extendedLanguageTag == "de" }
        model.select(subtitle: 4)
        if beside {
            await waitUntil { model.cues.contains { String($0.text.characters).contains("begonnen") } }
            #expect(server.requests.contains { $0.path.contains("/Subtitles/4/") })
        } else {
            await waitUntil { item.currentMediaSelection.selectedMediaOption(in: words)?.extendedLanguageTag == "de" }
        }
        // In the player it has, with nothing opened anew.
        #expect(try model.avPlayer?.currentItem === item && address(model) == url)
        #expect(server.requests.count { $0.path.contains("/PlaybackInfo") } == 1)
        await model.stop()
    }

    /// A TV fetches the film itself, and never at an address only this device has.
    @Test(.timeLimit(.minutes(3))) func aTVGetsTheServersOwnAddress() async throws {
        let server = try await Hev1Film().server(plain)
        let model = try phone(server, plain).model
        await model.start()
        await ready(model)
        let here = try #require(model.avPlayer)
        #expect(model.airPlaysVideo && !here.airPlaysVideo && !here.allowsExternalPlayback)
        await model.setAirPlayVideo(true)
        #expect(try address(model).host() == server.url.host() && address(model).port == server.url.port)
        #expect(try address(model).lastPathComponent == "master.m3u8" && model.avPlayer?.allowsExternalPlayback == true)
        #expect(model.avPlayer !== here, "the picture's place watches the new one for the TV")
        await model.setAirPlayVideo(false)
        #expect(ServerRelay.made(try address(model)))
        await model.stop()
    }

    /// What looked right and doesn't open plays as it did, repackaged by its server. Once: nobody tries the other name
    /// again.
    @Test(.timeLimit(.minutes(3))) func oneThatFailsPlaysAsItDid() async throws {
        let film = try Hev1Film()
        // Another file by the time the player asks.
        let server = try await film.server(plain, toPlayers: film.with(Array("avc1".utf8), at: film.tag))
        let phone = try phone(server, plain)
        let model = phone.model
        await model.start()
        await waitUntil { (try? address(model))?.lastPathComponent == "master.m3u8" }
        #expect(try address(model).port == server.url.port && phone.engines.value.isEmpty)
        #expect(!model.session.renames && model.error == nil)
        await model.stop()
    }

    /// The version that was looked into is gone, and the server offers another: that one's name is somewhere else.
    @Test(.timeLimit(.minutes(3))) func anotherVersionPlaysAsItDid() async throws {
        let server = try await Hev1Film().server(plain.replacing(#""Id":"src""#, with: #""Id":"other""#))
        let model = try phone(server, plain).model
        await model.start()
        #expect(try address(model).port == server.url.port && address(model).lastPathComponent == "master.m3u8")
        await model.stop()
    }

    /// Its sound plays on under a black picture, and Apple's player says nothing.
    @Test(.timeLimit(.minutes(3))) func oneThatShowsNoPicturePlaysAsItDid() async throws {
        let film = try Hev1Film().silent()
        let server = try await film.server(plain, toPlayers: film.with([0], at: film.settings + 22))
        let model = try phone(server, plain).model
        await model.start()
        await waitUntil { (try? address(model))?.lastPathComponent == "master.m3u8" }
        #expect(try address(model).port == server.url.port && !model.session.renames)
        await model.stop()
    }

    /// Its first picture comes also where nobody can see it, in a window behind others or no window at all: that is no
    /// reason to open it anew.
    @Test(.timeLimit(.minutes(3))) func oneThatNobodySeesPlaysOn() async throws {
        let server = try await Hev1Film().silent().server(plain)
        let model = try phone(server, plain).model
        await model.start()
        let url = try address(model)
        await waitUntil { model.time > 4 }
        #expect(try address(model) == url && model.session.renames && ServerRelay.made(url))
        #expect(server.requests.count { $0.path.contains("/PlaybackInfo") } == 1)
        await model.stop()
    }

    /// Nothing is tried where the film can't be looked at, or not soon, or where more than its name is in the way.
    @Test(.timeLimit(.minutes(3)), arguments: ["no parts of it", "its sound too", "not soon"])
    func theOldWayIsTakenAtOnceWhereItHasTo(why: String) async throws {
        let source = Hev1Film.source(
            Hev1Film.streams(range: "HDR10"),
            reasons: "VideoCodecTagNotSupported" + (why == "its sound too" ? ",AudioCodecNotSupported" : ""))
        let server = try await Hev1Film().server(source, ranges: why != "no parts of it")
        if why == "not soon" { RenamedFilm.patience = .zero }
        defer { RenamedFilm.patience = .seconds(5) }
        let model = try phone(server, source).model
        await model.start()
        #expect(try address(model).port == server.url.port && address(model).lastPathComponent == "master.m3u8")
        #expect(server.requests.count { $0.path.contains("/PlaybackInfo") } == 1 && model.session.renames)
        await model.stop()
    }

    /// An SDR film is mpv's on iPhone and iPad, whose page opens it there ahead. Nobody looks into it.
    @Test func anSDRFilmStaysWithMPV() async throws {
        let source = Hev1Film.source(Hev1Film.streams())
        let server = try await Hev1Film().server(source)
        let phone = try phone(server, source)
        await phone.model.start()
        #expect(phone.engines.value.map(\.url.port) == [server.url.port] && phone.model.engineKind == .mpv)
        #expect(!server.requests.contains { $0.path.contains("/stream") })
        await phone.model.stop()
    }

    /// The film's page stands open, and has read its index.
    private func page(_ server: SecureStubServer) async throws -> (task: Task<Void, any Error>, index: AVURLAsset) {
        var title = item
        title.userData = UserData()
        title.userData?.playbackPositionTicks = 20 * PlaybackClock.tick
        let page = Task {
            [prefs = Preferences(defaults: try #require(testDefaults(suiteName: "renamed-page-\(UUID())")))] in
            await FilmIndex.hold(
                try copy(plain), of: MergedItem(serverID: "s", item: title), from: client(server.url), prefs: prefs,
                isFree: { true })
        }
        await waitUntil {
            FilmIndex.held.last?.status(of: .tracks) != .notYetLoaded
                && FilmIndex.held.last.map { ServerRelay.made($0.url) } == true
        }
        let held = try #require(FilmIndex.held.last)
        _ = try await held.load(.tracks)
        return (page, held)
    }

    /// The page read the index, and its player finds it: the same way in, and no part of the film asked for twice.
    @Test(.timeLimit(.minutes(3))) func theIndexAPageReadIsItsPlayers() async throws {
        let server = try await Hev1Film().server(plain)
        let phone = try phone(server, plain)
        let (page, held) = try await page(server)
        let looked = server.requests.count { $0.path.contains(index) && !$0.path.contains("ApiKey") }
        await phone.model.start()
        #expect(phone.model.avPlayer?.currentItem?.asset === held && RenamedFilm.at(held.url) != nil)
        #expect(
            server.requests.count { $0.path.contains(index) && !$0.path.contains("ApiKey") } == looked,
            "the look counts")
        page.cancel()
        _ = await page.result
        // It goes with the last who has it.
        let relay = try #require(RenamedFilm.at(held.url)?.relay)
        await phone.model.stop()
        while !Task.isCancelled, await relay.listener != nil { await Task.yield() }
    }

    /// From far away Apple's player gets it once its page has read the index, for which it would wait. Before that the film
    /// plays as it did, and nobody asks for a part of it.
    @Test(.timeLimit(.minutes(3)), arguments: [false, true]) func fromFarAwayItsIndexComesFirst(isRead: Bool)
        async throws
    {
        let server = try await Hev1Film().server(plain)
        let model = try phone(server, plain).model
        let page = isRead ? try await page(server) : nil
        for _ in 0..<8 { ServerDistance.note(.milliseconds(400), from: server.url) }
        await model.start()
        #expect(try ServerRelay.made(address(model)) == isRead)
        if let page {
            #expect(model.avPlayer?.currentItem?.asset === page.index)
        } else {
            #expect(try address(model).port == server.url.port && address(model).lastPathComponent == "master.m3u8")
            #expect(!server.requests.contains { $0.path.contains(index) })
        }
        page?.task.cancel()
        await model.stop()
    }

    /// Paused with the phone locked, iOS takes the relay's socket: played on from the lock screen or back in the app, the
    /// film listens again where it was.
    @Test(.timeLimit(.minutes(3)), arguments: [false, true]) func afterALockedPhoneItIsWhereItWas(inFront: Bool)
        async throws
    {
        let server = try await Hev1Film().server(plain)
        let model = try phone(server, plain).model
        await model.start()
        await ready(model)
        let url = try address(model)
        await waitUntil { model.showsPlaying }
        model.pause()
        let relay = try #require(RenamedFilm.at(url)?.relay)
        let gone = await relay.listener
        gone?.cancel()
        // It lets go a moment later, and hears the relay's knock until then.
        while let gone, gone.state != .cancelled { await Task.yield() }
        if inFront { model.cameBack() } else { model.togglePlayback() }
        while !Task.isCancelled, await relay.listener === gone { await Task.yield() }
        let (data, _) = try await URLSession(configuration: .ephemeral).data(from: url)
        #expect(try data == Hev1Film().renamed && address(model) == url && model.error == nil)
        await model.stop()
    }

    /// A channel has no index to look into, and a question more may take a tuner. Those recorded come as TS and HLS; one
    /// whose tuner hands on an MP4 is a channel all the same.
    @Test func aLiveChannelIsNeverLookedInto() throws {
        let client = client(try #require(URL(string: "http://server.test")))
        let recorded = try JSONDecoder().decode(
            PlaybackInfo.self, from: Fixture.data("livetv-playbackinfo-hevc-mpv.json")
        ).mediaSources
        var source = try copy(plain).source
        #expect(try RenamedFilm.mayBe(copy(plain), on: client))
        source.liveStreamID = "tuner"
        for channel in recorded + [source] {
            let copy = PlayableCopy(serverID: "s", serverName: "Bristol", itemID: item.id, source: channel)
            #expect(channel.liveStreamID != nil && !RenamedFilm.mayBe(copy, on: client))
        }
    }

    /// Every other film: the questions it always took, in the same words, and the address it always had. Nor does the
    /// server hear anything new of one under this name: it is told what it is told of the same film called "hvc1".
    @Test(arguments: ["hvc1", "dvhe", "avc1"]) func anyOtherFilmTakesNotOneQuestionMore(tag: String) async throws {
        func asked(_ source: String) async throws -> (questions: [SecureStubServer.Request], address: String, host: URL)
        {
            let server = try await Hev1Film().server(source)
            let phone = try phone(server, source)
            await phone.model.start()
            let address = try phone.engines.value.first?.url ?? address(phone.model)
            await phone.model.stop()
            return (server.requests, address.absoluteString, server.url)
        }
        func profile(_ questions: [SecureStubServer.Request]) throws -> NSDictionary {
            let question = try #require(questions.first { $0.path.contains("/PlaybackInfo") })
            return try #require(try JSONSerialization.jsonObject(with: question.body) as? NSDictionary)
        }
        let codec = tag == "avc1" ? "h264" : "hevc"
        let streams = Hev1Film.streams(tag: tag, range: "HDR10").replacing(
            #""Codec":"hevc""#, with: #""Codec":"\#(codec)""#)
        let source =
            #"{"Id":"src","Container":"mp4","Bitrate":28000,"SupportsDirectPlay":true,"MediaStreams":\#(streams)}"#
        let other = try await asked(source)
        #expect(other.address == "\(other.host)/Videos/movie/\(index)&ApiKey=T1")
        #expect(other.questions.count { $0.path.contains("/PlaybackInfo") } == 1)
        // None of the look's, which come with the sign-in as a header.
        #expect(!other.questions.contains { $0.path.contains("/stream") && $0.value("Authorization") != nil })
        let renamed = try await asked(plain)
        #expect(renamed.questions.contains { $0.path.contains("/stream") && $0.value("Authorization") != nil })
        #expect(try profile(renamed.questions) == profile(other.questions))
    }
}
