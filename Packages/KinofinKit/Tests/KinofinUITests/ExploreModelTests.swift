import SwiftUI
import Testing

@testable import KinofinUI

/// "Because You Watched" grey, then the title in the label colour.
@Test func becauseYouWatchedLabel() {
    let label = ExploreView.becauseLabel("Catch Me If You Can")
    #expect(String(label.characters) == "Because You Watched Catch Me If You Can")
    #expect(label.runs.count == 2)
    #expect(label.runs.first?.foregroundColor == .secondary)
    #expect(label.runs.dropFirst().first?.foregroundColor == nil)
}
