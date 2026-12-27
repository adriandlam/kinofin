import AppKit
import SwiftUI
import Testing

@testable import KinofinUI

/// The Playback menu's Chapters: each by name with its start, the one playing checked. That one picked again goes back
/// to its start.
@MainActor @Test func theChaptersMenuGoesToAChapterByName() throws {
    // A menu sends its rows' actions through it.
    _ = NSApplication.shared
    var done: [PlayerAction] = []
    func menu(_ chapters: [(start: Double, name: String)]) throws -> NSMenuItem {
        let focus = PlayerFocus(
            playing: true, step: 10, bigStep: 30, chapterList: chapters, currentChapter: 1, perform: { done.append($0) })
        let menu = NSHostingMenu(rootView: ChaptersMenu(player: focus))
        menu.update()
        return try #require(menu.items.first)
    }
    let chapters = try menu([(0, "Low Tide"), (610, "The Keeper"), (3_700, "Morning")])
    let list = try #require(chapters.submenu)
    list.update()
    #expect(chapters.title == "Chapters" && list.items.map(\.title) == ["Low Tide", "The Keeper", "Morning"])
    #expect(list.items.map(\.state) == [.off, .on, .off])
    #expect(list.items.map(\.badge?.stringValue) == ["0:00", "10:10", "1:01:40"])
    list.performActionForItem(at: 1)
    #expect(done == [.to(610)])
    let none = try menu([])
    #expect(none.title == "Chapters" && none.submenu == nil && !none.isEnabled)
}
