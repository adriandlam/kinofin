import SwiftUI

/// A page's tabs, on its title line: a glass capsule, the chosen tab on a lighter one that glides to the next, as the
/// toolbar drew them. Off the toolbar, the system's segmented picker is the old boxed control on macOS 26, glass effect
/// or not. VoiceOver reads them as that picker.
struct PageTabs<Value: Hashable>: View {
    @Binding var selection: Value
    let tabs: [(Value, String)]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(tabs.indices, id: \.self) { index in
                let (value, title) = tabs[index]
                let on = value == selection
                Button { selection = value } label: {
                    Hover { hovering in
                        Text(title)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(on || hovering ? Palette.onMedia : Palette.onMediaSecondary)
                            .padding(.horizontal, 14)
                            .frame(height: 28)
                            .contentShape(.capsule)
                            .anchorPreference(key: ChosenTab.self, value: .bounds) { on ? $0 : nil }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .backgroundPreferenceValue(ChosenTab.self) { chosen in
            GeometryReader { proxy in
                if let chosen {
                    let frame = proxy[chosen]
                    Capsule().fill(.white.opacity(0.16))
                        .frame(width: frame.width, height: frame.height)
                        .offset(x: frame.minX, y: frame.minY)
                }
            }
        }
        .animation(reduceMotion ? nil : Motion.easeOut(0.2), value: selection)
        .padding(4)
        .glassEffect(.regular, in: .capsule)
        .fixedSize()
        .accessibilityRepresentation {
            Picker("Show", selection: $selection) {
                ForEach(tabs.indices, id: \.self) { Text(tabs[$0].1).tag(tabs[$0].0) }
            }
            .pickerStyle(.segmented)
        }
    }
}
