import KinofinModels
import Testing

struct DestructiveWordsTests {
    @Test func aStopNamesTheTitleAndSaysWhatIsLost() {
        #expect(DestructiveWords.stop("Low Tide") == DestructiveWords(title: "Stop Downloading “Low Tide”?",
            message: "What has downloaded so far is deleted.", button: "Stop Download"))
        #expect(DestructiveWords.stop("Harbour Lights", episodes: 2).title == "Stop Downloading 2 Episodes of “Harbour Lights”?")
    }
    /// The Mac's Pause All asks once for all of them, in the words of the pause of one.
    @Test func aPauseThatStartsOverSaysSo() {
        let one = DestructiveWords.pauseConverted("Low Tide")
        let all = DestructiveWords.pauseAllConverted
        #expect(one.title == "Pause Downloading “Low Tide”?" && one.button == "Pause Download")
        #expect(all.title == "Pause All Downloads?" && all.button == "Pause All" && all.message == one.message)
    }
    @Test func cancellingARequestQuotesItsNameAsTheOtherQuestionsDo() {
        #expect(DestructiveWords.cancelRequest("Far Shore").title == "Cancel the Request for “Far Shore”?")
    }
    @Test func signingOnePersonOutNamesThemAndTheirServers() {
        #expect(DestructiveWords.signOut("Sam", of: "Bristol") == DestructiveWords(title: "Sign Out Sam?",
            message: "This signs Sam out of Bristol.", button: "Sign Out"))
        #expect(DestructiveWords.signOut("Sam", of: "Bristol and Edinburgh", deletingDownloadsOn: "iPad").message
            == "This signs Sam out of Bristol and Edinburgh. Sam’s downloads on this iPad will be deleted.")
        let withTrakt = DestructiveWords.signOut("Sam", of: "Bristol", also: "This also signs out of Trakt.")
        #expect(withTrakt.message == "This signs Sam out of Bristol. This also signs out of Trakt.")
    }
    @Test func aDeleteSaysTheLibraryKeepsIt() {
        #expect(DestructiveWords.delete("Signal Hill", device: "iPhone") == DestructiveWords(title: "Delete “Signal Hill”?",
            message: "It is removed from this iPhone and stays in your library.", button: "Delete Download"))
        let show = DestructiveWords.delete("Harbour Lights", episodes: 4, device: "iPad")
        #expect(show.title == "Delete 4 Episodes of “Harbour Lights”?" && show.message == "They are removed from this iPad and stay in your library." && show.button == "Delete Downloads")
        #expect(DestructiveWords.delete(count: 3, device: "iPhone").button == "Delete Downloads")
        #expect(DestructiveWords.delete(count: 1, device: "iPhone").title == "Delete 1 Download?")
    }
}
