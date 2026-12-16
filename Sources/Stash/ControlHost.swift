import AppKit
import HUDKit
import StashKit

/// Stash's side of the MacHUD contract: serves the control socket at
/// `~/Library/Application Support/MacHUD/sockets/stash.sock` through HUDKit's router.
/// See docs/CONTRACT.md for the verbs.
@MainActor
final class ControlHost: HUDPanelHost {
    static let panelID = "history"
    static let actions = ["show", "hide", "toggle", "paste", "copy", "copy-clip", "search", "list", "pin", "delete", "clear",
                          "wheel", "insert-snippet", "open-snippets"]
    static let verbs = ["show", "hide", "toggle", "frame", "mode", "paste", "copy", "copy-clip", "search", "list", "pin", "delete", "clear",
                        "wheel", "insert-snippet", "open-snippets"]

    /// Used when running outside a bundle (e.g. `swift run`); mirrors Sources/Stash/Resources/machud.json.
    static let builtinManifest = HUDManifest(id: AppModel.bundleID, name: "Stash", socket: "stash", panels: [
        HUDManifest.Panel(id: panelID, title: "Stash", symbol: "list.clipboard",
                          defaultSize: HUDSize(PanelController.fullSize), compactSize: HUDSize(PanelController.compactSize),
                          capabilities: ["providesDrag", HUDTextFeed.capability],
                          verbs: verbs,
                          settingsSchema: "settings.json", kind: .hover, order: 2),
        HUDManifest.Panel(id: ClipsWidget.type, title: "Latest Clips", symbol: "doc.on.clipboard", kind: .widget,
                          widget: HUDWidgetSpec(sizes: [.small, .medium], defaultSize: .small, multiple: true,
                                                settingsSchema: "clips.widget.json")),
    ], commands: [
        HUDCommand(id: "toggle", title: "Show Stash", help: "Show or hide clipboard history.",
                   panel: panelID, hotkey: HUDHotKey(key: "v", modifiers: ["control", "option"]),
                   keywords: ["clipboard", "history", "clips"]),
        HUDCommand(id: "wheel", title: "Quick Draw",
                   help: "Hold to open the Quick Draw wheel of favourite snippets and images.",
                   action: "wheel", hotkey: HUDHotKey(key: "g", modifiers: ["control", "option"]),
                   trigger: .hold, palette: false),
        HUDCommand(id: "quick-draw", title: "Open Quick Draw",
                   help: "Open the Quick Draw wheel of favourite snippets and images.",
                   action: "wheel", keywords: ["wheel", "snippets", "images", "memes", "gif"]),
        HUDCommand(id: "snippets", title: "Open Stash Snippets",
                   help: "Manage text snippets and Quick Draw images.",
                   action: "open-snippets", keywords: ["snippets", "images", "codename", "quick draw"]),
        HUDCommand(id: "paste-latest", title: "Paste Latest Clip",
                   help: "Paste the most recent clipboard item into the frontmost app.",
                   action: "paste", args: ["index": "1"], keywords: ["clipboard", "paste", "recent"]),
        HUDCommand(id: "clear-history", title: "Clear Clipboard History",
                   help: "Remove all unpinned clips from Stash history.",
                   action: "clear", confirm: true, keywords: ["clipboard", "empty", "erase", "history"]),
    ], search: HUDSearchSpec(title: "Snippets & Quick Draw"))

    let manifest: HUDManifest
    let server: HUDSocketServer
    private(set) var router: HUDControlRouter!
    private let model: AppModel
    private let panel: PanelController
    private let paste: (Clip, Bool) -> [String: Any]
    private var lastPublished: String?
    private var routerWillPublish = false
    /// New-clip state events: at most one a second, bursts collapse into one trailing event.
    private var throttle = EventThrottle(interval: 1)
    /// Serves the `snippets` verb (back-compat) and `search` results. Set before `start()`.
    var snippets: SnippetsController?
    /// Handles `action wheel` (`phase=press|release` for the ⌃⌥G hold command, or click/search open/hide).
    var wheelHandler: ((_ phase: HUDCommand.Phase?, _ query: String?, _ hide: Bool) -> [String: Any])?
    /// Handles `action open-snippets` (opens the Snippets & Quick Draw Images window).
    var openSnippetsHandler: (() -> Void)?

