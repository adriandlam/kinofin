import Foundation
#if os(iOS)
import UIKit
#endif

/// Who this Mac is to Jellyfin: one device ID for the life of the install, and the Mac's name.
public struct ClientIdentity: Sendable, Hashable {
    public let deviceID: String
    public let deviceName: String
    public let clientName: String

    #if os(iOS)
    @MainActor
    #endif
    public init(deviceID: String, deviceName: String) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        #if os(iOS)
        self.clientName = (DeviceIdiom.current == .pad
            ? KinofinInfo.ClientName.iPad : KinofinInfo.ClientName.iPhone).rawValue
        #else
        self.clientName = KinofinInfo.clientName
        #endif
    }

    #if os(iOS)
    @MainActor
    #endif
    public static func load(defaults: UserDefaults = .standard) -> ClientIdentity {
        let key = Preferences.Key.deviceID.rawValue
        let id = defaults.string(forKey: key) ?? UUID().uuidString
        defaults.set(id, forKey: key)
        return ClientIdentity(deviceID: id, deviceName: Preferences(defaults: defaults).deviceName ?? systemName)
    }

    #if os(macOS)
    /// The Mac's own name, from Sharing.
    public static let systemName = Host.current().localizedName ?? "Mac"
    #elseif os(iOS)
    @MainActor public static let systemName = UIDevice.current.name
    #endif


    /// The `Authorization` header every request carries.
    public func authorization(token: String?) -> String {
        var header = #"MediaBrowser Client="\#(clientName)", Device="\#(Self.headerSafe(deviceName, fallback: clientName))", "#
            + #"DeviceId="\#(deviceID)", Version="\#(KinofinInfo.version)""#
        if let token { header += #", Token="\#(token)""# }
        return header
    }

    /// "Alex’s MacBook Pro" → "Alex's MacBook Pro": a header value is ASCII, and a quote would end the field. A name
    /// with nothing left ("爸爸的手机") is sent as the client's name: Jellyfin drops a session with no device name.
    static func headerSafe(_ name: String, fallback: String) -> String {
        let safe = String(name.replacingOccurrences(of: "’", with: "'").unicodeScalars.filter { $0.isASCII && $0 != "\"" })
        return safe.trimmingCharacters(in: .whitespaces).isEmpty ? fallback : safe
    }
}
