#if os(iOS)
import SwiftUI
import UIKit

extension View {
    /// Popovers are anchored to their invoking controls in a regular iPad content area. `idealHeight`: the popover's,
    /// for a List, which has no height of its own; nil for content that knows its height (`fittedSheet`).
    @ViewBuilder func touchOptions<Options: View>(
        isPresented: Binding<Bool>, idealWidth: CGFloat = 360, idealHeight: CGFloat? = nil, @ViewBuilder content: @escaping () -> Options
    ) -> some View {
        modifier(TouchOptions(isPresented: isPresented, idealWidth: idealWidth, idealHeight: idealHeight, options: content))
    }
}

extension View {
    /// The sheet's standard Close, left out when `touchOptions` shows it as an iPad popover.
    func touchOptionsClose(_ action: @escaping () -> Void) -> some View { modifier(TouchOptionsClose(action: action)) }
}

private struct TouchOptionsClose: ViewModifier {
    @Environment(\.touchOptionsIsPopover) private var inPopover
    let action: () -> Void
    func body(content: Content) -> some View {
        content.toolbar { if !inPopover { ToolbarItem(placement: .cancellationAction) { Button(role: .close, action: action) } } }
    }
}

extension EnvironmentValues {
    /// True inside an iPad popover from `touchOptions`; a sheet keeps its Close.
    @Entry var touchOptionsIsPopover = false
    /// True inside the Now Playing inspector: its column is compact, and the window it's in is wide.
    @Entry var inInspector = false
}

private struct TouchOptions<Options: View>: ViewModifier {
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.inInspector) private var inInspector
    /// Both sizes are counted at the usual text size. The system keeps a popover's height on the screen.
    @ScaledMetric private var textScale: CGFloat = 1
    let isPresented: Binding<Bool>
    let idealWidth: CGFloat
    let idealHeight: CGFloat?
    @ViewBuilder let options: () -> Options

    func body(content: Content) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            let wide = PadLayout.wide(width) || inInspector
            content.popover(isPresented: isPresented) {
                options()
                    // A popover closes with a tap outside: no Close in it (HIG popovers). Read from the presenter's
                    // width, since a popover's own content is always compact.
                    .environment(\.touchOptionsIsPopover, wide)
                    .frame(
                        idealWidth: wide ? max(idealWidth, min(540, idealWidth * textScale)) : nil,
                        idealHeight: wide ? idealHeight.map { $0 * max(1, textScale) } : nil
                    )
                    .presentationCompactAdaptation(.sheet)
                    // Solid, as Settings' grouped lists are: clear glass over bright artwork took the grey text below
                    // 3:1 and tinted the rows (accessibility: contrast).
                    .presentationBackground(Color(.systemGroupedBackground))
            }
        } else {
            content.sheet(isPresented: isPresented, content: options)
        }
    }
}
#endif