    init(model: AppModel, panel: PanelController, paste: @escaping (Clip, Bool) -> [String: Any]) {
        self.model = model
        self.panel = panel
        self.paste = paste
        var manifest = HUDManifest.main ?? Self.builtinManifest
        if let socket = AppEnvironment.socketName { manifest.socket = socket }
        self.manifest = manifest
        server = HUDSocketServer(path: manifest.socketPath, label: "stash.socket")
        router = HUDControlRouter(host: self, server: server, manifest: manifest)
        router.searchHandler = { [weak self] query, reply in
            reply(self?.searchResults(for: query) ?? [])
        }
    }

    func start() {
        router.install()
        // The `text-feed` capability's own verb (registered on the server directly, like
        // `agent-sessions`' `sessions`, not through `action`, so MacHUD's broker can address
        // every provider the same way).
        server.register(HUDTextFeed.command) { [weak self] args, done in
            guard let self else { done(["ok": false, "error": "host gone"]); return }
            self.handleFeed(args, done: done)
        }
        if let snippets {
            server.register(SnippetsController.command) { [weak snippets] args, done in
                guard let snippets else { done(["ok": false, "error": "host gone"]); return }
                snippets.handle(args, done: done)
            }
        }
        if !server.start() { NSLog("Stash: control socket failed to start at %@", server.path) }
        panel.onStateChange = { [weak self] in self?.publishIfChanged() }
        model.onClipsChange = { [weak self] in self?.clipsChangedThrottled() }
    }

    /// `feed {action:"add", text, source, title?, date?}` -> `{ok, id}`. `date` is ISO 8601;
    /// missing or unparseable falls back to now. An ignored source is accepted but not recorded
    /// (`id` comes back empty), matching how an ignored app's clipboard copies are dropped.
    /// Internal (not `private`) so tests can call it directly instead of round-tripping a socket.
    func handleFeed(_ args: [String: String], done: @escaping ([String: Any]) -> Void) {
        let action = args["action"] ?? args["_"] ?? HUDTextFeed.addAction
        guard action == HUDTextFeed.addAction else {
            done(["ok": false, "error": "feed action must be \(HUDTextFeed.addAction)"])
            return
        }
        guard let text = args["text"], !text.isEmpty else { done(["ok": false, "error": "text= required"]); return }
        guard let source = args["source"], !source.isEmpty else { done(["ok": false, "error": "source= required"]); return }
        let date = args["date"].flatMap { ISO8601DateFormatter().date(from: $0) } ?? Date()
        guard let clip = model.receiveFeedItem(text: text, source: source, title: args["title"], date: date) else {
            done(["ok": true, "id": ""])
            return
        }
        done(["ok": true, "id": clip.id.uuidString])
    }

