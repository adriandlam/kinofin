import Darwin
import Foundation

// Says what a file holds, never its name: Trakt's queue is named by the person, and the shared report has the log.
private let jsonFileLog = KinofinLog(category: "json-file")
// Stores and their synchronous readers can open the same file independently.
private let jsonFileLock = NSRecursiveLock()

public struct JSONFile<Value: Codable>: Sendable {
    private let url: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(_ url: URL, encoder: JSONEncoder = JSONEncoder(), decoder: JSONDecoder = JSONDecoder()) {
        self.url = url
        self.encoder = encoder
        self.decoder = decoder
    }

    public func load() -> Value? {
        jsonFileLock.withLock { try? readOrSetAside() }
    }

    @discardableResult public func save(_ value: Value) -> Bool {
        do {
            let data = try encoder.encode(value)
            try jsonFileLock.withLock {
                // Preserve an unreadable file even when a caller saves without loading first.
                _ = try readOrSetAside()
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
            }
            return true
        } catch {
            jsonFileLog.error("Couldn't save \(String(describing: Value.self), privacy: .public)")
            return false
        }
    }

    /// Only a file that was read and makes no sense is set aside. One that won't open stays where it is, and the error
    /// keeps `save` off it: iOS opens none of them until the phone is first unlocked after a restart.
    private func readOrSetAside() throws -> Value? {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
        do {
            return try decoder.decode(Value.self, from: data)
        } catch {
            let backup = url.appendingPathExtension("unreadable")
            // Rename replaces an older backup atomically, leaving both paths alone if it fails.
            let moved = url.withUnsafeFileSystemRepresentation { source in
                backup.withUnsafeFileSystemRepresentation { destination in
                    guard let source, let destination else { return false }
                    return rename(source, destination) == 0
                }
            }
            if moved {
                jsonFileLog.error("Set aside unreadable \(String(describing: Value.self), privacy: .public)")
                return nil
            }
            jsonFileLog.error("Couldn't set aside unreadable \(String(describing: Value.self), privacy: .public)")
            throw error
        }
    }
}
