import Foundation
import KinofinKit

/// The Custom Headers form, as first run, Add Address and a server's own settings show it.
public struct HeaderForm: Equatable, Sendable {
    public struct Row: Identifiable, Equatable, Sendable {
        public fileprivate(set) var id = UUID()
        /// What is typed. Kept as headers, which never print their values.
        private var typed = ServerHeader(name: "", value: "")
        private var saved: ServerHeader?

        init(saved: ServerHeader? = nil) {
            (typed.name, self.saved) = (saved?.name ?? "", saved)
        }

        public var name: String {
            get { typed.name }
            set { typed.name = newValue }
        }
        /// Empty for one the Keychain holds: it is never shown again, and stays unless another is typed.
        public var value: String {
            get { typed.value }
            set { typed.value = newValue }
        }
        /// In the empty field.
        public var placeholder: String { saved == nil ? ServerAccessWords.value : ServerAccessWords.saved }

        fileprivate var header: ServerHeader {
            let value = typed.value.trimmingCharacters(in: .whitespacesAndNewlines)
            // Typed by hand, the colon behind a name stays in its field: no name has one.
            return ServerHeader(
                name: typed.name.trimmingCharacters(in: .whitespacesAndNewlines.union([":"])),
                value: value.isEmpty ? saved?.value ?? "" : value)
        }
        fileprivate var key: String { header.name.lowercased() }
        fileprivate var isBlank: Bool { header.name.isEmpty && typed.value.isEmpty }
        /// What is wrong with what is there. A field still empty is no mistake yet.
        public var problem: ServerHeader.Problem? {
            var header = header
            if header.name.isEmpty { return nil }
            if header.value.isEmpty { header.value = "-" }
            return header.problem
        }
    }

    public var rows: [Row] { didSet { rows = Self.takingLinesApart(rows, was: oldValue) } }

    /// `saved`: what the server has already. `blank`: with none, one empty row to type in. The Mac's Details has none, as
    /// most servers need no header and everybody sees it.
    public init(saved: [ServerHeader] = [], blank: Bool = true) {
        rows = saved.map(Row.init)
        if rows.isEmpty, blank { add() }
    }

    /// Empty rows are nothing.
    public var headers: [ServerHeader] { rows.filter { !$0.isBlank }.map(\.header) }
    /// Whether what is there can be sent. An empty form can: it sends nothing.
    public var isReady: Bool { headers.allSatisfy { $0.problem == nil } }
    /// The first row's that has one.
    public var problem: ServerHeader.Problem? { rows.lazy.compactMap(\.problem).first }

    /// What a field writes to. The Mac's, on its way out, sends once more what was pasted into it, and by its place in
    /// the list that would go to another row: one that is gone takes nothing.
    public subscript(id: Row.ID) -> Row {
        get { rows.first { $0.id == id } ?? Row() }
        set { if let i = rows.firstIndex(where: { $0.id == id }) { rows[i] = newValue } }
    }

    public mutating func add() { rows.append(Row()) }
    public mutating func remove(_ id: Row.ID) { rows.removeAll { $0.id == id } }

    /// Cloudflare gives whole lines to copy, "Name: value", and two of them. Pasted into either field, a line fills its
    /// row. One with another name gets a row of its own, as do the lines after it: a field of one line has made the
    /// break between them a space. A row there under the same name goes: beside a new ID the old secret was still sent.
    private static func takingLinesApart(_ rows: [Row], was old: [Row]) -> [Row] {
        /// What was pasted into a field, behind, before or over what was there. Typed by hand, a line comes a letter at
        /// a time and stays as it is: a value may have a colon in it. Without a value at its end it isn't all of it:
        /// what was there is the end of what was pasted over it, the same lines once more.
        func added(to new: String, was old: String, _ line: Regex<Substring>) -> Substring? {
            guard abs(new.count - old.count) > 1 else { return nil }
            return [
                new.hasPrefix(old) ? new.dropFirst(old.count) : "", new.hasSuffix(old) ? new.dropLast(old.count) : "",
                new[...],
            ].first { $0.prefixMatch(of: line) != nil && !$0.contains(/:\s*$/) }
        }
        var pasted: [Row.ID: String] = [:]
        let split = rows.flatMap { row -> [Row] in
            var row = row
            let before = old.first { $0.id == row.id } ?? Row()
            let text: Substring
            if let lines = added(to: row.name, was: before.name, /\s*\w[^\s:]*:/) {
                (text, row.name) = (lines, before.header.value.isEmpty ? "" : before.name)
            } else if let lines = added(to: row.value, was: before.value, /\s*\w[\w\-]*:\s+\S/) {
                (text, row.value) = (lines, before.value)
            } else {
                return [row]
            }
            // Another row to the views: a Mac's field shows what was pasted, secret and all, for as long as the cursor
            // is in it, whatever the form has made of it.
            row.id = UUID()
            var made: [Row] = []
            for line in text.split(separator: /\s+(?=[A-Za-z0-9\-]+:\s)/) {
                let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                let fits = made.isEmpty && ["", parts[0].lowercased()].contains(row.key)
                var next = fits ? row : Row()
                next.name = parts[0]
                if let value = parts.dropFirst().first, !value.isEmpty {
                    next.value = value
                    pasted[next.id] = next.key
                }
                if made.isEmpty, !fits { made.append(row) }
                made.append(next)
            }
            return made
        }
        return split.filter { pasted[$0.id] != nil || !pasted.values.contains($0.key) }
    }
}
