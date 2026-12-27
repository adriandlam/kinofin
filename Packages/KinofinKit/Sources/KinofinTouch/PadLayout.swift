#if os(iOS)
import SwiftUI
import UIKit

/// The iPad's wide layouts: the inspector, wider grids and pages. Only in regular width, and
/// only on an iPad: a large iPhone turned sideways is regular too, and keeps the phone's layout.
enum PadLayout {
    @MainActor static func wide(_ width: UserInterfaceSizeClass?) -> Bool {
        width == .regular && UIDevice.current.userInterfaceIdiom == .pad
    }
}

extension View {
    /// A page's sides: the scene's padding, except on the iPad's wide layout, where the bar sets its large title 20 pt
    /// in and the scene's 16 left the content about 4 pt short of it. Every page's, or it shifts from one to the next.
    func browseMargins() -> some View { modifier(BrowseMargins()) }

    /// How a browse page opened from another shows its title: `mode`, except on the iPad's wide layout, where it stays
    /// small. There iPadOS opens the page with the small title in a row under the tab bar, and a large one only came
    /// out after a scroll, pushing the posters down (iPadOS 26.5).
    func browseTitle(_ mode: NavigationBarItem.TitleDisplayMode = .automatic) -> some View { modifier(BrowseTitle(mode: mode)) }

    /// The line under a browse page's title once that is small. Not `navigationSubtitle`, which is under the large one
    /// too: a page that has it as it opens starts with the small title (iOS 27.2).
    func browseSubtitle(_ text: String) -> some View {
        toolbar {
            if !text.isEmpty {
                ToolbarItem(placement: .subtitle) { Text(text).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}

private struct BrowseTitle: ViewModifier {
    let mode: NavigationBarItem.TitleDisplayMode
    @Environment(\.horizontalSizeClass) private var width
    func body(content: Content) -> some View {
        content.navigationBarTitleDisplayMode(PadLayout.wide(width) ? .inline : mode)
    }
}

private struct BrowseMargins: ViewModifier {
    @Environment(\.horizontalSizeClass) private var width
    func body(content: Content) -> some View {
        if PadLayout.wide(width) {
            content.safeAreaPadding(.horizontal, 20)
        } else {
            content.scenePadding(.horizontal)
        }
    }
}
#endif
