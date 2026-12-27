#if os(iOS)
import KinofinModels
import SwiftUI
import UIKit

/// A noninteractive display scene owns only the picture; the iPad keeps the controls and panels. For iOS 26: from iOS 27
/// on the player asks for the display itself (`PhonePlayerPresenter.withConnectedDisplay`).
@objc(KinofinExternalSceneDelegate)
public final class PadExternalSceneDelegate: NSObject, UIWindowSceneDelegate {
    public func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        PadExternalDisplay.shared.connect(scene)
    }
    public func sceneDidDisconnect(_ scene: UIScene) { PadExternalDisplay.shared.disconnect(scene) }
}

@MainActor final class PadExternalDisplay {
    static let shared = PadExternalDisplay()
    private weak var scene: UIWindowScene?
    private var window: UIWindow?
    private weak var surface: PlayerSurfaceHandle?
    private weak var model: TouchPlayerModel?

    func connect(_ scene: UIWindowScene) { self.scene = scene; update() }
    func disconnect(_ scene: UIScene) {
        guard self.scene === scene else { return }
        self.scene = nil
        window?.isHidden = true; window = nil
        surface?.physicalDisplay = false
    }
    func show(model: TouchPlayerModel, surface: PlayerSurfaceHandle) {
        self.surface?.physicalDisplay = false
        self.surface = surface; self.model = model
        update()
    }
    func end(_ surface: PlayerSurfaceHandle) {
        guard self.surface === surface else { return }
        surface.physicalDisplay = false
        self.surface = nil; model = nil
        window?.rootViewController = nil
        window?.isHidden = true; window = nil
    }
    private func update() {
        guard let scene, let surface, let model else { return }
        let window = window ?? UIWindow(windowScene: scene)
        surface.physicalDisplay = true
        window.rootViewController = UIHostingController(rootView: PadExternalVideo(model: model, surface: surface))
        window.backgroundColor = .black
        window.isHidden = false
        self.window = window
    }
}

struct PadExternalVideo: View {
    let model: TouchPlayerModel
    let surface: PlayerSurfaceHandle
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black
                // Not before the device's own view knows to leave the picture here.
                if surface.physicalDisplay { PlayerSurfaceView(handle: surface, external: true) }
                PhonePGSLines(model: model, fills: surface.fills, clearing: 0).id(model.subtitleIndex)
                PhoneSubtitleLines(cues: model.cues, video: model.videoSize, fills: surface.fills, clearing: 0)
            }
        }.ignoresSafeArea().preferredColorScheme(.dark).persistentSystemOverlays(.hidden)
    }
}
#endif
