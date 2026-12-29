import KinofinKit

// What a server's failure reads as. KinofinKit throws the error; the sentence is chosen here.

extension JellyfinError {
    /// What the person reads. A wrong password has its own text, chosen where sign-in happens.
    public var message: String {
        switch self {
        case .invalidAddress: "Enter your server’s address, for example jellyfin.example.com."
        case .unreachable: "The server isn’t reachable."
        case .untrustedCertificate: ServerAccessWords.untrusted
        case .unauthorized: "The server didn’t accept this sign-in."
        case .notJellyfin: "No Jellyfin server at this address."
        case .unsupportedVersion(let found):
            "Kinofin needs Jellyfin \(ServerVersion.floor.major).\(ServerVersion.floor.minor) or later. "
                + "This server runs \(found)."
        case .server(let status): "The server couldn’t complete the request (error \(status))."
        case .decoding: "The server sent an answer Kinofin couldn’t read."
        }
    }
}

extension SeerrError {
    /// Seerr answered and refused the saved key or sign-in: neither its address nor trying again is the cure, and what
    /// was asked for with that key is no longer the person's to see.
    public var refusesSignIn: Bool { self == .keyRejected || self == .sessionRejected }

    public var message: String {
        switch self {
        case .invalidAddress: "That isn’t an address. Enter the address you use to open Seerr."
        case .unreachable: "Seerr isn’t reachable. Check its address in Settings › Integrations."
        case .untrustedCertificate: ServerAccessWords.seerrCertificate
        case .keyRejected: "Seerr didn’t accept the API key. Check it in Settings › Integrations."
        case .sessionRejected: "Seerr didn’t accept your sign-in. Sign in again in Settings › Integrations."
        case .signInRefused: "Seerr didn’t accept that username and password. Check them and try again."
        case .emailSignInRefused: "Seerr didn’t accept that email and password. Check them and try again."
        case .permissionDenied: "Your Seerr account doesn’t have permission to do this. Ask your Seerr admin for access."
        case .quotaReached: "You’ve reached your Seerr request limit. Try again when your limit resets, or ask your Seerr admin for help."
        case .blocklisted: "This title is blocked in Seerr."
        case .noSeasonsAvailable: "Seerr has no seasons left to request."
        case .server(200..<300): "Kinofin couldn’t read Seerr’s response. Check that the address in Settings › Integrations opens Seerr."
        case .server(404): "Seerr couldn’t find what Kinofin asked for. Refresh and try again."
        case .server(409): "This title has already been requested."
        case .server(429): "Seerr is receiving too many requests. Wait a moment and try again."
        case .server(500...599): "Seerr is having trouble completing this. Try again in a moment."
        case .server: "Seerr refused the request. Refresh and try again."
        }
    }
}
