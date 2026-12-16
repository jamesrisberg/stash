import AppKit
import Carbon
import HUDKit
import StashKit
import SwiftUI

/// What the wheel shows and what is under the pointer; the view draws it.
@MainActor
final class WheelState: ObservableObject {
    enum Mode: Equatable {
        /// Opened by holding the hotkey: releasing it acts on what is under the pointer.
        case hold
        /// Open without the hotkey held: a click acts.
        case click
        /// The hub is a search field; the ring holds the matches.
        case search
    }

    @Published var mode: Mode = .click
    @Published var favorites: [QuickDrawItem] = []
    @Published var query = ""
    @Published var results: [QuickDrawItem] = []
    @Published var highlight: WheelGeometry.Target = .none
    /// Whether an image folder is chosen (the empty wheel says what to do).
    @Published var hasFolder = true
    /// The image behind an image item (`path`), animated for a GIF.
    var image: (String) -> NSImage? = { _ in nil }

    /// The items on the ring: the favourites, or the matches while searching.
    var ring: [QuickDrawItem] { mode == .search ? results : favorites }
    var geometry: WheelGeometry { WheelGeometry(count: ring.count) }
    /// The window is sized for the largest ring, so it never resizes while open.
    static let window = WheelGeometry(count: QuickDraw.searchLimit)

    var highlightedItem: QuickDrawItem? {
        if case .item(let i) = highlight, ring.indices.contains(i) { return ring[i] }
        return nil
    }

    /// The line under the hub: what releasing or clicking does now.
    var hint: String {
        switch mode {
        case .search:
            if results.isEmpty { return query.isEmpty ? "Type to search" : "No matches" }
            return "↩ pastes \(highlightedItem?.title ?? results[0].title) · esc closes"
        case .hold:
            switch highlight {
            case .item: return "Release to paste"
            case .search: return "Release to search"
            case .none: return "Release to close"
            }
        case .click:
            if favorites.isEmpty {
                return hasFolder ? "Star favourites in Snippets" : "Choose an image folder in Snippets"
            }
            return "Click to paste · type to search"
        }
    }
}

/// The wheel's window: a keyable panel that never activates Stash, so the app you were in
/// stays frontmost and the paste lands there. Keys reach `onKey` first.
final class WheelWindow: HUDPanelWindow {
    var onKey: ((NSEvent) -> Bool)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKey?(event) == true { return }
        super.sendEvent(event)
    }
}

/// The quick-draw wheel (⌃⌥G). Hold the hotkey: the favourites ring the pointer; release over
/// one to paste it, over the hub to search, anywhere else to close. A tap (released within
/// `tapTime`, whatever is under the pointer: near a screen edge the wheel is pushed off it)
/// opens the search. In the search the hub is a field, the ring
/// holds up to twelve matches as you type, a click or ↩ pastes. Typing while the wheel is open
/// starts a search too. Esc, a click outside, or the hotkey again closes it.
@MainActor
final class QuickDrawWheel: NSObject, NSWindowDelegate {
    /// Lets the wheel close and focus settle before the paste.
    static let pasteDelay: TimeInterval = 0.12
    /// A release sooner than this after the press is a tap.
    static let tapTime: TimeInterval = 0.25
    /// How long a paste waits for ⌃ and ⌥ to come up (else ⌘V would arrive as ⌃⌥⌘V).
    static let modifierWait: TimeInterval = 1.0
    /// How long all chord modifiers stay up after being held before the wheel closes itself
    /// (safety net if a host holding the chord crashes and never sends `phase=release`).
    static let modifierReleaseGrace: TimeInterval = 0.15
    private static let chordModifiers: NSEvent.ModifierFlags = [.control, .option, .command, .shift]

