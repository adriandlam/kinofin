import Foundation
import KinofinKit
import Observation

/// The toolbar's search. Titles answer at once, from the lists already held; every server is asked 250 ms after the
/// last keystroke (a search the next keystroke overtakes is dropped) for what only it knows: episodes, people, what
/// isn't in the library. Until it answers, what it found for the text before stays where it still answers.
@MainActor @Observable public final class SearchModel {
    public var text = "" {
        // A term that comes whole, from Recent or pasted, has no next keystroke to wait for.
        didSet { if text != oldValue { schedule(waits: !oldValue.isEmpty || text.count < 2) } }
    }
    /// ⌘F: how many times the field has been asked for. It takes the keys each time.
    public private(set) var asks = 0
    /// The field has the keys: Return opens the best match, which is ringed.
    public var focused = false
    /// Read through `project`: a title marked watched or favourite shows it at once.
    public var results: SearchResults? {
        guard var results = found else { return nil }
        (results.top, results.episodes) = (results.top.map(project), results.episodes.map(project))
        (results.collections, results.playlists) = (results.collections.map(project), results.playlists.map(project))
        results.videos = results.videos.map(project)
        return results
    }
    private var found: SearchResults?
    /// What `results` answer.
    public private(set) var shownTerm = ""
    public private(set) var searching = false
    /// What Return opens.
    @ObservationIgnored public var open: (MergedItem) -> Void = { _ in }
    /// The text changed: the library brings the results up, or takes them away.
    @ObservationIgnored public var termChanged: (String) -> Void = { _ in }
    @ObservationIgnored private var task: Task<Void, Never>?
    private let search: @MainActor (String) async -> SearchResults
    private let held: @MainActor () -> [MergedItem]?
    private let project: @MainActor (MergedItem) -> MergedItem

    public static let debounce = Duration.milliseconds(250)

    /// `held`: the titles already held, to look through; nil while nothing is. `project`: the watched and favourite
    /// changes made here, over a title (`TitleStateLog.project`).
    public init(held: @escaping @MainActor () -> [MergedItem]? = { nil }, project: @escaping @MainActor (MergedItem) -> MergedItem = { $0 },
        search: @escaping @MainActor (String) async -> SearchResults) {
        self.held = held
        self.project = project
        self.search = search
    }

    public var term: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Nothing answers the text, and every server has said so: never said while one is still being asked.
    public var nothingFound: Bool { !searching && results?.isEmpty == true }

    /// The best match: what Return opens.
    public var best: MergedItem? {
        results.flatMap { found in
            [found.top, found.episodes, found.videos, found.collections, found.playlists, found.people]
                .lazy.compactMap(\.first).first
        }
    }

    public func submit() {
        if let best { open(best) }
    }

    public func focus() {
        asks += 1
    }

    /// What has come for `term` while a slower server is still waited for: `searching` stays on, so nothing says No
    /// Results yet.
    func show(_ results: SearchResults, for term: String) {
        guard searching, term == self.term else { return }
        (found, shownTerm) = (results, term)
    }

    /// Try Again, a server that is back, a film that has just played: the same text asked again, once it has landed.
    /// What it found stays until then, and so does a page opened from it: on the Mac the results came up over that one.
    public func retry() async {
        schedule(again: term == shownTerm)
        await settled()
    }

    /// Returns once the search in flight, if any, has landed or been overtaken.
    public func settled() async {
        await task?.value
    }

    private func schedule(again: Bool = false, waits: Bool = true) {
        task?.cancel()
        let term = term
        guard !term.isEmpty else {
            termChanged(term)
            (found, shownTerm, searching) = (nil, "", false)
            return
        }
        searching = true
        let titles = again ? nil : held()
        let before = found?.top ?? []
        // With nothing found yet the results page waits for the held titles' match: up before it, it was blank.
        let upNow = found != nil || titles == nil
        if upNow, !again { termChanged(term) }
        let asked = ContinuousClock.now + (waits ? Self.debounce * Waits.pace : .zero)
        // The typed letter draws first: what was found for the text before stays until the held titles are matched.
        task = Task { [weak self] in
            if let titles {
                // What the servers found stays among them: a film nothing here holds went with each letter, and came
                // back only as they answered again.
                let top = await Self.offMain {
                    let still = before.filter { SearchMatch.score($0.title, term: term) > 0 }
                    return SearchMatch.merged(found: still, held: titles, term: term)
                }
                guard !Task.isCancelled, let self else { return }
                var now = self.found ?? SearchResults()
                now.top = top
                now.episodes = now.episodes.filter { SearchMatch.score($0.title, term: term) > 0 }
                now.videos = now.videos.filter { SearchMatch.score($0.title, term: term) > 0 }
                now.collections = now.collections.filter { SearchMatch.score($0.title, term: term) > 0 }
                now.playlists = now.playlists.filter { SearchMatch.score($0.title, term: term) > 0 }
                now.people = now.people.filter { SearchMatch.score($0.title, term: term) > 0 }
                (self.found, self.shownTerm) = (now, term)
                if !upNow { self.termChanged(term) }
            }
            try? await Task.sleep(until: asked)
            guard !Task.isCancelled, let self else { return }
            let found = await self.search(term)
            guard !Task.isCancelled else { return }
            (self.found, self.shownTerm, self.searching) = (found, term, false)
        }
    }

    /// Matching thousands of held titles takes tens of milliseconds: off the main thread, a keystroke never waits on it.
    @concurrent public nonisolated static func offMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T { work() }
}
