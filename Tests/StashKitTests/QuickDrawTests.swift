import Foundation
import XCTest
@testable import StashKit

/// Image snippets, favourites, the image folder (scan, renames, writing), the wheel's items,
/// search and geometry, and pasting an image.
final class QuickDrawTests: XCTestCase {
    private var root: URL!
    private var folder: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appending(path: "StashQuickDraw-\(UUID().uuidString)")
        folder = root.appending(path: "Memes")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func file(_ path: String, _ contents: String = UUID().uuidString) throws -> URL {
        let url = folder.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
        return url
    }

    private func imageSnippet(_ id: String, _ path: String, keyword: String = "") throws -> Snippet {
        Snippet(id: id, name: "", keyword: keyword, text: "", collection: Snippet.imageCollection,
                image: path, fingerprint: try ImageLibrary.fingerprint(of: folder.appending(path: path)))
    }

    // MARK: Favourites

    func testFavouritesKeepTheirOrderHonourTheLimitAndSurviveAReload() throws {
        let store = SnippetStore(directory: root)
        for id in ["a", "b", "c"] { try store.upsert(Snippet(id: id, name: id, keyword: ";" + id, text: id)) }
        try store.setFavorite("b", true, limit: 2)
        try store.setFavorite("a", true, limit: 2)
        XCTAssertEqual(store.favorites, ["b", "a"])
        XCTAssertThrowsError(try store.setFavorite("c", true, limit: 2)) {
            XCTAssertEqual($0 as? SnippetStore.StoreError, .favoritesFull(2))
        }
        XCTAssertNoThrow(try store.setFavorite("a", true, limit: 2), "starring a favourite again is no change")
        try store.moveFavorite("a", to: 0)
        XCTAssertEqual(store.favorites, ["a", "b"])

        let reloaded = SnippetStore(directory: root)
        try reloaded.load()
        XCTAssertEqual(reloaded.favorites, ["a", "b"])
        XCTAssertEqual(reloaded.favoriteSnippets.map(\.id), ["a", "b"])

        try reloaded.remove(id: "a")
        XCTAssertEqual(reloaded.favorites, ["b"], "a deleted snippet leaves the wheel")
        XCTAssertThrowsError(try reloaded.setFavorite("nope", true, limit: 8))
    }

