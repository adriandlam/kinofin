import AuthenticationServices
import KinofinKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// The provider's page during an SSO sign-in, open until Kinofin has its token or the person closes it.
@MainActor public protocol SignInPage: AnyObject {
    var isOpen: Bool { get }
    func close()
}

/// The page in the system's sign-in window: Safari's, so a passkey or a saved sign-in works. It never calls back (the
/// provider returns to the server, not to Kinofin); Kinofin closes it once the server has handed over the token.
@MainActor public final class SystemSignInPage: NSObject, SignInPage, ASWebAuthenticationPresentationContextProviding {
    public private(set) var isOpen = false
    private var session: ASWebAuthenticationSession?
    private let anchor: ASPresentationAnchor?

    public init(_ url: URL) {
        #if os(iOS)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        anchor = scenes.filter { $0.activationState == .foregroundActive }.flatMap(\.windows).first { $0.isKeyWindow }
            ?? scenes.filter { $0.activationState == .foregroundInactive }.flatMap(\.windows).first { $0.isKeyWindow }
        #else
        anchor = NSApp?.keyWindow ?? NSApp?.windows.first
        #endif
        super.init()
        guard anchor != nil else { return }
        let session = ASWebAuthenticationSession(url: url, callback: .customScheme(KinofinInfo.urlScheme)) {
            [weak self] _, _ in
            Task { @MainActor in self?.isOpen = false }
        }
        session.presentationContextProvider = self
        session.prefersEphemeralWebBrowserSession = false
        self.session = session
        isOpen = session.start()
    }

    public func close() {
        guard isOpen else { return }
        isOpen = false
        session?.cancel()
    }

    public nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated { anchor! }
    }
}
