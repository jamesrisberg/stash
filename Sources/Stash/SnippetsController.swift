import AppKit
import Combine
import FileKit
import HUDKit
import StashKit

/// Snippets: the store, the Alfred import, keyword expansion, the image folder, the quick-draw
/// favourites and the `snippets` socket verb (see docs/CONTRACT.md). Expansion follows the
/// `snippetExpansion` setting; the key tap and the system driver are the only parts that touch
/// the keyboard, and tests replace both. The image folder (`imageFolder`) is watched: a file
/// added, renamed or removed there shows at once, and an image snippet follows its file.
@MainActor
final class SnippetsController: ObservableObject {
    static let command = "snippets"
    static let actions = ["list", "insert", "import-alfred", "expansion", "library", "favorite", "favorites",
                          "codename", "save-clip", "folder", "wheel"]
    static let defaultListLimit = 50
    /// Gives the key that completed a keyword time to reach the app before it is deleted.
    static let expansionDelay: TimeInterval = 0.02
    /// Gives MacHUD's search bar time to close and hand focus back before `insert` pastes.
    static let insertDelay: TimeInterval = 0.12
    /// MacHUD, whose search bar finds snippets by keyword: typing one there searches, it must
    /// not expand.
    static let machudBundleID = "com.jrisberg.machud"
    /// termHUD, a persistent terminal panel where typing must never expand keywords.
    static let termHUDBundleID = "xyz.machud.termhud"
    /// Apps where keywords never expand, beside the `ignoreList` setting: Stash itself (a
    /// keyword typed into the Snippets editor), MacHUD and termHUD. For expansion only;
    /// clipboard recording is unaffected.
    static let expansionIgnored: Set<String> = [AppModel.bundleID, machudBundleID, termHUDBundleID]

    let store: SnippetStore
    let engine = SnippetExpansionEngine()
    let alfredFolder: URL
    private let model: AppModel
    /// Inserts for both expansion and `insert`, so one pending clipboard restore covers both.
    private let inserter: SnippetInserter

    @Published private(set) var snippets: [Snippet] = []
    @Published private(set) var collections: [String] = []
    /// The quick-draw favourites' snippet ids, in the wheel's order.
    @Published private(set) var favorites: [String] = []
    /// The image folder's images.
    @Published private(set) var library: [LibraryImage] = []
    /// Image snippets whose file is not in the folder (renamed outside it, deleted, or the folder
    /// is not there): kept, but never inserted or shown on the wheel.
    @Published private(set) var missingImages: Set<String> = []
    /// The image folder, from the `imageFolder` setting.
    private(set) var imageFolder: URL?
    /// Whether the key tap is running (expansion is on and Accessibility granted).
    @Published private(set) var expansionActive = false

