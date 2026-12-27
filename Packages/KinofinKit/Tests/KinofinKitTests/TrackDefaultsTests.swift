import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

private func audio(_ index: Int, _ language: String?, channels: Int = 6, codec: String = "eac3", isDefault: Bool = false, title: String? = nil)
    -> MediaStream
{
    var s = MediaStream(type: "Audio", index: index, codec: codec, language: language, channels: channels, isDefault: isDefault)
    s.title = title
    return s
}

private func subtitle(_ index: Int, _ language: String?, forced: Bool = false, sdh: Bool = false) -> MediaStream {
    var s = MediaStream(type: "Subtitle", index: index, codec: "subrip", language: language, isForced: forced)
    s.isHearingImpaired = sdh
    return s
}

private func prefs(
    audio: String? = nil, subtitle: String? = nil, on: Bool = false, sdh: Bool = false
) -> TrackPrefs {
    TrackPrefs(audioLanguage: audio, subtitleLanguage: subtitle, subtitlesOn: on, showSDH: sdh)
}

@Test func audioFollowsLanguage() {
    let streams = [audio(1, "eng", isDefault: true), audio(2, "fre")]
    #expect(TrackDefaults.choose(streams, prefs: prefs(audio: "fre")).audio == 2)
    #expect(TrackDefaults.choose(streams, prefs: prefs()).audio == 1)
    // A language the file doesn't have: the default track.
    #expect(TrackDefaults.choose(streams, prefs: prefs(audio: "jpn")).audio == 1)
}

@Test func subtitlesOffByDefault() {
    let streams = [audio(1, "eng", isDefault: true), subtitle(2, "eng"), subtitle(3, "fre")]
    #expect(TrackDefaults.choose(streams, prefs: prefs()).subtitle == nil)
    // A forced track in the audio's language shows anyway: it translates what isn't in that language.
    let forced = streams + [subtitle(4, "eng", forced: true)]
    #expect(TrackDefaults.choose(forced, prefs: prefs()).subtitle == 4)
    #expect(TrackDefaults.choose(streams, prefs: prefs(subtitle: "fre", on: true)).subtitle == 3)
    // On with no language set: the audio's language.
    #expect(TrackDefaults.choose(streams, prefs: prefs(on: true)).subtitle == 2)
}

@Test func sdhOnlyWhenAsked() {
    let streams = [audio(1, "eng", isDefault: true), subtitle(2, "eng", sdh: true), subtitle(3, "eng")]
    #expect(TrackDefaults.choose(streams, prefs: prefs(on: true)).subtitle == 3)
    #expect(TrackDefaults.choose(streams, prefs: prefs(on: true, sdh: true)).subtitle == 2)
}

/// Subtitles off still shows a forced track in the language spoken, so "forced only" was the same as off said
/// twice: picking a forced track in the player turns subtitles off, and the forced track still shows.
@Test func aForcedTrackPickedIsSubtitlesOff() throws {
    let defaults = try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)"))
    let prefs = Preferences(defaults: defaults)
    prefs.subtitlesOn = true
    let streams = [audio(1, "eng", isDefault: true), subtitle(2, "eng"), subtitle(3, "eng", forced: true)]
    TrackDefaults.remember(subtitle: streams[2], in: prefs)
    #expect(prefs.subtitlesOn == false)
    #expect(TrackDefaults.choose(streams, prefs: prefs.tracks).subtitle == 3)
    #expect(TrackDefaults.choose(Array(streams.prefix(2)), prefs: prefs.tracks).subtitle == nil)
}

@Test func labelsOnlyDisambiguate() {
    let tracks = [audio(1, "eng", channels: 6), audio(2, "eng", channels: 2), audio(3, "fre"), audio(4, "eng", channels: 2, title: "Director's Commentary")]
    #expect(TrackLabels.label(tracks[0], among: tracks) == "English 5.1")
    #expect(TrackLabels.label(tracks[1], among: tracks) == "English Stereo")
    #expect(TrackLabels.label(tracks[2], among: tracks) == "French")
    #expect(TrackLabels.label(tracks[3], among: tracks) == "English Commentary")
    let subs = [subtitle(5, "eng"), subtitle(6, "eng", sdh: true), subtitle(7, "ger"), subtitle(8, nil)]
    #expect(TrackLabels.label(subs[0], among: subs) == "English")
    #expect(TrackLabels.label(subs[1], among: subs) == "English SDH")
    #expect(TrackLabels.label(subs[2], among: subs) == "German")
    #expect(TrackLabels.label(subs[3], among: subs) == "Unknown")
}

