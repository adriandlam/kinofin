import Foundation

/// The question a destructive action asks first: a title naming the thing, what happens, and one button that
/// repeats the verb. The phone shows it in the system's confirmation dialog.
public struct DestructiveWords: Equatable, Sendable {
    public let title: String
    public let message: String
    public let button: String

    public init(title: String, message: String, button: String) {
        (self.title, self.message, self.button) = (title, message, button)
    }

    /// Stop a download still coming in: a movie or episode by name, a show's by its episode count.
    public static func stop(_ name: String, episodes: Int = 0) -> Self {
        Self(title: "Stop Downloading \(thing(name, episodes: episodes))?",
            message: "What has downloaded so far is deleted.", button: "Stop Download")
    }

    /// Pause a Smaller download that has begun: the server makes the file as it sends it, and can't go on from the middle.
    public static func pauseConverted(_ name: String, episodes: Int = 0) -> Self {
        Self(title: "Pause Downloading \(thing(name, episodes: episodes))?",
            message: startsOver, button: "Pause Download")
    }

    /// The same for the Mac's Pause All, once for all of them.
    public static let pauseAllConverted = Self(title: "Pause All Downloads?", message: startsOver, button: "Pause All")

    private static let startsOver =
        "A Smaller download can’t go on from where it stopped. It starts over when you resume it."

    /// Delete a finished download. `device`: "iPhone" or "iPad".
    public static func delete(_ name: String, episodes: Int = 0, device: String) -> Self {
        let many = episodes > 1
        return Self(title: "Delete \(thing(name, episodes: episodes))?",
            message: many ? "They are removed from this \(device) and stay in your library."
                : "It is removed from this \(device) and stays in your library.",
            button: many ? "Delete Downloads" : "Delete Download")
    }

    /// Edit's Delete with several rows picked.
    public static func delete(count: Int, device: String) -> Self {
        count == 1 ? Self(title: "Delete 1 Download?", message: "It is removed from this \(device) and stays in your library.", button: "Delete Download")
            : Self(title: "Delete \(count) Downloads?", message: "They are removed from this \(device) and stay in your library.", button: "Delete Downloads")
    }

    /// Settings › Downloads › Kept Shows: the show's next episodes stop downloading; what's here stays.
    public static func stopKeeping(_ name: String, device: String) -> Self {
        Self(title: "Stop Keeping “\(name)”?", message: "New episodes stop downloading. Those on this \(device) stay.",
            button: "Stop Keeping")
    }

    public static func removeFromPlaylist(_ name: String) -> Self {
        Self(title: "Remove “\(name)” from This Playlist?", message: "It stays in your library.", button: "Remove from Playlist")
    }

    public static func deletePlaylist(_ name: String) -> Self {
        Self(title: "Delete “\(name)”?", message: "The playlist is deleted from the server. Its titles stay in your library.",
            button: "Delete Playlist")
    }

    /// As the Request page's own question.
    public static func cancelRequest(_ name: String) -> Self {
        Self(title: "Cancel the Request for “\(name)”?", message: "Seerr stops looking for it.", button: "Cancel Request")
    }

    /// One person, of everyone signed in here. `device`: where their downloads go with them; nil when they have none.
    /// `also`: `SignedInAccounts.alsoSignedOut`.
    public static func signOut(
        _ name: String, of servers: String, deletingDownloadsOn device: String? = nil, also: String? = nil
    ) -> Self {
        let downloads = device.map { "\(name)’s downloads on this \($0) will be deleted." }
        let said = ["This signs \(name) out of \(servers).", downloads, also].compactMap { $0 }
        return Self(title: "Sign Out \(name)?", message: said.joined(separator: " "), button: "Sign Out")
    }

    /// Edit Home's Reset to Default.
    public static let resetHome = Self(title: "Reset Home?", message: "", button: "Reset to Default")

    public static let signOutOfTrakt = Self(title: "Sign Out of Trakt?", message: "", button: "Sign Out")

    public static let disconnectSeerr = Self(
        title: "Disconnect Seerr?", message: "Requests and Discover are hidden until Seerr is connected again.", button: "Disconnect")

    public static func clearRecentSearches(device: String) -> Self {
        Self(title: "Clear Recent Searches?", message: "Your recent searches on this \(device) are cleared.", button: "Clear Recent Searches")
    }

    private static func thing(_ name: String, episodes: Int) -> String {
        episodes > 1 ? "\(episodes) Episodes of “\(name)”" : "“\(name)”"
    }
}
