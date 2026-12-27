import Testing

@testable import KinofinUI

@MainActor @Test func cardsCapAtThree() {
    let cards = CornerCards()
    for n in 1...4 { cards.show(CornerCard(title: "Card \(n)")) }
    #expect(cards.cards.map(\.title) == ["Card 2", "Card 3", "Card 4"])
    cards.dismiss(cards.cards[0])
    #expect(cards.cards.map(\.title) == ["Card 3", "Card 4"])
}

@MainActor @Test func cardRenders() throws {
    let cards = CornerCards()
    cards.show(CornerCard(symbol: "checkmark.circle.fill", title: "Marked as Watched", detail: "The Long Voyage", action: .init(label: "Undo", run: {})))
    let card = CornerCardsView(cards: cards).frame(width: 360, height: 120)
    let rep = try renderWithHostingView(card.environment(\.colorScheme, .dark), name: "corner-card", appearance: .darkAqua)
    #expect(hasContent(rep))
}

/// The same card again (Play pressed three times on a title that can't play) replaces the one showing instead of
/// stacking copies of it (2026-12-01).
@MainActor @Test func sameCardShowsOnce() {
    let cards = CornerCards()
    for _ in 1...3 { cards.show(CornerCard(title: "Can’t Play The Other Guys", detail: "No copy of it can be played on this Mac.")) }
    cards.show(CornerCard(title: "Requested", detail: "Signal Hill"))
    #expect(cards.cards.map(\.title) == ["Can’t Play The Other Guys", "Requested"])
}
