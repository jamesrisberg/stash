import Foundation

/// Finding snippets by name, keyword or collection (`snippets list query=`, the Snippets
/// window), and the one-line preview MacHUD's search bar shows.
public enum SnippetSearch {
    public static let previewLength = 80

    /// Matching snippets, best first: keyword equal to the query, keyword starting with it,
    /// name starting with it, a word of the name starting with it, keyword containing it, name
    /// containing it, collection containing it. Case-insensitive; ties by collection, then name.
    /// An empty query lists everything by collection, then name.
    public static func rank(_ snippets: [Snippet], query: String) -> [Snippet] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let scored: [(Int, Snippet)] = snippets.compactMap { s in
            guard !q.isEmpty else { return (0, s) }
            return score(s, q).map { ($0, s) }
        }
        return scored.sorted { a, b in
            if a.0 != b.0 { return a.0 < b.0 }
            return ordered(a.1, b.1)
        }.map(\.1)
    }

    private static func score(_ s: Snippet, _ q: String) -> Int? {
        let keyword = s.keyword.lowercased()
        let name = s.name.lowercased()
        if keyword == q { return 0 }
        if keyword.hasPrefix(q) { return 1 }
        if name.hasPrefix(q) { return 2 }
        if name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(q) }) { return 3 }
        if keyword.contains(q) { return 4 }
        if name.contains(q) { return 5 }
        if s.collection.lowercased().contains(q) { return 6 }
        // An image snippet is found by its file too.
        if let image = s.image, image.lowercased().contains(q) { return 7 }
        return nil
    }

    /// By collection, then name, case-insensitively.
    public static func ordered(_ a: Snippet, _ b: Snippet) -> Bool {
        let c = a.collection.localizedCaseInsensitiveCompare(b.collection)
        if c != .orderedSame { return c == .orderedAscending }
        return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
    }

    /// `text` on one line (runs of whitespace and line breaks become one space), cut to
    /// `previewLength` characters with an ellipsis.
    public static func preview(_ text: String) -> String {
        let line = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard line.count > previewLength else { return line }
        return String(line.prefix(previewLength)).trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// Keywords that get in each other's way while typed.
public enum SnippetKeywords {
    /// Whether typing `longer` would expand `shorter` before `longer` is finished: `shorter`
    /// ends somewhere inside `longer` before its last character (`;cat` inside `;catdance`).
    /// A keyword that only ends `longer` (`cat` in `;bobcat`) does not: the longer wins there.
    public static func shadows(_ shorter: String, _ longer: String) -> Bool {
        guard !shorter.isEmpty, shorter.count < longer.count else { return false }
        var start = longer.startIndex
        while let range = longer.range(of: shorter, range: start..<longer.endIndex) {
            if range.upperBound < longer.endIndex { return true }
            start = longer.index(after: range.lowerBound)
        }
        return false
    }

    /// The snippet whose keyword gets in the way of `keyword` (the same keyword, one that
    /// expands while `keyword` is typed, or one `keyword` expands inside of), if any, leaving
    /// out `excluding`.
    public static func clash(_ keyword: String, in snippets: [Snippet], excluding id: String?) -> Snippet? {
        guard !keyword.isEmpty else { return nil }
        return snippets.first { s in
            s.id != id && !s.keyword.isEmpty
                && (s.keyword == keyword || shadows(s.keyword, keyword) || shadows(keyword, s.keyword))
        }
    }

    /// The warning for `clash` against `keyword`.
    public static func warning(_ keyword: String, clash: Snippet) -> String {
        let name = clash.name.isEmpty ? clash.keyword : clash.name
        if clash.keyword == keyword { return "\u{201C}\(name)\u{201D} has this keyword too." }
        if shadows(clash.keyword, keyword) { return "Typing this pastes \u{201C}\(name)\u{201D} (\(clash.keyword)) before it is finished." }
        return "Typing \(clash.keyword) (\u{201C}\(name)\u{201D}) pastes this before it is finished."
    }
}

/// A path for display and settings: the home folder at its start as `~`.
public enum HomePath {
    public static func abbreviate(_ path: String, home: String = NSHomeDirectory()) -> String {
        let h = home.hasSuffix("/") ? String(home.dropLast()) : home
        if path == h { return "~" }
        if path.hasPrefix(h + "/") { return "~" + path.dropFirst(h.count) }
        return path
    }
}