    var accessibilityScope: () -> HUDAccessibility.Scope = { .current }
    private func isTrusted() -> Bool { accessibilityScope() != .none }
    var canSimulatePaste: () -> Bool
    var isElectronFrontmost: () -> Bool = { SystemSnippetDriver.isElectron(NSWorkspace.shared.frontmostApplication) }
    var schedule: (TimeInterval, @escaping @MainActor @Sendable () -> Void) -> Void = { delay, work in
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            work()
        }
    }
    var placeholders: SnippetPlaceholders
    /// Runs before a paste from `insert` (the app hides its panel).
    var willPaste: (() -> Void)?
    /// Opens the quick-draw wheel (`wheel`), searching for the query when one is given; closes
    /// it with nil. Set by the app.
    var showWheel: ((_ query: String?, _ open: Bool) -> Void)?
    /// A paste was wanted but Stash lacks Accessibility (the app asks for it). Set by the app.
    var onAccessibilityMissing: (() -> Void)?
    /// Finds a history clip for `save-clip` (by `index=` or `id=`) and its blob. Set by the app.
    var clipLookup: ((_ args: [String: String]) throws -> (Clip, URL?))?
    /// Watches the image folder; off in tests, which call `rescanImages()`.
    var watchesFolder = true
    private let folderWatcher = FileSystemWatcher(latency: 0.4)
    /// The keyboard watcher; nil in tests and snapshots, where nothing is watched.
    private(set) var tap: SnippetKeyTap?
    private var settingsSink: AnyCancellable?

    init(model: AppModel, driver: SnippetInsertionDriver, alfredFolder: URL = AlfredSnippetImporter.defaultFolder()) {
        self.model = model
        inserter = SnippetInserter(driver: driver)
        self.alfredFolder = alfredFolder
        store = SnippetStore(directory: model.directory)
        canSimulatePaste = { [weak model] in model?.canSimulatePaste ?? false }
        placeholders = SnippetPlaceholders(clipboard: { [weak model] in model?.pasteboard.string(forType: .string) })
        do {
            try store.load()
        } catch {
            // Keep the unreadable file for the user (moved aside) and start empty, as the history does.
            let aside = store.fileURL.deletingPathExtension()
                .appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: store.fileURL, to: aside)
            NSLog("Stash: snippets unreadable (%@); moved to %@", error.localizedDescription, aside.path(percentEncoded: false))
            model.flash("Snippets file was unreadable; kept as \(aside.lastPathComponent)", seconds: 6)
        }
        store.onChange = { [weak self] in self?.storeChanged() }
        storeChanged()
        apply(model.settings)
        settingsSink = model.$settings.sink { [weak self] settings in self?.apply(settings) }
    }

    /// Starts watching the keyboard when expansion is on (the app calls this; tests do not).
    func startWatching() {
        let tap = SnippetKeyTap()
        tap.onKey = { [weak self] key, context in self?.keyTyped(key, context: context) }
        tap.onReset = { [weak self] in self?.engine.reset() }
        tap.onActiveChange = { [weak self] active in self?.expansionActive = active }
        self.tap = tap
        tap.setEnabled(model.settings.snippetExpansion)
    }

    private func storeChanged() {
        snippets = store.snippets
        collections = store.sortedCollections
        favorites = store.favorites
        refreshEngine()
    }

    /// Keywords of image snippets whose file is missing do not expand.
    private func refreshEngine() {
        engine.snippets = store.snippets.filter { !missingImages.contains($0.id) }
    }

    private func apply(_ settings: StashSettings) {
        engine.isEnabled = settings.snippetExpansion
        // Never in the ignored apps (password managers), Stash or MacHUD.
        engine.ignoredBundleIDs = Set(settings.ignoreList).union(Self.expansionIgnored)
        tap?.setEnabled(settings.snippetExpansion)
        let folder = settings.imageFolderURL?.standardizedFileURL
        if folder != imageFolder {
            imageFolder = folder
            folderWatcher.stop()
            if let folder, watchesFolder {
                folderWatcher.start(watching: folder) { [weak self] events in
                    MainActor.assumeIsolated {
                        guard Self.mayChangeImages(events) else { return }
                        self?.rescanImagesInBackground()
                    }
                }
            }
            rescanImages()
        }
    }

    /// Whether a batch of folder events can change the listing: any folder or image event, or
    /// one FSEvents could not detail. Other files (a download in progress) are ignored.
    nonisolated static func mayChangeImages(_ events: [FileEvent]) -> Bool {
        events.contains { e in
            !e.flags.contains(.isFile) || e.flags.contains(.mustScanSubDirs) || e.flags.contains(.rootChanged)
                || ImageLibrary.extensions.contains(e.url.pathExtension.lowercased())
        }
    }

    private var scanGeneration = 0

    /// Lists the folder off the main thread, then matches the snippets on it (a big or busy
    /// folder never stalls the app). A newer scan supersedes an older one still running.
    func rescanImagesInBackground() {
        guard let folder = imageFolder else { rescanImages(); return }
        scanGeneration += 1
        let generation = scanGeneration
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let images = ImageLibrary.scan(folder)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.scanGeneration == generation, self.imageFolder == folder else { return }
                    self.apply(images)
                }
            }
        }
    }

    // MARK: - The image folder

    /// Lists the folder again and matches the image snippets to its files: a renamed or moved
    /// file is followed, a gone one marked missing (kept, in case the folder comes back).
    func rescanImages() {
        scanGeneration += 1
        apply(imageFolder.map(ImageLibrary.scan) ?? [])
    }

    private func apply(_ images: [LibraryImage]) {
        let result = ImageLibrary.reconcile(store.snippets, images: images) { try? ImageLibrary.fingerprint(of: $0.url) }
        library = images
        missingImages = result.missing
        if !result.moved.isEmpty {
            do { try store.upsert(contentsOf: result.moved) } catch {
                NSLog("Stash: could not follow renamed images: %@", error.localizedDescription)
            }
        }
        refreshEngine()
    }

    /// The file an image path names in the folder.
    func imageURL(_ path: String) -> URL? { imageFolder?.appending(path: path) }

    /// The image snippet for the file at `path`, if it has one.
    func imageSnippet(path: String) -> Snippet? { store.snippets.first { $0.image == path } }

    /// Everything the wheel's search can paste.
    var quickDrawItems: [QuickDrawItem] {
        QuickDraw.items(snippets: store.snippets, favorites: store.favorites, images: library, missing: missingImages)
    }

    /// The wheel's favourites, in order.
    var quickDrawFavorites: [QuickDrawItem] {
        QuickDraw.favorites(snippets: store.snippets, favorites: store.favorites, missing: missingImages)
    }

    /// Gives the image at `path` a codename (and a name), making it an image snippet or
    /// updating the one it is. An empty keyword leaves it without one.
    @discardableResult
    func nameImage(path: String, keyword: String, name: String? = nil) throws -> Snippet {
        guard let url = imageURL(path), library.contains(where: { $0.path == path }) else {
            throw HUDControlError.invalid("no image \(path) in the image folder")
        }
        var snippet = imageSnippet(path: path) ?? Snippet(name: "", keyword: "", text: "", collection: Snippet.imageCollection,
                                                          image: path)
        snippet.keyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        if let name { snippet.name = name.trimmingCharacters(in: .whitespacesAndNewlines) }
        if snippet.fingerprint == nil { snippet.fingerprint = try? ImageLibrary.fingerprint(of: url) }
        try store.upsert(snippet)
        return snippet
    }

    /// Stars or unstars a wheel item: a snippet's id, or `file:<path>` for an image without a
    /// snippet (starring makes it one).
    func setFavorite(_ id: String, _ on: Bool) throws {
        var snippetID = id
        if let path = QuickDrawItem.filePath(fromID: id) {
            if let existing = imageSnippet(path: path) {
                snippetID = existing.id
            } else {
                guard on else { return }
                // A full wheel refuses before the file becomes a snippet.
                let limit = model.settings.favoriteLimit
                guard store.favorites.count < limit else { throw SnippetStore.StoreError.favoritesFull(limit) }
                snippetID = try nameImage(path: path, keyword: "").id
            }
        }
        try store.setFavorite(snippetID, on, limit: model.settings.favoriteLimit)
    }

    func moveFavorite(_ id: String, to index: Int) throws { try store.moveFavorite(id, to: index) }

    /// Saves a history clip's image into the image folder as `name` (or "Clip <date>") and makes
    /// it an image snippet with `keyword`, starred when `favorite`.
    @discardableResult
    func saveClip(_ clip: Clip, blobURL: URL?, name: String, keyword: String, favorite: Bool = false) throws -> Snippet {
        guard let folder = imageFolder else { throw HUDControlError.invalid("choose an image folder first (Snippets window > Images)") }
        // A full wheel refuses before anything is written, so a retry makes no copy.
        let limit = model.settings.favoriteLimit
        if favorite, store.favorites.count >= limit { throw SnippetStore.StoreError.favoritesFull(limit) }
        guard let source = ImageLibrary.source(of: clip, blobURL: blobURL) else {
            throw HUDControlError.invalid("that clip is not an image")
        }
        let data = try Data(contentsOf: source)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let fileName = trimmed.isEmpty ? Self.defaultClipName(clip.date) : trimmed
        let written = try ImageLibrary.write(data, named: fileName, extension: source.pathExtension.lowercased(), into: folder)
        rescanImages()
        guard let path = ImageLibrary.relativePath(of: written, in: folder) else {
            throw HUDControlError.invalid("saved \(written.lastPathComponent) outside the image folder")
        }
        let snippet = try nameImage(path: path, keyword: keyword, name: trimmed)
        if favorite { try store.setFavorite(snippet.id, true, limit: model.settings.favoriteLimit) }
        return snippet
    }

    static func defaultClipName(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Clip " + f.string(from: date)
    }

    /// Another snippet whose keyword gets in the way of `keyword` (`SnippetKeywords.clash`).
    func keywordClash(_ keyword: String, excluding id: String?) -> Snippet? {
        SnippetKeywords.clash(keyword, in: store.snippets, excluding: id)
    }

    /// Sets the image folder (the `imageFolder` setting); empty clears it.
    func setImageFolder(_ path: String) throws {
        var settings = model.settings
        settings.imageFolder = path
        try model.updateSettings(settings)
    }

    // MARK: - Expansion

    /// One key press from the tap: expands a completed keyword.
    func keyTyped(_ key: KeyInput, context: SnippetExpansionEngine.Context) {
        guard let match = engine.handle(key, context: context) else { return }
        schedule(Self.expansionDelay) { [weak self] in self?.insert(match.snippet, deleting: match.deleteCount) }
    }

    @discardableResult
    private func insert(_ snippet: Snippet, deleting deleteCount: Int) -> SnippetInserter.Method {
        guard let payload = payload(for: snippet) else {
            model.flash("\(snippet.keyword)'s image is not in the image folder", seconds: 4)
            return .failed
        }
        return insert(payload, deleting: deleteCount)
    }

    @discardableResult
    private func insert(_ payload: SnippetPayload, deleting deleteCount: Int) -> SnippetInserter.Method {
        if canSimulatePaste() && !isTrusted() { onAccessibilityMissing?() }
        // Text that cannot be pasted is typed (the inserter's own fallback); an image that cannot
        // be pasted is left on the clipboard, and said so.
        let canPaste = payload.text != nil ? canSimulatePaste() : canSimulatePaste() && isTrusted()
        let method = inserter.run(payload, deleteCount: deleteCount, canPaste: canPaste,
                                  restoreDelay: SnippetInserter.restoreDelay(electron: isElectronFrontmost()))
        switch method {
        case .copied: model.flash("Image copied; paste it with ⌘V", seconds: 4)
        case .failed: model.flash("Could not put that image on the clipboard", seconds: 4)
        case .paste, .type: break
        }
        return method
    }

    /// What `snippet` inserts: its expanded text, or its image file (nil when that is missing).
    func payload(for snippet: Snippet) -> SnippetPayload? {
        if let path = snippet.image {
            guard !missingImages.contains(snippet.id), let url = imageURL(path) else { return nil }
            return .image(url)
        }
        return .text(placeholders.expand(snippet.text))
    }

    /// What a wheel item inserts.
    func payload(for item: QuickDrawItem) -> SnippetPayload? {
        if let id = item.snippetID { return store.snippet(id: id).flatMap(payload(for:)) }
        return item.imagePath.flatMap(imageURL).map { .image($0) }
    }

    /// Pastes a wheel item into the frontmost app after `delay` (the wheel closes and focus
    /// settles first).
    func paste(_ item: QuickDrawItem, after delay: TimeInterval) {
        guard let payload = payload(for: item) else {
            model.flash("\(item.title) is not in the image folder", seconds: 4)
            return
        }
        schedule(delay) { [weak self] in self?.insert(payload, deleting: 0) }
    }

    func setExpansion(_ on: Bool) throws {
        var settings = model.settings
        settings.snippetExpansion = on
        try model.updateSettings(settings)
    }

    // MARK: - Editing (the Snippets window)

    func save(_ snippet: Snippet) throws { try store.upsert(snippet) }
    func delete(_ id: String) throws { try store.remove(id: id) }
    func addCollection(_ name: String) throws { try store.addCollection(name) }
    func removeCollection(_ name: String) throws { try store.removeCollection(name) }

    // MARK: - Import

    struct ImportResult {
        var batch: AlfredImport
        var summary: SnippetImportSummary
        var dryRun: Bool
    }

    func importFromAlfred(folder: URL? = nil, dryRun: Bool) throws -> ImportResult {
        let batch = try AlfredSnippetImporter(folder: folder ?? alfredFolder).read()
        let summary = try store.merge(batch, dryRun: dryRun)
        return ImportResult(batch: batch, summary: summary, dryRun: dryRun)
    }

    /// Imports from Alfred's folder and says what happened, for the window and the menu.
    func importFromAlfredMessage() -> String {
        do {
            let result = try importFromAlfred(dryRun: false)
            let s = result.summary
            return "Alfred: \(s.added) added, \(s.updated) updated, \(s.unchanged) unchanged"
                + (result.batch.unknownPlaceholders.isEmpty ? "" : "; some placeholders are left as typed")
        } catch {
            return "\(error)"
        }
    }

    // MARK: - Socket verb

    /// `snippets <action> [key=value ...]`; the action is the first bare word (`_`) or `action=`.
    func handle(_ args: [String: String], done: @escaping ([String: Any]) -> Void) {
        let action = args["action"] ?? args["_"] ?? ""
        do {
            switch action {
            case "list": done(list(args))
            case "insert": done(try insert(args))
            case "import-alfred": done(try importAlfred(args))
            case "expansion": done(try expansion(args))
            case "library": done(library(args))
            case "favorite": done(try favorite(args))
            case "favorites": done(["ok": true, "limit": model.settings.favoriteLimit, "items": quickDrawFavorites.map(row)])
            case "codename": done(try codename(args))
            case "save-clip": done(try saveClip(args))
            case "folder": done(try folder(args))
            case "wheel": done(try wheel(args))
            default:
                throw HUDControlError.invalid("snippets action must be one of \(Self.actions.joined(separator: ", "))")
            }
        } catch {
            done(["ok": false, "error": "\(error)"])
        }
    }

    /// `{snippets: [{id, name, keyword, collection, preview, kind[, path]}]}`, best match first.
    /// An image snippet's preview is its file name; one whose file is missing is left out.
    private func list(_ args: [String: String]) -> [String: Any] {
        let query = args["query"] ?? args["q"] ?? ""
        let limit = args["limit"].flatMap(Int.init).map { max(0, $0) } ?? Self.defaultListLimit
        let present = store.snippets.filter { !missingImages.contains($0.id) }
        let rows = SnippetSearch.rank(present, query: query).prefix(limit).map { s -> [String: Any] in
            var row: [String: Any] = ["id": s.id, "name": s.name, "keyword": s.keyword, "collection": s.collection,
                                      "kind": s.isImage ? "image" : "text"]
            if let path = s.image {
                // An image starred without a name or codename still reads as its file.
                if s.name.isEmpty { row["name"] = ImageLibrary.displayName(for: (path as NSString).lastPathComponent) }
                row["path"] = path
                row["preview"] = (path as NSString).lastPathComponent
            } else {
                row["preview"] = SnippetSearch.preview(placeholders.expandForPreview(s.text))
            }
            return row
        }
        return ["ok": true, "snippets": Array(rows)]
    }

    /// A wheel item on the wire.
    private func row(_ item: QuickDrawItem) -> [String: Any] {
        var row: [String: Any] = ["id": item.id, "title": item.title, "keyword": item.keyword,
                                  "kind": item.isImage ? "image" : "text", "favorite": item.isFavorite]
        if let path = item.imagePath { row["path"] = path }
        if case .text(let preview) = item.kind { row["preview"] = preview }
        return row
    }

    /// `library [query=] [limit=]`: what the wheel's search finds, best first: text and image
    /// snippets and the folder's unnamed images (`file:<path>` ids).
    private func library(_ args: [String: String]) -> [String: Any] {
        let limit = args["limit"].flatMap(Int.init).map { max(0, $0) } ?? Self.defaultListLimit
        let items = QuickDraw.search(quickDrawItems, query: args["query"] ?? args["q"] ?? "", limit: limit)
        var reply: [String: Any] = ["ok": true, "folder": imageFolder?.path(percentEncoded: false) ?? "",
                                    "images": library.count, "missing": missingImages.count, "items": items.map(row)]
        if imageFolder == nil { reply["hint"] = "no image folder: snippets folder path=<folder>" }
        return reply
    }

    /// `favorite id= [on=1|0] [index=]`: stars (the default) or unstars; `index=` (1-based) moves
    /// a favourite to that place on the wheel.
    private func favorite(_ args: [String: String]) throws -> [String: Any] {
        guard let id = args["id"], !id.isEmpty else { throw HUDControlError.invalid("id= required") }
        let on = try args["on"].map { raw -> Bool in
            guard let b = StashSettings.bool(raw) else { throw HUDControlError.invalid("on= takes 1 or 0") }
            return b
        } ?? true
        try setFavorite(id, on)
        if on, let raw = args["index"] {
            guard let n = Int(raw), n >= 1 else { throw HUDControlError.invalid("index= must be a number from 1") }
            let snippetID = QuickDrawItem.filePath(fromID: id).flatMap { imageSnippet(path: $0)?.id } ?? id
            try moveFavorite(snippetID, to: n - 1)
        }
        return ["ok": true, "favorites": quickDrawFavorites.map(row)]
    }

    /// `codename path= keyword= [name=]`: gives an image in the folder a codename. (Not `name`:
    /// a bare `name` would arrive as `name=1` and clash with the `name=` argument.)
    private func codename(_ args: [String: String]) throws -> [String: Any] {
        guard let path = args["path"], !path.isEmpty else { throw HUDControlError.invalid("path= required (relative to the image folder)") }
        let keyword = args["keyword"] ?? args["codename"] ?? ""
        let existing = imageSnippet(path: path)?.id
        let snippet = try nameImage(path: path, keyword: keyword, name: args["name"])
        var reply: [String: Any] = ["ok": true, "id": snippet.id, "keyword": snippet.keyword, "path": path]
        if let clash = keywordClash(snippet.keyword, excluding: existing ?? snippet.id) {
            reply["warning"] = SnippetKeywords.warning(snippet.keyword, clash: clash)
        }
        return reply
    }

    /// `save-clip index=|id= [name=] [keyword=] [favorite=1]`: saves a history image into the
    /// image folder as an image snippet.
    private func saveClip(_ args: [String: String]) throws -> [String: Any] {
        guard let clipLookup else { throw HUDControlError.invalid("history unavailable") }
        let (clip, blob) = try clipLookup(args)
        let favorite = StashSettings.bool(args["favorite"] ?? "0") ?? false
        let snippet = try saveClip(clip, blobURL: blob, name: args["name"] ?? "", keyword: args["keyword"] ?? "", favorite: favorite)
        return ["ok": true, "id": snippet.id, "path": snippet.image ?? "", "keyword": snippet.keyword,
                "favorite": store.isFavorite(snippet.id)]
    }

    /// `folder [path=]`: reports the image folder, or sets it (`path=` empty clears it).
    private func folder(_ args: [String: String]) throws -> [String: Any] {
        if let path = args["path"] {
            let expanded = (path as NSString).expandingTildeInPath
            var isDir: ObjCBool = false
            guard path.isEmpty || (FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir) && isDir.boolValue) else {
                throw HUDControlError.invalid("no folder at \(path)")
            }
            try setImageFolder(path)
        }
        return ["ok": true, "folder": imageFolder?.path(percentEncoded: false) ?? "", "images": library.count,
                "named": store.snippets.filter(\.isImage).count, "missing": missingImages.count]
    }

    /// `wheel [query=] | wheel hide`: opens the quick-draw wheel at the pointer (in search when a
    /// query is given) or closes it.
    private func wheel(_ args: [String: String]) throws -> [String: Any] {
        guard let showWheel else { throw HUDControlError.invalid("the wheel is unavailable") }
        let hide = args["hide"] != nil || args["state"] == "hide"
        showWheel(hide ? nil : args["query"], !hide)
        return ["ok": true, "shown": !hide, "accessibility": isTrusted()]
    }

    /// Pastes the expanded snippet into the frontmost app: `{pasted: true}`, or the text copied
    /// only, with a `hint`, when pasting is not possible (as `action paste` does).
    /// An `id=` may be a snippet's or a folder image's (`file:<path>`).
    private func insert(_ args: [String: String]) throws -> [String: Any] {
        guard let id = args["id"], !id.isEmpty else { throw HUDControlError.invalid("id= required") }
        let payload: SnippetPayload
        if let path = QuickDrawItem.filePath(fromID: id) {
            guard library.contains(where: { $0.path == path }), let url = imageURL(path) else {
                throw HUDControlError.invalid("no image \(path) in the image folder")
            }
            payload = .image(url)
        } else {
            guard let snippet = store.snippet(id: id) else { throw HUDControlError.invalid("no snippet \(id)") }
            guard let p = self.payload(for: snippet) else { throw HUDControlError.invalid("\(id)'s image is not in the image folder") }
            payload = p
        }
        let hint: String? = !canSimulatePaste() ? "private pasteboard in use; copied only"
            : !isTrusted() ? "enable Stash in \(Paster.permissionPlace) to paste; copied only" : nil
        if let hint {
            switch payload {
            case .text(let text): ClipReader.write(text: text, to: model.pasteboard)
            case .image(let url):
                guard let item = SystemSnippetDriver.imageItem(url) else {
                    throw HUDControlError.invalid("could not read \(url.lastPathComponent)")
                }
                item.setData(Data(), forType: ClipReader.stashMarker)
                model.pasteboard.clearContents()
                model.pasteboard.writeObjects([item])
            }
            model.watcher.skipCurrent()
            return ["ok": true, "pasted": false, "hint": hint]
        }
        willPaste?()
        schedule(Self.insertDelay) { [weak self] in self?.insert(payload, deleting: 0) }
        return ["ok": true, "pasted": true]
    }

    private func importAlfred(_ args: [String: String]) throws -> [String: Any] {
        let dryRun = StashSettings.bool(args["dry-run"] ?? args["dryRun"] ?? "0") ?? false
        let folder = args["path"].flatMap { $0.isEmpty ? nil : URL(filePath: ($0 as NSString).expandingTildeInPath) }
        let result = try importFromAlfred(folder: folder, dryRun: dryRun)
        return ["ok": true, "dryRun": dryRun,
                "snippets": result.batch.snippets.count, "collections": result.batch.collections.count,
                "byCollection": result.batch.countsByCollection,
                "added": result.summary.added, "updated": result.summary.updated, "unchanged": result.summary.unchanged,
                "skipped": result.batch.skippedFiles, "unknownPlaceholders": result.batch.unknownPlaceholders]
    }

    /// What keeps keywords from expanding everywhere, or nil. `tapActive` is nil when nothing
    /// watches the keyboard (tests).
    static func expansionHint(scope: HUDAccessibility.Scope, tapActive: Bool?) -> String? {
        if scope == .none { return "enable Stash in \(Paster.permissionPlace) to expand keywords" }
        if tapActive == false { return "macOS is not letting Stash watch typing; quit and reopen Stash" }
        if scope == .selectedApps { return "macOS limits Stash to the apps chosen in \(Paster.permissionPlace)" }
        return nil
    }

    /// `expansion` reports; `expansion on|off` (or `state=`/`enabled=`) switches and saves it.
    private func expansion(_ args: [String: String]) throws -> [String: Any] {
        let known: Set<String> = ["_", "action", "expansion", "state", "enabled", "on", "off"]
        if let stray = args.keys.first(where: { !known.contains($0) }) {
            throw HUDControlError.invalid("snippets expansion takes on or off, not \(stray)")
        }
        let value = args["state"] ?? args["enabled"] ?? (args["on"] != nil ? "on" : args["off"] != nil ? "off" : nil)
        if let value {
            guard let on = StashSettings.bool(value) else { throw HUDControlError.invalid("snippets expansion takes on or off") }
            try setExpansion(on)
        }
        let on = model.settings.snippetExpansion
        let scope = accessibilityScope()
        var reply: [String: Any] = ["ok": true, "expansion": on ? "on" : "off", "active": on && (tap?.isActive ?? false),
                                    "accessibility": scope != .none, "accessibilityScope": scope.rawValue]
        if on { reply["hint"] = Self.expansionHint(scope: scope, tapActive: tap?.isActive) }
        return reply
    }
}
