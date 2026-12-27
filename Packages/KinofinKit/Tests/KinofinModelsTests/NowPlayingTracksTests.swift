import Foundation
import KinofinKit
import KinofinModels
import Testing

@Suite struct NowPlayingTrackTests {
    @Test func pushedPGSAndExternalTracksKeepTheirIndexesAndUseTheSharedLabels() throws {
        let data = Data(#"{"Id":"i","Name":"Episode","MediaStreams":[{"Type":"Subtitle","Index":7,"Language":"eng","Codec":"pgssub"},{"Type":"Subtitle","Index":9,"Language":"eng","Codec":"subrip","IsExternal":true},{"Type":"Audio","Index":2,"Language":"fra"}]}"#.utf8)
        let item = try JSONDecoder().decode(RemoteNowPlayingItem.self, from: data)
        let values = NowPlayingTracks(streams: item.mediaStreams ?? [], controls: [.subtitle, .audio],
            audioIndex: 2, subtitleIndex: nil, preferredLanguages: [])
        #expect(values.subtitles?.rows.map(\.label) == ["Off", "English", "English 2"])
        #expect(values.subtitles?.rows.map(\.index) == [nil, 7, 9])
        #expect(values.subtitles?.rows.first?.selected == true)
        #expect(values.audio?.rows.first?.label == "French")
        #expect(values.audio?.rows.first?.selected == true)
    }

    @Test func playMethodAndWatchedStateComeFromThePush() throws {
        let state = try JSONDecoder().decode(RemotePlayState.self, from: Data(#"{"PlayMethod":"Transcode","MediaSourceId":"source"}"#.utf8))
        #expect(state.playMethod == "Transcode" && state.mediaSourceID == "source")
        let item = RemoteNowPlayingItem(id: "e", name: "Episode", userData: UserData(played: true))
        #expect(NowPlayingPresentation.menuItems(item: item, controls: []) == [.watched(true)])
    }

    @Test func onlyTheCommandsTheTargetOffersGetColumns() {
        let audio = NowPlayingTracks(streams: [], controls: [.audio], audioIndex: nil, subtitleIndex: nil, preferredLanguages: [])
        #expect(audio.audio != nil && audio.subtitles == nil)
        let subtitles = NowPlayingTracks(streams: [], controls: [.subtitle], audioIndex: nil, subtitleIndex: nil, preferredLanguages: [])
        #expect(subtitles.audio == nil && subtitles.subtitles?.rows.first?.label == "Off")
    }

    @Test func longSubtitlesKeepOffTheCheckedTrackAndPreferredLanguagesThenExpandInPlace() {
        let streams = (0..<10).map { MediaStream(type: "Subtitle", index: $0, language: $0 == 0 ? "fra" : "eng") }
        let column = NowPlayingTrackColumn.make(streams: streams, subtitle: true, selected: 9, preferredLanguages: ["fra", "eng"], expanded: false)
        #expect(column.rows.count == 5 && column.hiddenCount == 6)
        #expect(column.rows.first?.index == nil && column.rows.contains { $0.index == 9 })
        #expect(column.rows.contains { $0.index == 0 })
        let expanded = NowPlayingTrackColumn.make(streams: streams, subtitle: true, selected: 9, preferredLanguages: [], expanded: true)
        #expect(expanded.rows.count == 11 && expanded.hiddenCount == 0)
    }

    @Test func anUnknownTitleOffersNeitherShowOnNorMarkAsWatched() {
        let controls: Set<TargetControl> = [.displayContent, .stop]
        #expect(NowPlayingPresentation.menuItems(item: nil, controls: controls) == [.stop])
        #expect(NowPlayingPresentation.menuItems(item: RemoteNowPlayingItem(id: "", name: "Unknown"), controls: controls) == [.stop])
        #expect(NowPlayingMenuItem.showOn("Living Room").command(itemID: nil) == nil)
        #expect(NowPlayingMenuItem.showOn("Living Room").command(itemID: "") == nil)
    }

    @Test func moreMenuHasItsOrderSymbolsAndOnlySupportedRemoteCommands() {
        let episode = RemoteNowPlayingItem(id: "e", name: "Episode", seriesName: "Show")
        let menu = NowPlayingPresentation.menuItems(item: episode, controls: [.displayContent, .previousTrack, .nextTrack, .stop], deviceName: "Living Room")
        #expect(menu == [.showOn("Living Room"), .previousEpisode, .watched(false), .stop])
        #expect(menu.map(\.symbol) == ["info.circle", "backward.end", "checkmark.circle", "stop"])
        #expect(menu[0].command(itemID: "e") == .displayContent(itemID: "e"))
        #expect(NowPlayingMenuItem.watched(true).label == "Mark as Unwatched")
    }
}

@Suite struct NowPlayingVersionTests {
    @Test func theVersionUsesThePlayingAudioOrTheDefaultWhenNoIndexIsReported() {
        let streams = [MediaStream(type: "Video", index: 0, width: 1920),
            MediaStream(type: "Audio", index: 1, codec: "aac", channels: 2),
            MediaStream(type: "Audio", index: 2, codec: "eac3", channels: 6, isDefault: true)]
        let copy = PlayableCopy(serverID: "s", serverName: "Bristol", itemID: "film", source: MediaSource(id: "source", container: "mkv", mediaStreams: streams))
        #expect(NowPlayingVersion.caption(copy: copy, audioIndex: 2)?.text == "1080p, Dolby Digital Plus 5.1, Bristol")
        #expect(
            NowPlayingVersion.caption(copy: copy, audioIndex: nil)?.text
                == "1080p, Dolby Digital Plus 5.1, Bristol")
        #expect(NowPlayingVersion.caption(copy: copy, audioIndex: 1)?.text == "1080p, AAC Stereo, Bristol")
        #expect(NowPlayingVersion.caption(copy: copy, audioIndex: 99)?.text == "1080p, Bristol")
        #expect(NowPlayingVersion.caption(copy: nil, audioIndex: nil)?.text == nil)
    }

    @Test(arguments: ["DOVI", "DOVIWithHDR10", "DOVIWithHDR10Plus", "DOVIWithHLG"]) func dolbyVisionTakesTheDetailInsteadOfAudio(range: String) {
        let copy = PlayableCopy(serverID: "s", serverName: "Edinburgh", itemID: "episode", source: MediaSource(id: "source", container: "mkv", mediaStreams: [
            MediaStream(type: "Video", index: 0, videoRangeType: range, width: 3840),
            MediaStream(type: "Audio", index: 1, codec: "eac3", channels: 6)]))
        #expect(NowPlayingVersion.caption(copy: copy, audioIndex: 1)?.text == "4K Dolby Vision, Edinburgh")
    }

    @Test func missingVersionPartsHaveNoPlaceholders() {
        let copy = PlayableCopy(serverID: "s", serverName: "Bristol", itemID: "film", source: MediaSource(id: "source", container: nil, mediaStreams: [MediaStream(type: "Video", index: 0, width: 1920)]))
        #expect(NowPlayingVersion.caption(copy: copy, audioIndex: nil)?.text == "1080p, Bristol")
    }

    @Test func onlyTheSourceConfirmedOnTheServingServerMatchesEvenForASingleFilm() {
        var item = BaseItem(id: "film", name: "Film", serverID: "s", type: "Movie")
        item.mediaSources = [MediaSource(id: "source", container: "mkv", mediaStreams: [MediaStream(type: "Video", index: 0, width: 1920)])]
        let merged = MergedItem(id: "film", copies: [ItemCopy(serverID: "s", item: item)])
        var target = RemoteTarget(name: "Mac", deviceID: "mac", kind: .mac, sessions: [TargetSession(serverID: "s", session: RemoteSessionInfo(
            id: "session", userID: "user", deviceID: "mac", deviceName: "Mac", client: "Kinofin",
            nowPlayingItem: RemoteNowPlayingItem(id: "film", name: "Film"), playState: RemotePlayState(mediaSourceID: "source")))])
        let copy = NowPlayingVersion.copy(for: target, in: merged, serverNames: ["s": "Bristol"])
        #expect(copy?.quality == "1080p" && copy?.serverName == "Bristol")
        #expect(NowPlayingVersion.menuHeader(copy: copy, playMethod: "DirectPlay") == "1080p, Direct Play, Bristol")
        #expect(NowPlayingVersion.menuHeader(copy: copy, playMethod: "DirectStream") == "1080p, Direct Stream, Bristol")
        #expect(NowPlayingVersion.menuHeader(copy: copy, playMethod: "Transcode") == "1080p, Transcoding, Bristol")
        #expect(NowPlayingVersion.menuHeader(copy: copy, playMethod: nil) == "1080p, Bristol")
        target.sessions[0].session.playState?.mediaSourceID = nil
        #expect(NowPlayingVersion.copy(for: target, in: merged, serverNames: [:]) == nil)
        target.sessions[0].session.playState?.mediaSourceID = "missing"
        #expect(NowPlayingVersion.copy(for: target, in: merged, serverNames: [:]) == nil)
    }
}
