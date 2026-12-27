#if os(iOS)
import CoreSpotlight
import Foundation
import KinofinKit
import KinofinModels
import UIKit
import UniformTypeIdentifiers

@MainActor public final class TouchSpotlight {
    /// What there is to find, as the app holds it: gathered on the main thread, made into titles off it. A thousand of
    /// them held that thread for up to a fifth of a second, while a person scrolled.
    private struct Update: Sendable {
        let scope: [String]
        let lists: [[MergedItem]]
        let inventory: [String: Set<String>]
        let visibility: LibraryVisibility
        let users: [String: String]
        let downloads: [(id: String, manifest: DownloadManifest)]
        let servers: [SignedInServer]
        let store: DownloadStore
        /// All there is: Home and the saved lists are in.
        let whole: Bool
    }
    private struct Changes: Sendable {
        let removed: [String], changed: [SpotlightTitle], localIDs: Set<String>
    }
    private nonisolated static let file = ApplicationData.directory.appending(path: "search.json")

    private let index = CSSearchableIndex(name: "KinofinTitles", protectionClass: .completeUntilFirstUserAuthentication)
    private var requestedScope: [String]?
    private var resetRequested = false
    /// What the index holds. nil until the first update after a launch has seen what the last launch left.
    private var indexed: SpotlightIndexed?
    private var pending: Update?
    private var processing = false

    public init() {}

    /// `visibility`: Settings' hidden libraries, kept out of system search as out of the app's own lists.
    public func update(enabled: Bool, accounts: [SignedInServer], home: HomeSnapshot?,
        library: LibraryBrowseModel, downloads: TouchDownloads, visibility: LibraryVisibility = LibraryVisibility()) {
        let scope = enabled ? GridRules.accountIDs(accounts) : []
        let users = Self.users(accounts)
        let homeLists = home.map { [$0.hero, $0.continueWatching, $0.nextUp, $0.recentMovies, $0.recentShows] } ?? []
        let matchingLibrary = !scope.isEmpty && GridRules.accountIDs(library.servers) == scope
        if let requestedScope, requestedScope != scope { resetRequested = true }
        requestedScope = scope
        pending = Update(scope: scope, lists: homeLists + (matchingLibrary ? library.spotlightLists : []),
            inventory: matchingLibrary ? library.spotlightInventory : [:], visibility: visibility, users: users,
            downloads: downloads.finished(ownedBy: users).map { ($0.id, $0.manifest) }, servers: accounts,
            store: downloads.store,
            whole: home != nil && matchingLibrary && library.savedListsRead)
        guard !processing else { return }
        processing = true
        Task { await applyPendingUpdates() }
    }

    public static func users(_ accounts: [SignedInServer]) -> [String: String] {
        Dictionary(accounts.compactMap { server in server.client.userID.map { (server.id, $0) } },
            uniquingKeysWith: { first, _ in first })
    }

    private func applyPendingUpdates() async {
        defer { processing = false }
        while let update = pending {
            pending = nil
            do {
                if indexed == nil, !resetRequested {
                    indexed = await Self.left(token: await token(), scope: update.scope)
                    if indexed == nil { resetRequested = true }
                }
                if resetRequested {
                    resetRequested = false
                    try? FileManager.default.removeItem(at: Self.file)
                    do { try await index.deleteAllSearchableItems() }
                    catch { resetRequested = true; throw error }
                    indexed = SpotlightIndexed(scope: update.scope)
                }
                guard !resetRequested, !update.scope.isEmpty, let before = indexed else { continue }
                let looks = before.looksForCovers()
                let made = await Self.changes(update, since: before, covers: looks)
                if resetRequested { continue }
                if looks { indexed?.looked = .now }
                if !made.removed.isEmpty {
                    try await send([], removing: made.removed)
                    indexed?.removed(made.removed)
                }
                let changed = made.changed
                for offset in stride(from: 0, to: changed.count, by: 100) {
                    if resetRequested { break }
                    var items: [CSSearchableItem] = [], sent: [(SpotlightTitle, cover: Bool)] = []
                    for entry in changed[offset..<min(offset + 100, changed.count)] {
                        if resetRequested { break }
                        let item = await Self.searchable(entry, update: update, localIDs: made.localIDs)
                        let cover = item.attributeSet.thumbnailData != nil
                        if before.needs(entry, cover: cover) { items.append(item); sent.append((entry, cover)) }
                    }
                    if resetRequested { break }
                    if !items.isEmpty { try await send(items) }
                    for (entry, cover) in sent { indexed?.sent(entry, cover: cover) }
                }
                if !resetRequested, indexed != before, let indexed { await Self.save(indexed) }
            } catch {
                // Leave the last applied state intact so the next source refresh retries the update.
            }
        }
    }

