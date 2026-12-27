import Foundation
import KinofinKit

/// Which server's copy to use when more than one has a title.
public enum CopyRule {
    public static let best = Preferences.Default.copyRule
    public static let automatic = Preferences.Default.playFrom
    public static let bufferWarning = "May buffer from here"

    /// The server whose copy plays first; nil is The Best Copy.
    public static func preferred(_ stored: String) -> String? { stored == best ? nil : stored }
    public static func playFrom(_ prefs: Preferences = .shared) -> String { prefs.savedPlayFrom }
    public static func playFromServer(_ prefs: Preferences = .shared) -> String? { playFromServer(playFrom(prefs)) }
    public static func playFromServer(_ stored: String) -> String? { stored == automatic ? nil : preferred(stored) }
    /// The same for a title opened from the library of one `server`: from there, while that is among `servers`, those it
    /// can play from. Else as Settings say, and so when only another server's copy is here (`saved`, whose are): a
    /// downloaded title plays from its file.
    public static func playFrom(_ prefs: Preferences = .shared, openedFrom server: String?, among servers: some Sequence<String>,
        saved: Set<String>) -> String {
        guard let server, servers.contains(server), saved.isEmpty || saved.contains(server) else { return playFrom(prefs) }
        return server
    }

    /// An explicit pick wins. Automatic ranks by smooth playback when measurements are available.
    public static func playbackCopy(
        _ copies: [PlayableCopy], explicit: PlayableCopy? = nil, display: DisplayCapabilities, unreachable: Set<String>,
        setting: String, speeds: [String: Int], remembered: [String: Int], local: Set<String> = []
    ) -> PlayableCopy? {
        if let explicit { return listed(explicit, in: copies) }
        let mode: CopyChoice.Mode = setting == automatic && !speeds.isEmpty ? .automatic(speeds: speeds, local: local) : .bestPicture
        return CopyChoice.defaultCopy(copies, display: display, unreachable: unreachable, prefer: playFromServer(setting), mode: mode) {
            fits($0, rate: remembered[$0.serverID])
        }
    }

    /// What a Play of `title` waits for before the other servers get `PageBuilder.patience`: the copy picked, whichever
    /// server it is on; else one that plays, from the server Play From names when the title has one there.
    public static func enough(
        for title: MergedItem, explicit: PlayableCopy? = nil, setting: String, down: Set<String>
    ) -> @Sendable (ItemCopy) -> Bool {
        let named = title.copies.map(\.serverID).first { $0 == playFromServer(setting) && !down.contains($0) }
        return { copy in
            if let explicit { return explicit.serverID == copy.serverID && explicit.itemID == copy.item.id }
            return PageBuilder.plays(copy) && (named == nil || named == copy.serverID)
        }
    }

    public static func listed(_ picked: PlayableCopy, in copies: [PlayableCopy]) -> PlayableCopy {
        copies.first { $0 == picked } ?? copies.first { $0.id == picked.id } ?? picked
    }

    public static func fits(_ copy: PlayableCopy, rate: Int?) -> Bool {
        guard let rate, let bitrate = copy.source.bitrate else { return true }
        return bitrate <= LinkSpeed.budget(rate)
    }

    /// A question only once there's a second server.
    public static func shown(servers: Int) -> Bool { servers > 1 }

    /// The Mac's choices in its order, The Best Copy first, then each server once.
    public static func options(servers: [(id: String, name: String)]) -> [(tag: String, title: String)] {
        var seen = Set<String>()
        return [(best, "The Best Copy")] + servers.filter { seen.insert($0.id).inserted }.map { ($0.id, $0.name) }
    }

    public static func playFromOptions(servers: [(id: String, name: String)]) -> [(tag: String, title: String)] {
        [(automatic, "Automatic"), (best, "Best Picture")] + Array(options(servers: servers).dropFirst())
    }

    /// The section's header, in the phone's title case.
    public static func header(servers: Int) -> String {
        servers == 2 ? "When a Title Is on Both Servers" : "When a Title Is on More Than One Server"
    }

    public static func footer(_ idiom: DeviceIdiom) -> String {
        "The Best Copy plays the highest quality \(idiom == .pad ? "your iPad" : "your iPhone") can play as is."
    }

    /// An explicit server preference can narrow a Mac download; Automatic keeps the existing copy menu.
    public static func downloadCopies(_ copies: [PlayableCopy], prefer: String?, down: Set<String>) -> [PlayableCopy] {
        guard let prefer, !down.contains(prefer) else { return copies }
        let preferred = copies.filter { $0.serverID == prefer }
        return preferred.isEmpty ? copies : preferred
    }

    /// What Download adds while none of the title's servers answers: the copy picked on its page, else the one Play
    /// would take, by the details kept on this device. A list's record says neither how large the file is nor of what
    /// kind: there is nothing to add by it. `excluding`: servers that let this person download nothing, or no longer
    /// know them.
    @MainActor public static func queued(
        _ item: MergedItem, picked: PlayableCopy? = nil, saved: SavedTitles?, names: [String: String],
        display: DisplayCapabilities, excluding: Set<String>, prefer: String?
    ) -> (item: BaseItem, copy: PlayableCopy)? {
        // Its page has them already.
        let isPage = item.copies.contains { $0.item.mediaSources?.isEmpty == false }
        let known = isPage ? item.copies : saved?.details(item) ?? []
        let copies = PageRules.copies(known.map { ($0.serverID, $0.item) }, names: names).filter {
            names[$0.serverID] != nil && !excluding.contains($0.serverID)
                && ($0.source.size ?? 0) > 0 && $0.source.container?.isEmpty == false
        }
        guard
            let copy = copies.first(where: { $0.id == picked?.id })
                ?? CopyChoice.defaultCopy(copies, display: display, unreachable: [], prefer: prefer),
            let item = known.first(where: { $0.serverID == copy.serverID && $0.item.id == copy.itemID })?.item
        else { return nil }
        return (item, copy)
    }

    /// The server a page's download comes from: the copy picked on the page, else the preferred server's when it has the
    /// title and answers, else the first that answers.
    public static func downloadServer(_ item: MergedItem, picked: String?, prefer: String?, down: Set<String>) -> String {
        if let picked { return picked }
        return ordered(item.copies, prefer: prefer).first { !down.contains($0.serverID) }?.serverID ?? item.copies.first?.serverID ?? ""
    }

    /// The copy a Shortcut or Siri opens: the first on a server that answers, else the first.
    public static func reachable(_ item: MergedItem, down: Set<String>) -> ItemCopy? {
        item.copies.first { !down.contains($0.serverID) } ?? item.copies.first
    }

    /// The copies in the order they're tried (a tile menu's Download): the preferred server's first, the rest as they were.
    public static func ordered(_ copies: [ItemCopy], prefer: String?) -> [ItemCopy] {
        copies.filter { $0.serverID == prefer } + copies.filter { $0.serverID != prefer }
    }
}
