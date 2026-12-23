import AppKit
import HUDKit
import StashKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var model: AppModel!
    private var panel: PanelController!
    private var statusItem: NSStatusItem!
    private var control: ControlHost!
    private var widgets: HUDWidgetHost!
    private var snippets: SnippetsController!
    private var snippetsWindow: SnippetsWindow?
    private var wheel: QuickDrawWheel!

    func applicationDidFinishLaunching(_ notification: Notification) {
        HUDEditMenu.install(appName: "Stash")
        let args = CommandLine.arguments
        func value(_ flag: String) -> String? {
            args.firstIndex(of: flag).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
        }

        // `--demo`: sample clips for pictures. Never mixes with the real history: without
        // STASH_HOME it uses a throwaway folder, and it always uses a private pasteboard.
        let demo = args.contains("--demo")
        if demo {
            let dir = AppEnvironment.dataDirectory
                ?? FileManager.default.temporaryDirectory.appending(path: "StashDemo-\(ProcessInfo.processInfo.processIdentifier)")
            model = AppModel(directory: dir, pasteboard: NSPasteboard(name: NSPasteboard.Name("xyz.machud.stash.demo")))
            DemoClips.seed(model)
        } else {
            model = AppModel()
        }
        // Frames live next to the history. An instance isolated some other way (socket or
        // pasteboard only) shares the user's data folder, so it keeps none.
        let frames = AppEnvironment.isIsolated && AppEnvironment.dataDirectory == nil && !demo ? nil
            : PanelFrameStore(directory: model.directory)
        panel = PanelController(model: model, frames: frames)
        panel.onPaste = { [weak self] clip in self?.pasteFromPanel(clip) }
        model.pasteHandler = { [weak self] clip in self?.pasteFromPanel(clip) }
        model.modeHandler = { [weak self] compact in self?.panel.setMode(compact ? .compact : .full) }
        model.dismissHandler = { [weak self] in self?.panel.hide() }
        snippets = SnippetsController(model: model, driver: SystemSnippetDriver(pasteboard: model.pasteboard, watcher: model.watcher))
        snippets.willPaste = { [weak self] in if self?.panel.isShown == true { self?.panel.hide() } }
        wheel = QuickDrawWheel(snippets: snippets)
        snippets.showWheel = { [weak self] query, open in
            guard let wheel = self?.wheel else { return }
            if open { wheel.open(mode: query == nil ? .click : .search, query: query) } else { wheel.close() }
        }
        snippets.clipLookup = { [weak self] args in
            guard let model = self?.model else { throw HUDControlError.invalid("history unavailable") }
            let clip: Clip
            if let raw = args["id"] {
                guard let id = UUID(uuidString: raw), let found = model.clips.first(where: { $0.id == id }) else {
                    throw HUDControlError.invalid("no clip \(raw)")
                }
                clip = found
            } else {
                guard let n = Int(args["index"] ?? "1"), n >= 1 else { throw HUDControlError.invalid("index= must be a number from 1") }
                guard n <= model.clips.count else { throw HUDControlError.invalid("index \(n) out of range (1-\(model.clips.count))") }
                clip = model.clips[n - 1]
            }
            return (clip, model.store.blobURL(for: clip))
        }
        model.saveToQuickDrawHandler = { [weak self] clip in
            self?.panel.hide()
            self?.showSnippetsWindow().save(clip)
        }
        // A wheel pick or a typed codename that cannot paste asks for Accessibility (once a launch).
        var askedForAccessibility = false
        snippets.onAccessibilityMissing = { [weak self] in
            self?.model.flash("To paste, enable Stash in \(Paster.permissionPlace)", seconds: 8)
            guard !askedForAccessibility, !AppEnvironment.isIsolated else { return }
            askedForAccessibility = true
            HUDAccessibility.requestTrust()
        }
        if demo {
            DemoSnippets.seed(snippets)
            DemoImages.seed(snippets, in: model.directory)
        }
        control = ControlHost(model: model, panel: panel) { [weak self] clip, _ in
            self?.pasteToFrontmost(clip) ?? ["ok": false, "error": "app gone"]
        }
        // Desktop widgets: set before the socket starts, MacHUD syncs its instances on connect.
        widgets = ClipsWidget.makeHost(model: model, manifest: control.manifest)
        control.router.widgetHost = widgets
        control.snippets = snippets
        control.wheelHandler = { [weak self] phase, query, hide in
            guard let wheel = self?.wheel else { return ["ok": false, "error": "the wheel is unavailable"] }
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
        control.openSnippetsHandler = { [weak self] in self?.showSnippets() }
        // A snapshot run only draws: no control socket (a running app owns that name), no
        // announcement, no clipboard watcher (it would record into the real history beside the
        // running app), no hotkey, no menu bar item.
        let snapshotting = value("--snapshot") != nil || value("--snapshot-widgets") != nil || value("--snapshot-snippets") != nil
            || value("--snapshot-wheel") != nil || value("--snapshot-images") != nil
        if !snapshotting {
            control.start()
            model.start()
            snippets.startWatching()
            setupStatusItem()
            // While MacHUD runs, its menu hosts this one and the icon hides (HUDKit menu bar consolidation).
            control.router.menuProvider = { [weak self] in self?.statusItem?.menu }
            // menuBar.consumed is kept in <data directory>/menubar.json, so STASH_HOME isolates it too.
            HUDStatusItemPolicy.attach(statusItem, appID: control.manifest.id,
                                       store: .home(AppEnvironment.dataDirectory ?? ClipStore.defaultDirectory))
            // Shortcuts are the manifest's `commands`. MacHUD hosts them while running; on its
            // own, Stash registers its defaults and runs them through its router.
            let hotKeys = HUDCommandHotKeys.attach(HUDCommandRunner(router: control.router),
                                                   enabled: !AppEnvironment.noHotKeys)
            if hotKeys.failed.contains("toggle") {
                model.flash("⌃⌥V is taken by another app; use the menu bar icon", seconds: 8)
            } else if hotKeys.failed.contains("wheel") {
                model.flash("⌃⌥G is taken by another app; open Quick Draw from the menu bar icon", seconds: 8)
            }
        }

        // First launch shows the panel so the user sees something happen.
        let firstLaunch = !UserDefaults.standard.bool(forKey: "StashLaunchedBefore")
        if firstLaunch, !AppEnvironment.isIsolated { UserDefaults.standard.set(true, forKey: "StashLaunchedBefore") }
        if firstLaunch || args.contains("--show") || value("--snapshot") != nil { panel.show() }

        // `--snapshot-widgets <dir>`: PNGs of the clips widget at each size, all clips and
        // pinned only (clips-small.png, clips-medium-pinned.png, ...). Use with `--demo`.
        if let dir = value("--snapshot-widgets") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.writeWidgetSnapshots(to: URL(filePath: dir))
                if args.contains("--snapshot-quit") { NSApp.terminate(nil) }
            }
        }

        // `--snapshot-wheel <path.png>`: the quick-draw wheel with the favourites, the first lit;
        // `--snapshot-wheel-query <q>` pictures a search instead. Use with `--demo`.
        if let path = value("--snapshot-wheel") {
            if let q = value("--snapshot-wheel-query") { wheel.open(mode: .search, query: q, present: false) } else {
                wheel.open(mode: value("--snapshot-wheel-mode") == "hold" ? .hold : .click, present: false)
                wheel.state.highlight = value("--snapshot-wheel-mode") == "hold" ? .item(1) : .none
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                self?.wheel.writeSnapshot(to: URL(filePath: path))
                if args.contains("--snapshot-quit") { NSApp.terminate(nil) }
            }
        }

        // `--snapshot-images <path.png>`: the Snippets window's Images tab, first image selected.
        if let path = value("--snapshot-images") {
            showSnippetsWindow().showImages(selecting: snippets.library.first?.path)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                self?.snippetsWindow?.writeSnapshot(to: URL(filePath: path))
                if args.contains("--snapshot-quit") { NSApp.terminate(nil) }
            }
        }

        // `--snapshot-snippets <path.png>`: the Snippets window, first snippet selected. Use with `--demo`.
        if let path = value("--snapshot-snippets") {
            showSnippets(selecting: snippets.snippets.sorted(by: SnippetSearch.ordered).first?.id)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                self?.snippetsWindow?.writeSnapshot(to: URL(filePath: path))
                if args.contains("--snapshot-quit") { NSApp.terminate(nil) }
            }
        }

        // `--snapshot <path.png>`: write a PNG of the panel after it settles (for docs and for
        // checking the UI without Screen Recording permission). `--snapshot-mode compact`
        // pictures the strip; `--snapshot-query <q>` a search; `--snapshot-hover <n>` a hovered clip.
        if let path = value("--snapshot") {
            if value("--snapshot-mode") == "compact" { panel.setMode(.compact) }
            if let q = value("--snapshot-query") { model.query = q }
            // `--snapshot-hover <n>`: draw the nth clip (1 = newest) as hovered.
            if let n = value("--snapshot-hover").flatMap(Int.init), model.clips.indices.contains(n - 1) {
                model.forcedHoverID = model.clips[n - 1].id
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                self?.panel.writeSnapshot(to: URL(filePath: path))
                if args.contains("--snapshot-quit") { NSApp.terminate(nil) }
            }
        }
    }

    private func writeWidgetSnapshots(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for size in [HUDWidgetSize.small, .medium] {
            for pinnedOnly in [false, true] {
                let name = "\(ClipsWidget.type)-\(size.rawValue)\(pinnedOnly ? "-pinned" : "").png"
                let settings: [String: HUDSettingValue] = pinnedOnly ? [ClipsWidget.pinnedOnlyKey: .bool(true)] : [:]
                do {
                    try widgets.writeSnapshot(type: ClipsWidget.type, size: size, settings: settings, to: dir.appending(path: name))
                    print(dir.appending(path: name).path(percentEncoded: false))
                } catch {
                    NSLog("Stash: widget snapshot %@ failed: %@", name, "\(error)")
                }
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        panel.show()
        return true
    }

    // MARK: - Paste

    /// Enter in the panel: copy, then (if enabled and permitted) hide and ⌘V into the app
    /// that was frontmost when the panel opened.
    private func pasteFromPanel(_ clip: Clip) {
        guard model.copy(clip) else { model.flash("Could not copy that clip", seconds: 4); return }
        guard model.settings.pasteOnEnter else {
            model.flash("Copied")
            panel.hide()
            return
        }
        guard model.canSimulatePaste else {
            model.flash("Copied to the private pasteboard \(model.pasteboard.name.rawValue)")
            return
        }
        guard Paster.isTrusted else {
            model.flash("Copied. To paste automatically, enable Stash in \(Paster.permissionPlace)", seconds: 6)
            return
        }
        let target = panel.previousApp
        panel.hide()
        target?.activate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { Paster.postCommandV() }
    }

    /// `action paste index=`: copy, then ⌘V into whatever is frontmost.
    private func pasteToFrontmost(_ clip: Clip) -> [String: Any] {
        guard model.copy(clip) else { return ["ok": false, "error": "could not copy clip"] }
        var r: [String: Any] = ["ok": true, "copied": true, "title": clip.title]
        if !model.canSimulatePaste {
            r["pasted"] = false
            r["hint"] = "private pasteboard in use; copied only"
        } else if !Paster.isTrusted {
            r["pasted"] = false
            r["hint"] = "enable Stash in \(Paster.permissionPlace) to paste; copied only"
        } else {
            if panel.isShown { panel.hide() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { Paster.postCommandV() }
            r["pasted"] = true
        }
        return r
    }

    // MARK: - Status item

    private enum Tag: Int { case compact = 1, pause, accessibility, pasteOnEnter, snippetExpansion }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = HUDStatusIcon.image(fallbackSymbol: "list.clipboard", accessibilityDescription: "Stash")

        let menu = NSMenu()
        menu.delegate = self
        let toggle = NSMenuItem(title: "Show Stash", action: #selector(togglePanel), keyEquivalent: "v")
        toggle.keyEquivalentModifierMask = [.control, .option]
        menu.addItem(toggle)
        let compact = NSMenuItem(title: "Compact Strip", action: #selector(toggleCompact), keyEquivalent: "")
        compact.tag = Tag.compact.rawValue
        menu.addItem(compact)
        menu.addItem(NSMenuItem(title: "Snippets…", action: #selector(openSnippets), keyEquivalent: ""))
        let quickDraw = NSMenuItem(title: "Quick Draw", action: #selector(openWheel), keyEquivalent: "g")
        quickDraw.keyEquivalentModifierMask = [.control, .option]
        menu.addItem(quickDraw)
        menu.addItem(.separator())
        let pause = NSMenuItem(title: "Pause Recording", action: #selector(togglePause), keyEquivalent: "")
        pause.tag = Tag.pause.rawValue
        menu.addItem(pause)
        let enter = NSMenuItem(title: "Enter Pastes into Previous App", action: #selector(togglePasteOnEnter), keyEquivalent: "")
        enter.tag = Tag.pasteOnEnter.rawValue
        menu.addItem(enter)
        let expand = NSMenuItem(title: "Expand Snippet Keywords", action: #selector(toggleSnippetExpansion), keyEquivalent: "")
        expand.tag = Tag.snippetExpansion.rawValue
        menu.addItem(expand)
        menu.addItem(NSMenuItem(title: "Import Snippets from Alfred", action: #selector(importAlfredSnippets), keyEquivalent: ""))
        let ax = NSMenuItem(title: "Open \(HUDAccessibility.paneName)…", action: #selector(openPermission), keyEquivalent: "")
        ax.tag = Tag.accessibility.rawValue
        menu.addItem(ax)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Clear History (Keep Pinned)", action: #selector(clearHistory), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Reveal History Folder", action: #selector(revealData), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Stash", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        for item in menu.items where item.action != #selector(NSApplication.terminate(_:)) { item.target = self }
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        for item in menu.items {
            switch Tag(rawValue: item.tag) {
            case .compact: item.state = panel.mode == .compact ? .on : .off
            case .pause: item.state = model.isPaused ? .on : .off
            case .pasteOnEnter: item.state = model.settings.pasteOnEnter ? .on : .off
            case .snippetExpansion: item.state = model.settings.snippetExpansion ? .on : .off
            case .accessibility: item.isHidden = HUDAccessibility.Scope.current == .systemWide
            case nil: break
            }
            if item.action == #selector(togglePanel) { item.title = panel.isVisible ? "Hide Stash" : "Show Stash" }
        }
    }

    @objc private func togglePanel() { panel.toggle() }
    @objc private func toggleCompact() { panel.setMode(panel.mode == .compact ? .full : .compact) }
    @objc private func togglePause() {
        model.isPaused.toggle()
        control.publishIfChanged()
    }
    @objc private func togglePasteOnEnter() {
        var s = model.settings
        s.pasteOnEnter.toggle()
        try? model.updateSettings(s)
    }
    @objc private func openSnippets() { showSnippets() }
    @objc private func openWheel() { wheel.open(mode: .click) }
    @objc private func toggleSnippetExpansion() {
        do { try snippets.setExpansion(!model.settings.snippetExpansion) } catch {
            model.flash("Could not save: \(error.localizedDescription)", seconds: 5)
        }
    }
    /// Imports (or re-imports) Alfred's snippets and shows them with the counts.
    @objc private func importAlfredSnippets() {
        showSnippets(message: snippets.importFromAlfredMessage())
    }

    private func showSnippets(selecting id: String? = nil, message: String? = nil) {
        showSnippetsWindow().show(selecting: id, message: message)
    }

    private func showSnippetsWindow() -> SnippetsWindow {
        if let snippetsWindow { return snippetsWindow }
        let window = SnippetsWindow(snippets: snippets, model: model)
        snippetsWindow = window
        return window
    }

    @objc private func openPermission() {
        if !HUDAccessibility.usesSettingsForRequests { HUDAccessibility.requestTrust() }
        HUDAccessibility.openSettings()
    }
    @objc private func clearHistory() { model.clear(keepPinned: true) }
    @objc private func revealData() {
        let dir = model.store.directory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([dir])
    }
}
