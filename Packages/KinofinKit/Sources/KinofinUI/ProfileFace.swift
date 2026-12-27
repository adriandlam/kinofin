import AppKit
import KinofinKit
import KinofinModels
import SwiftUI

/// A person's picture: their Jellyfin image when they have one, else a circle in their own colour with two white
/// eyes. Never initials. Yours is blue (the person this Mac was set up with, `Preferences.ownerName`, and whoever is
/// signing in before anyone is); everyone else's colour comes from their name, not a user ID: each server gives the same
/// person another ID.
struct ProfileFace: View {
    let name: String
    let size: CGFloat
    var image: CGImage?
    /// Blinks once after it appears: the Signed In step's hello.
    var blinks = false
    @State private var blink = 0
    @AppStorage(Preferences.Key.ownerName.rawValue) private var owner = Preferences.Default.ownerName
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var scale

    init(name: String, size: CGFloat, image: CGImage? = nil, blinks: Bool = false) {
        self.name = name
        self.size = size
        self.image = image
        self.blinks = blinks
    }

    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                Self.color(for: name, owner: owner)
                HStack(spacing: ProfileFaceAppearance.eyes(size: size, scale: scale).gap) {
                    eye
                    eye
                }
                .keyframeAnimator(initialValue: 1.0, trigger: blink) { eyes, open in
                    eyes.scaleEffect(x: 1, y: open)
                } keyframes: { _ in
                    CubicKeyframe(0.08, duration: 0.07)
                    CubicKeyframe(1, duration: 0.14)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .accessibilityHidden(true)
        .task {
            guard blinks, !reduceMotion else { return }
            try? await Task.sleep(for: ProfileFaceAppearance.blinkDelay)
            blink += 1
        }
    }

    private var eye: some View {
        let eyes = ProfileFaceAppearance.eyes(size: size, scale: scale)
        return Capsule().fill(.white).frame(width: eyes.width, height: eyes.height)
    }

    /// Blue first: it is the owner's.
    static let palette: [NSColor] = [
        .systemBlue, .systemPurple, .systemPink, .systemRed, .systemOrange, .systemYellow, .systemGreen, .systemMint,
        .systemTeal, .systemCyan, .systemIndigo,
    ]

    static func colorIndex(for name: String, owner: String?) -> Int {
        ProfileFaceAppearance.faceColourIndex(name: name, owner: owner, paletteCount: palette.count)
    }

    /// The system colour as dark appearance draws it, at 60 % of its brightness, so it sits quietly beside artwork.
    static func color(for name: String, owner: String?) -> Color {
        var resolved = NSColor.gray
        NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance {
            resolved = palette[colorIndex(for: name, owner: owner)].usingColorSpace(.sRGB) ?? .gray
        }
        return Color(
            hue: resolved.hueComponent, saturation: resolved.saturationComponent,
            brightness: resolved.brightnessComponent * 0.6)
    }
}

extension ProfileFace {
    /// The face at a menu's size, for an item's image: a menu draws an image, not a view.
    @MainActor static func menuImage(name: String, image: CGImage?) -> NSImage {
        let renderer = ImageRenderer(content: ProfileFace(name: name, size: 16, image: image))
        renderer.scale = 2
        return renderer.nsImage ?? NSImage()
    }
}

/// Switch User's people, each with their face, the one in use checked; then Add User (per server once there are
/// two). The same in the app menu and on the sidebar's account row's right-click.
struct PeopleMenuContent: View {
    let app: AppModel
    let library: LibraryModel

    var body: some View {
        Picker(
            "Switch User",
            selection: Binding(
                get: { library.currentPerson ?? "" },
                set: { name in if name != library.currentPerson { Task { await library.switchUser(to: name) } } })
        ) {
            ForEach(library.people, id: \.self) { name in
                Label { Text(name) } icon: { Image(nsImage: ProfileFace.menuImage(name: name, image: library.face(of: name))) }
                    .tag(name)
            }
        }
        .pickerStyle(.inline)
        .labelsHidden()
        AddUserButton(app: app, servers: ServersPane.servers(library.accounts))
    }
}

/// Add User…, or with two servers a menu of them: which server the new person signs in to.
struct AddUserButton: View {
    let app: AppModel
    let servers: [(id: String, name: String)]
    var inSettings = false

    var body: some View {
        Group {
            if servers.count == 1, let server = servers.first {
                Button("Add User…") { Task { await app.addUser(to: server.id, inSettings: inSettings) } }
            } else {
                Menu("Add User") {
                    ForEach(servers, id: \.id) { server in
                        Button("\(server.name)…") { Task { await app.addUser(to: server.id, inSettings: inSettings) } }
                    }
                }
                .fixedSize()
            }
        }
        .disabled(app.sheet != nil)
    }
}
