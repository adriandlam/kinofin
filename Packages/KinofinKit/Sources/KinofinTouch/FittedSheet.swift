#if os(iOS)
import SwiftUI

/// Sheets as tall as what they hold, up to the full screen, where their list scrolls (owner, 2026-12-13).
/// `.fittedSheet()` on the sheet, `.fitsSheet()` on its List or Form, which reports the height it needs.
extension View {
    func fittedSheet() -> some View { modifier(FittedSheet()) }
    func fitsSheet() -> some View { modifier(FitsSheet()) }
}

extension EnvironmentValues {
    @Entry var sheetHeight: Binding<CGFloat>? = nil
}

private struct FittedSheet: ViewModifier {
    @State private var height: CGFloat = 0
    /// Half height for the moment before the list is measured.
    @State private var detents: Set<PresentationDetent> = [.medium]
    @State private var detent = PresentationDetent.medium
    func body(content: Content) -> some View {
        content
            // In an iPad popover, which takes its content's own height (`touchOptions` without one).
            .frame(idealHeight: height > 0 ? height : 460)
            .environment(\.sheetHeight, $height)
            .presentationDetents(detents, selection: $detent)
            .presentationDragIndicator(.visible)
            // A sheet given another height jumps there. One that knows both goes smoothly from the first to the second,
            // so the new one is added, then chosen, and the old one goes once the sheet has arrived.
            .task(id: height) {
                guard height > 0 else { return }
                let next = PresentationDetent.height(height)
                if detent != .medium {
                    detents.insert(next)
                    do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
                    detent = next
                    do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                }
                (detents, detent) = ([next], next)
            }
    }
}

private struct FitsSheet: ViewModifier {
    @Environment(\.sheetHeight) private var sheetHeight
    // The smallest bottom inset seen: the home indicator. The keyboard also lands in that inset, and sizing the
    // sheet to it made the sheet grow by a keyboard, move up, and measure again, which jittered (owner, 2026-12-18).
    @State private var bottom: CGFloat = .infinity
    @State private var needed: CGFloat = 0
    /// The page has the sheet to itself: no other page over it, and none sliding in or out.
    @State private var settled = false
    /// The sheet's first page, on its way in: the sheet takes its height as it is learnt.
    @State private var opening = false
    func body(content: Content) -> some View {
        // The top inset holds the navigation bar.
        content.onScrollGeometryChange(for: [CGFloat].self) {
            [$0.contentSize.height + $0.contentInsets.top, $0.contentInsets.bottom, $0.contentSize.height]
        } action: { _, measured in
            // Asked before its rows are laid out, a list says it is empty, and the sheet stayed a strip of nothing.
            guard measured[2] > 0 else { return }
            bottom = min(bottom, measured[1])
            // An iPad's sheet floats, with no home indicator to leave room for: its last line stood on the edge.
            needed = (measured[0] + max(bottom, 16)).rounded(.up)
            report()
        }
        // The sheet takes its new height once a page has slid in: resized in the middle of that, the page was drawn only
        // as far down as the old height until it stood. It also measures a page that comes back from under another.
        .background { PageSettled { settled = $0 } }
        .onChange(of: settled) { if settled { opening = false; report() } }
        // A pushed page brings a background of its own, lighter than the sheet's glass its first page stands on.
        .scrollContentBackground(.hidden).containerBackground(.clear, for: .navigation)
    }

    private func report() {
        guard let sheetHeight, needed > 0, abs(sheetHeight.wrappedValue - needed) > 1 else { return }
        if sheetHeight.wrappedValue == 0 { opening = true } else if !settled, !opening { return }
        sheetHeight.wrappedValue = needed
    }
}

/// UIKit's word that a page has finished coming in, or starts to leave. SwiftUI's `onAppear` comes when it starts coming.
struct PageSettled: UIViewControllerRepresentable {
    let changed: (Bool) -> Void

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) { controller.changed = changed }

    final class Controller: UIViewController {
        var changed: (Bool) -> Void = { _ in }
        override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); changed(true) }
        override func viewWillDisappear(_ animated: Bool) { super.viewWillDisappear(animated); changed(false) }
    }
}
#endif
