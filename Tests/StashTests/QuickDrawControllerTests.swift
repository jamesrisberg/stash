import AppKit
import FileKit
import HUDKit
import StashKit
@testable import Stash
import XCTest

/// The image folder, image snippets and favourites through the app's controller and the
/// `snippets` verb's new actions. A fake driver records the inserts; nothing posts key events.
@MainActor
final class QuickDrawControllerTests: XCTestCase {
    private var pasteboard: NSPasteboard!
    private var root: URL!
    private var folder: URL!
    private var model: AppModel!
    private var driver: SnippetsTests.FakeDriver!
    private var snippets: SnippetsController!
    private var trusted = true

    override func setUp() async throws {
        pasteboard = NSPasteboard(name: NSPasteboard.Name("xyz.machud.stash.tests.\(UUID().uuidString)"))
        root = FileManager.default.temporaryDirectory.appending(path: "StashQuickDrawApp-\(UUID().uuidString)")
        folder = root.appending(path: "Memes")
        try FileManager.default.createDirectory(at: folder.appending(path: "reactions"), withIntermediateDirectories: true)
        try Data("cat-bytes".utf8).write(to: folder.appending(path: "cat.gif"))
        try Data("dog-bytes".utf8).write(to: folder.appending(path: "reactions/dog.png"))
        model = AppModel(directory: root, pasteboard: pasteboard)
        driver = SnippetsTests.FakeDriver()
        snippets = SnippetsController(model: model, driver: driver, alfredFolder: root.appending(path: "no-alfred"))
        snippets.watchesFolder = false
        snippets.accessibilityScope = { [unowned self] in self.trusted ? .systemWide : .none }
        snippets.canSimulatePaste = { true }
        snippets.schedule = { [unowned self] delay, work in self.driver.after(delay) { MainActor.assumeIsolated { work() } } }
        try snippets.store.upsert(Snippet(id: "sig", name: "Signature", keyword: "sig", text: "Kind regards", collection: "Mail"))
        try model.updateSettings(try model.settings.applying(["imageFolder": folder.path(percentEncoded: false), "snippetExpansion": "on"]))
    }

    override func tearDown() async throws {
        pasteboard.releaseGlobally()
        try? FileManager.default.removeItem(at: root)
    }

    private func call(_ words: String...) -> [String: Any] {
        var reply: [String: Any] = [:]
        snippets.handle(HUDSocketClient.parseArguments(words)) { reply = $0 }
        return reply
    }

    private func type(_ text: String, app: String = "com.example.editor") {
        for ch in text {
            snippets.keyTyped(KeyInput(keyCode: 0, characters: String(ch), modifiers: []),
                              context: .init(secureInput: false, frontmostBundleID: app))
        }
    }

    func testTheFolderIsListedAndACodenamePastesItsImage() throws {
        XCTAssertEqual(snippets.library.map(\.path), ["cat.gif", "reactions/dog.png"])
        let reply = call("codename", "path=cat.gif", "keyword=;cat")
        XCTAssertEqual(reply["ok"] as? Bool, true, "\(reply)")
        XCTAssertEqual(snippets.imageSnippet(path: "cat.gif")?.keyword, ";cat")
        XCTAssertEqual(snippets.imageSnippet(path: "cat.gif")?.name, "", "the action's own word is not taken as name=")
        _ = call("codename", "path=cat.gif", "keyword=;cat", "name=Grumpy")
        XCTAssertEqual(snippets.imageSnippet(path: "cat.gif")?.name, "Grumpy")

        type("hey ;cat")
        XCTAssertEqual(driver.log, ["backspace×4", "save", "write-image:cat.gif", "paste", "restore"])
    }

