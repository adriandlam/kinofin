import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

private final class Count: @unchecked Sendable {
    private let lock = NSLock()
    private var terms: [String] = []
    func add(_ term: String) { lock.withLock { terms.append(term) } }
    var all: [String] { lock.withLock { terms } }
}

/// Three keystrokes inside 250 ms ask the servers once, for the last text.
@MainActor @Test func debounceCancels() async throws {
    let count = Count()
    let model = SearchModel { term in
        count.add(term)
        return SearchResults()
    }
    // Three keystrokes with no wait between them: well inside 250 ms whatever else the machine is doing.
    model.text = "d"
    model.text = "da"
    model.text = "dar"
    await model.settled()
    #expect(count.all == ["dar"])
    #expect(model.results != nil)
    model.text = "  "
    #expect(model.results == nil)
}

/// A term that comes whole, tapped in Recent or pasted, is asked for at once.
@MainActor @Test func aWholeTermIsAskedForAtOnce() async {
    let count = Count()
    let model = SearchModel { term in
        count.add(term)
        return SearchResults()
    }
    defer { model.text = "" }
    // At this pace the wait for a next keystroke would outlast the test.
    Waits.$pace.withValue(1000) { model.text = "Ada Moss" }
    await waitUntil { !count.all.isEmpty }
    #expect(count.all == ["Ada Moss"])
}

/// A keystroke's turn only takes the letter: the held titles are matched off the main thread, and the results land
/// after it. 8,000 titles took 25 ms of the key's turn in a Release build, far more in this Debug one.
@MainActor @Test func aKeystrokeNeverWaitsOnMatching() async throws {
    let held = (0..<8000).map { n in
        MergedItem(id: "m\(n)", copies: [ItemCopy(serverID: "s1", item: BaseItem(id: "m\(n)", name: "Tide \(n)", serverID: "s1", type: "Movie"))])
    }
    let model = SearchModel(held: { held }) { _ in SearchResults() }
    let start = ContinuousClock.now
    model.text = "t"
    let took = ContinuousClock.now - start
    #expect(model.results == nil, "matched in the keystroke's turn")
    #expect(took < .milliseconds(15))
    await waitUntil { model.results != nil }
    #expect(model.results?.top.count == 40 && model.shownTerm == "t")
}

/// A film only a server had found stays while its name is typed on: nothing here holds it, so it went with each letter
/// until the servers had answered again.
@MainActor @Test func whatAServerFoundStaysAsItsNameIsTypedOn() async throws {
    func film(_ id: String, _ name: String) -> MergedItem {
        MergedItem(serverID: "s1", item: BaseItem(id: id, name: name, serverID: "s1", type: "Movie"))
    }
    let held = [film("m1", "Tidewater")]
    var answer = SearchResults()
    answer.top = [held[0], film("m2", "Low Tide"), film("m3", "Tideland")]
    let model = SearchModel(held: { held }) { [answer] term in
        if term != "tid" { try? await Task.sleep(for: .seconds(600)) }
        return answer
    }
    defer { model.text = "" }
    model.text = "tid"
    await model.settled()
    #expect(model.results?.top.count == 3 && !model.searching)
    model.text = "tidel"
    await waitUntil { model.shownTerm == "tidel" }
    #expect(model.searching && model.results?.top.map(\.title) == ["Tideland"])
    // Nor is all of it asked for again at each return from a result, as a task of the iPhone's page did, which these
    // tests don't build.
    let tasks = try lines(in: "../../Sources/KinofinTouch", skipping: nil) {
        $0.contains(".task(id: preferences.visibility)")
    }
    #expect(tasks.isEmpty)
}

/// Asked again, for a server that is back or a film that has just played, a search keeps what it found until the new
/// answer is in, also a title only its server knows by that name. It doesn't come up over a page opened from it.
@MainActor @Test func theSameTextAskedAgainKeepsWhatItFound() async throws {
    let (asked, played, answers) = (Locked(0), Locked(false), Locked(true))
    let model = SearchModel(
        held: { [] },
        search: { _ in
            asked.value += 1
            await waitUntil { answers.value }
            var film = BaseItem(id: "m1", name: "Low Tide", serverID: "s1", type: "Movie")
            film.userData = UserData(played: played.value)
            var found = SearchResults()
            found.top = [MergedItem(serverID: "s1", item: film)]
            return found
        })
    var broughtUp = 0
    model.termChanged = { _ in broughtUp += 1 }
    model.text = "marée"
    await model.settled()
    #expect(model.results?.top.map(\.isPlayed) == [false] && broughtUp == 1)

    (played.value, answers.value) = (true, false)
    let again = Task { await model.retry() }
    await waitUntil { asked.value == 2 }
    #expect(model.searching && model.results?.top.map(\.title) == ["Low Tide"] && model.shownTerm == "marée")
    answers.value = true
    await again.value
    #expect(!model.searching && model.results?.top.map(\.isPlayed) == [true] && broughtUp == 1)
    // The iPhone's page asks after a film, and for a server's new client. These tests don't build it.
    let lines = try lines(in: "../../Sources/KinofinTouch", skipping: nil) {
        $0.contains(".onChange(of: [library.revision, library.plays]) { Task { await search.search.retry() } }")
    }
    #expect(lines.count == 1)
}

/// The first letter brings the results page up with the held titles' match on it: pushed before the match landed,
/// the page under the field went blank for as long as matching took. Emptied, the page goes at once.
@MainActor @Test func theResultsPageNeverComesUpBlank() async throws {
    let held = [MergedItem(id: "m1", copies: [ItemCopy(serverID: "s1", item: BaseItem(id: "m1", name: "Tidewater", serverID: "s1", type: "Movie"))])]
    let model = SearchModel(held: { held }) { _ in SearchResults() }
    var shownWith: [(String, SearchResults?)] = []
    model.termChanged = { [unowned model] in shownWith.append(($0, model.results)) }
    model.text = "t"
    await waitUntil { !shownWith.isEmpty }
    #expect(shownWith.first?.1?.top.map(\.title) == ["Tidewater"], "the page came up before its results")
    model.text = ""
    #expect(shownWith.last?.0 == "")
}
