import CoreGraphics
import Testing

@testable import KinofinModels

/// The parts as an iPhone 17 Pro's bar has them, the same on iOS 26 and iOS 27.
@Suite struct TabBarPartsTests {
    private let window = CGSize(width: 402, height: 874)
    private let button = CGRect(x: 319, y: 791, width: 62, height: 62)
    private let tabs = CGRect(x: 21, y: 791, width: 290, height: 62)
    private let folded = CGRect(x: 28, y: 798, width: 48, height: 48)
    /// Stands at the edge while the bar changes.
    private let helper = CGRect(x: 0, y: 791, width: 100, height: 100)
    private let field = CGRect(x: 84, y: 798, width: 290, height: 48)

    @Test func theOpenBarHasNoRoomForAField() {
        let bar = TabBarParts([button, tabs], in: window)
        #expect(bar?.shape == .open)
        #expect(bar?.button == button)
        #expect(bar?.field == nil)
    }

    @Test func theFieldRunsFromTheFoldedTabToTheButtonsFarSide() {
        let bar = TabBarParts([folded, button], in: window)
        #expect(bar?.shape == .folded)
        #expect(bar?.field == field)
        #expect(bar?.smallButton == CGRect(x: 326, y: 798, width: 48, height: 48))
    }

    @Test func whileItChangesTheBarShowsBoth() {
        let bar = TabBarParts([folded, button, tabs, helper], in: window)
        #expect(bar?.shape == .changing)
        #expect(bar?.button == button)
        #expect(bar?.field == field)
    }

    @Test func aBarItDoesNotKnowIsLeftAlone() {
        #expect(TabBarParts([], in: window) == nil)
        #expect(TabBarParts([tabs], in: window) == nil)
        #expect(TabBarParts([button], in: window) == nil)
        #expect(TabBarParts([button, tabs].map { $0.offsetBy(dx: 0, dy: 100) }, in: window) == nil)
    }
}
