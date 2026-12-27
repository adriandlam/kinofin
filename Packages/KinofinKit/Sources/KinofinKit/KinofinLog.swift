import Foundation
import OSLog
import Synchronization

/// Kinofin's own lines in the system's log. Its errors are kept here as well, where a report takes them from
/// (`DiagnosticsReport`). To read them back took the system 1.2 to 9.9 s, and from a program that writes much at once
/// it takes no more lines for a while. The tests do, with their network and media frameworks: those that looked for an
/// error then found none (3 of 16 whole runs, 2026-12-26).
package struct KinofinLog: Sendable {
    package typealias Entry = (date: Date, category: String, text: String)
    private static let kept = Mutex<[Entry]>([])
    /// This run's last thousand errors, oldest first. A report has twenty. The model tests, all one run, write some
    /// 450, and each looks for its own.
    package static var errors: [Entry] { kept.withLock { $0 } }

    private let category: String
    private let system: Logger

    package init(category: String) {
        self.category = category
        system = Logger(subsystem: KinofinInfo.logSubsystem, category: category)
    }

    package func notice(_ line: Line) { system.notice("\(line.text, privacy: .public)") }

    package func error(_ line: Line) {
        system.error("\(line.text, privacy: .public)")
        Self.kept.withLock { $0 = $0.suffix(999) + [(.now, category, line.text)] }
    }

    /// Written as for the system's `Logger`, but a value not marked public doesn't compile: people send reports on.
    package struct Line: ExpressibleByStringInterpolation, Sendable {
        fileprivate let text: String
        package init(stringLiteral text: String) { self.text = text }
        package init(stringInterpolation parts: StringInterpolation) { text = parts.text }

        package struct StringInterpolation: StringInterpolationProtocol {
            package enum Privacy { case `public` }
            fileprivate var text = ""
            package init(literalCapacity: Int, interpolationCount: Int) {}
            package mutating func appendLiteral(_ literal: String) { text += literal }
            package mutating func appendInterpolation(_ value: some CustomStringConvertible, privacy: Privacy) {
                text += value.description
            }
            /// As the system's log writes one: 12.500000.
            package mutating func appendInterpolation(_ value: Double, privacy: Privacy) {
                text += String(format: "%f", value)
            }
        }
    }
}
