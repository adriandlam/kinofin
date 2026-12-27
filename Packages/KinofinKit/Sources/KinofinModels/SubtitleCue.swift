import CoreMedia
import Foundation
import KinofinKit

/// One subtitle as a player hands it over: its words, italics and bold kept, and how the system's caption style
/// (System Settings › Accessibility › Captions) says to draw it. AVPlayer has already worked the style out; it comes
/// on the text.
public struct SubtitleCue: Sendable, Equatable, Identifiable {
    public var text: AttributedString
    /// The text's size as a share of the picture's height.
    public var size = 0.0333
    /// Alpha, red, green, blue, as Core Media writes a colour.
    public var color: [Double] = [1, 1, 1, 1]
    public var background: [Double] = [0.5, 0, 0, 0]
    public var shadowed = false
    public var outlined = false
    /// nil: the system's default caption font.
    public var font: SubtitleStyle.Font?
    /// At the top of the picture: a sign, or a line moved clear of words burned into the film.
    public var top = false
    public var id: String { String(text.characters) + (top ? "/top" : "") }

    public init(text: AttributedString) { self.text = text }

    public init(_ string: NSAttributedString) {
        var text = AttributedString(string.string)
        let whole = NSRange(location: 0, length: string.length)
        func key(_ name: CFString) -> NSAttributedString.Key { NSAttributedString.Key(name as String) }
        string.enumerateAttributes(in: whole) { attributes, range, _ in
            var intent: InlinePresentationIntent = []
            if (attributes[key(kCMTextMarkupAttribute_ItalicStyle)] as? Bool) == true { intent.insert(.emphasized) }
            if (attributes[key(kCMTextMarkupAttribute_BoldStyle)] as? Bool) == true { intent.insert(.stronglyEmphasized) }
            if !intent.isEmpty, let range = Range(range, in: text) { text[range].inlinePresentationIntent = intent }
        }
        self.text = text
        // Jellyfin 10.11 leaves a line's place in the words of the WebVTT it serves: "{\\an8}HARBOUR OFFICE".
        readCodes()
        guard string.length > 0 else { return }
        let style = string.attributes(at: 0, effectiveRange: nil)
        func number(_ name: CFString) -> Double? { (style[key(name)] as? NSNumber)?.doubleValue }
        func argb(_ name: CFString) -> [Double]? {
            guard let parts = style[key(name)] as? [NSNumber], parts.count == 4 else { return nil }
            return parts.map(\.doubleValue)
        }
        if let percent = number(kCMTextMarkupAttribute_BaseFontSizePercentageRelativeToVideoHeight), percent > 0 { size = percent / 100 }
        if let color = argb(kCMTextMarkupAttribute_ForegroundColorARGB) { self.color = color }
        if let background = argb(kCMTextMarkupAttribute_BackgroundColorARGB) { self.background = background }
        if let edge = style[key(kCMTextMarkupAttribute_CharacterEdgeStyle)] as? String {
            outlined = edge == kCMTextMarkupCharacterEdgeStyle_Uniform as String
            shadowed = edge != kCMTextMarkupCharacterEdgeStyle_None as String && !outlined
        }
        let line = number(kCMTextMarkupAttribute_OrthogonalLinePositionPercentageRelativeToWritingDirection)
        if let line, line < 50 { top = true }
    }

    /// The lines mpv has on screen, one a row: it writes every text format as ASS (`sub-text/ass`). They come in the
    /// system's caption style, as AVPlayer's do.
    public static func lines(ass: String, system: SubtitleStyle = .system()) -> [SubtitleCue] {
        ass.split(separator: "\n").map {
            SubtitleCue(ass: String($0)).inSystemStyle(system)
        }
        .filter { !$0.text.characters.allSatisfy(\.isWhitespace) }
    }

    /// A line written as ASS.
    public init(ass: String) {
        text = AttributedString(
            ass.replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\h", with: " "))
        readCodes()
        while let escape = text.range(of: #"\\(?=[{}])"#, options: .regularExpression) { text.removeSubrange(escape) }
    }

    /// Takes ASS's codes, in braces, out of the words. Italics, bold and a place at the top are kept; the others are the
    /// file's look, and a line drawn here has the person's. Braces with no code in them are words.
    private mutating func readCodes() {
        var intent: InlinePresentationIntent = []
        while let block = text.range(of: #"\{(\\[^}]*)?\}"#, options: .regularExpression) {
            let before = intent
            for code in String(text[block].characters).dropFirst().dropLast().split(separator: "\\") {
                switch code {
                case "i1": intent.insert(.emphasized)
                case "i0", "i": intent.remove(.emphasized)
                case "b1": intent.insert(.stronglyEmphasized)
                case "b0", "b": intent.remove(.stronglyEmphasized)
                case "r": intent = []
                case "an7", "an8", "an9": top = true
                default: break
                }
            }
            if intent != before { text[block.lowerBound...].inlinePresentationIntent = intent.isEmpty ? nil : intent }
            text.removeSubrange(block)
        }
    }

    /// The line in the system's caption style, whose default font is the view's own.
    func inSystemStyle(_ system: SubtitleStyle = .system()) -> SubtitleCue {
        var cue = styled(system)
        if system.font == .system { cue.font = nil }
        return cue
    }

    /// The line in the style chosen in Settings; as it came, in the system's caption style, when none is.
    public func styled(_ style: SubtitleStyle?) -> SubtitleCue {
        guard let style else { return self }
        var cue = self
        let look = SubtitleLook(style)
        (cue.size, cue.color, cue.background) = (look.size, look.color, look.background)
        (cue.outlined, cue.shadowed, cue.font) = (look.outlined, look.shadowed, look.font)
        return cue
    }
}
