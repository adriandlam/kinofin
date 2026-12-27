#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI
import UIKit

extension View {
    func touchHaptic<Value: Equatable>(_ feedback: SensoryFeedback, trigger: Value,
        condition: @escaping (Value, Value) -> Bool = { _, _ in true }) -> some View {
        touchHaptic(trigger: trigger) { old, new in condition(old, new) ? feedback : nil }
    }

    func touchHaptic<Value: Equatable>(trigger: Value,
        _ feedback: @escaping (Value, Value) -> SensoryFeedback?) -> some View {
        modifier(TouchHaptics(trigger: trigger, feedback: feedback))
    }
}

extension View {
    func downloadCompletionFeedback(_ completion: TouchDownloads.Completion?, visible: [String], active: Bool = true) -> some View {
        modifier(DownloadCompletionFeedback(completion: completion, visible: visible, active: active))
    }
}

private struct DownloadCompletionFeedback: ViewModifier {
    let completion: TouchDownloads.Completion?
    let visible: [String]
    let active: Bool
    @Environment(\.scenePhase) private var phase
    @State private var onScreen = false

    func body(content: Content) -> some View {
        content
            .onAppear { onScreen = true }
            .onDisappear { onScreen = false }
            .touchHaptic(.success, trigger: completion) { _, new in
                onScreen && active && phase == .active && new.map { visible.contains($0.downloadID) } == true
            }
    }
}

extension View {
    /// A tap when a hold opens a menu: context menus and Menus with a primary action play none on their own
    /// (owner, 2026-12-13), so every hold in the app wears this. Off where the menu would have nothing in it.
    func holdHaptic(_ on: Bool = true) -> some View { modifier(HoldHaptic(on: on)) }
}

private struct HoldHaptic: ViewModifier {
    let on: Bool
    @State private var holds = 0

    func body(content: Content) -> some View {
        content
            .gesture(HoldRecognizer { if on { holds += 1 } })
            .touchHaptic(.impact(weight: .medium), trigger: holds)
    }
}

/// A UIKit long press that recognizes alongside everything else, so a context menu's or a Menu's own hold
/// can't swallow it (a SwiftUI LongPressGesture loses to them and never fires).
private struct HoldRecognizer: UIGestureRecognizerRepresentable {
    let began: () -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let hold = UILongPressGestureRecognizer()
        hold.minimumPressDuration = 0.35
        hold.cancelsTouchesInView = false
        hold.delaysTouchesEnded = false
        hold.delegate = context.coordinator
        return hold
    }

    func handleUIGestureRecognizerAction(_ hold: UILongPressGestureRecognizer, context: Context) {
        if hold.state == .began { began() }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

private struct TouchHaptics<Value: Equatable>: ViewModifier {
    let trigger: Value
    let feedback: (Value, Value) -> SensoryFeedback?

    func body(content: Content) -> some View {
        content.sensoryFeedback(trigger: trigger, feedback)
    }
}
#endif
