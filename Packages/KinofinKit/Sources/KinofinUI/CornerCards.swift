import KinofinModels
import SwiftUI

/// What one corner card says: a symbol, a title, a detail line and at most one action, with Share Diagnostics beside it
/// when that has failed before.
struct CornerCard: Identifiable, Equatable {
    struct Action {
        let label: String
        let run: @MainActor () -> Void
    }

    let id = UUID()
    var symbol = "checkmark.circle.fill"
    var symbolColor: Color = .green
    var title: String
    var detail = ""
    var action: Action?
    var sharesDiagnostics = false
    /// Once it has left the corner however it left: closed, timed out, pushed out by newer ones, or after its action.
    var closed: (@MainActor () -> Void)?

    static func == (a: CornerCard, b: CornerCard) -> Bool { a.id == b.id }
}

/// The cards at the window's bottom trailing corner, newest at the bottom, three at most (Loupe's).
@MainActor @Observable final class CornerCards {
    private(set) var cards: [CornerCard] = [] {
        didSet { for card in oldValue where !cards.contains(card) { card.closed?() } }
    }

    func show(_ card: CornerCard) {
        // The same news again replaces the card already saying it.
        cards.removeAll { $0.title == card.title && $0.detail == card.detail }
        cards.append(card)
        if cards.count > 3 { cards.removeFirst(cards.count - 3) }
    }

    func dismiss(_ card: CornerCard) {
        cards.removeAll { $0.id == card.id }
    }
}

struct CornerCardsView: View {
    let cards: CornerCards
    var diagnostics: @MainActor () async -> String = { "" }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            ForEach(cards.cards) { card in
                CardRow(card: card, diagnostics: diagnostics) { cards.dismiss(card) }
                    .transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : Motion.cardRise)))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .animation(Motion.card(reduceMotion: reduceMotion), value: cards.cards)
    }
}

private struct CardRow: View {
    let card: CornerCard
    let diagnostics: @MainActor () async -> String
    let close: () -> Void
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            HStack(spacing: 10) {
                CardLabel(title: card.title, detail: card.detail) {
                    DoneSymbol(name: card.symbol, style: card.symbolColor)
                }
                Spacer(minLength: 0)
                if !card.sharesDiagnostics { action }
            }
            // Two buttons leave the words no room beside them.
            if card.sharesDiagnostics {
                HStack(spacing: 8) {
                    ShareDiagnosticsButton(make: diagnostics)
                    action
                }
            }
        }
        .controlSize(.small)
        .modifier(CornerCardStyle(hovering: $hovering, stays: card.sharesDiagnostics, close: close))
        // Gone by itself after 6 s, not while the pointer is on it. Not with a report to share either: the menu it is
        // shared from opens outside the card, and would go with it.
        .closesItself(after: .seconds(6), when: !card.sharesDiagnostics, hovering: $hovering, close: close)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(card.title)
        .onAppear { AccessibilityNotification.Announcement(card.title).post() }
    }

    @ViewBuilder private var action: some View {
        if let action = card.action {
            Button(action.label) {
                action.run()
                close()
            }
        }
    }
}

extension EnvironmentValues {
    /// Makes the report wherever a server is added: in the window, in its sheet and in Settings.
    @Entry var diagnostics: @MainActor () async -> String = { "" }
}

/// The iPhone's Share Diagnostics…, a spinner in the words' place until the report is made.
struct ShareDiagnosticsButton: View {
    let make: @MainActor () async -> String
    @State private var report: String?

    var body: some View {
        ShareLink(item: report ?? "", preview: SharePreview(DiagnosticsReport.name)) {
            Text(DiagnosticsReport.share).opacity(report == nil ? 0 : 1)
                .overlay { if report == nil { ProgressView().controlSize(.small) } }
        }
        .disabled(report == nil)
        // The words are hidden while it is made.
        .accessibilityLabel(DiagnosticsReport.share)
        .task { report = await make() }
    }
}