/// No subtitles at all: the list is Off alone and S does nothing. One audio track: A stays on it.
@Test func noTracksNoCycle() {
    let streams = [audio(1, "eng", isDefault: true)]
    #expect(TrackDefaults.next(after: nil, in: streams, type: "Subtitle") == nil)
    #expect(TrackDefaults.next(after: 1, in: streams, type: "Audio") == 1)
    let two = streams + [subtitle(2, "eng"), subtitle(3, "fre")]
    #expect(TrackDefaults.next(after: nil, in: two, type: "Subtitle") == 2)
    #expect(TrackDefaults.next(after: 2, in: two, type: "Subtitle") == 3)
    #expect(TrackDefaults.next(after: 3, in: two, type: "Subtitle") == nil)
}

/// A choice in the player becomes the default everywhere: the language, and whether it is SDH.
@Test func choiceBecomesDefault() throws {
    let defaults = try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)"))
    let prefs = Preferences(defaults: defaults)
    #expect(prefs.subtitlesOn == false && prefs.seekStep == 5 && prefs.bigSeekStep == 20 && prefs.countdown == 8)
    #expect(prefs.skipIntros && prefs.skipCredits && prefs.hideSpoilers && prefs.autoplayNext && prefs.resumeRewind == 5)
    TrackDefaults.remember(audio: audio(2, "fre"), in: prefs)
    TrackDefaults.remember(subtitle: subtitle(3, "eng", sdh: true), in: prefs)
    #expect(prefs.audioLanguage == "fre")
    var picked = TrackPrefs(audioLanguage: "fre", subtitleLanguage: "eng", subtitlesOn: true, showSDH: true)
    picked.subtitleTitle = ""
    #expect(prefs.tracks == picked)
    TrackDefaults.remember(subtitle: nil, in: prefs)
    #expect(prefs.subtitlesOn == false && prefs.subtitleLanguage == "eng")
}

/// Two tracks in one language never read the same: their own title tells them apart, else a number does (two
/// "Chinese" rows, owner, 2026-12-01).
@Test func twinTracksReadDifferently() {
    var simplified = MediaStream(type: "Subtitle", index: 4, codec: "subrip", language: "chi")
    simplified.title = "Simplified"
    var traditional = MediaStream(type: "Subtitle", index: 5, codec: "subrip", language: "chi")
    traditional.title = "Chinese (Traditional)"
    let pair = [simplified, traditional]
    #expect(TrackLabels.label(simplified, among: pair) == "Chinese Simplified")
    #expect(TrackLabels.label(traditional, among: pair) == "Chinese (Traditional)")
    let a = MediaStream(type: "Subtitle", index: 6, codec: "subrip", language: "cze")
    let b = MediaStream(type: "Subtitle", index: 7, codec: "subrip", language: "cze")
    #expect(TrackLabels.label(a, among: [a, b]) == "Czech" && TrackLabels.label(b, among: [a, b]) == "Czech 2")
}

/// C turns subtitles on and off. On is the track your defaults pick; off keeps a forced track, which carries foreign
/// dialogue, and a forced track alone counts as off.
@Test func cTogglesSubtitles() {
    let streams = [audio(1, "eng"), subtitle(2, "eng", forced: true), subtitle(3, "eng"), subtitle(4, "fre")]
    let mine = prefs(audio: "eng")
    #expect(TrackDefaults.toggled(nil, in: streams, prefs: mine) == 3)
    #expect(TrackDefaults.toggled(2, in: streams, prefs: mine) == 3)
    #expect(TrackDefaults.toggled(3, in: streams, prefs: mine) == 2)
    #expect(TrackDefaults.toggled(4, in: streams, prefs: mine) == 2)
    #expect(TrackDefaults.toggled(nil, in: streams, prefs: prefs(audio: "eng", subtitle: "fre")) == 4)
    // Nothing in your language: on still turns something on.
    let foreign = [audio(1, "jpn"), subtitle(2, "spa")]
    #expect(TrackDefaults.toggled(nil, in: foreign, prefs: prefs(audio: "jpn", subtitle: "eng")) == 2)
    #expect(TrackDefaults.toggled(2, in: foreign, prefs: mine) == nil)
    #expect(TrackDefaults.toggled(nil, in: [audio(1, "eng")], prefs: mine) == nil)
}

