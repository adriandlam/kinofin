#if os(iOS)
import SwiftUI

/// The app's three kinds of button, each a stock style in the system accent. Glass is for what floats above content
/// (bars, the player's controls over video, notices); a button that scrolls with the page is a bordered one, as the
/// HIG asks ("Don't use Liquid Glass in the content layer").
extension View {
    /// Play, Resume, Continue, Done, Request, Try Again, Play Here: the system's prominent button, white with a black semibold label.
    func primaryButton(floating: Bool = false) -> some View {
        modifier(ButtonRoleStyle(floating: floating, prominent: true, shape: .capsule))
    }

    /// Beside a primary, or alone where nothing is primary. The label stays in the primary colour, so only the main
    /// action is filled (white, as the Mac's buttons over artwork are white on glass) (buttons: "prefer using the default monochromatic appearance of button labels").
    func secondaryButton(floating: Bool = false) -> some View {
        modifier(ButtonRoleStyle(floating: floating, prominent: false, shape: .capsule))
    }

    /// A symbol alone (Favorite, Download, the ellipsis): a circle, its symbol in the primary colour.
    func circleButton(floating: Bool = false) -> some View {
        CircleFrame { modifier(ButtonRoleStyle(floating: floating, prominent: false, shape: .circle)) }
    }
}

/// A sheet's confirming button: white with a black label, as the app's main buttons (the white accent alone would draw
/// it white on white). While it runs it stays that button, the ring in its words' place, as Request's own does (owner,
/// 2027-01-01).
struct ConfirmButton: View {
    let title: String
    var enabled = true
    var busy = false
    /// What VoiceOver says while it runs: "Signing In".
    var busyTitle = "Loading"
    let action: @MainActor () -> Void

    var body: some View {
        Button(role: .confirm) {
            if !busy { action() }
        } label: {
            Text(title).waits(busy, tint: .black)
        }
        .tint(.white).foregroundStyle(.black).disabled(!enabled && !busy)
        .accessibilityLabel(busy ? busyTitle : title)
    }
}

/// A round button takes the room its circle does. The system's frame is wider than it is tall, so the gaps between
/// round buttons were uneven and one at the edge stood inside the page's margin.
private struct CircleFrame: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(.unspecified) ?? .zero
        let side = min(size.width, size.height)
        return CGSize(width: side, height: side)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: .unspecified)
    }
}

private struct ButtonRoleStyle: ViewModifier {
    let floating: Bool
    let prominent: Bool
    let shape: ButtonBorderShape
    @Environment(\.isEnabled) private var isEnabled
    /// Disabled reads as disabled: glass doesn't dim a primary-coloured label by itself (owner, 2026-12-13).
    private var label: HierarchicalShapeStyle { isEnabled ? .primary : .tertiary }

    /// A disabled primary takes the secondary look, whose primary-coloured label the system dims: the white fill's
    /// black label would be black on the disabled grey. A busy primary stays enabled and ignores taps instead.
    func body(content: Content) -> some View {
        switch (floating, prominent && isEnabled) {
        case (true, true): content.buttonStyle(.glassProminent).buttonBorderShape(shape).tint(.white).foregroundStyle(.black).fontWeight(.semibold)
        case (true, false): content.buttonStyle(.glass).buttonBorderShape(shape).foregroundStyle(label)
        case (false, true): content.buttonStyle(.borderedProminent).buttonBorderShape(shape).tint(.white).foregroundStyle(.black).fontWeight(.semibold)
        // Tinted with the label colour, so its fill is the system's grey rather than a pale blue.
        case (false, false): content.buttonStyle(.bordered).buttonBorderShape(shape).tint(.primary).foregroundStyle(label)
        }
    }
}
#endif