    func testARenamedImageIsFollowedAndAGoneOneStopsExpanding() throws {
        try snippets.nameImage(path: "cat.gif", keyword: ";cat")
        try snippets.nameImage(path: "reactions/dog.png", keyword: ";dog")
        try FileManager.default.moveItem(at: folder.appending(path: "cat.gif"), to: folder.appending(path: "reactions/Grumpy.gif"))
        try FileManager.default.removeItem(at: folder.appending(path: "reactions/dog.png"))
        snippets.rescanImages()

        XCTAssertEqual(snippets.imageSnippet(path: "reactions/Grumpy.gif")?.keyword, ";cat")
        let dog = try XCTUnwrap(snippets.store.snippets.first { $0.keyword == ";dog" })
        XCTAssertTrue(snippets.missingImages.contains(dog.id))

        type(";dog")
        XCTAssertEqual(driver.log, [], "a missing image's codename does not expand")
        let listed = (call("list")["snippets"] as? [[String: Any]])?.compactMap { $0["keyword"] as? String } ?? []
        XCTAssertEqual(Set(listed), ["sig", ";cat"], "MacHUD's search never offers a missing image")
        let cat = (call("list", "query=;cat")["snippets"] as? [[String: Any]])?.first
        XCTAssertEqual(cat?["kind"] as? String, "image")
        XCTAssertEqual(cat?["path"] as? String, "reactions/Grumpy.gif")
        XCTAssertEqual(cat?["preview"] as? String, "Grumpy.gif")
    }

    func testStarringAFileMakesItASnippetInTheWheelsOrderUpToTheLimit() throws {
        try model.updateSettings(try model.settings.applying(["favoriteLimit": "2"]))
        XCTAssertEqual(call("favorite", "id=file:cat.gif")["ok"] as? Bool, true)
        XCTAssertEqual(call("favorite", "id=sig")["ok"] as? Bool, true)
        let full = call("favorite", "id=file:reactions/dog.png")
        XCTAssertEqual(full["ok"] as? Bool, false)
        XCTAssertTrue((full["error"] as? String)?.contains("holds 2") ?? false, "\(full)")
        XCTAssertNil(snippets.imageSnippet(path: "reactions/dog.png"), "a refused star makes no snippet")

        XCTAssertEqual(call("favorite", "id=sig", "index=1")["ok"] as? Bool, true)
        let faves = (call("favorites")["items"] as? [[String: Any]]) ?? []
        XCTAssertEqual(faves.compactMap { $0["kind"] as? String }, ["text", "image"])
        XCTAssertEqual(faves.last?["path"] as? String, "cat.gif")

        XCTAssertEqual(call("favorite", "id=sig", "on=0")["ok"] as? Bool, true)
        XCTAssertEqual(snippets.quickDrawFavorites.map(\.imagePath), ["cat.gif"])
    }

    func testLibrarySearchesTextImagesAndUnnamedFiles() throws {
        try snippets.nameImage(path: "cat.gif", keyword: ";cat", name: "Grumpy")
        let items = (call("library", "query=") ["items"] as? [[String: Any]]) ?? []
        XCTAssertEqual(items.compactMap { $0["id"] as? String }.filter { $0.hasPrefix("file:") }, ["file:reactions/dog.png"])
        let dog = (call("library", "query=dog")["items"] as? [[String: Any]])?.first
        XCTAssertEqual(dog?["id"] as? String, "file:reactions/dog.png")
        XCTAssertEqual((call("library", "query=cat")["items"] as? [[String: Any]])?.first?["title"] as? String, "Grumpy")
    }

