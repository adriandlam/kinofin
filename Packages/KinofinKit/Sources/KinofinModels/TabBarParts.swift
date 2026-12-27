import CoreGraphics

/// The iPhone's tab bar, read from where its parts stand. SwiftUI says neither when the bar folds nor where its buttons
/// are, and Search stretches into a field beside the folded tab (owner, 2026-12-23).
public struct TabBarParts: Equatable, Sendable {
    /// For most of a second after a change the bar shows both its old tabs and its new ones.
    public enum Shape: Sendable { case open, folded, changing }

    public let shape: Shape
    /// The round Search button, apart from the tabs.
    public let button: CGRect
    /// The same button as it is beside the folded tab.
    public let smallButton: CGRect?
    /// The room from the folded tab to that button's far side.
    public let field: CGRect?

    /// From the parts that show. Nil when they aren't a bar this knows: the system's own button then stays as it is.
    public init?(_ parts: [CGRect], in window: CGSize) {
        // At the very edge stands a helper of the system's, not a button; below the screen, a bar put away.
        let parts = parts.filter { $0.height > 40 && $0.minX > 0 && $0.maxY <= window.height }
        let tabs = parts.filter { $0.minX < window.width / 2 }
        guard let button = parts.last(where: { $0.minX > window.width / 2 && $0.width < 80 }), !tabs.isEmpty else {
            return nil
        }
        let small = tabs.first { $0.width < 80 }
        shape = small == nil ? .open : tabs.contains { $0.width >= 80 } ? .changing : .folded
        self.button = button
        smallButton = small.map {
            CGRect(x: button.midX - $0.height / 2, y: $0.minY, width: $0.height, height: $0.height)
        }
        field = small.flatMap { tab in
            let start = tab.maxX + 8
            let end = button.midX + tab.height / 2
            // Shorter than this its words say nothing.
            return end - start < 160 ? nil : CGRect(x: start, y: tab.minY, width: end - start, height: tab.height)
        }
    }
}
