import AVFoundation
import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinModels

/// Audio, subtitles and copy picked on a title's page before Play: what the line says, and that it is what plays.
@MainActor @Suite struct PageTracksTests {
    // MARK: A film in two files

    /// Bristol's: 4K, with a commentary beside the film's own English.
    private static let bristol = source("4k", width: 3840, [
        audio(1, "eng"), audio(2, "eng", title: "Director’s Commentary", channels: 2), audio(3, "fre"),
        subtitle(4, "eng"), subtitle(5, "eng", sdh: true), subtitle(6, "fre"),
    ])
    /// Edinburgh's: 1080p, the same tracks in another order, without French subtitles.
    private static let edinburgh = source("hd", width: 1920, [
        audio(1, "fre"), audio(2, "eng"), audio(3, "eng", title: "Director’s Commentary", channels: 2),
        subtitle(4, "eng", sdh: true), subtitle(5, "eng"),
    ])

    private static func source(_ id: String, width: Int, _ tracks: [MediaStream]) -> MediaSource {
        MediaSource(id: id, container: "mkv", supportsDirectPlay: true,
            mediaStreams: [MediaStream(type: .video, index: 0, codec: "h264", width: width, height: width * 9 / 16)] + tracks, bitrate: 8_000_000)
    }
    private static func audio(_ index: Int, _ language: String?, title: String? = nil, channels: Int = 6) -> MediaStream {
        var stream = MediaStream(type: .audio, index: index, codec: "ac3", language: language, channels: channels)
        stream.title = title
        return stream
    }
    private static func subtitle(_ index: Int, _ language: String, sdh: Bool = false, forced: Bool = false) -> MediaStream {
        var stream = MediaStream(type: .subtitle, index: index, codec: "subrip", language: language, isForced: forced)
        stream.isHearingImpaired = sdh
        return stream
    }
    private func copy(_ source: MediaSource, server: String = "bristol", item: String = "film") -> PlayableCopy {
        PlayableCopy(serverID: server, serverName: server.capitalized, itemID: item, source: source)
    }
    private static func film(_ id: String, server: String, _ source: MediaSource) -> BaseItem {
        var item = BaseItem(id: id, name: "The Long Voyage", serverID: server, type: .movie)
        item.providerIDs = ["Tmdb": "603"]; item.productionYear = 2021
        item.runTimeTicks = 7_200 * PlaybackClock.tick
        item.mediaSources = [source]
        return item
    }

