import CryptoKit
import Foundation

/// A file as it was when it was named: its size and content hash. Finds an image snippet's
/// file again after it was renamed or moved inside the image folder.
public struct ImageFingerprint: Codable, Equatable, Hashable, Sendable {
    public var size: Int64
    /// Hex SHA-256 of the file's bytes.
    public var sha256: String
    public init(size: Int64, sha256: String) {
        self.size = size
        self.sha256 = sha256
    }
}

/// One image file in the image folder.
public struct LibraryImage: Equatable, Hashable, Identifiable, Sendable {
    /// The path relative to the image folder, with `/` between folders: the id an image
    /// snippet stores.
    public var path: String
    public var url: URL
    public var size: Int64
    public var modified: Date?

    public init(path: String, url: URL, size: Int64, modified: Date? = nil) {
        self.path = path
        self.url = url
        self.size = size
        self.modified = modified
    }

    public var id: String { path }
    /// The file name without its extension.
    public var name: String { (url.lastPathComponent as NSString).deletingPathExtension }
    /// The subfolder it is in, relative to the image folder; empty at the top.
    public var folder: String { (path as NSString).deletingLastPathComponent }
    public var isAnimated: Bool { ImageLibrary.animatedExtensions.contains(url.pathExtension.lowercased()) }
}

/// The image folder: which files count, reading them, finding renamed files again, and writing
/// a new image into it.
public enum ImageLibrary {
    /// Image types the folder lists (lowercased extensions).
    public static let extensions: Set<String> = ["gif", "png", "jpg", "jpeg", "webp", "heic", "heif", "tif", "tiff", "bmp", "apng"]
    static let animatedExtensions: Set<String> = ["gif", "apng"]
    /// Files listed at most: a folder bigger than this is not a meme folder.
    public static let maxFiles = 5000
    /// Folders deep below the image folder that are still listed.
    public static let maxDepth = 4