    func testAHistoryImageIsSavedIntoTheFolderWithACodename() throws {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 3, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        for x in 0..<3 { for y in 0..<2 { rep.setColor(.red, atX: x, y: y) } }
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let clip = try model.store.add(ClipPayload(kind: .image, blobData: png, blobExtension: "png")).clip
        snippets.clipLookup = { [unowned self] _ in (clip, self.model.store.blobURL(for: clip)) }
        let reply = call("save-clip", "index=1", "name=Red square", "keyword=;red", "favorite=1")
        XCTAssertEqual(reply["ok"] as? Bool, true, "\(reply)")
        XCTAssertEqual(reply["path"] as? String, "Red square.png")
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: "Red square.png")), png)
        XCTAssertEqual(snippets.imageSnippet(path: "Red square.png")?.keyword, ";red")
        XCTAssertEqual(snippets.favorites, [snippets.imageSnippet(path: "Red square.png")?.id].compactMap { $0 })

        let again = call("save-clip", "index=1", "name=Red square")
        XCTAssertEqual(again["path"] as? String, "Red square 2.png", "never overwrites")

        try model.updateSettings(try model.settings.applying(["imageFolder": ""]))
        XCTAssertTrue((call("save-clip", "index=1")["error"] as? String)?.contains("image folder") ?? false)
        XCTAssertFalse(snippets.missingImages.isEmpty, "with no folder every image snippet is missing, not deleted")
        XCTAssertEqual(snippets.store.snippets.filter(\.isImage).count, 2)
    }

    func testInsertingAFileWithoutAccessibilityCopiesTheImage() throws {
        trusted = false
        let reply = call("insert", "id=file:cat.gif")
        XCTAssertEqual(reply["pasted"] as? Bool, false)
        let url = pasteboard.string(forType: .fileURL).flatMap(URL.init(string:))
        XCTAssertEqual(url?.lastPathComponent, "cat.gif")
        XCTAssertEqual(pasteboard.data(forType: ClipReader.gifType), Data("cat-bytes".utf8))
        XCTAssertNil(model.watcher.poll(), "Stash's own write is not recorded")
        XCTAssertEqual(call("insert", "id=file:nope.gif")["ok"] as? Bool, false)
    }

    func testSavingToAFullWheelWritesNothing() throws {
        try model.updateSettings(try model.settings.applying(["favoriteLimit": "1"]))
        try snippets.setFavorite("sig", true)
        let clip = try model.store.add(ClipPayload(kind: .image, blobData: Data("png".utf8), blobExtension: "png")).clip
        snippets.clipLookup = { [unowned self] _ in (clip, self.model.store.blobURL(for: clip)) }
        let reply = call("save-clip", "name=Full", "favorite=1")
        XCTAssertEqual(reply["ok"] as? Bool, false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appending(path: "Full.png").path(percentEncoded: false)))
        XCTAssertEqual(snippets.store.snippets.filter(\.isImage).count, 0)
    }

    func testAnUnreadableImageLeavesTheClipboardAlone() throws {
        trusted = false
        pasteboard.clearContents()
        pasteboard.setString("mine", forType: .string)
        try FileManager.default.removeItem(at: folder.appending(path: "cat.gif"))  // not rescanned: still listed
        let reply = call("insert", "id=file:cat.gif")
        XCTAssertEqual(reply["ok"] as? Bool, false)
        XCTAssertEqual(pasteboard.string(forType: .string), "mine")

        let system = SystemSnippetDriver(pasteboard: pasteboard, watcher: model.watcher)
        XCTAssertNil(system.writeClipboard(.image(folder.appending(path: "cat.gif"))))
        XCTAssertEqual(pasteboard.string(forType: .string), "mine", "the driver builds the item before clearing")
    }

    func testAStarredImageWithoutANameListsAsItsFile() throws {
        try snippets.setFavorite("file:reactions/dog.png", true)
        let row = (call("list", "query=dog")["snippets"] as? [[String: Any]])?.first
        XCTAssertEqual(row?["name"] as? String, "dog")
        XCTAssertEqual(row?["kind"] as? String, "image")
    }

    func testOnlyImageAndFolderEventsRescan() {
        let file = FileEvent.Flags.isFile
        XCTAssertFalse(SnippetsController.mayChangeImages([FileEvent(path: "/m/download.crdownload", flags: [file, .modified])]))
        XCTAssertTrue(SnippetsController.mayChangeImages([FileEvent(path: "/m/cat.GIF", flags: [file, .created])]))
        XCTAssertTrue(SnippetsController.mayChangeImages([FileEvent(path: "/m/sub", flags: [.isDirectory, .renamed])]))
        XCTAssertTrue(SnippetsController.mayChangeImages([FileEvent(path: "/m", flags: [.mustScanSubDirs])]))
    }

    func testCodenameWarnsWhenOneFiresInsideAnother() {
        _ = call("codename", "path=cat.gif", "keyword=;cat")
        let reply = call("codename", "path=reactions/dog.png", "keyword=;catdance")
        XCTAssertTrue((reply["warning"] as? String)?.contains("before it is finished") ?? false, "\(reply)")
    }

    func testAPasteWithoutAccessibilityAsksForIt() throws {
        trusted = false
        var asked = 0
        snippets.onAccessibilityMissing = { asked += 1 }
        try snippets.nameImage(path: "cat.gif", keyword: ";cat")
        type(";cat")
        XCTAssertEqual(asked, 1)
        XCTAssertTrue(driver.log.contains("write-image:cat.gif"), "the image is still left on the clipboard")
        XCTAssertEqual(call("expansion")["accessibility"] as? Bool, false)
    }

    func testFolderAction() throws {
        let reply = call("folder")
        XCTAssertEqual(reply["images"] as? Int, 2)
        XCTAssertEqual(call("folder", "path=/no/such/folder")["ok"] as? Bool, false)
        XCTAssertEqual(call("folder", "path=")["folder"] as? String, "")
        XCTAssertEqual(snippets.library, [])
    }

    private func makeHost() -> (ControlHost, PanelController) {
        let panel = PanelController(model: model, frames: nil)
        let host = ControlHost(model: model, panel: panel) { _, _ in ["ok": true] }
        host.snippets = snippets
        return (host, panel)
    }

    private func send(_ host: ControlHost, _ verb: String, _ args: [String: String] = [:]) -> [String: Any] {
        var reply: [String: Any] = [:]
        host.router.handle(verb, args: args) { reply = $0 }
        return reply
    }

    func testSearchVerbReturnsSnippetsAndQuickDrawImagesWithAbsolutePaths() throws {
        try snippets.nameImage(path: "cat.gif", keyword: ";cat", name: "Grumpy Cat")
        let (host, panel) = makeHost()
        defer { panel.panel.orderOut(nil) }

        let hello = send(host, "hello")
        let verbs = try XCTUnwrap(hello["verbs"] as? [String])
        XCTAssertTrue(verbs.contains(HUDControlRouter.searchVerb))

        // Text snippet search + executing the returned HUDSearchResult request inserts it.
        let sigReply = send(host, "search", ["q": "sig", "limit": "5"])
        XCTAssertEqual(sigReply["ok"] as? Bool, true, "\(sigReply)")
        let sigRows = try XCTUnwrap(sigReply["results"] as? [[String: Any]]).map(HUDSearchResult.decode)
        let sigRow = try XCTUnwrap(sigRows.first)
        XCTAssertNil(sigRow.problem)
        XCTAssertEqual(sigRow.kind, "snippet")
        XCTAssertEqual(sigRow.action, "insert-snippet")
        XCTAssertEqual(sigRow.args["id"], "sig")
        XCTAssertNil(sigRow.image)
        XCTAssertEqual(sigRow.score, 1.0)

        let sigReq = try sigRow.request()
        let insertReply = send(host, sigReq.verb, sigReq.args)
        XCTAssertEqual(insertReply["ok"] as? Bool, true, "\(insertReply)")
        XCTAssertEqual(insertReply["pasted"] as? Bool, true)

        // Named image snippet returns absolute image path.
        let catReply = send(host, "search", ["q": "cat", "limit": "5"])
        let catRows = try XCTUnwrap(catReply["results"] as? [[String: Any]]).map(HUDSearchResult.decode)
        let catRow = try XCTUnwrap(catRows.first)
        XCTAssertNil(catRow.problem)
        XCTAssertEqual(catRow.kind, "image")
        XCTAssertEqual(catRow.image, folder.appending(path: "cat.gif").standardizedFileURL.path(percentEncoded: false))
        XCTAssertEqual(catRow.action, "insert-snippet")
        XCTAssertEqual(catRow.args["id"], snippets.imageSnippet(path: "cat.gif")?.id)
        let catScore = try XCTUnwrap(catRow.score)
        XCTAssertTrue((0...1).contains(catScore))

        // Unnamed Quick Draw image also appears with absolute image path and file:<path> id.
        let dogReply = send(host, "search", ["q": "dog", "limit": "5"])
        let dogRows = try XCTUnwrap(dogReply["results"] as? [[String: Any]]).map(HUDSearchResult.decode)
        let dogRow = try XCTUnwrap(dogRows.first)
        XCTAssertNil(dogRow.problem)
        XCTAssertEqual(dogRow.kind, "image")
        XCTAssertEqual(dogRow.image, folder.appending(path: "reactions/dog.png").standardizedFileURL.path(percentEncoded: false))
        XCTAssertEqual(dogRow.args["id"], "file:reactions/dog.png")

        // Empty query returns results without crashing and respects limit.
        let capped = send(host, "search", ["q": "", "limit": "2"])
        XCTAssertEqual((capped["results"] as? [[String: Any]])?.count, 2)
        XCTAssertEqual(send(host, "search", ["q": "cat", "limit": "0"])["ok"] as? Bool, false)
    }

    func testWheelHoldActionIsIdempotentForPressAndRelease() throws {
        let (host, panel) = makeHost()
        defer { panel.panel.orderOut(nil) }
        let wheel = QuickDrawWheel(snippets: snippets)
        defer { wheel.close() }
        host.wheelHandler = { phase, query, hide in
            switch phase {
            case .press:
                wheel.hotKeyPressed()
                return ["ok": true, "phase": "press", "open": wheel.isOpen]
            case .release:
                wheel.hotKeyReleased()
                return ["ok": true, "phase": "release", "open": wheel.isOpen]
            case nil:
                if hide { wheel.close() } else { wheel.open(mode: query == nil ? .click : .search, query: query) }
                return ["ok": true, "shown": !hide, "open": wheel.isOpen]
            }
        }

        // Release without prior press is a no-op.
        let strayRelease = send(host, "action", ["name": "wheel", "phase": "release"])
        XCTAssertEqual(strayRelease["ok"] as? Bool, true)
        XCTAssertFalse(wheel.isOpen)

        // Press opens in hold mode; repeated press while held is a no-op (stays open in hold).
        let press1 = send(host, "action", ["name": "wheel", "phase": "press"])
        XCTAssertEqual(press1["ok"] as? Bool, true)
        XCTAssertTrue(wheel.isOpen)
        XCTAssertEqual(wheel.state.mode, .hold)

        let press2 = send(host, "action", ["name": "wheel", "phase": "press"])
        XCTAssertEqual(press2["ok"] as? Bool, true)
        XCTAssertTrue(wheel.isOpen)
        XCTAssertEqual(wheel.state.mode, .hold)

        // Release transitions out of hold (quick release opens search, or closes after tapTime).
        let release1 = send(host, "action", ["name": "wheel", "phase": "release"])
        XCTAssertEqual(release1["ok"] as? Bool, true)
        XCTAssertNotEqual(wheel.state.mode, .hold)

        // Second release is a no-op.
        let modeAfterRelease = wheel.state.mode
        let release2 = send(host, "action", ["name": "wheel", "phase": "release"])
        XCTAssertEqual(release2["ok"] as? Bool, true)
        XCTAssertEqual(wheel.state.mode, modeAfterRelease)

        // Bad phase is rejected.
        XCTAssertEqual(send(host, "action", ["name": "wheel", "phase": "hold"])["ok"] as? Bool, false)
    }

    func testWheelHideFlagParsesBooleanStrings() {
        let (host, panel) = makeHost()
        defer { panel.panel.orderOut(nil) }
        var received: [Bool] = []
        host.wheelHandler = { _, _, hide in
            received.append(hide)
            return ["ok": true, "hide": hide]
        }

        XCTAssertEqual(send(host, "action", ["name": "wheel", "hide": "0"])["hide"] as? Bool, false)
        XCTAssertEqual(send(host, "action", ["name": "wheel", "hide": "false"])["hide"] as? Bool, false)
        XCTAssertEqual(send(host, "action", ["name": "wheel", "hide": "1"])["hide"] as? Bool, true)
        XCTAssertEqual(send(host, "action", ["name": "wheel", "hide": "true"])["hide"] as? Bool, true)
        XCTAssertEqual(send(host, "action", ["name": "wheel", "hide": "maybe"])["ok"] as? Bool, false)
        XCTAssertEqual(received, [false, false, true, true])
    }

    func testBarePanelToggleUnparksParkedPanel() throws {
        let (host, panel) = makeHost()
        defer { panel.panel.orderOut(nil) }
        try host.setPanelMode(ControlHost.panelID, mode: .parked)
        XCTAssertEqual(panel.mode, .parked)
        XCTAssertTrue(panel.isShown)

        let reply = send(host, "panel", ["id": ControlHost.panelID, "action": "toggle"])
        XCTAssertEqual(reply["ok"] as? Bool, true, "\(reply)")
        XCTAssertNotEqual(panel.mode, .parked, "bare toggle must unpark a parked panel, not hide it")
        XCTAssertTrue(panel.isShown)
    }

    func testWheelHoldClosesWhenModifiersReturnToUpAfterBeingHeld() {
        let wheel = QuickDrawWheel(snippets: snippets)
        defer { wheel.close() }
        var held: NSEvent.ModifierFlags = []
        wheel.modifierFlags = { held }

        // Open in hold mode with no modifiers yet: safety net stays idle.
        wheel.hotKeyPressed()
        XCTAssertTrue(wheel.isOpen)
        wheel.checkHoldModifiers(now: 1.0)
        wheel.checkHoldModifiers(now: 5.0)
        XCTAssertTrue(wheel.isOpen, "never saw modifiers down: does not close synthetic holds")

        // Modifiers seen down, then released: stays open briefly during release grace, then closes.
        held = [.control, .option]
        wheel.checkHoldModifiers(now: 6.0)
        XCTAssertTrue(wheel.isOpen)

        held = []
        wheel.checkHoldModifiers(now: 6.05)
        XCTAssertTrue(wheel.isOpen, "grace window allows normal phase=release to arrive first")
        wheel.checkHoldModifiers(now: 6.05 + QuickDrawWheel.modifierReleaseGrace + 0.01)
        XCTAssertFalse(wheel.isOpen, "modifiers all up past grace closes a stranded hold wheel")
    }

    func testCommandHotKeysReportsManifestShortcutsInHello() throws {
        let (host, panel) = makeHost()
        defer { panel.panel.orderOut(nil) }
        var chords: [HUDHotKey] = []
        var nextID: UInt32 = 1
        let fake = HUDCommandHotKeys.Registrar(
            register: { key, _, _ in chords.append(key); defer { nextID += 1 }; return nextID },
            unregister: { _ in }
        )
        let hostFile = root.appending(path: "host.json")
        let keys = HUDCommandHotKeys(runner: HUDCommandRunner(router: host.router),
                                     enabled: true, hostURL: hostFile, registrar: fake)
        host.router.commandHotKeys = keys
        keys.evaluate()

        let hello = send(host, "hello")
        let state = try XCTUnwrap(HUDCommandHotKeys.State(reply: hello))
        XCTAssertEqual(state.registered, ["toggle", "wheel"])
        XCTAssertFalse(state.hosted)
        XCTAssertEqual(chords.map(\.canonical), [
            HUDHotKey(key: "v", modifiers: ["control", "option"]).canonical,
            HUDHotKey(key: "g", modifiers: ["control", "option"]).canonical,
        ])
    }
}