/// A pick in a show's episode is the show's: the next episode starts with it, everything else keeps the defaults, and
/// what wasn't picked for the show still follows them.
@Test func aShowRemembersItsOwnTracks() throws {
    let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)")))
    prefs.audioLanguage = "eng"
    TrackDefaults.remember(audio: audio(2, "jpn"), forShow: "s1/show", in: prefs)
    TrackDefaults.remember(subtitle: subtitle(3, "eng", sdh: true), forShow: "s1/show", in: prefs)
    #expect(prefs.tracks == TrackPrefs(audioLanguage: "eng", subtitleLanguage: nil, subtitlesOn: false, showSDH: Preferences.systemSDH))
    var picked = TrackPrefs(audioLanguage: "jpn", subtitleLanguage: "eng", subtitlesOn: true, showSDH: true)
    picked.subtitleTitle = ""
    #expect(prefs.tracks(forShow: "s1/show") == picked)
    #expect(prefs.tracks(forShow: "s1/other") == prefs.tracks && prefs.tracks(forShow: nil) == prefs.tracks)
    // Off keeps the language it had; a forced track is off.
    TrackDefaults.remember(subtitle: subtitle(4, "eng", forced: true), forShow: "s1/show", in: prefs)
    #expect(prefs.tracks(forShow: "s1/show").subtitlesOn == false && prefs.tracks(forShow: "s1/show").subtitleLanguage == "eng")
    // Only the audio was picked for this one: its subtitles follow the defaults as they change.
    TrackDefaults.remember(audio: audio(2, "fre"), forShow: "s1/film-like", in: prefs)
    prefs.subtitlesOn = true
    #expect(prefs.tracks(forShow: "s1/film-like").subtitlesOn == true)
    #expect(prefs.remembersTracks(forShows: ["s2/show", "s1/show"]))
    prefs.forgetTracks(forShows: ["s1/show"])
    #expect(!prefs.remembersTracks(forShows: ["s1/show"]) && prefs.tracks(forShow: "s1/show") == prefs.tracks)
    // No show: the defaults, as before.
    TrackDefaults.remember(audio: audio(2, "ger"), forShow: nil, in: prefs)
    #expect(prefs.audioLanguage == "ger")
}

/// "Only when the audio isn't in English": subtitles in your language for a film in another one, and for one in
/// English only the forced track, as with subtitles off.
@Test func subtitlesOnlyForAnotherLanguage() {
    var mine = prefs(audio: "eng", on: true)
    mine.ownLanguage = "eng"
    let english = [audio(1, "eng", isDefault: true), subtitle(2, "eng", forced: true), subtitle(3, "eng"), subtitle(4, "fre")]
    #expect(TrackDefaults.choose(english, prefs: mine).subtitle == 2)
    #expect(TrackDefaults.choose(Array(english.prefix(1) + english.suffix(2)), prefs: mine).subtitle == nil)
    // Japanese only: subtitles come on, in English with no subtitle language set (Same as Audio is the Japanese).
    let japanese = [audio(1, "jpn", isDefault: true), subtitle(2, "jpn"), subtitle(3, "eng")]
    #expect(TrackDefaults.choose(japanese, prefs: mine).audio == 1)
    #expect(TrackDefaults.choose(japanese, prefs: mine).subtitle == 3)
    var french = mine
    french.subtitleLanguage = "fre"
    #expect(TrackDefaults.choose(japanese + [subtitle(4, "fre")], prefs: french).subtitle == 4)
    // English is there: it plays, with no subtitles.
    #expect(TrackDefaults.choose(japanese + [audio(5, "eng")], prefs: mine).subtitle == nil)
    // Off is off.
    mine.subtitlesOn = false
    #expect(TrackDefaults.choose(japanese, prefs: mine).subtitle == nil)
    // Original audio: no language of yours to compare with, so subtitles are simply on.
    let original = prefs(on: true)
    #expect(TrackDefaults.choose(japanese, prefs: original).subtitle == 2)
}

/// Settings keeps ger, por and nor; a server writes deu, pt-br or pob, and nob. German and Brazilian tracks were passed
/// over, and German audio was taken for a foreign language.
@Test(arguments: [
    ("ger", "deu"), ("deu", "ger"), ("fre", "fra"), ("dut", "nld"), ("chi", "zho"), ("chi", "zh-hans"),
    ("por", "pt-br"), ("por", "pob"), ("nor", "nob"), ("nor", "nno"),
])
func aLanguageIsFoundUnderEveryCodeAServerWrites(setting: String, written: String) {
    let streams = [
        audio(1, "eng", isDefault: true), audio(2, written), subtitle(3, "eng"), subtitle(4, written),
        subtitle(5, written, forced: true),
    ]
    let both = prefs(audio: setting, subtitle: setting, on: true)
    #expect(TrackDefaults.choose(streams, prefs: both) == TrackChoice(audio: 2, subtitle: 4))
    var mine = prefs(audio: setting, on: true)
    mine.ownLanguage = setting
    #expect(TrackDefaults.choose(streams, prefs: mine) == TrackChoice(audio: 2, subtitle: 5))
}

