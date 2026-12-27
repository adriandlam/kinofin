import Foundation
import KinofinKit
import KinofinModels
import Testing

@Suite struct OtherAuditTests {
    @Test func aSetPlaysItsFirstUnwatchedEntryOrItsFirst() {
        func entry(_ id: String, _ type: ItemKind = "Movie", played: Bool = false) -> MergedItem {
            var item = BaseItem(id: id, name: id, serverID: "s", type: type)
            item.userData = UserData(played: played)
            return MergedItem(serverID: "s", item: item)
        }
        func plays(_ entries: [MergedItem], collection: Bool = false) -> [String]? {
            PageRules.playThrough(entries, collection: collection).map { [$0.first.title] + ($0.rest ?? []).map(\.title) }
        }
        #expect(plays([entry("a", played: true), entry("b"), entry("c", played: true)]) == ["b", "c"])
        #expect(plays([entry("a", played: true), entry("b", played: true)]) == ["a", "b"])
        #expect(plays([]) == nil)
        // A show in a collection has no file to queue; come to first, it plays by itself.
        let mixed = [entry("a"), entry("show", "Series"), entry("b")]
        #expect(plays(mixed, collection: true) == ["a", "b"])
        #expect(PageRules.playThrough(Array(mixed.dropFirst()), collection: true).map { $0.first.title == "show" && $0.rest == nil } == true)
    }

    @Test func aPlaylistOrCollectionFromOutsideTheAppOpensAsItDoesInside() {
        func open(_ type: String) -> LibraryDestination {
            .item(MergedItem(id: type, copies: [ItemCopy(serverID: "s", item: BaseItem(id: type, name: type, serverID: "s", type: ItemKind(rawValue: type)))]))
        }
        guard case .playlist(let copy) = open("Playlist") else { Issue.record("A playlist opens its list"); return }
        #expect(copy.item.id == "Playlist")
        guard case .grid(.collection) = open("BoxSet") else { Issue.record("A collection opens its grid"); return }
        guard case .title = open("Movie") else { Issue.record("A movie opens its page"); return }
    }

    @Test func nowPlayingSaysAMoveIsUnderWay() {
        let target = RemoteTarget(name: "Den", deviceID: "mac", kind: .mac, sessions: [])
        let tv = RemoteTarget(name: "Living Room", deviceID: "tv", kind: .tv, sessions: [])
        func presentation(moving: Bool, issue: RemoteModel.Issue? = nil) -> NowPlayingPresentation {
            NowPlayingPresentation(target: target, targets: [], position: nil, paused: false, playing: true, volume: nil,
                controls: [.playPause], step: 10, issue: issue, chip: moving ? tv : nil, isMoving: moving)
        }
        #expect(presentation(moving: true).statusLine == "Moving to Living Room…")
        #expect(presentation(moving: false).statusLine == nil)
        #expect(presentation(moving: true, issue: .targetDidNotRespond(deviceID: "tv", name: "Living Room")).statusLine
            == "Living Room didn’t respond")
    }

    @Test func theTracksSheetIsNamedForWhatItHolds() {
        let audio = MediaStream(type: "Audio", index: 1, language: "eng")
        let subtitle = MediaStream(type: "Subtitle", index: 2, language: "eng")
        func tracks(_ streams: [MediaStream], _ controls: Set<TargetControl>) -> NowPlayingTracks {
            NowPlayingTracks(streams: streams, controls: controls, audioIndex: 1, subtitleIndex: nil, preferredLanguages: ["eng"])
        }
        #expect(tracks([audio, subtitle], [.audio, .subtitle]).title == "Subtitles and Audio")
        #expect(tracks([audio, subtitle], [.audio]).title == "Audio")
        #expect(tracks([audio, subtitle], [.subtitle]).title == "Subtitles")
    }
}
