import Foundation

public enum ApplicationData {
    public static let directory = URL.applicationSupportDirectory.appending(
        path: KinofinInfo.isTestApp ? "Kinofin Dev" : "Kinofin", directoryHint: .isDirectory)
}
