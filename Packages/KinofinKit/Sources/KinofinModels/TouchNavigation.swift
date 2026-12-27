import Foundation

/// The tabs shared by iPhone and iPad.
public enum TouchNavigation: Hashable, Sendable {
    case home, library, downloads, search

    public enum Destination: Hashable, Sendable {
        case tab(TouchNavigation), libraryRow(LibraryLink.Kind)
    }

    public static func goDestinations(library: [LibraryLink.Kind]) -> [Destination] {
        [.tab(.home), .tab(.library)] + library.map(Destination.libraryRow) + [.tab(.downloads)]
    }
}

public enum TouchWindowLayout {
    /// Scale the artwork with the detail column while reserving room for Dynamic Type.
    public static func homeHeroHeight(width: CGFloat, scaledHeight: CGFloat) -> CGFloat {
        min(max(width * 0.7, scaledHeight * 0.72), scaledHeight * 0.9)
    }

    /// Leave space to browse comfortably beside the 300 pt inspector.
    public static func showsNowPlayingInspector(regular: Bool, width: Double) -> Bool {
        regular && width >= 1_000
    }
}
