# Changelog

All notable changes to Stash are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[Semantic Versioning](https://semver.org/); the current version is in [VERSION](VERSION).

## [Unreleased]

## [0.5.2] - 2026-12-23

### Fixed
- On macOS 27.3, Stash points to the right setting for pasting and snippet expansion: Privacy &
  Security → System & App Protection Override. Its menu opens that pane, and the Snippets window
  and hints name it.
- `stash snippets expansion` reports how far the permission reaches (`accessibilityScope`: `none`,
  `selectedApps` or `systemWide`) and says when macOS is not letting Stash watch typing.

## [0.5.1] - 2026-12-20

### Fixed
- Rebuilt against HUDKit 0.6.1: the windowed Stash Snippets panel now clamps to the display's `visibleFrame` and automatically re-fits across display changes and wake, and `HUDParking.restFrame` keeps oversized panels top-aligned so the drag bar stays reachable.

## [0.5.0] - 2026-12-16

### Added
- Commands for MacHUD's search bar and Shortcuts page: Show Stash (`⌃⌥V`), Quick Draw (`⌃⌥G`, hold), Open Quick Draw, Open Stash Snippets, Paste Latest Clip, and Clear Clipboard History (with confirmation).
- Snippets and Quick Draw images (with thumbnails) now appear directly in MacHUD's ⌘Space search results (`search` verb).
- Image snippets: choose an image folder on the Snippets window's new Images tab and give its
  images and GIFs codenames. Typing a codename pastes the image as the file itself, so chat apps
  upload it and a GIF stays animated. Renaming or moving a file inside the folder keeps its
  codename.
- The quick-draw wheel: hold ⌃⌥G and your favourite snippets and images ring the pointer; release
  over one to paste it, or over Search to type, with the matches filling the ring as you go.
  Star up to 8 favourites (the `favoriteLimit` setting, up to 12).
- Save to Quick Draw…: right-click an image in the history to save it into the image folder with
  a codename.
- `stash snippets folder|library|codename|favorite|favorites|save-clip|wheel` and `stash wheel`.
  `snippets list` rows carry `kind` (and `path` for an image); MacHUD's search bar finds and
  pastes image snippets as it does text ones.

### Changed
- MacHUD now manages Stash's `⌃⌥V` and `⌃⌥G` shortcuts while running; Stash falls back to its manifest defaults when run standalone (HUDKit contract 0.6).
- The history keeps a copied GIF as a GIF when the app you copied from provides one, instead of
  only its first frame.

## [0.4.3] - 2026-11-14

### Changed
- Updated shared window handling with HUDKit 0.5.3.

## [0.4.2] - 2026-11-14

### Fixed
- Panels recover onto the current desktop when macOS leaves them on another desktop,
  while keeping keyboard focus in the app you are using.

## [0.4.1] - 2026-10-29

### Fixed
- Rebuilt with HUDKit 0.5.1 so animated hover shows retry desktop recovery when macOS
  still considers the panel open on another desktop or a hide is in progress. Hovering
  keeps focus in the app you are using.

## [0.4.0] - 2026-10-13

### Added
- Snippets: keep reusable text with a name, a keyword and a collection, and manage them in the
  new Snippets window (menu bar icon > Snippets…). `{date}`, `{time}` and `{clipboard}` are filled
  in when a snippet is used.
- Import your snippets from Alfred (Snippets window or menu bar icon > Import Snippets from
  Alfred). Collections, keyword prefixes and suffixes come along, and importing again updates
  the snippets instead of adding copies.
- Keyword expansion: type a snippet's keyword anywhere and it is replaced by the snippet, and your
  clipboard is put back afterwards. It is off until you switch it on (Expand Snippet Keywords),
  so it does not clash with Alfred. It needs Accessibility, and never runs in password fields or
  the apps Stash ignores.
- MacHUD's search bar can find snippets and paste them into the app you are in (`stash snippets
  list`, `stash snippets insert`).

## [0.3.0] - 2026-10-02

### Added
- A desktop widget, Latest Clips, for MacHUD: small shows your newest clip, medium the newest
  three. Click a clip to copy it back onto the clipboard. Place it more than once, and set
  "Pinned clips only" per widget to show just your pinned clips. It needs a MacHUD with widget
  support (HUDKit contract 0.3).

### Fixed
- `--snapshot` and `--snapshot-widgets` draw only: they no longer start the control socket under
  the app's default name (which clashed with the running app), watch the clipboard, register
  the hotkey or add a second menu bar icon.

## [0.2.0] - 2026-09-29

### Added
- HUDKit's `text-feed` capability: other apps (e.g. dictation) can add an item straight to
  the history without it passing through the pasteboard. Feed items are tagged with their
  source (a small icon and label, such as a mic for Dictation) instead of an app name, and
  are searchable, pasteable and capped like any clip. A new `ignoredFeedSources` setting
  hides feed items from sources you list there.

### Changed
- Built with HUDKit 0.2.0: `hello` reports contract version 0.2.0, and a socket request's
  `args` values that are JSON objects or arrays reach the app as JSON text.

## [0.1.0] - 2026-09-27

First release: a clipboard history for macOS 14+ in the MacHUD family, built on HUDKit.

### Added
- StashKit, the UI-free core: a clipboard watcher that skips secure input, ignored apps
  (password managers and Keychain Access by default) and concealed, transient or
  auto-generated content; a clip model for text, rich text, images, files and links; a
  persistent history (`history.json` plus `blobs/`) with pinned clips exempt from a cap;
  settings; an event throttle.
- Stash, a menu bar app (no Dock icon) with a history panel on HUD glass: search, keyboard
  navigation and paste (⌃⌥V toggles; ↩ pastes into the app you were in via a simulated ⌘V,
  which needs Accessibility), pin, delete, drag out, Sift targets for file clips, and a
  compact strip of the five newest clips. A click copies a clip back without pasting,
  closing or reordering; rows lift on hover with a "Click to copy · ⏎ paste" hint.
- Menu bar menu: Show Stash, Compact Strip, Pause Recording, Enter Pastes into Previous App,
  Grant Accessibility…, Clear History (Keep Pinned), Reveal History Folder and Quit. App and
  menu bar icons from the MacHUD family set, with an SF Symbol fallback for the status item.
- MacHUD contract: `machud.json` (panel `history`, `kind: hover`, order 2 in the dock after
  Scratch, `providesDrag`), `settings.json` schema (`historyCap`, `pollIntervalMs`,
  `ignoreList`, `pasteOnEnter`), and the HUDKit socket verbs plus the `copy`, `copy-clip`,
  `paste`, `search`, `list`, `pin`, `delete` and `clear` actions. `hello` reports the app's
  `version` and `statusItem`.
- Hover panel that slides out of MacHUD's dock edge and back (a show during a hide wins),
  with quick fades, a close button, a drag header and frames kept in `frames.json`.
  `panel mode parked` parks it at the screen edge, or at the edge and peek MacHUD asks for.
- Menu bar consolidation: while MacHUD runs, Stash's menu appears in MacHUD's status menu
  (`menu`, `menu-invoke`) and its own icon hides; opt out with
  `settings set menuBar.consumed=false`, kept in `<home>/menubar.json`.
- `stash` CLI with `copy` (text or stdin), `list`, `paste`, `search`, `pin`, `delete`,
  `clear` and `watch` shorthands.
- Isolated test instances via `STASH_HOME`, `STASH_SOCKET`, `STASH_PASTEBOARD` and
  `STASH_NO_HOTKEYS`; `--demo` and `--snapshot` for visual checks without Screen Recording.
- Builds and installs through HUDKit's `hud-build.sh` / `hud-install.sh`.
