#if os(iOS)
import UIKit
#endif

public enum DeviceIdiom: Equatable, Sendable {
    case phone, pad, mac

    #if os(iOS)
    @MainActor
    #endif
    public static var current: Self {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad ? .pad : .phone
        #else
        .mac
        #endif
    }

    public var name: String {
        switch self {
        case .phone: "iPhone"
        case .pad: "iPad"
        case .mac: "Mac"
        }
    }

    /// The device as a place something plays or is kept: "This iPad".
    public var thisDevice: String { "This \(name)" }
}
