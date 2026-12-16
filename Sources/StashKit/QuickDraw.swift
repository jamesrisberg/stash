import Foundation

/// One thing the quick-draw wheel can paste: a text snippet, an image snippet, or an image in
/// the image folder that has no codename yet.
public struct QuickDrawItem: Equatable, Identifiable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// A text snippet, with its one-line preview.
        case text(preview: String)
        /// An image, by its path relative to the image folder.
        case image(path: String)
    }

    /// The snippet's id, or `file:<path>` for an image without a snippet.
    public var id: String
    public var title: String
    /// The codename or keyword; empty when it has none.
    public var keyword: String
    public var kind: Kind
    public var isFavorite: Bool
    /// The snippet it is; nil for an image without one.
    public var snippetID: String?

    public init(id: String, title: String, keyword: String, kind: Kind, isFavorite: Bool = false, snippetID: String? = nil) {
        self.id = id
        self.title = title
        self.keyword = keyword
        self.kind = kind
        self.isFavorite = isFavorite
        self.snippetID = snippetID
    }

    public var imagePath: String? { if case .image(let p) = kind { return p } else { return nil } }
    public var isImage: Bool { imagePath != nil }

    /// The id an image without a snippet goes by.
    public static func fileID(_ path: String) -> String { "file:" + path }
    /// The path in a `fileID`, or nil for a snippet's id.
    public static func filePath(fromID id: String) -> String? { id.hasPrefix("file:") ? String(id.dropFirst(5)) : nil }
}

/// Builds and searches what the wheel shows.
public enum QuickDraw {
    /// The default and the range of the `favoriteLimit` setting: how many favourites the wheel holds.
    public static let defaultFavoriteLimit = 8
    public static let favoriteLimitRange = 1...12
    /// Results the wheel shows for a search: one ring's worth.
    public static let searchLimit = 12

    /// Everything the wheel can paste: every text snippet, every image snippet whose file is
    /// there (not in `missing`), and every image in the folder no snippet names.
    public static func items(snippets: [Snippet], favorites: [String], images: [LibraryImage],
                             missing: Set<String> = []) -> [QuickDrawItem] {
        let starred = Set(favorites)
        var named = Set<String>()
        var result: [QuickDrawItem] = []
        for s in snippets {
            if let path = s.image {
                named.insert(path)
                guard !missing.contains(s.id) else { continue }
            }
            result.append(item(s, favorite: starred.contains(s.id)))
        }
        for image in images where !named.contains(image.path) {
            result.append(QuickDrawItem(id: QuickDrawItem.fileID(image.path), title: ImageLibrary.displayName(for: image.url.lastPathComponent),
                                        keyword: "", kind: .image(path: image.path)))
        }
        return result
    }

    /// The favourites, in the wheel's order, leaving out images whose file is missing.
    public static func favorites(snippets: [Snippet], favorites: [String], missing: Set<String> = []) -> [QuickDrawItem] {
        let byID = Dictionary(snippets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return favorites.compactMap { id in
            guard let s = byID[id], !missing.contains(id) else { return nil }
            return item(s, favorite: true)
        }
    }

    static func item(_ s: Snippet, favorite: Bool) -> QuickDrawItem {
        let kind: QuickDrawItem.Kind = s.image.map { .image(path: $0) } ?? .text(preview: SnippetSearch.preview(s.text))
        let title = s.name.isEmpty ? (s.image.map { ImageLibrary.displayName(for: ($0 as NSString).lastPathComponent) } ?? s.keyword) : s.name
        return QuickDrawItem(id: s.id, title: title, keyword: s.keyword, kind: kind, isFavorite: favorite, snippetID: s.id)
    }

    /// Matches for `query`, best first, at most `limit`. Case-insensitive: codename equal to the
    /// query, codename starting with it, title starting with it, a word of the title starting with
    /// it, codename containing it, title containing it, an image's folder path containing it.
    /// Within a rank favourites come first, then named items, then by title. An empty query lists
    /// the favourites, then everything else named, then the rest.
    public static func search(_ items: [QuickDrawItem], query: String, limit: Int = searchLimit) -> [QuickDrawItem] {
        searchScored(items, query: query, limit: limit).map(\.item)
    }

    /// Matches for `query`, best first, with a 0...1 relevance score (nil when `query` is empty)
    /// for cross-app ranking in MacHUD's search bar.
    public static func searchScored(_ items: [QuickDrawItem], query: String, limit: Int = searchLimit) -> [(item: QuickDrawItem, score: Double?)] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let scored: [(Int, QuickDrawItem)] = items.compactMap { item in
            guard !q.isEmpty else { return (0, item) }
            return score(item, q).map { ($0, item) }
        }
        let sorted = scored.sorted { a, b in
            if a.0 != b.0 { return a.0 < b.0 }
            if a.1.isFavorite != b.1.isFavorite { return a.1.isFavorite }
            if a.1.keyword.isEmpty != b.1.keyword.isEmpty { return !a.1.keyword.isEmpty }
            return a.1.title.localizedCaseInsensitiveCompare(b.1.title) == .orderedAscending
        }
        let tierScores = [1.0, 0.94, 0.88, 0.82, 0.74, 0.66, 0.58]
        return sorted.prefix(max(0, limit)).enumerated().map { index, pair in
            guard !q.isEmpty else { return (pair.1, nil) }
            let base = tierScores.indices.contains(pair.0) ? tierScores[pair.0] : 0.5
            let favoriteBoost = (pair.1.isFavorite && pair.0 > 0) ? 0.02 : 0.0
            let decay = index == 0 ? 0.0 : min(0.04, Double(index) * 0.002)
            let normalized = max(0.0, min(1.0, base + favoriteBoost - decay))
            return (pair.1, normalized)
        }
    }

    private static func score(_ item: QuickDrawItem, _ q: String) -> Int? {
        let keyword = item.keyword.lowercased()
        // A codename's leading punctuation (`;cat`) need not be typed.
        let bareKeyword = String(keyword.drop { !$0.isLetter && !$0.isNumber })
        let title = item.title.lowercased()
        if !keyword.isEmpty && (keyword == q || bareKeyword == q) { return 0 }
        if !keyword.isEmpty && (keyword.hasPrefix(q) || bareKeyword.hasPrefix(q)) { return 1 }
        if title.hasPrefix(q) { return 2 }
        if title.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(q) }) { return 3 }
        if keyword.contains(q) { return 4 }
        if title.contains(q) { return 5 }
        if let path = item.imagePath, path.lowercased().contains(q) { return 6 }
        return nil
    }
}
