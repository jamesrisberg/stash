import Foundation

/// One pasteboard item's data, by type (what `SavedClipboard` keeps).
public struct PasteboardEntry: Equatable, Sendable {
    public var type: String
    public var data: Data
    public init(type: String, data: Data) {
        self.type = type
        self.data = data
    }
}

/// The clipboard as it was before a snippet borrowed it: every item, every type.
public struct SavedClipboard: Equatable, Sendable {
    public var items: [[PasteboardEntry]]
    public init(items: [[PasteboardEntry]]) { self.items = items }
}

/// What a snippet puts on the clipboard: its text (placeholders filled in) or its image file.
public enum SnippetPayload: Equatable, Sendable {
    case text(String)
    /// An image file: written as the file itself plus its image data, so a GIF stays animated.
    case image(URL)

    public var text: String? { if case .text(let t) = self { return t } else { return nil } }
}

/// What inserting a snippet needs from the system: key events, the clipboard and a clock.
/// The app's driver posts real events; tests record the calls.
public protocol SnippetInsertionDriver: AnyObject {
    /// Posts `count` presses of Delete (backspace).
    func postBackspaces(_ count: Int)
    /// Posts ⌘V; false when that is not permitted.
    func postPaste() -> Bool
    /// Types `text` as key events; false when that is not possible.
    func type(_ text: String) -> Bool
    /// The clipboard's contents, or nil when they are too large to hold and put back safely.
    func saveClipboard() -> SavedClipboard?
    /// Puts `payload` on the clipboard, marked so no clipboard manager records it. Returns the
    /// pasteboard's change count after the write, nil when the write failed.
    func writeClipboard(_ payload: SnippetPayload) -> Int?
    func clipboardChangeCount() -> Int
    func restoreClipboard(_ saved: SavedClipboard)
    func after(_ seconds: TimeInterval, _ work: @escaping () -> Void)
}

/// Replaces a typed keyword with a snippet: deletes the keyword, puts the text or image on the
/// clipboard, pastes it, then gives the clipboard back. When pasting is not possible (a
/// private pasteboard, a clipboard too large to hold, a failed write or ⌘V) it types the text
/// instead, giving a borrowed clipboard back at once. An image cannot be typed: it is left on
/// the clipboard to paste by hand (`copied`), and a clipboard too large to hold is not given
/// back after an image's paste.
///
/// One restore is pending at a time. A snippet inserted while the previous one's restore is
/// still due reuses the clipboard saved for it (the clipboard now holds the previous snippet,
/// not the user's copy) and replaces its restore, so back-to-back snippets still end with the
/// user's clipboard. A copy the user makes in between is what is saved and given back instead.
public final class SnippetInserter {
    public enum Method: Equatable, Sendable {
        case paste, type
        /// An image that could not be pasted, left on the clipboard.
        case copied
        /// An image that could not be written to the clipboard either.
        case failed
    }

    /// Lets the deletes land before the paste or the typing.
    public static let keySettle: TimeInterval = 0.05

    /// How long the snippet stays on the clipboard before the user's clipboard comes back.
    /// Native apps read the pasteboard as ⌘V arrives; an Electron app can take seconds to,
    /// and restoring before it has read would paste the user's own clipboard instead
    /// (SpeakFree's measured values). There is no signal that the paste was consumed, so the
    /// restore waits and only happens if the clipboard still holds the snippet.
    public static func restoreDelay(electron: Bool) -> TimeInterval { electron ? 3.0 : 0.3 }

    private struct PendingRestore {
        var saved: SavedClipboard
        /// The change count after the latest snippet write.
        var written: Int
        var generation: Int
    }

    public let driver: SnippetInsertionDriver
    private var pending: PendingRestore?
    private var generation = 0

    public init(driver: SnippetInsertionDriver) { self.driver = driver }

    /// Starts the sequence and returns the method it chose; the paste, typing and restore
    /// happen on the driver's clock.
    @discardableResult
    public func run(text: String, deleteCount: Int, canPaste: Bool, restoreDelay: TimeInterval) -> Method {
        run(.text(text), deleteCount: deleteCount, canPaste: canPaste, restoreDelay: restoreDelay)
    }

    @discardableResult
    public func run(_ payload: SnippetPayload, deleteCount: Int, canPaste: Bool, restoreDelay: TimeInterval) -> Method {
        let driver = self.driver
        if deleteCount > 0 { driver.postBackspaces(deleteCount) }
        switch payload {
        case .text(let text): return runText(text, canPaste: canPaste, restoreDelay: restoreDelay)
        case .image: return runImage(payload, canPaste: canPaste, restoreDelay: restoreDelay)
        }
    }

    private func runText(_ text: String, canPaste: Bool, restoreDelay: TimeInterval) -> Method {
        let driver = self.driver
        guard canPaste, let saved = clipboardToGiveBack() else {
            driver.after(Self.keySettle) { _ = driver.type(text) }
            return .type
        }
        generation += 1
        let mine = generation
        guard let written = driver.writeClipboard(.text(text)) else {
            // The write may already have cleared the clipboard: give it back now, and drop any
            // pending restore (`generation` moved on, so its timer does nothing).
            pending = nil
            driver.restoreClipboard(saved)
            driver.after(Self.keySettle) { _ = driver.type(text) }
            return .type
        }
        pending = PendingRestore(saved: saved, written: written, generation: mine)
        driver.after(Self.keySettle) { [weak self] in
            guard driver.postPaste() else {
                if self?.pending?.generation == mine { self?.pending = nil }
                driver.restoreClipboard(saved)
                _ = driver.type(text)
                return
            }
            self?.scheduleRestore(saved, written: written, generation: mine, after: restoreDelay)
        }
        return .paste
    }

    private func runImage(_ payload: SnippetPayload, canPaste: Bool, restoreDelay: TimeInterval) -> Method {
        let driver = self.driver
        // Saved before the write; nil (too large to hold) means the image stays on the clipboard.
        let saved = canPaste ? clipboardToGiveBack() : nil
        generation += 1
        let mine = generation
        pending = nil
        guard let written = driver.writeClipboard(payload) else {
            // The driver leaves the clipboard alone when it cannot build the image; give back
            // what was saved in case a write had begun.
            if let saved { driver.restoreClipboard(saved) }
            return .failed
        }
        guard canPaste else { return .copied }
        if let saved { pending = PendingRestore(saved: saved, written: written, generation: mine) }
        driver.after(Self.keySettle) { [weak self] in
            guard driver.postPaste() else {
                // Left on the clipboard to paste by hand; nothing is given back.
                if self?.pending?.generation == mine { self?.pending = nil }
                return
            }
            if let saved { self?.scheduleRestore(saved, written: written, generation: mine, after: restoreDelay) }
        }
        return .paste
    }

    private func scheduleRestore(_ saved: SavedClipboard, written: Int, generation mine: Int, after delay: TimeInterval) {
        let driver = self.driver
        driver.after(delay) { [weak self] in
            // A later snippet replaced this restore; it gives the clipboard back itself.
            guard let self, self.pending?.generation == mine else { return }
            self.pending = nil
            // Only if the snippet is still what is on the clipboard: a copy made since wins.
            if driver.clipboardChangeCount() == written { driver.restoreClipboard(saved) }
        }
    }

    /// The pending restore's clipboard while the clipboard still holds the last snippet, else
    /// the clipboard as it is now (nil when it is too large to hold).
    private func clipboardToGiveBack() -> SavedClipboard? {
        if let pending, driver.clipboardChangeCount() == pending.written { return pending.saved }
        pending = nil
        return driver.saveClipboard()
    }
}