    private let display = DisplayCapabilities(supportsHDR: false, maxHeight: 2160)
    private func preferences(_ audio: String? = "eng") throws -> Preferences {
        let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "page-tracks-\(UUID())")))
        prefs.audioLanguage = audio
        return prefs
    }
    private func line(_ copy: PlayableCopy, picks: TrackPicks? = nil, prefs: Preferences, show: String? = nil, copies: [PlayableCopy] = [],
        elsewhere: Bool = false) -> PageTracks? {
        PageTracks(copy, among: copies.map { PageSourceRow(copy: $0, destination: "", selected: nil, down: []) }, picks: picks,
            prefs: prefs.tracks(forShow: show), audioDescription: false, elsewhere: elsewhere)
    }

    // MARK: What the line says

    @Test func whatIsTickedIsWhatThePlayersStartWith() throws {
        let prefs = try preferences(), copy = copy(Self.bristol)
        func starts(show: String? = nil) -> TrackChoice {
            PlayerPolicy.tracks(copy.source.mediaStreams, prefs: prefs.tracks(forShow: show), audioDescription: false, requested: (nil, nil))
        }
        var tracks = try #require(line(copy, prefs: prefs))
        #expect(tracks.audio.first(where: \.selected)?.index == starts().audio && tracks.subtitles.first(where: \.selected)?.index == starts().subtitle)
        #expect(tracks.audioName == "English 5.1" && tracks.subtitleName == "Off" && tracks.quality == nil)
        // A show's own memory, and subtitles on.
        prefs.subtitlesOn = true
        TrackDefaults.remember(audio: copy.source.mediaStreams[3], forShow: "bristol/show", in: prefs)
        tracks = try #require(line(copy, prefs: prefs, show: "bristol/show"))
        #expect(tracks.audio.first(where: \.selected)?.index == starts(show: "bristol/show").audio)
        #expect(tracks.subtitles.first(where: \.selected)?.index == starts(show: "bristol/show").subtitle)
        #expect(tracks.audioName == "French" && tracks.subtitleName == "French")
        #expect(tracks.spoken == "Audio: French, Subtitles: French")
    }

    @Test func offComesFirstAndTwoEnglishTracksAreToldApart() throws {
        let tracks = try #require(line(copy(Self.bristol), prefs: try preferences()))
        #expect(tracks.audio.map(\.label) == ["English 5.1", "English Commentary", "French"])
        #expect(tracks.subtitles.map(\.label) == ["Off", "English", "English SDH", "French"])
        #expect(tracks.subtitles.first?.id == -1)
    }

    /// One audio track, no subtitles and one copy: nothing to choose, so nothing shows. Any one of them more, and it does.
    @Test func nothingShowsWithNothingToChoose() throws {
        let prefs = try preferences()
        let plain = copy(Self.source("a", width: 1920, [Self.audio(1, "eng")]))
        #expect(line(plain, prefs: prefs) == nil && line(plain, prefs: prefs, copies: [plain]) == nil)
        #expect(PageTracks(nil, among: [], picks: nil, prefs: prefs.tracks, audioDescription: false) == nil)
        let subtitled = try #require(line(copy(Self.source("a", width: 1920, [Self.audio(1, "eng"), Self.subtitle(2, "eng")])), prefs: prefs))
        #expect(subtitled.audio.isEmpty && subtitled.copies.isEmpty && subtitled.subtitles.count == 2)
        #expect(subtitled.audioName == "English" && subtitled.subtitleName == "Off" && subtitled.title == "Subtitles")
        let copies = try #require(line(plain, prefs: prefs, copies: [plain, copy(Self.edinburgh, server: "edinburgh")]))
        #expect(copies.audio.isEmpty && copies.subtitles.isEmpty && copies.copies.count == 2)
        #expect(copies.quality == "1080p" && copies.title == "Copy")
        // The one track of a file that doesn't say its language isn't called "Unknown".
        let untagged = try #require(line(copy(Self.source("a", width: 1920, [Self.audio(1, nil), Self.subtitle(2, "eng")])), prefs: prefs))
        #expect(untagged.audioName == nil && untagged.spoken == "Subtitles: Off")
    }

    /// On a narrow iPhone the copy is named shorter, so the end time keeps its place; a server picked by hand stays.
    @Test func theCopysNameGetsShorterButKeepsItsServer() throws {
        let prefs = try preferences()
        var file = Self.bristol
        file.mediaStreams[0].videoRange = "HDR"
        let here = copy(file), there = copy(Self.edinburgh, server: "edinburgh")
        func names(_ playing: PlayableCopy, picked: Bool) -> [String]? {
            PageTracks(playing, among: [here, there].map { PageSourceRow(copy: $0, destination: "", selected: picked ? playing : nil, down: []) },
                picks: nil, prefs: prefs.tracks, audioDescription: false)?.copyNames
        }
        #expect(names(here, picked: false) == ["4K HDR", "4K", ""] && names(there, picked: false) == ["1080p", ""])
        #expect(names(here, picked: true) == ["4K HDR, Bristol", "4K, Bristol", "Bristol"])
        #expect(names(there, picked: true) == ["1080p, Edinburgh", "Edinburgh"])
        #expect(line(here, prefs: prefs)?.copyNames == [""], "one copy goes without saying")
    }

    /// Another device decides its own defaults: only what was picked is ticked or named.
    @Test func forAnotherDeviceOnlyPicksAreTicked() throws {
        let prefs = try preferences(), copy = copy(Self.bristol)
        let untouched = try #require(line(copy, prefs: prefs, copies: [copy, self.copy(Self.edinburgh, server: "edinburgh")], elsewhere: true))
        #expect((untouched.audio + untouched.subtitles).filter(\.selected).isEmpty)
        #expect(untouched.quality == nil && untouched.audioName == nil && untouched.subtitleName == nil && untouched.title == "Audio & Subtitles")
        let picked = try #require(line(copy, picks: TrackPicks(copy: copy, audio: 3, subtitle: -1), prefs: prefs, elsewhere: true))
        #expect(picked.audio.filter(\.selected).map(\.index) == [3] && picked.subtitles.filter(\.selected).map(\.id) == [-1])
        #expect(picked.audioName == "French" && picked.subtitleName == "Off")
    }

    // MARK: Picks

    /// A track's number belongs to its file. In another the same track is found by what it is; one that isn't there leaves
    /// that file's defaults to choose.
    @Test func aPickIsTheSameTrackInAnotherFile() {
        let here = copy(Self.bristol), there = copy(Self.edinburgh, server: "edinburgh", item: "movie")
        func moved(_ audio: Int?, _ subtitle: Int?) -> [Int?] {
            let tracks = TrackPicks(copy: here, audio: audio, subtitle: subtitle).on(there)
            return [tracks.audio, tracks.subtitle]
        }
        #expect(moved(1, 4) == [2, 5])
        #expect(moved(2, 5) == [3, 4], "the commentary, and SDH")
        #expect(moved(3, 6) == [1, nil], "no French subtitles there")
        #expect(moved(nil, -1) == [nil, -1] && moved(nil, nil) == [nil, nil])
        // In its own file, listed again, each is itself.
        for index in 1...3 { #expect(TrackPicks(copy: here, audio: index).on(here).audio == index) }
        #expect(TrackPicks(copy: here, subtitle: 6).moved(to: there) == nil)
        #expect(TrackPicks(copy: here, audio: 3, subtitle: 6).moved(to: there) == TrackPicks(copy: there, audio: 1))
    }

    @Test func pickingOneKeepsTheOther() {
        let page = TitlePageModel(MergedItem(serverID: "bristol", item: Self.film("film", server: "bristol", Self.bristol)))
        let here = copy(Self.bristol)
        page.pick(audio: 3, of: here)
        page.pick(subtitle: 5, of: here)
        #expect(page.picks == TrackPicks(copy: here, audio: 3, subtitle: 5) && page.selected == nil)
        page.pick(subtitle: -1, of: here)
        #expect(page.picks == TrackPicks(copy: here, audio: 3, subtitle: -1))
    }

    /// Play takes the picks from the page, and the line goes on saying what it said: they are the defaults at once, not
    /// once the player is open.
    @Test func theLineStaysAsPickedWhileThePlayerOpens() throws {
        let page = TitlePageModel(MergedItem(serverID: "bristol", item: Self.film("film", server: "bristol", Self.bristol)))
        let here = copy(Self.bristol), prefs = try preferences()
        func says() -> String? { PageTracks(of: page, playing: here, among: [], prefs: prefs)?.spoken }
        #expect(page.takePicks(prefs: prefs) == nil && says() == "Audio: English 5.1, Subtitles: Off")
        page.pick(audio: 3, of: here)
        page.pick(subtitle: 6, of: here)
        #expect(page.takePicks(prefs: prefs) == TrackPicks(copy: here, audio: 3, subtitle: 6) && page.picks == nil)
        #expect(says() == "Audio: French, Subtitles: French")
    }

    /// French picked alone: the subtitles ticked are those the player then shows. Same as Audio, they are French. Only for
    /// foreign audio, a film shows none, as its French is the default from then on; a show's is still foreign. With audio on
    /// Original no language is anyone's own until then: a film's French subtitles were ticked and never came.
    @Test(arguments: [("eng", false, false, "French"), ("eng", false, true, "French"), ("eng", true, false, "Off"), ("eng", true, true, "English"),
        (nil, true, false, "Off"), (nil, true, true, "French")] as [(String?, Bool, Bool, String)])
    func theSubtitlesTickedFollowTheAudioPicked(language: String?, onlyForeign: Bool, ofShow: Bool, subtitles: String) throws {
        let here = copy(Self.bristol), prefs = try preferences(language)
        (prefs.subtitlesOn, prefs.onlyForeignAudio) = (true, onlyForeign)
        var item = BaseItem(id: "film", name: "Low Water", serverID: "bristol", type: ofShow ? .episode : .movie)
        (item.seriesID, item.mediaSources) = (ofShow ? "show" : nil, [Self.bristol])
        let page = TitlePageModel(MergedItem(serverID: "bristol", item: item))
        page.pick(audio: 3, of: here)
        let ticked = try #require(PageTracks(of: page, playing: here, among: [], prefs: prefs))
        let picks = try #require(page.takePicks(prefs: prefs))
        let plays = PlayerPolicy.tracks(here.source.mediaStreams, prefs: prefs.tracks(forShow: ofShow ? "bristol/show" : nil), audioDescription: false,
            requested: picks.on(here))
        #expect(ticked.audio.first(where: \.selected)?.index == plays.audio && ticked.subtitles.first(where: \.selected)?.index == plays.subtitle)
        #expect(ticked.audioName == "French" && ticked.subtitleName == subtitles)
        #expect(PageTracks(of: page, playing: here, among: [], prefs: prefs)?.spoken == ticked.spoken, "and so it says while the player opens")
    }

    /// As in the player: a film's pick is the default for everything, an episode's that show's alone.
    @Test func aPickIsRememberedAsOneInThePlayerIs() throws {
        let copy = copy(Self.bristol)
        let film = try preferences()
        TrackPicks(copy: copy, audio: 3, subtitle: 5).remember(for: Self.film("film", server: "bristol", Self.bristol), on: copy, in: film)
        #expect(film.audioLanguage == "fre" && film.subtitlesOn && film.subtitleLanguage == "eng" && film.showSDH)
        let show = try preferences()
        var episode = BaseItem(id: "film", name: "Low Water", serverID: "bristol", type: .episode)
        episode.seriesID = "show"
        TrackPicks(copy: copy, audio: 3, subtitle: -1).remember(for: episode, on: copy, in: show)
        #expect(show.audioLanguage == "eng")
        let mine = show.tracks(forShow: "bristol/show")
        #expect(mine.audioLanguage == "fre" && !mine.subtitlesOn)
    }

    /// Of two English subtitles with no name the second is picked here: once the film has played, the page ticks the
    /// second again. Another film's ticks its first.
    @Test func theSecondOfTwoSubtitlesIsTickedAgain() throws {
        let file = Self.source("rip", width: 1920, [Self.audio(1, "eng"), Self.subtitle(2, "eng"), Self.subtitle(3, "eng")])
        let prefs = try preferences()
        func ticked(_ id: String) -> String? {
            let page = TitlePageModel(MergedItem(serverID: "bristol", item: Self.film(id, server: "bristol", file)))
            return PageTracks(of: page, playing: copy(file, item: id), among: [], prefs: prefs)?.subtitleName
        }
        TrackPicks(copy: copy(file), subtitle: 3).remember(for: Self.film("film", server: "bristol", file), on: copy(file), in: prefs)
        #expect(ticked("film") == "English 2" && ticked("other") == "English")
    }

    // MARK: From the page to the stream

    /// `bristol` and `edinburgh` hold the film; a request to a server in `away` doesn't get through. The device in the living
    /// room is open on those in `room`.
    private func servers(_ films: [BaseItem], away: Locked<Set<String>> = Locked([]), room: Locked<[String]> = Locked([])) -> ([SignedInServer], FakeTransport) {
        let transport = FakeTransport { request in
            let host = request.url?.host() ?? "", path = request.url?.path ?? ""
            guard !away.value.contains(where: host.hasPrefix) else { throw JellyfinError.unreachable }
            if path == "/Sessions" {
                return (200, Data((room.value.first(where: host.hasPrefix).map { server in #"""
                    [{"Id":"tv-\#(server)","DeviceId":"tv","DeviceName":"Living Room","UserId":"u","Client":"Kinofin","SupportsRemoteControl":true,
                    "Capabilities":{"SupportedCommands":["Play","PlayState"]}}]
                    """# } ?? "[]").utf8))
            }
            if let film = films.first(where: { host.hasPrefix($0.serverID) && path.contains("/Items/\($0.id)") }) {
                if path.hasSuffix("/PlaybackInfo") {
                    let sources = try JSONEncoder().encode(film.mediaSources)
                    return (200, Data(#"{"PlaySessionId":"ps","MediaSources":"#.utf8) + sources + Data("}".utf8))
                }
                if path.hasSuffix("/Items/\(film.id)") { return (200, try JSONEncoder().encode(film)) }
            }
            if path.hasSuffix("/Items") {
                // Searched for by name, as on the servers a title isn't known to be on.
                let found = request.url?.query()?.contains("searchTerm") == true ? films.filter { host.hasPrefix($0.serverID) } : []
                return (200, Data(#"{"Items":"#.utf8) + (try JSONEncoder().encode(found)) + Data(#","TotalRecordCount":\#(found.count)}"#.utf8))
            }
            return path.contains("/Sessions/") ? (204, Data()) : (404, Data())
        }
        return (["bristol", "edinburgh"].map { id in
            SignedInServer(id: id, name: id.capitalized, client: JellyfinClient(baseURL: URL(string: "https://\(id).example.com")!,
                identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "t", userID: "u", transport: transport))
        }, transport)
    }
    private func merged(_ films: [BaseItem]) -> MergedItem {
        MergedItem(id: "voyage", copies: films.map { ItemCopy(serverID: $0.serverID, item: $0) })
    }
    private static let both = [film("film", server: "bristol", bristol), film("movie", server: "edinburgh", edinburgh)]

    /// The player Play made, opened with fakes in place of AVPlayer and mpv: what it asks its server for, and what mpv is
    /// told to play.
    private func opens(_ made: TouchPlayerModel, on servers: ([SignedInServer], FakeTransport), prefs: Preferences, mpv: Bool)
        async throws -> (asked: [String: Any], played: (audio: Int?, subtitle: Int?)?, stream: URL?) {
        let engine = FakeEngine(answers: true)
        var makeMPV: (@MainActor (MPVMedia) -> any PlaybackEngine)?
        if mpv { makeMPV = { _ in engine } }
        let client = try #require(servers.0.first { $0.id == made.copy.serverID }).client
        var stream: URL?
        let player = TouchPlayerModel(copy: made.copy, item: made.item, client: client, start: .resume(nil), prefs: prefs,
            makePlayer: { url in stream = url; return AVPlayer() }, makeMPV: makeMPV)
        player.requestedTracks = made.requestedTracks
        await player.start()
        if mpv { await waitUntil { engine.selected != nil } }
        #expect(player.engineKind == (mpv ? Engine.mpv : .avPlayer))
        let body = try #require(servers.1.requests.last(where: Fixture.isPlaybackInfo)?.httpBody)
        await player.stop()
        return (try #require(JSONSerialization.jsonObject(with: body) as? [String: Any]), engine.selected, stream)
    }

    @Test(arguments: [true, false]) func aTrackPickedOnThePageIsAskedForAndPlayed(mpv: Bool) async throws {
        var films = Self.both
        // AVPlayer opens no mkv: there the server converts, with the track named in the stream's address.
        if !mpv {
            films[0].mediaSources?[0].supportsDirectPlay = false
            films[0].mediaSources?[0].transcodingURL = "/videos/film/master.m3u8?VideoCodec=h264&AudioStreamIndex=1&TranscodeReasons=ContainerNotSupported"
        }
        let answers = servers(films), servers = answers.0, prefs = try preferences(), playback = TouchPlayback()
        let page = TitlePageModel(merged(films))
        #expect(playback.copy(for: page, servers: servers, down: [], speeds: [:], display: display, prefs: prefs) == nil)
        await page.load(servers: servers, down: [])
        let shown = try #require(playback.copy(for: page, servers: servers, down: [], speeds: [:], display: display, prefs: prefs))
        #expect(shown.source.id == "4k")
        page.pick(audio: 2, of: shown)
        page.pick(subtitle: 6, of: shown)
        #expect(playback.player == nil, "a pick starts nothing")
        await playback.play(page.merged, explicit: page.selected, start: .resume(nil), servers: servers, down: [], display: display, prefs: prefs, picks: page.picks)
        let made = try #require(playback.player)
        #expect(made.copy.id == shown.id && made.requestedTracks == (2, 6))
        let (asked, played, stream) = try await opens(made, on: answers, prefs: prefs, mpv: mpv)
        #expect(asked["AudioStreamIndex"] as? Int == 2 && asked["SubtitleStreamIndex"] as? Int == 6 && asked["MediaSourceId"] as? String == "4k")
        if mpv { #expect(played?.audio == 2 && played?.subtitle == 6) }
        else { #expect(stream?.query()?.contains("AudioStreamIndex=2") == true) }
        await playback.close()
    }

    /// The server with the copy the tracks were picked on doesn't answer: the other's plays, the same tracks by its numbers.
    @Test func theOtherServersCopyPlaysTheSameTracks() async throws {
        let (all, _) = servers(Self.both), prefs = try preferences(), playback = TouchPlayback()
        let page = TitlePageModel(merged(Self.both))
        await page.load(servers: all, down: [])
        page.pick(audio: 2, of: copy(Self.bristol))
        let left = servers(Self.both, away: Locked(["bristol"]))
        await playback.play(page.merged, explicit: nil, start: .resume(nil), servers: left.0, down: ["bristol"], display: display, prefs: prefs, picks: page.picks)
        let made = try #require(playback.player)
        #expect(made.copy.source.id == "hd" && made.requestedTracks == (3, nil))
        let (asked, played, _) = try await opens(made, on: left, prefs: prefs, mpv: true)
        #expect(asked["AudioStreamIndex"] as? Int == 3 && played?.audio == 3)
        await playback.close()
    }

    /// Tracks picked on one copy hold Automatic to it; another copy picked by hand wins, with those tracks.
    @Test func theCopyTracksWerePickedOnPlays() async throws {
        let (servers, _) = servers(Self.both), prefs = try preferences(), playback = TouchPlayback()
        let hd = copy(Self.edinburgh, server: "edinburgh", item: "movie")
        let page = TitlePageModel(merged(Self.both))
        await page.load(servers: servers, down: [])
        page.pick(audio: 1, of: hd)
        #expect(playback.copy(for: page, servers: servers, down: [], speeds: [:], display: display, prefs: prefs)?.id == hd.id)
        await playback.play(page.merged, explicit: nil, start: .resume(nil), servers: servers, down: [], display: display, prefs: prefs, picks: page.picks)
        var made = try #require(playback.player)
        #expect(made.copy.id == hd.id && made.requestedTracks == (1, nil))
        page.selected = copy(Self.bristol)
        await playback.play(page.merged, explicit: page.selected, start: .resume(nil), servers: servers, down: [], display: display, prefs: prefs, picks: page.picks)
        made = try #require(playback.player)
        #expect(made.copy.source.id == "4k" && made.requestedTracks == (3, nil))
        #expect(prefs.audioLanguage == "fre")
        await playback.close()
    }

    /// What was picked for an episode is that one's. The next plays in the language its show was given, and is asked for no
    /// track by a number of the last file's.
    @Test func theNextEpisodeIsNotHeldToThePick() async throws {
        let episodes = (1...2).map { number in
            var item = BaseItem(id: "e\(number)", name: "Low Water", serverID: "bristol", type: .episode)
            (item.seriesID, item.parentIndexNumber, item.indexNumber) = ("show", 1, number)
            (item.mediaSources, item.runTimeTicks) = ([Self.bristol], 3_000 * PlaybackClock.tick)
            return item
        }
        let (servers, _) = servers(episodes), prefs = try preferences(), playback = TouchPlayback()
        let page = TitlePageModel(MergedItem(serverID: "bristol", item: episodes[0]))
        await page.load(servers: servers, down: [])
        page.pick(audio: 2, of: copy(Self.bristol, item: "e1"))
        page.pick(subtitle: 6, of: copy(Self.bristol, item: "e1"))
        await playback.play(page.merged, explicit: nil, start: .resume(nil), servers: servers, down: [], display: display, prefs: prefs, picks: page.picks)
        let made = try #require(playback.player)
        #expect(made.item.id == "e1" && made.requestedTracks == (2, 6))
        made.playEpisode?(episodes[1], false, 0)
        await waitUntil { playback.player?.item.id == "e2" }
        let next = try #require(playback.player)
        #expect(next.item.id == "e2" && next.requestedTracks == (nil, nil))
        // Its own English soundtrack, not the commentary, and the French subtitles the show has now.
        let starts = PlayerPolicy.tracks(Self.bristol.mediaStreams, prefs: prefs.tracks(forShow: "bristol/show"), audioDescription: false, requested: (nil, nil))
        #expect(starts.audio == 1 && starts.subtitle == 6)
        await playback.close()
    }

    // MARK: Choosing the server

    /// Every row says its quality, then whose copy it is and its size, Automatic first; the line says the server once one
    /// was picked, and goes back with Automatic (owner, 2026-12-24: "Can we select which server to play?").
    @Test func theServerPickedIsSaid() async throws {
        var films = Self.both
        films[0].mediaSources?[0].size = 58_200_000_000
        let (servers, _) = servers(films), playback = TouchPlayback(), prefs = try preferences()
        let page = TitlePageModel(merged(films))
        await page.load(servers: servers, down: [])
        func tracks() throws -> PageTracks {
            let rows = PageSourceRow.rows(page.copies(names: servers.names), selected: page.selected, destination: "This iPhone", down: [], loaded: true, speeds: [:])
            return try #require(PageTracks(of: page, playing: playback.copy(for: page, servers: servers, down: [], speeds: [:], display: display, prefs: prefs), among: rows, prefs: prefs))
        }
        let automatic = try tracks()
        #expect(automatic.copies.map(\.title) == ["Automatic", "4K", "1080p"])
        #expect(automatic.copies.map(\.detail) == ["Best for This iPhone", "Bristol, 58.2 GB", "Edinburgh"])
        #expect(automatic.copies.map(\.selected) == [true, false, false])
        #expect(automatic.quality == "4K" && automatic.server == nil)
        page.selected = automatic.copies[2].copy
        let picked = try tracks()
        #expect(picked.quality == "1080p" && picked.server == "Edinburgh" && picked.copies.map(\.selected) == [false, false, true])
        #expect(picked.spoken == "1080p, Edinburgh, Audio: English 5.1, Subtitles: Off")
        page.selected = nil
        #expect(try tracks() == automatic)
        // Two files on one server: the quality tells them apart.
        let one = [copy(Self.bristol), copy(Self.edinburgh)]
        let line = PageTracks(one[1], among: PageSourceRow.rows(one, selected: one[1], destination: "This iPhone", down: [], loaded: true, speeds: [:]), picks: nil,
            prefs: prefs.tracks(forShow: nil), audioDescription: false)
        #expect(line?.quality == "1080p" && line?.server == nil)
    }

    // MARK: Downloads

    /// The film downloaded from Bristol, its English and French subtitles beside it. `smaller`: at 720p, with the one
    /// soundtrack that has, numbered 1.
    private func downloaded(_ film: BaseItem, smaller: Bool) throws -> TouchDownloads {
        let store = DownloadStore(root: temporaryDirectory(), freeSpace: { 1_000_000_000_000 })
        var manifest = DownloadManifest(itemID: film.id, serverID: film.serverID, sourceID: "4k", container: smaller ? "mp4" : "mkv", total: 1)
        if smaller { manifest.convertedBitrate = DownloadRules.smallerBitrate }
        try store.create(manifest)
        try Data([1]).write(to: store.partURL(manifest))
        try store.finish(manifest)
        store.saveItem(film, for: manifest)
        let subs = try store.folder(manifest).appending(path: "subs")
        try FileManager.default.createDirectory(at: subs, withIntermediateDirectories: true)
        for index in [4, 6] { try Data("1\n00:00:01,000 --> 00:00:02,000\nHello\n".utf8).write(to: subs.appending(path: "\(index).srt")) }
        return TouchDownloads(store: store, defaults: try #require(testDefaults(suiteName: "page-tracks-downloads-\(UUID())")), configuration: .ephemeral)
    }

    /// Offline, the page names the tracks of the file that is here, and they play. Picked on the 4K file while its server
    /// was still there, the French subtitles are found in the download, and a soundtrack it hasn't got leaves its own.
    @Test func aSmallerDownloadHasItsOwnTracks() async throws {
        let film = Self.both[0], prefs = try preferences(), playback = TouchPlayback()
        let downloads = try downloaded(film, smaller: true)
        playback.downloads = downloads
        let away = servers([], away: Locked(["bristol", "edinburgh"])).0, down: Set = ["bristol", "edinburgh"]
        let page = TitlePageModel(MergedItem(serverID: "bristol", item: film), saved: SavedTitles(store: downloads.store) { downloads.finished })
        await page.load(servers: away, down: down)
        let shown = try #require(playback.copy(for: page, servers: away, down: down, speeds: [:], display: display, prefs: prefs))
        let tracks = try #require(line(shown, prefs: prefs))
        #expect(tracks.audio.isEmpty && tracks.audioName == "English" && tracks.subtitles.map(\.id) == [-1, 4, 6])
        for picks in [TrackPicks(copy: shown, subtitle: 6), TrackPicks(copy: copy(Self.bristol), audio: 3, subtitle: 6)] {
            await playback.play(page.merged, explicit: nil, start: .resume(nil), servers: away, down: down, display: display, prefs: prefs, picks: picks)
            let made = try #require(playback.player)
            #expect(made.localManifest?.convertedBitrate != nil && made.requestedTracks == (nil, 6))
        }
        #expect(prefs.audioLanguage == "eng" && prefs.subtitleLanguage == "fre")
        await playback.close()
    }

    /// Its server answers, so the 4K file streams: the line is about that one, not the smaller file that is here.
    @Test func theLineIsAboutTheFileThatPlays() async throws {
        let (servers, _) = servers(Self.both), prefs = try preferences(), playback = TouchPlayback()
        playback.downloads = try downloaded(Self.both[0], smaller: true)
        let page = TitlePageModel(merged(Self.both))
        await page.load(servers: servers, down: [])
        let shown = try #require(playback.copy(for: page, servers: servers, down: [], speeds: [:], display: display, prefs: prefs))
        #expect(shown.source.mediaStreams.count { $0.type == .audio } == 3)
        // The original downloaded is that very film, and it plays from here with the same numbers.
        playback.downloads = try downloaded(Self.both[0], smaller: false)
        let original = try #require(playback.copy(for: page, servers: servers, down: [], speeds: [:], display: display, prefs: prefs))
        page.pick(audio: 2, subtitle: 4, of: original)
        await playback.play(page.merged, explicit: nil, start: .resume(nil), servers: servers, down: [], display: display, prefs: prefs, picks: page.picks)
        let made = try #require(playback.player)
        #expect(made.localManifest != nil && made.requestedTracks == (2, 4))
        await playback.close()
    }

    /// An HDR file whose picked soundtrack only mpv plays streams while its server answers, as one that starts with it does.
    @Test func aPickedSoundtrackDecidesWhetherAnHDRFilePlaysFromHere() throws {
        var film = Self.both[0]
        var video = MediaStream(type: .video, index: 0, codec: "hevc", videoRangeType: "HDR10", width: 3840, height: 2160)
        video.codecTag = "hvc1"
        var aac = Self.audio(1, "eng"), dts = Self.audio(2, "eng", title: "DTS")
        (aac.codec, dts.codec) = ("aac", "dts")
        film.mediaSources = [MediaSource(id: "4k", container: "mp4", mediaStreams: [video, aac, dts])]
        let downloads = try downloaded(film, smaller: false)
        var manifest = try #require(downloads.finished.first).manifest
        manifest.container = "mp4"
        let file = SavedFile(store: downloads.store, manifest: manifest), copy = copy(film.mediaSources![0])
        let hdr = DisplayCapabilities(supportsHDR: true, maxHeight: 2160), prefs = try preferences()
        #expect(file.plays(copy, answering: true, rate: nil, display: hdr, prefs: prefs))
        #expect(!file.plays(copy, audio: 2, answering: true, rate: nil, display: hdr, prefs: prefs))
    }

    // MARK: The next episode

    /// French picked for one episode is the show's, as picked in the player: the next one starts in French too, by its own
    /// number, and nothing else goes along.
    @Test func anEpisodesPickDoesNotSurpriseTheNext() async throws {
        func episode(_ number: Int, _ source: MediaSource) -> BaseItem {
            var item = BaseItem(id: "e\(number)", name: "Episode \(number)", serverID: "bristol", type: .episode)
            item.seriesID = "show"; item.parentIndexNumber = 1; item.indexNumber = number
            item.mediaSources = [source]
            return item
        }
        let first = episode(1, Self.bristol), next = episode(2, Self.edinburgh)
        let (servers, _) = servers([first, next]), prefs = try preferences(), playback = TouchPlayback()
        await playback.play(MergedItem(serverID: "bristol", item: first), explicit: nil, start: .resume(nil), servers: servers, down: [],
            display: display, prefs: prefs, picks: TrackPicks(copy: copy(Self.bristol, item: "e1"), audio: 3, subtitle: 5))
        let made = try #require(playback.player)
        #expect(made.requestedTracks == (3, 5))
        made.playEpisode?(next, false, 0)
        await waitUntil { playback.player?.item.id == "e2" }
        let player = try #require(playback.player)
        #expect(player.requestedTracks == (nil, nil))
        let starts = PlayerPolicy.tracks(player.copy.source.mediaStreams, prefs: prefs.tracks(forShow: player.syncKey), audioDescription: false,
            requested: player.requestedTracks)
        #expect(starts == TrackChoice(audio: 1, subtitle: 4), "French, and English for the hard of hearing")
        // Every other show and film starts as before.
        #expect(prefs.audioLanguage == "eng" && !prefs.subtitlesOn)
        await playback.close()
    }

    /// What was chosen for a show's next episode holds as long as its page is open: over a minute spent on another page, when
    /// the cache lets go of the episode's own, and once the other server is back with a copy, which is then offered too.
    @Test func aShowsChoiceHoldsWhileItsPageIsOpen() async throws {
        func episode(_ id: String, _ server: String, _ source: MediaSource) -> BaseItem {
            var item = BaseItem(id: id, name: "Low Water", serverID: server, type: .episode)
            (item.seriesID, item.mediaSources) = ("show", [source])
            return item
        }
        let copies = [episode("e1", "bristol", Self.bristol), episode("e1", "edinburgh", Self.edinburgh)]
        let (servers, _) = servers(copies), clock = Locked(Date.now), hd = copy(Self.edinburgh, server: "edinburgh", item: "e1")
        let cache = TitlePageCache(now: { clock.value }), alone = merged([copies[1]])
        let page = cache.page(alone, home: nil, opening: false)
        await page.load(servers: servers, down: ["bristol"])
        page.select(hd) { hd }
        page.pick(audio: 1, of: hd)
        clock.value += PageBuilder.freshFor + 1
        #expect(cache.page(alone, home: nil, opening: false, after: page) === page)
        for minutes in [0.0, 5] {
            clock.value += minutes * 60
            let back = cache.page(merged(copies), home: nil, opening: false, after: page)
            await back.load(servers: servers, down: [])
            #expect(back.copies(names: servers.names).count == 2 && back.selected?.id == hd.id && back.picks == TrackPicks(copy: hd, audio: 1))
        }
        let after = cache.page(merged([episode("e2", "edinburgh", Self.edinburgh)]), home: nil, opening: false, after: page)
        #expect(after.selected == nil && after.picks == nil, "the episode after it plays as ever")
    }

    // MARK: Another device

    /// The Play the living room was sent: to which session, with which file and tracks.
    private func sent(_ transport: FakeTransport) -> [String?]? {
        guard let url = transport.requests.last(where: { $0.httpMethod == "POST" && $0.url?.path.hasSuffix("/Playing") == true })?.url else { return nil }
        let query = Dictionary((URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value) }) { $1 }
        return [url.path] + ["mediaSourceId", "audioStreamIndex", "subtitleStreamIndex", "startIndex"].map { query[$0] ?? nil }
    }

    /// Sent with the copy they were picked on, to a device signed in to its server; to one signed in only to the other, or
    /// with the first one gone since, with the other's copy and its numbers.
    @Test(arguments: [(["bristol"], [], "bristol", "4k", "3"), (["edinburgh"], [], "edinburgh", "hd", "1"),
        (["bristol", "edinburgh"], ["bristol"], "edinburgh", "hd", "1")] as [([String], Set<String>, String, String, String)])
    func picksGoAlongToAnotherDevice(signedIn: [String], gone: Set<String>, playsFrom: String, source: String, audio: String) async throws {
        let away = Locked<Set<String>>([])
        let (servers, transport) = servers(Self.both, away: away, room: Locked(signedIn))
        let remote = RemoteModel(servers: servers, open: FakeSockets().open, sleep: { _ in try await Task.sleep(for: .seconds(3_600)) },
            defaults: try #require(testDefaults(suiteName: "page-tracks-remote-\(UUID())")))
        await remote.setActive(true)
        away.value = gone
        await remote.refreshSessions()
        let target = try #require(remote.targets.first?.target)
        #expect(await remote.playFromLibrary(merged(Self.both), on: target, picks: TrackPicks(copy: copy(Self.bristol), audio: 3, subtitle: -1)) == .sent)
        await waitUntil { sent(transport) != nil }
        #expect(sent(transport) == ["/Sessions/tv-\(playsFrom)/Playing", source, audio, "-1", "0"])
        await remote.setActive(false)
    }

    /// Edinburgh's copy picked, and no track. The Mac or iPad it is sent to has both servers and would take Bristol's 4K:
    /// it plays the one picked, with the other to fall back on.
    @Test func aCopyPickedGoesAlongToAnotherDevice() async throws {
        let (servers, transport) = servers(Self.both, room: Locked(["bristol", "edinburgh"])), prefs = try preferences()
        let remote = RemoteModel(servers: servers, open: FakeSockets().open, sleep: { _ in try await Task.sleep(for: .seconds(3_600)) },
            defaults: try #require(testDefaults(suiteName: "page-tracks-copy-\(UUID())")))
        await remote.setActive(true)
        await remote.refreshSessions()
        let target = try #require(remote.targets.first?.target), hd = copy(Self.edinburgh, server: "edinburgh", item: "movie")
        #expect(await remote.playFromLibrary(merged(Self.both), on: target, explicit: hd) == .sent)
        await waitUntil { sent(transport) != nil }
        #expect(sent(transport) == ["/Sessions/tv-edinburgh/Playing", "hd", nil, nil, "0"])
        await remote.setActive(false)

        // As its server hands it on there.
        let playback = TouchPlayback()
        var play = RemotePlay(itemIDs: ["movie"], startIndex: 0, startPositionTicks: 0, mediaSourceID: "hd")
        await playback.receive(play, from: "edinburgh", servers: servers, display: display, prefs: prefs)
        #expect(playback.player?.copy.id == hd.id)
        #expect(playback.player?.alternatives.map(\.serverID) == ["bristol"])
        // Jellyfin's web app names its page's one file with every Play, picked or not: the best one plays.
        play.startIndex = nil
        await playback.receive(play, from: "edinburgh", servers: servers, display: display, prefs: prefs)
        #expect(playback.player?.copy.source.id == "4k")
        await playback.close()
    }

    /// French subtitles picked on Bristol's file, for a device that has only Edinburgh's, without them: nobody picked that
    /// one, so it isn't named, and the device chooses its own.
    @Test func aCopyNobodyPickedIsNotNamed() async throws {
        let (servers, transport) = servers(Self.both, room: Locked(["edinburgh"]))
        let remote = RemoteModel(servers: servers, open: FakeSockets().open, sleep: { _ in try await Task.sleep(for: .seconds(3_600)) },
            defaults: try #require(testDefaults(suiteName: "page-tracks-unnamed-\(UUID())")))
        await remote.setActive(true)
        await remote.refreshSessions()
        let target = try #require(remote.targets.first?.target)
        #expect(await remote.playFromLibrary(merged(Self.both), on: target, picks: TrackPicks(copy: copy(Self.bristol), subtitle: 6)) == .sent)
        await waitUntil { sent(transport) != nil }
        #expect(sent(transport) == ["/Sessions/tv-edinburgh/Playing", nil, nil, nil, nil])
        await remote.setActive(false)
    }

    /// The same to a closed device, which opens on Edinburgh first. Bristol, where the tracks were picked, gets a few
    /// seconds more; then the title goes to Edinburgh, not nowhere for two minutes.
    @Test(arguments: [("bristol", "4k", "3"), ("edinburgh", "hd", "1")]) func picksGoAlongToAClosedDevice(playsFrom: String, source: String, audio: String) async throws {
        let room = Locked(["bristol", "edinburgh"]), clock = Locked(Date(timeIntervalSince1970: 1_800_000_000)), settling = Locked(false)
        let (servers, transport) = servers(Self.both, room: room)
        let remote = RemoteModel(servers: servers, open: FakeSockets().open, sleep: { wait in
            let end = clock.value + wait / .seconds(1)
            if wait == .seconds(5) { settling.value = true }
            while clock.value < end { try await Task.sleep(for: .milliseconds(5)) }
        }, now: { clock.value }, defaults: try #require(testDefaults(suiteName: "page-tracks-closed-\(UUID())")))
        await remote.setActive(true)
        room.value = []
        await remote.refreshSessions()
        let target = try #require(remote.targets.first?.target)
        #expect(await remote.playFromLibrary(merged(Self.both), on: target, picks: TrackPicks(copy: copy(Self.bristol), audio: 3, subtitle: -1)) == .queued)
        room.value = ["edinburgh"]
        await remote.refreshSessions()
        #expect(remote.queuedPlay.pending != nil && sent(transport) == nil)
        if playsFrom == "bristol" {
            room.value.append("bristol")
            await remote.refreshSessions()
        } else {
            await waitUntil { settling.value }
            clock.value += 5
        }
        await waitUntil { sent(transport) != nil }
        #expect(sent(transport) == ["/Sessions/tv-\(playsFrom)/Playing", source, audio, "-1", "0"])
        await remote.setActive(false)
    }

    /// On the device it is sent to: Kinofin's picks are obeyed. The numbers Jellyfin's web app sends with every Play still
    /// hold only for the copy they came with.
    @Test func onlyPicksAreTakenAsPicks() async throws {
        let (servers, _) = servers(Self.both)
        func resolved(_ play: RemotePlay) async throws -> TrackPicks? { try await TargetPlayback.resolve(play, from: "bristol", servers: servers)?.picks }
        let picked = RemotePlay(itemIDs: ["film"], startIndex: 0, startPositionTicks: 0, mediaSourceID: "4k", audioStreamIndex: 3, subtitleStreamIndex: -1)
        #expect(try await resolved(picked) == TrackPicks(copy: copy(Self.bristol), audio: 3, subtitle: -1))
        var web = picked
        web.startIndex = nil
        #expect(try await resolved(web) == nil)
        let playback = TouchPlayback()
        await playback.receive(picked, from: "bristol", servers: servers, display: display, prefs: try preferences())
        let made = try #require(playback.player)
        #expect(made.copy.source.id == "4k" && made.requestedTracks == (3, -1))
        await playback.close()
    }
}
