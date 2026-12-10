import Foundation

/// A piece of text or an image to reuse: inserted from MacHUD's search bar (`snippets insert`)
/// or the quick-draw wheel, or typed as its keyword and inserted in place when `autoExpand` is
/// on and expansion is switched on.
///
/// An image snippet (`image` set) is a file in the image folder (the `imageFolder` setting),
/// named by its path relative to that folder; its keyword is its codename and `text` is unused.
/// `fingerprint` is the file as it was when it was named, so a renamed or moved file is found
/// again (`ImageLibrary.reconcile`).
public struct Snippet: Codable, Equatable, Identifiable, Sendable {
    /// Alfred's uid for an imported snippet (so a re-import updates it), else a UUID.
    public var id: String
    public var name: String
    public var keyword: String
    /// May hold `{date}`, `{time}` and `{clipboard}`, filled in when the snippet is inserted.
    public var text: String
    public var collection: String
    public var autoExpand: Bool
    /// The image's path relative to the image folder; nil for a text snippet.
    public var image: String?
    public var fingerprint: ImageFingerprint?

    public init(id: String = UUID().uuidString, name: String, keyword: String, text: String,
                collection: String = SnippetStore.defaultCollection, autoExpand: Bool = true,
                image: String? = nil, fingerprint: ImageFingerprint? = nil) {
        self.id = id
        self.name = name
        self.keyword = keyword
        self.text = text
        self.collection = collection
        self.autoExpand = autoExpand
        self.image = image
        self.fingerprint = fingerprint
    }

    public var isImage: Bool { image != nil }

    /// The collection image snippets are listed under.
    public static let imageCollection = "Images"
}

/// The snippets, their collections and the favourites, kept in `snippets.json` next to the
/// history (`{"version": 1, "collections": [...], "snippets": [...], "favorites": [...]}`) and
/// rewritten atomically on every change. Collections are listed by name, so an empty one
/// survives. `favorites` is the quick-draw wheel's snippet ids, in the wheel's order.
public final class SnippetStore {
    public static let fileName = "snippets.json"
    public static let defaultCollection = "Default Collection"

    public enum StoreError: Error, CustomStringConvertible, Equatable {
        case collectionNotEmpty(String)
        case favoritesFull(Int)
        case noSnippet(String)
        public var description: String {
            switch self {
            case .collectionNotEmpty(let name): return "collection \(name) still has snippets"
            case .favoritesFull(let limit): return "the wheel holds \(limit) favourites; unstar one first"
            case .noSnippet(let id): return "no snippet \(id)"
            }
        }
    }

    private struct File: Codable {
        var version = 1
        var collections: [String]
        var snippets: [Snippet]
        /// Missing in files written before favourites existed.
        var favorites: [String]?
    }

    public let fileURL: URL
    public private(set) var snippets: [Snippet] = []
    /// Every collection name, in the order they were added (snippets' collections included).
    public private(set) var collections: [String] = []
    /// Favourite snippet ids, in the wheel's order; every id names a snippet.
    public private(set) var favorites: [String] = []
    /// Anything changed (after it was saved).
    public var onChange: (() -> Void)?

    public init(directory: URL) {
        fileURL = directory.appending(path: Self.fileName)
    }

