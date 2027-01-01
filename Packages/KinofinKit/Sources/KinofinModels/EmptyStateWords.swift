import Foundation

/// Why a page has nothing to show although nothing says it is empty. `HomeModel.blankPage` decides it, once, for every
/// page on iPhone, iPad and Mac.
public enum BlankPage: Equatable, Sendable {
    case offline, connecting
    /// Every server refused the session, by name: a sign-in helps, trying again doesn't.
    case signedOut([String])
    /// The servers to check, by name.
    case unreachable([String])
    /// Every server answered and lets the account have nothing just now, by name.
    case refused([String])
    /// Its login proxy or its certificate keeps Kinofin away, as every other server's does that is away: trying again
    /// doesn't help.
    case blocked(id: String, name: String, ConnectionState)

    public var title: String {
        switch self {
        case .blocked(_, _, let status): status.title
        case .offline: "You’re Offline"
        case .connecting: "Connecting…"
        case .signedOut: "Signed Out"
        case .unreachable: "Can’t Reach Your Servers"
        case .refused: "No Access Right Now"
        }
    }
    public var symbol: String {
        switch self {
        case .offline: "wifi.slash"
        case .signedOut, .refused: EmptyStateWords.signedOutSymbol
        case .blocked: "exclamationmark.lock"
        case .connecting, .unreachable: "wifi.exclamationmark"
        }
    }
    public func detail(device: String) -> String {
        switch self {
        case .offline: EmptyStateWords.offline
        case .connecting: ""
        case .signedOut(let names): EmptyStateWords.signedOut(names.formatted(.list(type: .and)))
        case .unreachable(let names): EmptyStateWords.unreachable(serverNames: names, device: device)
        case .refused(let names): "\(EmptyStateWords.refusing(names, who: "this account")). Ask whoever runs \(names.count == 1 ? "it" : "them")."
        case .blocked(_, let name, let status): EmptyStateWords.blocked(name, status)
        }
    }
}

/// The line over a list that lacks some of its titles, or can't play them.
public struct AwayLine: Equatable, Sendable {
    public let text: String
    /// The server whose sign-in brings them back.
    public let signIn: String?
    /// One of them may only be out of reach: asking again can help.
    public let canRetry: Bool
}

/// What a blank page says next (HIG writing: "Provide clear next steps on any blank screens").
public enum EmptyStateWords {
    /// Under "Can’t Reach Your Servers": what to check, naming the servers when they're known.
    public static func unreachable(serverNames: [String] = [], device: String = "iPhone") -> String {
        let which = switch serverNames.count {
        case 0: "your servers are"
        case 1: "\(serverNames[0]) is"
        default: FirstRunPresentation.serverNames(serverNames) + " are"
        }
        return "Check this \(device)’s connection, or that \(which) on."
    }
    /// The button under it opens what helps. About a certificate only this is known: whoever answers shows another one.
    public static func blocked(_ server: String, _ status: ConnectionState) -> String {
        status == .blocked
            ? String(localized: "The login proxy in front of \(server) didn’t let Kinofin in.")
            : String(
                localized: """
                    Something else may be answering for \(server). If this Wi-Fi wants you to sign in, do that first.
                    """)
    }
    /// No network at all: nothing to check on a server.
    #if os(iOS)
    public static let offline = "Turn off Airplane Mode or connect to Wi-Fi."
    #else
    /// A Mac has no Airplane Mode, and may be on a cable.
    public static let offline = "Connect to a network and try again."
    #endif
    /// Jellyfin gives no reason: the account is outside its hours, kept to the home network, or locked.
    static func refusing(_ names: [String], who: String) -> String {
        "\(names.formatted(.list(type: .and))) \(names.count == 1 ? "isn’t" : "aren’t") letting \(who) in right now"
    }
    /// Every server refused the session: trying again can't help.
    public static func signedOut(_ serverNames: String) -> String { "You’re signed out of \(serverNames). Sign in again to see your library." }
    public static let signedOutSymbol = "person.crop.circle.badge.exclamationmark"
    /// Home, with nothing from any server.
    public static let homeTitle = "Nothing Here Yet"
    public static func home(servers: Int) -> String {
        let who = servers == 1 ? "Your server" : "Your servers"
        return "\(who) may still be scanning, or this account may not have a movie or TV library."
    }
    /// One line over results some servers didn't send: what's shown is not everything.
    public static let incomplete = missing("Some servers didn’t answer")
    /// The same with the reason known (`PageRules.downNote`).
    public static func missing(_ reason: String) -> String { "\(reason), so some titles may be missing." }
    public static let playlists = "Add a movie or episode to a playlist from its menu, and it appears here."
    public static let playlist = "Add a movie or episode to this playlist from its menu."
    public static let noChannels = String(localized: "Channels show here once your server has found them.")
    /// Play on a playlist or a collection that has none.
    static func nothingToPlay(in list: String) -> String { String(localized: "There’s nothing in “\(list)” to play.") }
    /// A home video library or an album with only pictures in it.
    public static let photos = String(localized: "Kinofin shows videos, not photos.")
    /// A library grid all of whose titles are in libraries hidden in Settings.
    public static let hidden = "Their library is hidden in Settings."
    /// A library grid with nothing in it: why, by what narrowed it.
    /// `server`: only Available On narrows it, which is all some grids' menus offer.
    public static func grid(favorites: Bool, filtered: Bool, server: Bool = false) -> String {
        if favorites { return "Tap the heart on a movie or show to keep it here." }
        if server && !filtered { return "Choose All Servers from the sort menu." }
        return filtered ? "Try another filter or genre from the sort menu." : "Nothing on your servers belongs here yet."
    }
}
