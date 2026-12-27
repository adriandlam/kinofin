import Foundation
import KinofinKit
import KinofinModels

/// What Shortcuts asks of the app (the intents are in the app target): titles by name, a title by its link, and
/// Resume Watching.
extension AppModel {
    /// The library with its accounts read, once signed in: a shortcut can run before the window has started anything.
    private func ready() async -> LibraryModel? {
        await start()
        guard let library else { return nil }
        if library.accounts.isEmpty { await library.loadAccounts() }
        return library
    }

    /// Movies and shows on every server whose name matches, one per title however many servers hold it; the exact
    /// name first.
    public func findTitles(named name: String) async -> [TitleMatch] {
        guard let library = await ready() else { return [] }
        let clients = library.accounts.map(\.serverID).filter { !library.failingIDs.contains($0) }
            .compactMap { server in library.client(for: server).map { (server, $0) } }
        var lists = await TitleMatch.copies(named: name, on: clients)
        // What is on this Mac plays with its server away.
        let found = lists.joined().map { Download.id(serverID: $0.serverID, itemID: $0.item.id) }
        lists.append(
            library.onThisMac.filter { $0.title.localizedStandardContains(name) }.flatMap(\.copies)
                .filter { !found.contains(Download.id(serverID: $0.serverID, itemID: $0.item.id)) })
        let merged = library.visibility.items(LibraryMerger.merge(lists))
        let exact = { (item: MergedItem) in item.title.caseInsensitiveCompare(name) == .orderedSame }
        return (merged.filter(exact) + merged.filter { !exact($0) }).map { TitleMatch($0.copies[0]) }
    }

    /// The title a link names; nil when no server signed in to has it.
    public func title(_ link: KinofinLink) async -> TitleMatch? {
        await ready()?.title(link)?.copies.first(where: link.names).map(TitleMatch.init)
    }

    /// Continue Watching, for Shortcuts to suggest.
    public func suggestedTitles() async -> [TitleMatch] {
        guard let library = await ready() else { return [] }
        if library.home == nil { await library.refreshHome() }
        return (library.home?.continueWatching ?? []).map { TitleMatch($0.copies[0]) }
    }

    /// Plays the first title in Continue Watching that can play from where it was left, and says which, or why none does.
    public func resumeWatching() async -> String {
        guard let library = await ready() else { return String(localized: "Nothing is in Continue Watching.") }
        await library.refreshHome(unlessFresh: true)
        guard
            let first = await library.homeModel.resumed(
                underWay: library.savedUnderWay, isHere: { !library.savedCopies(of: $0).isEmpty })
        else { return await library.homeModel.whyNothingResumes() }
        await library.play(first)
        return String(localized: "Playing \(TitleMatch(first.copies[0]).name).")
    }
}
