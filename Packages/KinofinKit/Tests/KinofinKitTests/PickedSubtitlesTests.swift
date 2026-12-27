import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit

/// Several subtitles in one language: the ones picked are found again by their name. The next episode, and the next
/// film, came with the first of them again (walk, 2026-12-25).
@Suite struct PickedSubtitlesTests {
    private func subtitle(_ index: Int, _ language: String, _ title: String?, sdh: Bool = false) -> MediaStream {
        var track = MediaStream(type: .subtitle, index: index, codec: "ass", language: language)
        (track.title, track.isHearingImpaired) = (title, sdh)
        return track
    }

    private func preferences() throws -> Preferences {
        Preferences(defaults: try #require(testDefaults(suiteName: "picked-subtitles-\(UUID().uuidString)")))
    }

    private func shows(_ tracks: [MediaStream], _ prefs: Preferences, _ show: String?) -> Int? {
        TrackDefaults.choose(tracks, prefs: prefs.tracks(forShow: show)).subtitle
    }

    @Test(arguments: [nil, "bristol/show"]) func theOnesPickedComeAgain(show: String?) throws {
        let prefs = try preferences()
        let film = [
            subtitle(2, "eng", "Dialogue"), subtitle(3, "eng", "Signs"), subtitle(4, "eng", nil),
            subtitle(5, "eng", "Dialogue", sdh: true),
        ]
        for picked in film {
            TrackDefaults.remember(subtitle: picked, forShow: show, in: prefs)
            #expect(shows(film, prefs, show) == picked.index)
        }
        TrackDefaults.remember(subtitle: film[1], forShow: show, in: prefs)
        #expect(shows([subtitle(2, "eng", "Full"), film[1]], prefs, show) == 3)
        #expect(shows([subtitle(2, "eng", "Full"), film[2]], prefs, show) == 2, "none so named: the first, as before")
        // The language comes first, and so does SDH.
        #expect(shows([subtitle(2, "fre", "Signs"), subtitle(3, "eng", "Full")], prefs, show) == 3)
        #expect(shows([subtitle(2, "eng", "Signs", sdh: true), subtitle(3, "eng", "Full")], prefs, show) == 3)
    }

    /// Ripped discs often name none of theirs, and the menu says "English" and "English 2". The second comes again in the
    /// show and in the film it was picked in, also where another sound track moved every number. In any other film the
    /// first does.
    @Test func ofSeveralWithNoNameTheSamePlaceComesAgain() throws {
        let prefs = try preferences()
        let film = [subtitle(2, "eng", nil), subtitle(3, "eng", nil), subtitle(4, "eng", nil, sdh: true)]
        let next = [subtitle(3, "eng", nil), subtitle(4, "eng", nil)]
        TrackDefaults.remember(subtitle: film[1], among: film, forShow: "bristol/show", in: prefs)
        #expect(shows(film, prefs, "bristol/show") == 3 && shows(next, prefs, "bristol/show") == 4)
        TrackDefaults.remember(subtitle: film[1], among: film, forShow: nil, film: "bristol/film", in: prefs)
        #expect(shows(film, prefs, "bristol/film") == 3 && shows(film, prefs, "bristol/other") == 2)
        TrackDefaults.remember(subtitle: film[0], among: film, forShow: nil, film: "bristol/film", in: prefs)
        #expect(shows(film, prefs, "bristol/film") == 2)
    }

    /// Read out over the film's own sound they are of no use, and that sound is what the next film starts with.
    @Test(arguments: [nil, "bristol/show"]) func aCommentarysDoNotComeAgain(show: String?) throws {
        let prefs = try preferences()
        let film = [subtitle(2, "eng", nil), subtitle(3, "eng", "Director’s Commentary")]
        TrackDefaults.remember(subtitle: film[1], among: film, forShow: show, film: "bristol/film", in: prefs)
        #expect(shows(film, prefs, show ?? "bristol/film") == 2)
    }

    /// Set in Settings, or picked in an older Kinofin, which keeps no name: the first of the language, as before.
    @Test func withNoNameKeptTheFirstShows() throws {
        let prefs = try preferences()
        let film = [
            subtitle(2, "eng", "Signs"), subtitle(3, "eng", nil),
            subtitle(4, "fre", "Full"), subtitle(5, "fre", "Signs"),
        ]
        (prefs.subtitlesOn, prefs.subtitleLanguage) = (true, "eng")
        #expect(shows(film, prefs, nil) == 2)
        prefs.rememberTracks(["on": true, "subtitle": "eng", "sdh": false], forShow: "bristol/show")
        TrackDefaults.remember(subtitle: film[1], in: prefs)
        #expect(shows(film, prefs, nil) == 3)
        #expect(shows(film, prefs, "bristol/show") == 2, "a film's name isn't the show's")
        // The name goes with the language it was picked in.
        TrackDefaults.remember(subtitle: film[0], in: prefs)
        prefs.subtitleLanguage = "fre"
        #expect(shows(film, prefs, nil) == 4)
    }
}
