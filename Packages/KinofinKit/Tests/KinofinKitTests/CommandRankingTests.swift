import KinofinKit
import Testing

/// A name that starts with the text (or has a word that does) comes before one that only contains it.
@Test func prefixBeforeContains() {
    #expect(CommandRanking.rank("mo", ["Remove from Favorites", "Movies", "Home"]) == [1, 0])
    #expect(CommandRanking.rank("show", ["Go to Show", "TV Shows", "Shower Thoughts"]) == [0, 1, 2])
    #expect(CommandRanking.rank("zz", ["Movies"]).isEmpty)
}

@Test func diacritics() {
    #expect(CommandRanking.rank("amelie", ["Amélie", "Pamela"]) == [0])
    #expect(CommandRanking.rank("ÉCOLE", ["l’école"]) == [0])
}

/// Each word typed starts a word of the name, in any order or apart, after the names that hold the text whole:
/// "sleep 30" is Sleep Timer's 30 Minutes.
@Test func everyWordStartsOne() {
    #expect(CommandRanking.rank("sleep 30", ["Sleep Timer 30 Minutes", "Sleep Timer", "30 Rock"]) == [0])
    #expect(CommandRanking.rank("info play", ["Playback Info", "Play"]) == [0])
}