    /// With a new token each time: should the app end before the file of what was sent is written, the two don't match,
    /// and the next launch sends all.
    private func send(_ items: [CSSearchableItem], removing removed: [String] = []) async throws {
        let token = UUID().uuidString
        index.beginBatch()
        if !removed.isEmpty { index.deleteSearchableItems(withIdentifiers: removed, completionHandler: nil) }
        if !items.isEmpty { index.indexSearchableItems(items, completionHandler: nil) }
        try await index.endBatch(withClientState: Data(token.utf8))
        indexed?.token = token
    }
    private func token() async -> Data? {
        await withCheckedContinuation { found in
            index.fetchLastClientState { state, _ in found.resume(returning: state) }
        }
    }
    @concurrent private nonisolated static func left(token: Data?, scope: [String]) async -> SpotlightIndexed? {
        SpotlightIndexed.left(in: file, token: token, scope: scope)
    }
    @concurrent private nonisolated static func save(_ indexed: SpotlightIndexed) async { indexed.save(in: file) }

    @concurrent private nonisolated static func changes(_ update: Update, since indexed: SpotlightIndexed, covers: Bool)
        async -> Changes
    {
        let local = update.downloads.compactMap { row -> MergedItem? in
            guard let item = update.store.item(for: row.manifest) else { return nil }
            return MergedItem(id: row.id, copies: [ItemCopy(serverID: row.manifest.serverID, item: item)])
        }
        let entries = SpotlightTitle.entries(update.lists, users: update.users, inventory: update.inventory,
            local: local, visibility: update.visibility)
        let changes = indexed.changes(to: entries, whole: update.whole, covers: covers)
        return Changes(
            removed: changes.gone, changed: changes.wanted,
            localIDs: Set(local.flatMap(\.copies).map(SpotlightTitle.copyID)))
    }

    /// One at a time, not a hundred: a reset is asked about after each, and the last person's titles go at once.
    @concurrent private nonisolated static func searchable(_ entry: SpotlightTitle, update: Update,
        localIDs: Set<String>) async -> sending CSSearchableItem {
        let attributes = CSSearchableItemAttributeSet(contentType: .audiovisualContent)
        attributes.title = entry.title
        attributes.displayName = entry.title
        let details = [entry.year.map(String.init), entry.kind, entry.overview].compactMap { $0 }
        attributes.contentDescription = details.joined(separator: ", ")
        attributes.keywords = [entry.kind, entry.year.map(String.init)].compactMap { $0 }
        if let server = update.servers.first(where: { $0.id == entry.copy.serverID }) {
            let local = localIDs.contains(SpotlightTitle.copyID(entry.copy))
            // 800: a film's picture that is no poster (`HomeWords.cover`). Not an episode's, a frame that can spoil it.
            for width in PictureSize.coverWidths + [720] + (entry.copy.item.type == .episode ? [] : [800]) {
                for poster in entry.posters(width: width) {
                    let request = URLRequest(url: poster.url(baseURL: server.client.baseURL))
                    guard let key = TouchPictures.name(request) else { continue }
                    let cached = await TouchPictures.cache.data(named: key) ?? (local ? update.store.image(poster) : nil)
                    guard let cached, let image = await ImageDecoder.decode(cached, maxPixel: 160) else { continue }
                    attributes.thumbnailData = UIImage(cgImage: image).jpegData(compressionQuality: 0.8)
                    break
                }
                if attributes.thumbnailData != nil { break }
            }
        }
        return CSSearchableItem(uniqueIdentifier: entry.id, domainIdentifier: "KinofinTitles", attributeSet: attributes)
    }
}
#endif