    func testAFileWrittenBeforeFavouritesAndImagesLoads() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let old = #"{"version":1,"collections":["Mail"],"snippets":[{"id":"s","name":"Sig","keyword":"sig","text":"Hi","collection":"Mail","autoExpand":true}]}"#
        try Data(old.utf8).write(to: root.appending(path: SnippetStore.fileName))
        let store = SnippetStore(directory: root)
        try store.load()
        XCTAssertEqual(store.snippets.first?.text, "Hi")
        XCTAssertNil(store.snippets.first?.image)
        XCTAssertEqual(store.favorites, [])
    }

    func testImageSnippetsRoundTrip() throws {
        _ = try file("cat.gif")
        let store = SnippetStore(directory: root)
        let snippet = try imageSnippet("img", "cat.gif", keyword: ";cat")
        try store.upsert(snippet)
        let reloaded = SnippetStore(directory: root)
        try reloaded.load()
        XCTAssertEqual(reloaded.snippet(id: "img"), snippet)
        XCTAssertTrue(reloaded.snippet(id: "img")?.isImage ?? false)
    }

    // MARK: The folder

    func testScanListsImagesOnlySortedWithSubfolders() throws {
        _ = try file("b.gif")
        _ = try file("A.PNG")
        _ = try file("reactions/no.jpg")
        _ = try file("notes.txt")
        _ = try file(".hidden.png")
        _ = try file("a/b/c/d/e/too-deep.png")
        let images = ImageLibrary.scan(folder)
        XCTAssertEqual(images.map(\.path), ["A.PNG", "b.gif", "reactions/no.jpg"])
        XCTAssertEqual(images.first { $0.path == "reactions/no.jpg" }?.folder, "reactions")
        XCTAssertTrue(images.first { $0.path == "b.gif" }?.isAnimated ?? false)
        XCTAssertEqual(ImageLibrary.scan(root.appending(path: "missing")), [])
    }

    func testARenamedFileIsFoundByItsFingerprintAndAGoneOneIsMissing() throws {
        let catURL = try file("cat.gif", "meow")
        _ = try file("dog.png", "woof")
        let cat = try imageSnippet("cat", "cat.gif")
        let dog = try imageSnippet("dog", "dog.png")
        let still = try imageSnippet("still", "dog.png")

        try FileManager.default.createDirectory(at: folder.appending(path: "animals"), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: catURL, to: folder.appending(path: "animals/Grumpy Cat.gif"))
        try FileManager.default.removeItem(at: folder.appending(path: "dog.png"))
        _ = try file("other.png", "something else")
        _ = try file("still.png", "woof")  // dog's bytes again

        var asked: [String] = []
        let result = ImageLibrary.reconcile([cat, dog, still, Snippet(name: "t", keyword: "t", text: "t")], images: ImageLibrary.scan(folder)) {
            asked.append($0.path)
            return try? ImageLibrary.fingerprint(of: $0.url)
        }
        XCTAssertEqual(Set(result.moved.map(\.id)), ["cat", "dog"])
        XCTAssertEqual(result.moved.first { $0.id == "cat" }?.image, "animals/Grumpy Cat.gif")
        XCTAssertEqual(result.moved.first { $0.id == "dog" }?.image, "still.png")
        XCTAssertEqual(result.missing, ["still"], "one file can be claimed once")
        XCTAssertFalse(asked.contains("other.png"), "only files whose size matches a lost snippet are read")
    }

    func testNothingLostReadsNothing() throws {
        _ = try file("cat.gif")
        let result = ImageLibrary.reconcile([try imageSnippet("cat", "cat.gif")], images: ImageLibrary.scan(folder)) { _ in
            XCTFail("no file needs reading")
            return nil
        }
        XCTAssertEqual(result, .init())
    }

    func testWritingANewImageNeverOverwrites() throws {
        let first = try ImageLibrary.write(Data("1".utf8), named: "Saved: clip/1", extension: "png", into: folder)
        let second = try ImageLibrary.write(Data("2".utf8), named: "Saved: clip/1", extension: "png", into: folder)
        XCTAssertEqual(first.lastPathComponent, "Saved- clip-1.png")
        XCTAssertEqual(second.lastPathComponent, "Saved- clip-1 2.png")
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "1")
        XCTAssertEqual(ImageLibrary.relativePath(of: second, in: folder), "Saved- clip-1 2.png")
        XCTAssertNil(ImageLibrary.relativePath(of: root.appending(path: "x.png"), in: folder))
    }

    func testAClipCanBeSavedFromAnImageOrASingleImageFile() throws {
        let blob = root.appending(path: "blob.gif")
        let image = Clip(kind: .image, blob: "blob.gif", size: 1, contentHash: "h")
        XCTAssertEqual(ImageLibrary.source(of: image, blobURL: blob), blob)
        let gif = URL(filePath: "/tmp/x/cat.GIF")
        XCTAssertEqual(ImageLibrary.source(of: Clip(kind: .files, fileURLs: [gif], size: 1, contentHash: "h"), blobURL: nil), gif)
        XCTAssertNil(ImageLibrary.source(of: Clip(kind: .files, fileURLs: [gif, gif], size: 1, contentHash: "h"), blobURL: nil))
        XCTAssertNil(ImageLibrary.source(of: Clip(kind: .files, fileURLs: [URL(filePath: "/tmp/a.txt")], size: 1, contentHash: "h"), blobURL: nil))
        XCTAssertNil(ImageLibrary.source(of: Clip(kind: .text, text: "hi", size: 2, contentHash: "h"), blobURL: nil))
    }

    func testCodenameSuggestions() {
        XCTAssertEqual(ImageLibrary.suggestedCodename(for: "Distracted Boyfriend.gif"), ";distractedboyfriend")
        XCTAssertEqual(ImageLibrary.suggestedCodename(for: "🙂.png"), ";image")
        XCTAssertEqual(ImageLibrary.displayName(for: "this_is-fine.gif"), "this is fine")
    }

    func testAFileEditedInPlaceIsFingerprintedAgainSoALaterRenameIsFollowed() throws {
        let url = try file("cat.gif", "meow")
        let cat = try imageSnippet("cat", "cat.gif")
        try Data("meow, but longer now".utf8).write(to: url)
        let edited = ImageLibrary.reconcile([cat], images: ImageLibrary.scan(folder)) { try? ImageLibrary.fingerprint(of: $0.url) }
        XCTAssertEqual(edited.moved.map(\.id), ["cat"])
        let refreshed = try XCTUnwrap(edited.moved.first)
        XCTAssertEqual(refreshed.fingerprint, try ImageLibrary.fingerprint(of: url))

        try FileManager.default.moveItem(at: url, to: folder.appending(path: "grumpy.gif"))
        let renamed = ImageLibrary.reconcile([refreshed], images: ImageLibrary.scan(folder)) { try? ImageLibrary.fingerprint(of: $0.url) }
        XCTAssertEqual(renamed.moved.first?.image, "grumpy.gif")
        XCTAssertEqual(renamed.missing, [])
    }

    func testKeywordsThatExpandInsideAnotherAreCaught() {
        XCTAssertTrue(SnippetKeywords.shadows(";cat", ";catdance"))
        XCTAssertTrue(SnippetKeywords.shadows("cat", "concatenate"))
        XCTAssertFalse(SnippetKeywords.shadows("cat", ";bobcat"), "ending the longer one: the longer wins")
        XCTAssertTrue(SnippetKeywords.shadows("ab", "abab"), "an earlier occurrence still fires first")
        XCTAssertFalse(SnippetKeywords.shadows(";cat", ";cat"))
        XCTAssertFalse(SnippetKeywords.shadows("", ";cat"))

        let snippets = [Snippet(id: "a", name: "Cat", keyword: ";cat", text: ""),
                        Snippet(id: "b", name: "", keyword: ";dog", text: "")]
        XCTAssertEqual(SnippetKeywords.clash(";catdance", in: snippets, excluding: nil)?.id, "a")
        XCTAssertEqual(SnippetKeywords.clash(";do", in: snippets, excluding: nil)?.id, "b", "a new keyword inside an old one")
        XCTAssertEqual(SnippetKeywords.clash(";cat", in: snippets, excluding: "x")?.id, "a")
        XCTAssertNil(SnippetKeywords.clash(";cat", in: snippets, excluding: "a"))
        XCTAssertNil(SnippetKeywords.clash(";fish", in: snippets, excluding: nil))
        XCTAssertTrue(SnippetKeywords.warning(";catdance", clash: snippets[0]).contains("before it is finished"))
    }

    func testHomeIsAbbreviatedOnlyAtTheStart() {
        XCTAssertEqual(HomePath.abbreviate("/Users/a/Memes", home: "/Users/a"), "~/Memes")
        XCTAssertEqual(HomePath.abbreviate("/Users/a", home: "/Users/a/"), "~")
        XCTAssertEqual(HomePath.abbreviate("/Volumes/Backup/Users/a/Memes", home: "/Users/a"), "/Volumes/Backup/Users/a/Memes")
        XCTAssertEqual(HomePath.abbreviate("/Users/a2/Memes", home: "/Users/a"), "/Users/a2/Memes")
    }

    func testAnImageSnippetIsFoundByItsFile() {
        let s = Snippet(id: "i", name: "", keyword: ";x", text: "", image: "reactions/dog.gif")
        XCTAssertEqual(SnippetSearch.rank([s], query: "dog").map(\.id), ["i"])
    }

    // MARK: Items and search

    func testItemsCoverTextImagesAndUnnamedFilesButNotMissingOnes() throws {
        _ = try file("cat.gif")
        _ = try file("this_is-fine.png")
        let text = Snippet(id: "t", name: "Signature", keyword: "sig", text: "Kind regards")
        let cat = try imageSnippet("cat", "cat.gif", keyword: ";cat")
        let gone = Snippet(id: "gone", name: "Gone", keyword: ";gone", text: "", image: "gone.gif")
        let items = QuickDraw.items(snippets: [text, cat, gone], favorites: ["cat"], images: ImageLibrary.scan(folder),
                                    missing: ["gone"])
        XCTAssertEqual(items.map(\.id), ["t", "cat", "file:this_is-fine.png"])
        XCTAssertEqual(items[0].kind, .text(preview: "Kind regards"))
        XCTAssertTrue(items[1].isFavorite)
        XCTAssertEqual(items[1].title, "cat", "an unnamed image snippet goes by its file name")
        XCTAssertEqual(items[2].title, "this is fine")
        XCTAssertNil(items[2].snippetID)
        XCTAssertEqual(QuickDrawItem.filePath(fromID: items[2].id), "this_is-fine.png")

        let faves = QuickDraw.favorites(snippets: [text, cat, gone], favorites: ["gone", "cat", "t"], missing: ["gone"])
        XCTAssertEqual(faves.map(\.id), ["cat", "t"])
    }

    func testSearchRanksCodenamesThenTitlesFavouritesFirst() {
        let items = [
            QuickDrawItem(id: "1", title: "Cat Facts", keyword: "cf", kind: .text(preview: "")),
            QuickDrawItem(id: "2", title: "Grumpy", keyword: ";cat", kind: .image(path: "grumpy.gif")),
            QuickDrawItem(id: "3", title: "Concat", keyword: "", kind: .image(path: "concat.png")),
            QuickDrawItem(id: "4", title: "Catalog", keyword: "", kind: .image(path: "catalog.png"), isFavorite: true),
            QuickDrawItem(id: "5", title: "Dog", keyword: "", kind: .image(path: "cats/dog.png")),
            QuickDrawItem(id: "6", title: "Bird", keyword: "", kind: .text(preview: "")),
        ]
        XCTAssertEqual(QuickDraw.search(items, query: "cat").map(\.id), ["2", "4", "1", "3", "5"],
                       "codename (without its ;), title prefix (favourite first), title contains, folder path")
        XCTAssertEqual(QuickDraw.search(items, query: ";CAT").map(\.id).first, "2")
        XCTAssertEqual(QuickDraw.search(items, query: "").map(\.id), ["4", "1", "2", "6", "3", "5"],
                       "empty: favourites, then named, then the rest, by title")
        XCTAssertEqual(QuickDraw.search(items, query: "", limit: 2).count, 2)
    }

    // MARK: Geometry

    func testTheWheelPlacesItemsClockwiseFromTheTopAndHitsThem() {
        let g = WheelGeometry(count: 4)
        XCTAssertEqual(g.radius, WheelGeometry.minRadius)
        XCTAssertEqual(g.position(0).x, 0, accuracy: 0.001)
        XCTAssertEqual(g.position(0).y, g.radius, accuracy: 0.001)
        XCTAssertEqual(g.position(1).x, g.radius, accuracy: 0.001, "the second item is to the right")
        XCTAssertEqual(g.target(at: CGPoint(x: 5, y: -5)), .search)
        XCTAssertEqual(g.target(at: CGPoint(x: 0, y: 100)), .item(0))
        XCTAssertEqual(g.target(at: CGPoint(x: 100, y: 10)), .item(1))
        XCTAssertEqual(g.target(at: CGPoint(x: -3, y: -100)), .item(2))
        XCTAssertEqual(g.target(at: CGPoint(x: -100, y: 60)), .item(3))
        XCTAssertEqual(g.target(at: CGPoint(x: -20, y: 100)), .item(0), "nearest direction, across the top")
        XCTAssertEqual(g.target(at: CGPoint(x: 0, y: 600)), .none, "past the ring")
        XCTAssertEqual(WheelGeometry(count: 0).target(at: CGPoint(x: 0, y: 100)), .none)

        let twelve = WheelGeometry(count: 12)
        XCTAssertGreaterThan(twelve.radius, WheelGeometry.minRadius, "twelve cells need a longer ring")
        let a = twelve.position(0), b = twelve.position(1)
        XCTAssertGreaterThanOrEqual(hypot(a.x - b.x, a.y - b.y), WheelGeometry.cell.width, "neighbours never overlap")
    }

    func testTheWheelOpensOnThePointerButStaysOnScreen() {
        let g = WheelGeometry(count: 8)
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        XCTAssertEqual(g.centre(near: CGPoint(x: 700, y: 450), in: screen), CGPoint(x: 700, y: 450))
        let corner = g.centre(near: CGPoint(x: 2, y: 2), in: screen)
        XCTAssertEqual(corner.x, g.side / 2)
        XCTAssertEqual(corner.y, g.side / 2)
    }

    // MARK: Settings

    func testSettingsHoldTheFolderAndALimitInRange() throws {
        var s = try StashSettings().applying(["imageFolder": " ~/Pictures/Memes ", "favoriteLimit": "12"])
        XCTAssertEqual(s.imageFolder, "~/Pictures/Memes")
        XCTAssertEqual(s.imageFolderURL?.path(percentEncoded: false).hasSuffix("/Pictures/Memes/"), true)
        XCTAssertFalse(s.imageFolderURL?.path(percentEncoded: false).contains("~") ?? true)
        XCTAssertEqual(s.favoriteLimit, 12)
        XCTAssertThrowsError(try s.applying(["favoriteLimit": "13"]))
        s.imageFolder = ""
        XCTAssertNil(s.imageFolderURL)
        let decoded = try JSONDecoder().decode(StashSettings.self, from: Data(#"{"favoriteLimit": 99}"#.utf8))
        XCTAssertEqual(decoded.favoriteLimit, QuickDraw.defaultFavoriteLimit, "an out-of-range saved value keeps the default")
    }
}

/// Pasting an image: written as a file, pasted, the clipboard given back; never typed.
final class ImageInsertionTests: XCTestCase {
    private var driver: SnippetInsertionTests.FakeDriver!
    private var inserter: SnippetInserter!
    private let cat = SnippetPayload.image(URL(filePath: "/tmp/memes/cat.gif"))

    override func setUp() {
        driver = SnippetInsertionTests.FakeDriver()
        inserter = SnippetInserter(driver: driver)
    }

    func testPastesTheImageThenRestoresTheClipboard() {
        XCTAssertEqual(inserter.run(cat, deleteCount: 4, canPaste: true, restoreDelay: 0.3), .paste)
        driver.runAll()
        XCTAssertEqual(driver.log, ["backspace×4", "save", "write:image:cat.gif", "wait 0.05", "paste", "wait 0.3", "restore"])
        XCTAssertEqual(driver.clipboardText, "mine")
    }

    func testAnImageIsLeftOnTheClipboardWhenItCannotBePasted() {
        XCTAssertEqual(inserter.run(cat, deleteCount: 0, canPaste: false, restoreDelay: 0.3), .copied)
        driver.runAll()
        XCTAssertEqual(driver.log, ["write:image:cat.gif"], "never typed, never restored")

        driver.log = []
        driver.pasteWorks = false
        XCTAssertEqual(inserter.run(cat, deleteCount: 0, canPaste: true, restoreDelay: 0.3), .paste)
        driver.runAll()
        XCTAssertEqual(driver.log, ["save", "write:image:cat.gif", "wait 0.05", "paste"], "a refused ⌘V leaves the image to paste by hand")
    }

    func testAClipboardTooLargeToHoldIsNotGivenBackAfterAnImage() {
        driver.canSave = false
        XCTAssertEqual(inserter.run(cat, deleteCount: 0, canPaste: true, restoreDelay: 0.3), .paste)
        driver.runAll()
        XCTAssertEqual(driver.log, ["save", "write:image:cat.gif", "wait 0.05", "paste"])
    }

    func testAFailedImageWriteGivesTheClipboardBack() {
        driver.writeWorks = false
        XCTAssertEqual(inserter.run(cat, deleteCount: 0, canPaste: true, restoreDelay: 0.3), .failed)
        XCTAssertEqual(driver.log, ["save", "write:image:cat.gif", "restore"])
        XCTAssertEqual(driver.clipboardText, "mine")
    }

    func testATextSnippetRightAfterAnImageStillEndsWithTheUsersClipboard() {
        inserter.run(cat, deleteCount: 0, canPaste: true, restoreDelay: 0.3)
        inserter.run(text: "hello", deleteCount: 0, canPaste: true, restoreDelay: 0.3)
        driver.runAll()
        XCTAssertEqual(driver.clipboardText, "mine")
        XCTAssertEqual(driver.log.filter { $0 == "save" }.count, 1, "the second reuses the clipboard saved for the first")
    }
}