    /// Reads the file; no file is an empty store. An unreadable file throws and is left as it is.
    public func load() throws {
        guard FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)) else {
            snippets = []
            collections = []
            favorites = []
            return
        }
        let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: fileURL))
        snippets = file.snippets
        collections = Self.merged(file.collections, file.snippets.map(\.collection))
        favorites = Self.kept(file.favorites ?? [], in: file.snippets)
    }

    public func isFavorite(_ id: String) -> Bool { favorites.contains(id) }

    /// The favourite snippets, in the wheel's order.
    public var favoriteSnippets: [Snippet] { favorites.compactMap(snippet(id:)) }

    /// Stars or unstars a snippet. Starring one more than `limit` throws `favoritesFull`;
    /// starring a favourite or unstarring a non-favourite changes nothing.
    public func setFavorite(_ id: String, _ on: Bool, limit: Int) throws {
        guard snippet(id: id) != nil else { throw StoreError.noSnippet(id) }
        guard on != isFavorite(id) else { return }
        if on {
            guard favorites.count < limit else { throw StoreError.favoritesFull(limit) }
            try commit(snippets, collections, favorites + [id])
        } else {
            try commit(snippets, collections, favorites.filter { $0 != id })
        }
    }

    /// Moves a favourite to `index` in the wheel's order (clamped).
    public func moveFavorite(_ id: String, to index: Int) throws {
        guard let from = favorites.firstIndex(of: id) else { throw StoreError.noSnippet(id) }
        var next = favorites
        next.remove(at: from)
        next.insert(id, at: min(max(0, index), next.count))
        try commit(snippets, collections, next)
    }

    public func snippet(id: String) -> Snippet? { snippets.first { $0.id == id } }

    /// Collection names, case-insensitively sorted.
    public var sortedCollections: [String] {
        collections.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Adds `snippet`, or replaces the one with its id. Returns whether it was new.
    @discardableResult
    public func upsert(_ snippet: Snippet) throws -> Bool {
        var next = snippets
        let isNew: Bool
        if let i = next.firstIndex(where: { $0.id == snippet.id }) {
            next[i] = snippet
            isNew = false
        } else {
            next.append(snippet)
            isNew = true
        }
        try commit(next, Self.merged(collections, [snippet.collection]), favorites)
        return isNew
    }

    /// Adds or replaces several snippets at once (one write), keeping the order of those it
    /// replaces: the image folder's reconcile path.
    public func upsert(contentsOf changed: [Snippet]) throws {
        guard !changed.isEmpty else { return }
        var next = snippets
        for snippet in changed {
            if let i = next.firstIndex(where: { $0.id == snippet.id }) { next[i] = snippet } else { next.append(snippet) }
        }
        try commit(next, Self.merged(collections, changed.map(\.collection)), favorites)
    }

    public func remove(id: String) throws {
        try commit(snippets.filter { $0.id != id }, collections, favorites.filter { $0 != id })
    }

    public func addCollection(_ name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try commit(snippets, Self.merged(collections, [trimmed]), favorites)
    }

    /// Removes an empty collection; one with snippets throws.
    public func removeCollection(_ name: String) throws {
        guard !snippets.contains(where: { $0.collection == name }) else { throw StoreError.collectionNotEmpty(name) }
        try commit(snippets, collections.filter { $0 != name }, favorites)
    }

    /// Replaces everything at once (one write): the import's path.
    func replace(snippets newSnippets: [Snippet], collections newCollections: [String]) throws {
        try commit(newSnippets, Self.merged(newCollections, newSnippets.map(\.collection)), favorites)
    }

    private func commit(_ newSnippets: [Snippet], _ newCollections: [String], _ newFavorites: [String]) throws {
        let keptFavorites = Self.kept(newFavorites, in: newSnippets)
        let file = File(collections: newCollections, snippets: newSnippets, favorites: keptFavorites)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(file).write(to: fileURL, options: .atomic)
        snippets = newSnippets
        collections = newCollections
        favorites = keptFavorites
        onChange?()
    }

    /// `ids` without duplicates or ids no snippet has.
    private static func kept(_ ids: [String], in snippets: [Snippet]) -> [String] {
        let known = Set(snippets.map(\.id))
        var seen = Set<String>()
        return ids.filter { known.contains($0) && seen.insert($0).inserted }
    }

    /// `base` followed by the names in `extra` it lacks, in order, without duplicates.
    private static func merged(_ base: [String], _ extra: [String]) -> [String] {
        var seen = Set<String>()
        return (base + extra).filter { seen.insert($0).inserted }
    }
}
