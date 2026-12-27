import KinofinModels
import SwiftUI

/// First run's text field: a 48 pt capsule as wide as the column, with an optional control inside its right end.
struct CapsuleField<Trailing: View>: View {
    let placeholder: String
    /// What VoiceOver calls the field, when the placeholder is an example of what to type.
    var name: String? = nil
    @Binding var text: String
    var secure = false
    var focus: FocusState<Bool>.Binding
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if secure {
                    SecureField(placeholder, text: $text)
                } else {
                    TextField(name ?? placeholder, text: $text, prompt: Text(placeholder))
                }
            }
            .textFieldStyle(.plain)
            .font(.system(size: 15))
            .focused(focus)
            // The capsule draws the only ring.
            .focusEffectDisabled()
            trailing
        }
        .padding(.leading, FirstRunMetrics.field / 2.4)
        .padding(.trailing, Trailing.self == EmptyView.self ? FirstRunMetrics.field / 2.4 : 6)
        .frame(height: FirstRunMetrics.field)
        // Focused, the field lifts a step in the grey every selection uses, inside one ring hugging its outside edge,
        // in white rather than accent: blue read as off for the app, a 1 pt line inside too faint, 3 pt too thick
        // (owner, 2026-12-01).
        .background(focus.wrappedValue ? Palette.fillStrong : Palette.fill, in: .capsule)
        // 2 pt round the window's 48 pt field; 1.5 round the sheet's 40 pt one, where 2 read as heavy (owner, 2026-12-02).
        .overlay {
            let ring: CGFloat = FirstRunMetrics.field < 48 ? 1.5 : 2
            Capsule().strokeBorder(.white.opacity(focus.wrappedValue ? 0.3 : 0), lineWidth: ring).padding(-ring)
        }
        .animation(Motion.easeOut(Motion.fade), value: focus.wrappedValue)
        .contentShape(.capsule)
        .onTapGesture { focus.wrappedValue = true }
    }
}

extension CapsuleField where Trailing == EmptyView {
    init(_ placeholder: String, text: Binding<String>, secure: Bool = false, focus: FocusState<Bool>.Binding) {
        self.init(placeholder: placeholder, text: text, secure: secure, focus: focus) { EmptyView() }
    }
}

/// The other way through a step ("… Instead", "Add Another Server"): grey text at weight 500 that brightens under the
/// pointer. Never an accent link.
struct TextActionStyle: ButtonStyle {
    var size: CGFloat = 13
    var color: Color = .secondary

    func makeBody(configuration: Configuration) -> some View {
        // A 24 pt target around a 16 pt line (Cancel on the Up Next card was 15 pt tall under a countdown); the
        // padding is taken back outside, so nothing near it moves.
        Hover { hovering in
            configuration.label
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(hovering || configuration.isPressed ? .primary : color)
                .padding(.vertical, 4)
                .contentShape(.rect)
        }
        .padding(.vertical, -4)
    }
}

/// Back and Continue: 34 pt capsules at least 110 pt wide. Continue is the accent-filled default.
struct StepButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        Hover { hovering in
            configuration.label
                .font(.system(size: FirstRunMetrics.buttonFont, weight: prominent ? .semibold : .medium))
                .foregroundStyle(prominent ? Color.white : Color.primary)
                .padding(.horizontal, FirstRunMetrics.button * 0.65)
                .frame(minWidth: FirstRunMetrics.buttonMinWidth, minHeight: FirstRunMetrics.button)
                .background(fill(hovering: hovering, pressed: configuration.isPressed), in: .capsule)
                .opacity(isEnabled ? 1 : 0.4)
                .contentShape(.capsule)
        }
        .animation(Motion.easeOut(Motion.fade), value: isEnabled)
    }

    private func fill(hovering: Bool, pressed: Bool) -> Color {
        if prominent { return Color.accentColor.filled(hovering: hovering, pressed: pressed) }
        return pressed ? Palette.fillStrong.opacity(1.6) : hovering ? Palette.fillStrong.opacity(1.3) : Palette.fillStrong
    }
}