/// Both kinds of Portuguese in one file: the one asked for by its own code comes before the rest of the language.
@Test func theFormPickedComesBeforeTheRestOfItsLanguage() {
    let streams = [audio(1, "por"), audio(2, "pt-br"), subtitle(3, "por"), subtitle(4, "pt-br")]
    func choice(_ code: String) -> TrackChoice {
        TrackDefaults.choose(streams, prefs: prefs(audio: code, subtitle: code, on: true))
    }
    #expect(choice("por") == TrackChoice(audio: 1, subtitle: 3) && choice("pt-br") == TrackChoice(audio: 2, subtitle: 4))
    // A track of no known language is never taken for one.
    let unknown = [audio(1, "eng"), subtitle(2, nil), subtitle(3, "und")]
    #expect(TrackDefaults.choose(unknown, prefs: prefs(subtitle: "ger", on: true)).subtitle == nil)
}

/// C still turns subtitles on in your own language, and a show's own pick wins over the rule.
@Test func theRuleGivesWayToAPick() throws {
    var mine = prefs(audio: "eng", on: true)
    mine.ownLanguage = "eng"
    let english = [audio(1, "eng"), subtitle(2, "eng")]
    #expect(TrackDefaults.toggled(nil, in: english, prefs: mine) == 2)
    #expect(TrackDefaults.toggled(2, in: english, prefs: mine) == nil)
    let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)")))
    prefs.audioLanguage = "eng"
    prefs.subtitlesOn = true
    prefs.onlyForeignAudio = true
    #expect(prefs.tracks.ownLanguage == "eng")
    TrackDefaults.remember(subtitle: subtitle(2, "eng"), forShow: "s1/show", in: prefs)
    #expect(TrackDefaults.choose(english, prefs: prefs.tracks(forShow: "s1/show")).subtitle == 2)
    #expect(TrackDefaults.choose(english, prefs: prefs.tracks(forShow: "s1/other")).subtitle == nil)
}

/// Audio with no language, or "und", isn't known to be another language: it isn't taken for one, so an untagged
/// English film doesn't come on with subtitles.
@Test func unknownAudioIsntAnotherLanguage() {
    var mine = prefs(audio: "eng", on: true)
    mine.ownLanguage = "eng"
    for language in [nil, "und", ""] {
        let untagged = [audio(1, language, isDefault: true), subtitle(2, "eng")]
        #expect(TrackDefaults.choose(untagged, prefs: mine).subtitle == nil)
    }
}

/// A Smaller download numbers its one audio track 1, and the subtitle files beside it keep the server's 0 and 1: the
/// second of those isn't the audio.
@Test func aSubtitleWithTheAudiosNumberIsntTheAudio() {
    var mine = prefs(audio: "eng", on: true)
    mine.ownLanguage = "eng"
    let smaller = [subtitle(0, "eng"), subtitle(1, "spa"), MediaStream(type: "Video", index: 0, codec: "h264"), audio(1, "eng")]
    #expect(TrackDefaults.choose(smaller, prefs: mine) == TrackChoice(audio: 1, subtitle: nil))
}

/// A show switched to its Japanese audio is still in another language than yours: the language a show remembers
/// for its audio doesn't become yours, so its subtitles come on.
@Test func aShowsAudioIsntYourLanguage() throws {
    let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)")))
    prefs.audioLanguage = "eng"
    prefs.subtitlesOn = true
    prefs.onlyForeignAudio = true
    TrackDefaults.remember(audio: audio(1, "jpn"), forShow: "s1/anime", in: prefs)
    let anime = [audio(1, "jpn"), audio(2, "eng", isDefault: true), subtitle(3, "eng")]
    #expect(TrackDefaults.choose(anime, prefs: prefs.tracks(forShow: "s1/anime")) == TrackChoice(audio: 1, subtitle: 3))
    #expect(TrackDefaults.choose(anime, prefs: prefs.tracks(forShow: "s1/other")) == TrackChoice(audio: 2, subtitle: nil))
}
