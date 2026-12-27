#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI
import UIKit

struct TouchProfileFace: View {
    let person: FirstRunPerson
    let size: CGFloat
    /// Nil falls back to the person this phone was set up with, as the Mac's faces do.
    let owner: String?
    var pulses = false
    @AppStorage(Preferences.Key.ownerName.rawValue) private var storedOwner = Preferences.Default.ownerName
    @State private var picture: UIImage?
    /// Whose picture that is. It stays while the same person's is asked for again, as when their server's address changes.
    @State private var shown: String?
    /// The face stands in for a picture only when there is none, not while one is on its way.
    @State private var missing = false
    @State private var pulsed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let picture {
                Image(uiImage: picture).resizable().scaledToFill()
            } else if person.picture != nil, !missing {
                Color(.tertiarySystemFill)
            } else {
                colour
                // Two white eyes, never initials: the Mac's face (owner, 2026-12-12).
                HStack(spacing: eyes.gap) { eye; eye }
                    .keyframeAnimator(initialValue: 1.0, trigger: pulsed) { initial, scale in
                        initial.scaleEffect(scale)
                    } keyframes: { _ in
                        CubicKeyframe(0.9, duration: 0.07)
                        CubicKeyframe(1, duration: 0.14)
                    }
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .accessibilityHidden(true)
        // One fetched before is there from the first frame: at each launch the coloured face stood in for it first.
        .onChange(of: person.picture?.url, initial: true) {
            let saved = person.picture.flatMap(TouchPictures.name).flatMap(TouchPictures.cache.file).flatMap { UIImage(data: $0) }
            if saved != nil || shown != person.id { (picture, missing, shown) = (saved, false, person.id) }
        }
        .task(id: person.picture?.url) {
            guard let request = person.picture else { return picture = nil }
            // From disk when it was fetched before, faded in as Now Playing's picture is.
            let loaded = await TouchPictures.data(request).flatMap { UIImage(data: $0) }
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion || picture != nil ? nil : TouchMotion.easeOut(0.2)) {
                (picture, missing) = (loaded ?? picture, loaded == nil)
            }
        }
        .task(id: pulses && !reduceMotion) {
            guard pulses, !reduceMotion, !pulsed else { return }
            do { try await Task.sleep(for: ProfileFaceAppearance.blinkDelay) } catch { return }
            guard !Task.isCancelled else { return }
            pulsed = true
        }
    }

    @Environment(\.displayScale) private var scale

    private var eye: some View {
        Capsule().fill(.white).frame(width: eyes.width, height: eyes.height)
    }

    private var eyes: (width: CGFloat, height: CGFloat, gap: CGFloat) {
        ProfileFaceAppearance.eyes(size: size, scale: scale)
    }

    /// The Mac's palette: blue first, the owner's, as on the Mac (grey read as no colour; owner, 2026-12-14); orange,
    /// brown and purple where the Mac has teal, cyan and indigo. Eleven, so the shared index rule holds.
    private var colour: Color {
        let palette: [UIColor] = [.systemBlue, .systemPurple, .systemPink, .systemRed, .systemOrange,
            .systemYellow, .systemGreen, .systemMint, .systemOrange, .systemBrown, .systemPurple]
        let index = ProfileFaceAppearance.faceColourIndex(
            name: person.name, owner: owner ?? storedOwner, paletteCount: palette.count)
        let value = palette[index]
            .resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        _ = value.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return Color(hue: Double(hue), saturation: Double(saturation), brightness: Double(brightness) * 0.6)
    }
}
#endif