/// Hands its content whether the pointer is on it: in at once, out quickly, colour only.
struct Hover<Content: View>: View {
    @ViewBuilder var content: (Bool) -> Content
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let fade = Motion.hoverFade(reduceMotion: reduceMotion)
        content(hovering)
            .onHover { inside in
                withAnimation(fade.map { Motion.easeOut(inside ? $0.in : $0.out) }) { hovering = inside }
            }
    }
}

// Hover, everywhere the same, colour only, in at once and out on a quick ease-out (`Hover`):
// - artwork: a 30% grey dims it, as in Apple's TV app (`tileHovering`, inside the tile's shape);
// - glass: a white wash over the glass (`glassWash`), never a tint on it;
// - a white button: a touch darker; an accent one: a touch lighter (`filled`);
// - a symbol or a line of text: grey to full strength.

extension Color {
    /// An accent-filled button: a touch lighter under the pointer, darker pressed.
    func filled(hovering: Bool, pressed: Bool) -> Color {
        pressed ? mix(with: .black, by: 0.15) : hovering ? mix(with: .white, by: 0.1) : self
    }
}

extension View {
    /// Glass under the pointer: a faint white wash over it, firmer pressed. Over the glass, not a tint on it: a tinted
    /// glass left the window undrawn.
    func glassWash<S: Shape>(_ shape: S, hovering: Bool, pressed: Bool = false) -> some View {
        overlay { shape.fill(.white.opacity(pressed ? 0.16 : hovering ? 0.1 : 0)).allowsHitTesting(false) }
    }

    /// A white button under the pointer: a touch darker, firmer pressed.
    func solidShade<S: Shape>(_ shape: S, hovering: Bool, pressed: Bool = false) -> some View {
        overlay { shape.fill(Palette.buttonPrimaryLabel.opacity(pressed ? 0.16 : hovering ? 0.08 : 0)).allowsHitTesting(false) }
    }
}

/// A symbol-only button that's secondary at rest: full strength under the pointer.
struct QuietIconStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        // 4 pt more to click on every side, taken back outside.
        Hover { hovering in
            configuration.label.foregroundStyle(hovering || configuration.isPressed ? .primary : .secondary)
                .padding(4)
                .contentShape(.rect)
        }
        .padding(-4)
    }
}

/// The red line under a field or a step: why it failed. `offersDiagnostics`: it isn't the first time.
struct FailureLine: View {
    let text: String
    var offersDiagnostics = false
    @Environment(\.diagnostics) private var diagnostics

    var body: some View {
        VStack(spacing: 8) {
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(Palette.red)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("Error: \(text)")
            if text == FirstRunModel.localNetworkRefused { LocalNetworkSettingsButton().buttonStyle(TextActionStyle()) }
            if offersDiagnostics { ShareDiagnosticsButton(make: diagnostics).buttonStyle(TextActionStyle()) }
        }
        .transition(.opacity)
    }
}

/// Under the words that macOS refuses the local network: the page that allows it.
struct LocalNetworkSettingsButton: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button("Open System Settings") {
            openURL(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!)
        }
    }
}

extension View {
    /// An icon-only control's name: its tooltip and what VoiceOver reads, from one string.
    func named(_ name: String) -> some View {
        help(name).accessibilityLabel(name)
    }

    /// Why something was refused, said aloud as its red line comes up: VoiceOver finds the line only by hand. First in
    /// line, as the field that was refused takes the keys back and its name would be spoken over this.
    func announces(_ refusal: String?) -> some View {
        onChange(of: refusal, initial: true) { _, refusal in
            guard var said = refusal.map({ AttributedString($0) }) else { return }
            said.accessibilitySpeechAnnouncementPriority = .high
            AccessibilityNotification.Announcement(said).post()
        }
    }
}
