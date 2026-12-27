import Foundation
import Testing

/// Icon-only controls in the app's source whose modifier chain gives VoiceOver no name. SwiftUI on the Mac builds its
/// accessibility tree only for a connected assistive app, so an offscreen walk sees nothing; the source is what's
/// checked. A control is icon-only when its label closure starts with an Image and holds no Text or Label; its name is
/// a `.named(…)` or `.accessibilityLabel(…)` before the next control starts.
func unnamedIconControls() throws -> [String] {
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../Sources/KinofinUI").standardized
    let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }
        .filter { $0.pathExtension == "swift" } ?? []
    let start = #/(Button|Menu)\b.*label:\s*\{|Button\(action:[^)]*\)\s*\{/#
    let nextControl = #/^\s*(Button|Menu|AirPlayButton|panelButton|ShareLink|Toggle|Picker)\b/#
    var found: [String] = []
    for file in files {
        let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
        for (i, line) in lines.enumerated() where line.firstMatch(of: start) != nil {
            let opening = line.components(separatedBy: line.contains("label:") ? "label:" : "{").dropFirst().joined()
            let label = ([opening] + lines[(i + 1)..<min(i + 4, lines.count)]).joined(separator: "\n")
            let firstLabelLine = label.trimmingCharacters(in: CharacterSet(charactersIn: " {\n")).components(separatedBy: "\n").first ?? ""
            guard firstLabelLine.contains("Image("), !label.contains("Text("), !label.contains("Label(") else { continue }
            var chain: [String] = []
            for next in lines[(i + 1)..<min(i + 16, lines.count)] {
                if next.firstMatch(of: nextControl) != nil { break }
                chain.append(next)
            }
            let named = (chain + [line]).contains { $0.contains(".named(") || $0.contains(".accessibilityLabel(") }
            if !named { found.append("\(file.lastPathComponent):\(i + 1)") }
        }
    }
    return found.sorted()
}

@Test func everyControlLabelled() throws {
    let unnamed = try unnamedIconControls()
    #expect(unnamed.isEmpty, "\(unnamed.joined(separator: ", "))")
}
