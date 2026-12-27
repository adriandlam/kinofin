#if os(iOS)
import SwiftUI

extension EnvironmentValues {
    /// The stack's namespace for the zoom from a tile to the page it opens; nil outside a stack that has one.
    @Entry var titleZoom: Namespace.ID? = nil
    /// Set on a page that grew out of Home's spotlight, whose Play sits where the page's does.
    @Entry var playWidths: PlayWidths? = nil
}

/// The spotlight's Play and the title page's, one button to the eye: whichever arrives starts at the other's width, then
/// takes its own (owner, 2026-12-19). Not observed: it's read as a page opens or closes, and written on every frame of
/// the growth, which mustn't redraw Home.
@MainActor final class PlayWidths {
    var spotlight: CGFloat?
    var page: CGFloat?
}

/// A page to push and the tile it grows out of, as one value. As two, the push read the second as it was when the page
/// behind was last drawn: the first page opened from a grid slid in from the side, and was made anew, empty, at the
/// next draw.
struct ZoomPush<Page: Hashable>: Hashable {
    let page: Page
    var zoom: String? = nil
}

/// A navigation stack's zoom: the tiles on its pages and the title pages they open share one namespace.
private struct TitleZoomScope: ViewModifier {
    @Namespace private var zoom
    func body(content: Content) -> some View { content.environment(\.titleZoom, zoom) }
}

private struct ZoomSource: ViewModifier {
    let id: String?
    let cornerRadius: CGFloat
    @Environment(\.titleZoom) private var zoom
    func body(content: Content) -> some View {
        if let zoom, let id {
            // The page grows from the tile's own rounded shape.
            // A square source isn't clipped: the spotlight's artwork draws past its page while swiping.
            if cornerRadius > 0 {
                content.matchedTransitionSource(id: id, in: zoom) { $0.clipShape(.rect(cornerRadius: cornerRadius)) }
            } else {
                content.matchedTransitionSource(id: id, in: zoom)
            }
        } else { content }
    }
}

private struct ZoomDestination: ViewModifier {
    /// As it was pushed. The id a page is given can change while it is open, and the other branch below is another
    /// page: Try Again blanked a title's page and loaded it from nothing.
    @State private var id: String?
    @Environment(\.titleZoom) private var zoom
    init(id: String?) { _id = State(initialValue: id) }
    func body(content: Content) -> some View {
        if let zoom, let id { content.navigationTransition(.zoom(sourceID: id, in: zoom)) } else { content }
    }
}

extension View {
    /// Around a navigation stack: its tiles can zoom into what they open.
    func titleZoomScope() -> some View { modifier(TitleZoomScope()) }
    /// A tile, hero or artwork the page it opens grows out of. `id` is unique on the stack's pages; nil, it's no source.
    func zoomSource(_ id: String?, cornerRadius: CGFloat = 0) -> some View { modifier(ZoomSource(id: id, cornerRadius: cornerRadius)) }
    /// A pushed page that grows out of the tile with this `id` (and shrinks back into it); nil pushes as usual.
    func zoomDestination(_ id: String?) -> some View { modifier(ZoomDestination(id: id)) }
}
#endif