    /// The image files under `folder`, sorted by path; hidden files, packages and anything
    /// deeper than `maxDepth` are left out. A missing folder lists nothing.
    public static func scan(_ folder: URL) -> [LibraryImage] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        let root = folder.standardizedFileURL.resolvingSymlinksInPath()
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        let rootComponents = root.pathComponents
        var images: [LibraryImage] = []
        for case let url as URL in walker {
            let relative = Array(url.resolvingSymlinksInPath().pathComponents.dropFirst(rootComponents.count))
            if relative.count > maxDepth + 1 { walker.skipDescendants(); continue }
            guard extensions.contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            images.append(LibraryImage(path: relative.joined(separator: "/"), url: url,
                                       size: Int64(values.fileSize ?? 0), modified: values.contentModificationDate))
            if images.count >= maxFiles { break }
        }
        return images.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    /// The file's size and SHA-256, read in 1 MB pieces.
    public static func fingerprint(of url: URL) throws -> ImageFingerprint {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var size: Int64 = 0
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
            size += Int64(chunk.count)
        }
        return ImageFingerprint(size: size, sha256: hasher.finalize().map { String(format: "%02x", $0) }.joined())
    }

    /// What a rescan found about the image snippets.
    public struct Reconciliation: Equatable, Sendable {
        /// Image snippets to save again: those whose file moved (with the new path), and those
        /// whose file is in place but changed size or had no fingerprint (with a fresh one, so a
        /// later rename is still followed).
        public var moved: [Snippet] = []
        /// Ids of image snippets whose file is gone and was not found under another name.
        public var missing: Set<String> = []
        public init(moved: [Snippet] = [], missing: Set<String> = []) {
            self.moved = moved
            self.missing = missing
        }
    }

    /// Matches image snippets to the folder's files. A snippet whose path is still there keeps
    /// it. One whose file is gone takes the unclaimed file with the same fingerprint (a rename
    /// or a move inside the folder); `fingerprint` is asked only for unclaimed files whose size
    /// matches a missing snippet's, so a rescan reads few files. Otherwise it is missing (kept,
    /// not deleted: the folder may be on a drive that is not mounted).
    public static func reconcile(_ snippets: [Snippet], images: [LibraryImage],
                                 fingerprint: (LibraryImage) -> ImageFingerprint?) -> Reconciliation {
        let byPath = Dictionary(images.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        var claimed = Set<String>()
        var lost: [Snippet] = []
        var result = Reconciliation()
        for var snippet in snippets {
            guard let path = snippet.image else { continue }
            if let image = byPath[path] {
                claimed.insert(path)
                // Edited in place (or never fingerprinted): fingerprint it again.
                if snippet.fingerprint?.size != image.size, let print = fingerprint(image) {
                    snippet.fingerprint = print
                    result.moved.append(snippet)
                }
            } else {
                lost.append(snippet)
            }
        }
        guard !lost.isEmpty else { return result }
        let wantedSizes = Set(lost.compactMap { $0.fingerprint?.size })
        var unclaimed: [ImageFingerprint: [LibraryImage]] = [:]
        for image in images where !claimed.contains(image.path) && wantedSizes.contains(image.size) {
            if let print = fingerprint(image) { unclaimed[print, default: []].append(image) }
        }
        for var snippet in lost {
            if let print = snippet.fingerprint, var candidates = unclaimed[print], !candidates.isEmpty {
                let found = candidates.removeFirst()
                unclaimed[print] = candidates
                snippet.image = found.path
                result.moved.append(snippet)
            } else {
                result.missing.insert(snippet.id)
            }
        }
        return result
    }

    /// A codename to offer for a file: `;` and its name's letters and digits, lowercased
    /// (`Distracted Boyfriend.gif` → `;distractedboyfriend`), cut to 24 characters. The `;`
    /// keeps an ordinary word from pasting an image while you type.
    public static func suggestedCodename(for fileName: String) -> String {
        let base = (fileName as NSString).deletingPathExtension.lowercased()
        let kept = base.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) && $0.isASCII }
        let slug = String(String.UnicodeScalarView(kept).prefix(24))
        return ";" + (slug.isEmpty ? "image" : slug)
    }

    /// A display name for a file: its name without the extension, with `-` and `_` as spaces.
    public static func displayName(for fileName: String) -> String {
        (fileName as NSString).deletingPathExtension
            .replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
    }

    /// Writes `data` into `folder` as `<name>.<ext>`, adding ` 2`, ` 3`, ... when that name is
    /// taken, and returns the file. The name is cleaned of `/` and `:` and leading dots.
    public static func write(_ data: Data, named name: String, extension ext: String, into folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var base = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasPrefix(".") { base.removeFirst() }
        if base.isEmpty { base = "Image" }
        var url = folder.appending(path: "\(base).\(ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            url = folder.appending(path: "\(base) \(n).\(ext)")
            n += 1
        }
        try data.write(to: url, options: .withoutOverwriting)
        return url
    }

    /// The image file a clip can be saved to the image folder from: an image clip's blob (a PNG,
    /// or a GIF when the copy carried one), or a files clip holding one image file. Nil for
    /// anything else.
    public static func source(of clip: Clip, blobURL: URL?) -> URL? {
        switch clip.kind {
        case .image: return blobURL
        case .files:
            guard let urls = clip.fileURLs, urls.count == 1, extensions.contains(urls[0].pathExtension.lowercased()) else { return nil }
            return urls[0]
        case .text, .richText, .url: return nil
        }
    }

    /// The path of `url` relative to `folder`, or nil when it is not inside it.
    public static func relativePath(of url: URL, in folder: URL) -> String? {
        let root = folder.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let file = url.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        guard file.count > root.count, Array(file.prefix(root.count)) == root else { return nil }
        return file.dropFirst(root.count).joined(separator: "/")
    }
}