    let state = WheelState()
    var modifierFlags: () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags }
    private let snippets: SnippetsController
    private var window: WheelWindow?
    private var backdrop: HUDSoftBackdropView?
    private var host: NSView?
    private var centre = CGPoint.zero
    private var tracker: Timer?
    private var lastPointer = CGPoint(x: -1, y: -1)
    private var clickMonitor: Any?
    private var globalClickMonitor: Any?
    private var images: [String: NSImage] = [:]
    private var pressedAt: Date?
    private var sawHoldModifiers = false
    private var holdModifiersUpSince: TimeInterval?

    init(snippets: SnippetsController) {
        self.snippets = snippets
        super.init()
        state.image = { [weak self] path in self?.image(path) }
    }

    var isOpen: Bool { window?.isVisible ?? false }

    // MARK: Hotkey

    func hotKeyPressed() {
        if isOpen {
            // A held key repeats its press: the wheel is already open for it.
            if state.mode == .hold { return }
            close()
            return
        }
        pressedAt = Date()
        open(mode: .hold)
    }

    func hotKeyReleased() {
        guard isOpen, state.mode == .hold else { return }
        if let pressedAt, Date().timeIntervalSince(pressedAt) < Self.tapTime {
            startSearch("")
            return
        }
        updateHighlight(force: true)
        switch state.highlight {
        case .item(let i): pick(i)
        case .search: startSearch("")
        case .none: close()
        }
    }

    // MARK: Opening and closing

    /// Opens the wheel on the pointer (or keeps it open), searching for `query` when given.
    /// `present: false` (snapshots) lays it out without showing it or following the pointer.
    func open(mode: WheelState.Mode = .click, query: String? = nil, present: Bool = true) {
        reload()
        let window = self.window ?? makeWindow()
        if !window.isVisible {
            let pointer = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main
            centre = WheelState.window.centre(near: pointer, in: screen?.visibleFrame ?? .zero)
            let side = WheelState.window.side
            window.setFrame(CGRect(x: centre.x - side / 2, y: centre.y - side / 2, width: side, height: side), display: false)
            state.highlight = .none
            lastPointer = CGPoint(x: -1, y: -1)
        }
        state.mode = mode
        state.query = ""
        sawHoldModifiers = mode == .hold && !modifierFlags().intersection(Self.chordModifiers).isEmpty
        holdModifiersUpSince = nil
        if let query { startSearch(query) } else { refreshBackdrop() }
        guard present else { return }
        window.alphaValue = 1
        window.makeKeyAndOrderFront(nil)
        startTracking()
    }

    func close() {
        stopTracking()
        window?.orderOut(nil)
        state.mode = .click
        state.query = ""
        state.results = []
        state.highlight = .none
        sawHoldModifiers = false
        holdModifiersUpSince = nil
        images.removeAll()
    }

    /// Re-reads the favourites (they may have changed since the wheel last opened).
    private func reload() {
        state.favorites = snippets.quickDrawFavorites
        state.hasFolder = snippets.imageFolder != nil
    }

    // MARK: Search

    func startSearch(_ query: String) {
        state.mode = .search
        setQuery(query)
        refreshBackdrop()
        // The field appears with the search; the window must hold the keyboard for it.
        if let window, window.isVisible, !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
    }

    func setQuery(_ query: String) {
        state.query = query
        state.results = QuickDraw.search(snippets.quickDrawItems, query: query, limit: QuickDraw.searchLimit)
        state.highlight = state.results.isEmpty ? .none : .item(0)
        refreshBackdrop()
    }

    // MARK: Picking

    private func pick(_ index: Int) {
        guard state.ring.indices.contains(index) else { return }
        let item = state.ring[index]
        close()
        pasteWhenModifiersUp(item, deadline: Date().addingTimeInterval(Self.modifierWait))
    }

    /// Pastes once ⌃, ⌥ and ⇧ are up (or the wait runs out), after the wheel's own delay.
    private func pasteWhenModifiersUp(_ item: QuickDrawItem, deadline: Date) {
        let held = NSEvent.modifierFlags.intersection([.control, .option, .shift, .command])
        if held.isEmpty || Date() >= deadline {
            snippets.paste(item, after: Self.pasteDelay)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            self?.pasteWhenModifiersUp(item, deadline: deadline)
        }
    }

    // MARK: Pointer

    private func startTracking() {
        stopTracking()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickTracking() }
        }
        RunLoop.main.add(timer, forMode: .common)
        tracker = timer
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.isOpen else { return event }
            // A click in another of Stash's windows (its menu bar icon) closes the wheel and goes on.
            guard event.window === self.window else {
                self.close()
                return event
            }
            return self.click(event) ? nil : event
        }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    private func stopTracking() {
        tracker?.invalidate()
        tracker = nil
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
        clickMonitor = nil
        globalClickMonitor = nil
    }

    private func tickTracking() {
        checkHoldModifiers(now: ProcessInfo.processInfo.systemUptime)
        guard isOpen else { return }
        updateHighlight(force: false)
    }

    /// Safety net for a hold session: if chord modifiers were seen held and have all returned to up
    /// past `modifierReleaseGrace`, close the wheel so a crashed host never leaves it stuck open.
    func checkHoldModifiers(now: TimeInterval) {
        guard isOpen, state.mode == .hold else { return }
        let held = modifierFlags().intersection(Self.chordModifiers)
        if !held.isEmpty {
            sawHoldModifiers = true
            holdModifiersUpSince = nil
            return
        }
        guard sawHoldModifiers else { return }
        if let since = holdModifiersUpSince {
            if now - since >= Self.modifierReleaseGrace { close() }
        } else {
            holdModifiersUpSince = now
        }
    }

    /// Follows the pointer. While searching, the keyboard's highlight stays until the pointer moves.
    private func updateHighlight(force: Bool) {
        let pointer = NSEvent.mouseLocation
        guard force || pointer != lastPointer else { return }
        let first = lastPointer.x < 0
        lastPointer = pointer
        if state.mode == .search && first && !force { return }
        let target = state.geometry.target(at: CGPoint(x: pointer.x - centre.x, y: pointer.y - centre.y))
        if state.mode == .search, case .none = target { return }
        if target != state.highlight { state.highlight = target }
    }

    /// A click in Stash: on an item pastes it, on the hub searches, elsewhere closes.
    private func click(_ event: NSEvent) -> Bool {
        let point = NSEvent.mouseLocation
        let target = state.geometry.target(at: CGPoint(x: point.x - centre.x, y: point.y - centre.y))
        switch target {
        case .item(let i): pick(i)
        case .search:
            if state.mode == .search { return false }  // the field takes the click
            startSearch("")
        case .none: close()
        }
        return true
    }

    // MARK: Keys

    private func key(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch Int(event.keyCode) {
        case kVK_Escape:
            close()
            return true
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if case .item(let i) = state.highlight { pick(i) } else if state.mode == .search, !state.results.isEmpty { pick(0) }
            return true
        case kVK_Tab:
            step(mods.contains(.shift) ? -1 : 1)
            return true
        case kVK_RightArrow, kVK_DownArrow:
            step(1)
            return true
        case kVK_LeftArrow, kVK_UpArrow:
            step(-1)
            return true
        default:
            break
        }
        // Typing while the wheel is open starts a search with what was typed.
        if state.mode != .search, mods.isDisjoint(with: [.command, .control, .option]),
           let chars = event.characters, !chars.isEmpty, chars.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
            startSearch(chars)
            return true
        }
        return false
    }

    /// Moves the highlight around the ring.
    private func step(_ delta: Int) {
        let count = state.ring.count
        guard count > 0 else { return }
        if case .item(let i) = state.highlight {
            state.highlight = .item(((i + delta) % count + count) % count)
        } else {
            state.highlight = .item(delta > 0 ? 0 : count - 1)
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        // Another window took the keyboard (a click elsewhere, an app switch).
        if state.mode != .hold { close() }
    }

    // MARK: Window

    private func makeWindow() -> WheelWindow {
        let side = WheelState.window.side
        let frame = CGRect(x: 0, y: 0, width: side, height: side)
        let w = WheelWindow(contentRect: frame, keyable: true, level: .floating)
        // Over the other HUD panels, as MacHUD's own wheel and search bar are.
        w.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        w.identifier = NSUserInterfaceItemIdentifier("xyz.machud.stash.wheel")
        w.isMovableByWindowBackground = false
        w.hasShadow = false
        w.delegate = self
        w.onKey = { [weak self] event in self?.key(event) ?? false }
        let container = NSView(frame: frame)
        let backdrop = HUDSoftBackdropView(frame: frame)
        backdrop.autoresizingMask = [.width, .height]
        backdrop.tint = NSColor.black.withAlphaComponent(0.32)
        container.addSubview(backdrop)
        let host = NSHostingView(rootView: QuickDrawWheelView(state: state, setQuery: { [weak self] q in self?.setQuery(q) })
            .environment(\.colorScheme, .dark))
        host.frame = frame
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        w.contentView = container
        self.window = w
        self.backdrop = backdrop
        self.host = host
        return w
    }

    /// The blurred field fits the ring now showing: solid to just past the cells, then fading.
    private func refreshBackdrop() {
        let geometry = state.geometry
        let solid = geometry.count == 0 ? WheelGeometry.hubRadius + 40
            : geometry.radius + WheelGeometry.cell.height / 2 + 4
        backdrop?.field = Self.field(side: WheelState.window.side, solid: solid, fade: 34)
    }

    /// A round alpha field `side` across: opaque to `solid` from the centre, clear `fade` past it.
    static func field(side: CGFloat, solid: CGFloat, fade: CGFloat) -> NSImage {
        NSImage(size: CGSize(width: side, height: side), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext,
                  let gradient = CGGradient(colorSpace: CGColorSpaceCreateDeviceGray(),
                                            colorComponents: [0, 1, 0, 1, 0, 0] as [CGFloat],
                                            locations: [0, solid / (solid + fade), 1], count: 3) else { return false }
            let c = CGPoint(x: rect.midX, y: rect.midY)
            ctx.drawRadialGradient(gradient, startCenter: c, startRadius: 0, endCenter: c, endRadius: solid + fade, options: [])
            return true
        }
    }

    // MARK: Images

    private func image(_ path: String) -> NSImage? {
        if let hit = images[path] { return hit }
        guard let url = snippets.imageURL(path), let image = NSImage(contentsOf: url) else { return nil }
        images[path] = image
        return image
    }

    // MARK: Snapshot

    /// The wheel's content over a stand-in desktop (the blur is the window server's and does not
    /// show in a picture), for `--snapshot-wheel`.
    func writeSnapshot(to url: URL) {
        guard let host else { return }
        let size = host.bounds.size
        let scale: CGFloat = 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = size
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        // A busy light-and-dark stand-in desktop, then the field's tint as the blur would carry it.
        NSGradient(colors: [NSColor(calibratedRed: 0.85, green: 0.88, blue: 0.95, alpha: 1),
                            NSColor(calibratedRed: 0.25, green: 0.32, blue: 0.45, alpha: 1)])?.draw(in: CGRect(origin: .zero, size: size), angle: -60)
        let geometry = state.geometry
        let solid = geometry.count == 0 ? WheelGeometry.hubRadius + 40 : geometry.radius + WheelGeometry.cell.height / 2 + 4
        let field = Self.field(side: size.width, solid: solid, fade: 34)
        let tinted = NSImage(size: size, flipped: false) { rect in
            NSColor(calibratedWhite: 0.22, alpha: 0.86).setFill()
            rect.fill()
            field.draw(in: rect, from: .zero, operation: .destinationIn, fraction: 1)
            return true
        }
        tinted.draw(in: CGRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        host.cacheDisplay(in: host.bounds, to: rep)
        do {
            try rep.representation(using: .png, properties: [:])?.write(to: url)
            print(url.path(percentEncoded: false))
        } catch {
            NSLog("Stash: wheel snapshot failed: %@", error.localizedDescription)
        }
    }
}