    /// History changes (the badge) go out rate-limited.
    private func clipsChangedThrottled() {
        switch throttle.signal(now: Date()) {
        case .fire:
            publishIfChanged()
        case .schedule(let delay):
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                self.throttle.firePending(now: Date())
                self.publishIfChanged()
            }
        case .coalesced:
            break
        }
    }

    /// Pushes `state` to subscribers when anything they can see changed.
    func publishIfChanged() {
        let signature = panelStates.map { "\($0.visible)|\($0.mode)|\($0.badge ?? "")|\($0.status ?? "")" }.joined()
        guard signature != lastPublished else { return }
        lastPublished = signature
        if !routerWillPublish { router.publishState() }
    }

    private func routed(_ body: () throws -> Void) rethrows {
        routerWillPublish = true
        defer { routerWillPublish = false }
        try body()
    }

    // MARK: - HUDPanelHost

    var panelDescriptors: [HUDManifest.Panel] { manifest.panels }

    var panelStates: [HUDPanelState] {
        let pinned = model.clips.filter(\.pinned).count
        var status = model.isPaused ? "paused" : "\(pinned) pinned"
        if !model.query.isEmpty { status += ", search: \(model.query)" }
        return [HUDPanelState(id: Self.panelID, visible: panel.isShown, mode: panel.mode,
                              badge: String(model.clips.count), status: status)]
    }

    private func check(_ id: String) throws {
        guard id == Self.panelID else { throw HUDControlError.noSuchPanel(id) }
    }

    func showPanel(_ id: String) throws { try check(id); routed { panel.show() } }
    func hidePanel(_ id: String) throws { try check(id); routed { panel.hide() } }
    func togglePanel(_ id: String) throws { try check(id); routed { panel.toggle() } }

    /// MacHUD's dock: `from=`/`anchor=` slide out of the button, `reason=hover` is a quick
    /// fade that never takes focus, `reason=click|summon` focuses the panel.
    func showPanel(_ id: String, options: [String: String]) throws {
        try check(id)
        routed { panel.show(HUDPanelTransition(options)) }
    }

    /// `to=<edge>` slides back toward the dock in 0.1 s.
    func hidePanel(_ id: String, options: [String: String]) throws {
        try check(id)
        routed { panel.hide(HUDPanelTransition(options)) }
    }

    func togglePanel(_ id: String, options: [String: String]) throws {
        try check(id)
        routed { panel.toggle(HUDPanelTransition(options)) }
    }

    func setPanelFrame(_ id: String, frame: CGRect) throws {
        try check(id)
        guard frame.width >= 100, frame.height >= 40 else { throw HUDControlError.invalid("frame too small") }
        routed { panel.setFrame(frame) }
    }

    func setPanelMode(_ id: String, mode: HUDPanelMode) throws {
        try setPanelMode(id, mode: mode, options: HUDPanelModeOptions())
    }

    /// `parked` honours the edge/peek MacHUD passes (HUDKit 0.2) and remembers them.
    func setPanelMode(_ id: String, mode: HUDPanelMode, options: HUDPanelModeOptions) throws {
        try check(id)
        routed { panel.setMode(mode, options: options) }
    }

    // MARK: Settings

    func settings() -> [String: Any] { model.settings.json }

    func updateSettings(_ values: [String: String]) throws {
        let new: StashSettings
        do { new = try model.settings.applying(values) } catch { throw HUDControlError.invalid("\(error)") }
        try model.updateSettings(new)
    }

    // MARK: Actions

    func performAction(_ name: String, args: [String: String], done: @escaping ([String: Any]) -> Void) {
        do {
            switch name {
            case "show", "hide", "toggle":
                switch name {
                case "show": panel.show()
                case "hide": panel.hide()
                default: panel.isShown ? panel.hide() : panel.show()
                }
                done(["ok": true, "visible": panel.isShown])
            case "copy":
                guard let text = args["text"], !text.isEmpty else { throw HUDControlError.invalid("text= required") }
                let clip = model.copyText(text)
                done(["ok": true, "count": model.clips.count, "id": clip?.id.uuidString ?? ""])
            case "copy-clip":
                // What a click on a row does: copy only, no paste, no reorder, no new clip.
                let clip = try clip(at: args["index"] ?? "1")
                let ok = model.clickCopy(clip)
                done(["ok": ok, "copied": ok, "id": clip.id.uuidString, "title": clip.title,
                      "count": model.clips.count, "pasteboard": model.pasteboard.name.rawValue])
            case "paste":
                let clip = try clip(at: args["index"] ?? "1")
                done(paste(clip, true))
            case "search":
                let q = args["q"] ?? args["query"] ?? ""
                model.query = q
                let limit = Int(args["limit"] ?? "") ?? 20
                let hits = model.store.search(q)
                done(["ok": true, "total": hits.count, "results": hits.prefix(limit).map(describe)])
                publishIfChanged()
            case "list":
                let limit = Int(args["limit"] ?? "") ?? 20
                done(["ok": true, "total": model.clips.count, "results": model.clips.prefix(limit).map(describe)])
            case "pin":
                let clip = try clip(at: args["index"] ?? "")
                let on = args["on"].map { ["1", "true", "yes", "on"].contains($0.lowercased()) } ?? !clip.pinned
                model.store.setPinned(on, id: clip.id)
                done(["ok": true, "pinned": on])
            case "delete":
                let clip = try clip(at: args["index"] ?? "")
                model.remove(clip)
                done(["ok": true, "count": model.clips.count])
            case "clear":
                let all = ["1", "true", "yes"].contains((args["all"] ?? "").lowercased())
                model.clear(keepPinned: !all)
                done(["ok": true, "count": model.clips.count])
            case "wheel":
                guard let wheelHandler else { throw HUDControlError.invalid("the wheel is unavailable") }
                let phase: HUDCommand.Phase?
                if let raw = args["phase"] {
                    guard let parsed = HUDCommand.Phase(rawValue: raw) else {
                        throw HUDControlError.invalid("phase must be press or release")
                    }
                    phase = parsed
                } else {
                    phase = nil
                }
                let hide: Bool
                if let raw = args["hide"] {
                    guard let flag = StashSettings.bool(raw) else {
                        throw HUDControlError.invalid("hide must be true or false")
                    }
                    hide = flag
                } else {
                    hide = args["state"] == "hide"
                }
                done(wheelHandler(phase, args["query"], hide))
            case "insert-snippet":
                // Action shim for `snippets insert` so search results and commands can invoke it.
                guard let snippets else { throw HUDControlError.invalid("snippets unavailable") }
                var forwarded = args
                forwarded["action"] = "insert"
                snippets.handle(forwarded, done: done)
            case "open-snippets":
                guard let openSnippetsHandler else { throw HUDControlError.invalid("snippets window unavailable") }
                openSnippetsHandler()
                done(["ok": true])
            default:
                throw HUDControlError.invalid("unknown action \(name) (\(Self.actions.joined(separator: ", ")))")
            }
        } catch {
            done(["ok": false, "error": "\(error)"])
        }
    }

    /// `index=` is 1-based over the history, newest first (the order `list` prints).
    private func clip(at raw: String) throws -> Clip {
        guard let n = Int(raw), n >= 1 else { throw HUDControlError.invalid("index= must be a number from 1") }
        guard n <= model.clips.count else { throw HUDControlError.invalid("index \(n) out of range (1-\(model.clips.count))") }
        return model.clips[n - 1]
    }

    private func describe(_ clip: Clip) -> [String: Any] {
        var d: [String: Any] = [
            "index": (model.clips.firstIndex(of: clip) ?? -1) + 1,
            "id": clip.id.uuidString, "kind": clip.kind.rawValue, "title": clip.title,
            "pinned": clip.pinned, "size": clip.size,
            "date": ISO8601DateFormatter().string(from: clip.date),
        ]
        if let feedSource = clip.feedSource {
            d["source"] = feedSource
            d["feed"] = true
        } else if let source = clip.sourceBundleID {
            d["source"] = source
        }
        if let urls = clip.fileURLs { d["paths"] = urls.map { $0.path(percentEncoded: false) } }
        return d
    }

    /// Answers MacHUD's `search` verb with matching text snippets and Quick Draw images
    /// (HUDKit contract 0.6). Missing images are excluded by `snippets.quickDrawItems`.
    func searchResults(for query: HUDSearchQuery) -> [HUDSearchResult] {
        guard let snippets else { return [] }
        let matches = QuickDraw.searchScored(snippets.quickDrawItems, query: query.text, limit: query.limit)
        return matches.compactMap { item, score -> HUDSearchResult? in
            if let path = item.imagePath {
                guard let url = snippets.imageURL(path)?.standardizedFileURL else { return nil }
                let fileName = (path as NSString).lastPathComponent
                let subtitle = item.keyword.isEmpty ? fileName : "\(item.keyword) · \(fileName)"
                let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fileName : item.title
                return HUDSearchResult(
                    id: "image-\(item.id)",
                    title: title,
                    subtitle: subtitle,
                    kind: "image",
                    image: url.path(percentEncoded: false),
                    symbol: "photo",
                    action: "insert-snippet",
                    args: ["id": item.id],
                    score: score
                )
            } else {
                let rawPreview: String
                if let id = item.snippetID, let snippet = snippets.store.snippet(id: id) {
                    rawPreview = SnippetSearch.preview(snippets.placeholders.expandForPreview(snippet.text))
                } else if case .text(let p) = item.kind {
                    rawPreview = p
                } else {
                    rawPreview = ""
                }
                let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? (rawPreview.isEmpty ? "Untitled snippet" : rawPreview)
                    : item.title
                let subtitle: String?
                if !item.keyword.isEmpty && !rawPreview.isEmpty {
                    subtitle = "\(item.keyword) · \(rawPreview)"
                } else if !item.keyword.isEmpty {
                    subtitle = item.keyword
                } else {
                    subtitle = rawPreview.isEmpty ? nil : rawPreview
                }
                return HUDSearchResult(
                    id: "snippet-\(item.id)",
                    title: title,
                    subtitle: subtitle,
                    kind: "snippet",
                    symbol: "text.quote",
                    action: "insert-snippet",
                    args: ["id": item.id],
                    score: score
                )
            }
        }
    }

    func quit() { NSApp.terminate(nil) }
}
