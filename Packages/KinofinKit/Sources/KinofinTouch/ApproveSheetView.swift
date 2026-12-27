#if os(iOS)
import KinofinModels
import SwiftUI

struct ApproveSheetView: View {
    let values: ApprovePresentation
    let approve: () -> Void
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationStack {
            ScrollView { VStack(spacing: nil) {
                Image(systemName: values.glyph).font(.largeTitle).imageScale(.large).accessibilityHidden(true)
                    .padding(.bottom)
                // Whole: every server it signs in to is read before Approve.
                Text(values.question).font(.title3.bold()).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if let hint = values.unknownServerHint {
                    Text(hint).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true).padding(.top, 4)
                }
                if !values.unknownServer {
                    // The accounts being signed in, one per person (a server can have someone else signed in): the
                    // one fact to check, so it reads as plainly as the question.
                    VStack(spacing: 6) {
                        ForEach(values.people, id: \.name) { person in
                            HStack {
                                TouchProfileFace(person: person, size: 24, owner: nil, pulses: values.phase == .done)
                                Text(person.name).font(.subheadline.weight(.semibold))
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .padding(.bottom)
                    if let line = values.failureLine {
                        Text(line).font(.subheadline).multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .transition(.opacity)
                    }
                    if !values.ended { Button { if !values.busy { approve() } } label: {
                        // The words keep the capsule's height in every state; the spinner is dark, as the white
                        // button's own tint would draw it white on white.
                        Text(values.button).opacity(values.busy ? 0 : 1)
                            .overlay {
                                if values.phase == .working { LoadingIndicator(small: true).tint(.black) }
                                else if values.phase == .done { Image(systemName: "checkmark") }
                            }
                            .frame(maxWidth: .infinity)
                    }
                    .primaryButton().controlSize(.large)
                    .allowsHitTesting(!values.busy)
                    .accessibilityLabel(values.button)
                    .accessibilityValue(values.approvalAccessibilityValue) }
                }
            }
            .padding() }
            .scrollBounceBehavior(.basedOnSize)
            .fitsSheet()
            // The words, spinner and check cross-fade, and the failure line fades in.
            .animation(reduceMotion ? nil : TouchMotion.toggle, value: values.phase)
            .navigationTitle("Approve Sign-In").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if values.ended {
                    // Nothing to confirm on a server this phone doesn't know, or with a code turned down: the standard Close.
                    ToolbarItem(placement: .cancellationAction) { Button(role: .close, action: close) }
                } else if values.phase != .done {
                    // "Not Now": the question is left for later.
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: close).disabled(values.busy) }
                }
            }
        }
        .fittedSheet()
        // Cancel is off while approving, and so is the swipe: the result is shown, not finished unseen.
        .interactiveDismissDisabled(values.busy)
        .preferredColorScheme(.dark)
        .touchHaptic(.success, trigger: values.phase) { _, new in new == .done }
        .touchHaptic(trigger: values.phase) { _, new in
            new == .failed ? (values.partial ? .warning : .error) : nil
        }
    }
}

public struct RemoteApproveSheet: View {
    let model: ApproveModel
    let close: () -> Void
    public init(model: ApproveModel, close: @escaping () -> Void) { self.model = model; self.close = close }

    public var body: some View {
        ApproveSheetView(values: model.presentation, approve: { Task { await model.approve() } }, close: close)
            .task(id: model.completedAt) { if await model.waitToClose() { close() } }
    }
}
#endif
