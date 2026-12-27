import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

@Suite struct LibrarySidebarTests {
    @Test func sharesThreeLibraryGroupsAndDestinations() {
        let rows = LibraryLink.Group.allCases.map { $0.rows(hasSeerr: true, hasTrakt: true) }
        #expect(
            rows == [[.discover], [.movies, .shows, .collections, .genres], [.watchlist, .favorites, .playlists]])
        #expect(LibraryDestination.link(.discover) == .discover)
        #expect(LibraryDestination.link(.genres) == .genres)
        #expect(LibraryDestination.link(.watchlist) == .watchlist)
    }

    @Test func unavailableOrHiddenRowsStayOut() {
        #expect(LibraryLink.Group.discovery.rows(hasSeerr: false, hasTrakt: true, order: ["discover"]).isEmpty)
        #expect(LibraryLink.Group.discovery.rows(hasSeerr: true, hasTrakt: true, hidden: ["discover"]).isEmpty)
        #expect(
            LibraryLink.Group.personal.rows(hasSeerr: true, hasTrakt: false, order: ["watchlist"]) == [
                .favorites, .playlists,
            ])
        #expect(
            LibraryLink.Group.personal.rows(hasSeerr: false, hasTrakt: true, hidden: ["favorites"]) == [
                .watchlist, .playlists,
            ])
        #expect(
            LibraryLink.Group.personal.rows(hasSeerr: false, hasTrakt: true, hidden: ["watchlist"]) == [
                .favorites, .playlists,
            ])
    }

    @Test func oldOrderIgnoresRemovedKeysAndKeepsUnnamedRowsInDefaultOrder() {
        let saved = ["requests", "playlists", "traktLists", "shows", "collections", "favorites"]
        let rows = LibraryLink.Group.allCases.map { $0.rows(hasSeerr: true, hasTrakt: true, order: saved) }
        #expect(
            rows == [[.discover], [.shows, .collections, .movies, .genres], [.playlists, .favorites, .watchlist]])
    }

    @Test func moveKeepsExcludedRowsInTheirSlots() {
        let group = LibraryLink.Group.personal
        let previous = ["movies", "requests", "favorites"]
        let saved = LibraryLink.moving([.favorites, .playlists], in: group, from: [1], to: 0, saved: previous)
        #expect(saved == ["movies", "requests", "playlists", "watchlist", "favorites"])
        #expect(group.rows(hasSeerr: true, hasTrakt: true, order: saved) == [.playlists, .watchlist, .favorites])
    }

    @MainActor @Test func orderAndVisibilityArePerPersonAndReadTheLegacyOrder() throws {
        let suite = "kinofin-tests-sidebar-\(UUID().uuidString)"
        let defaults = try #require(testDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = Preferences(defaults: defaults)
        preferences.sidebarOrder = ["requests", "shows"]
        let library = TouchBrowsePreferences(defaults: defaults)

        library.select("Alex")
        #expect(library.sidebarOrder == ["requests", "shows"])
        library.setSidebarOrder(["genres", "movies"])
        library.setHiddenSidebarRows(["favorites"])
        library.select("Robin")
        #expect(library.sidebarOrder == ["requests", "shows"] && library.hiddenSidebarRows.isEmpty)
        library.select("Alex")
        #expect(library.sidebarOrder == ["genres", "movies"] && library.hiddenSidebarRows == ["favorites"])
        #expect(preferences.sidebarOrder(for: "Alex") == ["genres", "movies"])
        #expect(preferences.hiddenSidebarRows(for: "Alex") == ["favorites"])
    }
}
