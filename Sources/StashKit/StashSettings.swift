import Foundation

/// User settings, described for MacHUD's shared settings window by `Sources/Stash/Resources/settings.json`
/// and persisted as `preferences.json` next to the history.
public struct StashSettings: Codable, Equatable, Sendable {
    /// Unpinned clips kept.
    public var historyCap: Int = 200
    /// Pasteboard poll interval in milliseconds.
    public var pollIntervalMs: Int = 250
    /// Bundle ids whose copies are never recorded.
    public var ignoreList: [String] = StashSettings.defaultIgnoreList
    /// Enter pastes into the previous app (needs Accessibility); off, Enter only copies.
    public var pasteOnEnter: Bool = true
    /// `text-feed` sources (e.g. "Dictation") whose items `feed add` does not record. Empty
    /// (the default) shows every source.
    public var ignoredFeedSources: [String] = []
    /// Typed snippet keywords expand in place (needs Accessibility). Off by default: while
    /// Alfred is still expanding the same keywords, both would.
    public var snippetExpansion: Bool = false
    /// The image folder (`~` allowed): its images are image snippets and quick-draw items.
    /// Empty: none chosen.
    public var imageFolder: String = ""
    /// Favourites the quick-draw wheel holds (`QuickDraw.favoriteLimitRange`).
    public var favoriteLimit: Int = QuickDraw.defaultFavoriteLimit

    public init() {}

    /// `imageFolder` as a URL, `~` expanded; nil when none is chosen.
    public var imageFolderURL: URL? {
        let path = imageFolder.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return nil }
        return URL(filePath: (path as NSString).expandingTildeInPath, directoryHint: .isDirectory)
    }

    public static let historyCapRange = 10...5000
    public static let pollIntervalRange = 50...5000

    /// Password managers and credential tools.
    public static let defaultIgnoreList = [
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.bitwarden.desktop",
        "com.lastpass.LastPass",
        "com.dashlane.dashlanephonefinal",
        "org.keepassxc.keepassxc",
        "in.sinew.Enpass-Desktop",
        "com.apple.keychainaccess",
        "com.apple.Passwords",
    ]

    /// Saved values are merged over the defaults key by key: a missing key, or one whose value no
    /// longer decodes, keeps its default and the other saved values are kept.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = StashSettings()
        historyCap = (try? c.decodeIfPresent(Int.self, forKey: .historyCap)) ?? d.historyCap
        pollIntervalMs = (try? c.decodeIfPresent(Int.self, forKey: .pollIntervalMs)) ?? d.pollIntervalMs
        ignoreList = (try? c.decodeIfPresent([String].self, forKey: .ignoreList)) ?? d.ignoreList
        pasteOnEnter = (try? c.decodeIfPresent(Bool.self, forKey: .pasteOnEnter)) ?? d.pasteOnEnter
        ignoredFeedSources = (try? c.decodeIfPresent([String].self, forKey: .ignoredFeedSources)) ?? d.ignoredFeedSources
        snippetExpansion = (try? c.decodeIfPresent(Bool.self, forKey: .snippetExpansion)) ?? d.snippetExpansion
        imageFolder = (try? c.decodeIfPresent(String.self, forKey: .imageFolder)) ?? d.imageFolder
        let limit = (try? c.decodeIfPresent(Int.self, forKey: .favoriteLimit)) ?? d.favoriteLimit
        favoriteLimit = QuickDraw.favoriteLimitRange.contains(limit) ? limit : d.favoriteLimit
    }

    public enum SettingsError: Error, CustomStringConvertible, Equatable {
        case invalid(String)
        public var description: String { if case .invalid(let why) = self { return why }; return "" }
    }

    public var pollInterval: TimeInterval { Double(pollIntervalMs) / 1000 }

    /// The `settings get` form, matching the schema's types (`ignoreList` is a comma-separated string).
    public var json: [String: Any] {
        ["historyCap": historyCap, "pollIntervalMs": pollIntervalMs, "ignoreList": ignoreList.joined(separator: ","),
         "pasteOnEnter": pasteOnEnter, "ignoredFeedSources": ignoredFeedSources.joined(separator: ","),
         "snippetExpansion": snippetExpansion, "imageFolder": imageFolder, "favoriteLimit": favoriteLimit]
    }

    /// Returns a copy with string values from `settings set` applied. Validates every value
    /// before applying any. `ignoreList` is comma-separated.
    public func applying(_ values: [String: String]) throws -> StashSettings {
        var s = self
        for (key, value) in values {
            switch key {
            case "historyCap":
                guard let n = Int(value), Self.historyCapRange.contains(n) else {
                    throw SettingsError.invalid("historyCap must be an integer in \(Self.historyCapRange.lowerBound)-\(Self.historyCapRange.upperBound)")
                }
                s.historyCap = n
            case "pollIntervalMs":
                guard let n = Int(value), Self.pollIntervalRange.contains(n) else {
                    throw SettingsError.invalid("pollIntervalMs must be an integer in 50-5000")
                }
                s.pollIntervalMs = n
            case "ignoreList":
                s.ignoreList = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            case "ignoredFeedSources":
                s.ignoredFeedSources = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            case "pasteOnEnter":
                guard let on = Self.bool(value) else { throw SettingsError.invalid("pasteOnEnter must be true or false") }
                s.pasteOnEnter = on
            case "snippetExpansion":
                guard let on = Self.bool(value) else { throw SettingsError.invalid("snippetExpansion must be true or false") }
                s.snippetExpansion = on
            case "imageFolder":
                s.imageFolder = value.trimmingCharacters(in: .whitespacesAndNewlines)
            case "favoriteLimit":
                let range = QuickDraw.favoriteLimitRange
                guard let n = Int(value), range.contains(n) else {
                    throw SettingsError.invalid("favoriteLimit must be an integer in \(range.lowerBound)-\(range.upperBound)")
                }
                s.favoriteLimit = n
            default:
                throw SettingsError.invalid("unknown setting \(key)")
            }
        }
        return s
    }

    /// A wire boolean: 1/true/yes/on or 0/false/no/off, any case; nil otherwise.
    public static func bool(_ value: String) -> Bool? {
        switch value.lowercased() {
        case "1", "true", "yes", "on": return true
        case "0", "false", "no", "off": return false
        default: return nil
        }
    }
}

/// Loads and saves `StashSettings` as JSON.
public struct SettingsStore: Sendable {
    public let fileURL: URL

    public init(directory: URL = ClipStore.defaultDirectory) {
        fileURL = directory.appending(path: "preferences.json")
    }

    /// Defaults when there is no file; a corrupt file also falls back to defaults (and is left alone).
    public func load() -> StashSettings {
        guard let data = try? Data(contentsOf: fileURL) else { return StashSettings() }
        do {
            return try JSONDecoder().decode(StashSettings.self, from: data)
        } catch {
            NSLog("Stash: ignoring unreadable %@: %@", fileURL.path(percentEncoded: false), error.localizedDescription)
            return StashSettings()
        }
    }

    public func save(_ settings: StashSettings) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(settings).write(to: fileURL, options: .atomic)
    }
}
