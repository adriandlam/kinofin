import Foundation

/// The command bar's matching: case and accents don't count ("amelie" finds "Amélie"); a name with a word that starts
/// with the text comes before one that only contains it; each keeps its given order.
public enum CommandRanking {
    public static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// The indexes of `names` that match `query`, best first.
    public static func rank(_ query: String, _ names: [String]) -> [Int] {
        let q = fold(query.trimmingCharacters(in: .whitespaces))
        guard !q.isEmpty else { return [] }
        var prefix: [Int] = []
        var contains: [Int] = []
        // Each word typed starts one of the name's, wherever: "sleep 30" for "Sleep Timer 30 Minutes".
        var everyWord: [Int] = []
        let typed = q.split { !$0.isLetter && !$0.isNumber }
        for (index, name) in names.enumerated() {
            let folded = fold(name)
            let words = folded.split { !$0.isLetter && !$0.isNumber }
            if words.contains(where: { $0.hasPrefix(q) }) || folded.hasPrefix(q) {
                prefix.append(index)
            } else if folded.contains(q) {
                contains.append(index)
            } else if typed.count > 1, typed.allSatisfy({ word in words.contains { $0.hasPrefix(word) } }) {
                everyWord.append(index)
            }
        }
        return prefix + contains + everyWord
    }
}
