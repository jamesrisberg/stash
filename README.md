# Stash

A clipboard manager for macOS, and a sibling of [Sift](../sift) in the MacHUD family. macOS 14+.

## What it is

Stash lives in the menu bar (no Dock icon) and keeps a searchable history of what you copy:
text, rich text, images, files and links, with pinned clips and a compact strip of the last
five. It also keeps your snippets: text, and the images and GIFs in a folder you choose, each
with a codename. MacHUD's search bar can insert them, typing a keyword or codename can paste
it, and the quick-draw wheel (hold ⌃⌥G) puts your favourites around the pointer. On its own it shows its panel from the menu bar icon or ⌃⌥V; inside MacHUD it is a hover
button in the tool dock (order 2, after Scratch) whose panel slides out while the pointer is
over it. It also offers a desktop widget, Latest Clips, that MacHUD can place on your desktop.

## Install

Check out HUDKit (the shared kit and build scripts) and Sift (Stash uses its FileKit for
thumbnails and file actions) next to this repo, then install:

```sh
ls ~/dev            # hudkit  sift  stash
~/dev/stash/install.sh
```

`install.sh` builds a release, quits a running copy, installs `/Applications/Stash.app`, links
the `stash` command onto your PATH and launches it.

## Use

| Key | Does |
|---|---|
| ⌃⌥V | show or hide the panel; the search field has focus, so just type |
| ⌃⌥G (hold) | the quick-draw wheel: release on a favourite to paste it (see [Images](#images-and-the-quick-draw-wheel)) |
| ↑ ↓ | move |
| ↩ | paste into the app you were in |
| ⌘C | copy only |
| ⌘P | pin or unpin |
| ⌫ (⌘⌫ while searching) | delete |
| esc | clear the search, then close |

- **Click** a clip to copy it back onto the clipboard: the row flashes "Copied", the panel
  stays open and the list keeps its order (Stash does not record its own copy as a new
  clip). Hovering a row lifts it and shows "Click to copy · ⏎ paste".
- **Double-click** pastes, **⌘-click** pins or unpins, drag one out to drop its text, link,
  file or image anywhere, and right-click a file clip to copy it into one of Sift's targets.
- The compact strip shows the five newest clips side by side, with the same clicks. Switch
  with the button in the corner or the menu bar menu.

The menu bar icon's menu has Show Stash, Compact Strip, Snippets…, Quick Draw, Pause Recording, Enter Pastes
into Previous App, Expand Snippet Keywords, Import Snippets from Alfred, Open System & App
Protection Override… (until Stash has system-wide access), Clear History (Keep Pinned), Reveal History Folder and Quit.
In the MacHUD dock, hover the button to see the panel. Stash takes no drops; its panel is a
drag source (`providesDrag`).

Pasting sends a simulated ⌘V, which needs macOS's Accessibility permission. On macOS 27.3 it is
in System Settings → Privacy & Security → **System & App Protection Override** (earlier: Device
Control and Data Access, or Accessibility); the menu bar icon's menu opens it. Enable Stash there,
using **+** to add it if it is missing. **Choose Apps** limits Stash to the apps you select; read
[Apple's explanation](https://support.apple.com/en-us/149699) before choosing **Bypass System
Protections**. Without the permission, Stash copies the clip and shows a hint instead.

## Snippets

A snippet is a piece of text you reuse, with a name, an optional keyword and a collection.
Open **Snippets…** from the menu bar icon to see them by collection, add (+), edit and delete
them, and add collections. In MacHUD's search bar, type a snippet's name, keyword or collection
and pick it to paste it into the app you are in.

- **Placeholders**: `{date}` and `{time}` become the date and time in your Mac's medium format
  (as in Alfred), `{clipboard}` the text on your clipboard. Anything else in braces is inserted
  as typed.
- **Import from Alfred**: the Snippets window's button, or **Import Snippets from Alfred** in the
  menu, reads Alfred's snippets (collections, names, keywords with each collection's prefix and
  suffix, and "don't auto-expand"). Importing again updates the snippets it imported before
  instead of adding copies, and keeps snippets you made in Stash. Alfred's files are only read.
- **Expansion**: with **Expand Snippet Keywords** on (in the menu, the Snippets window or
  the `snippetExpansion` setting), typing a keyword anywhere replaces it with its snippet: Stash
  deletes the keyword, pastes the text and puts your clipboard back. It is off by default: turn
  off Alfred's snippet expansion first, or both expand the same keyword. It needs Accessibility,
  the permission pasting already uses. It never runs in password fields (secure input), in the
  apps on your ignore list, in Stash's own windows or in MacHUD (typing a keyword into its search
  bar finds the snippet), nor while an input method (Japanese, Chinese, …) is selected. Keywords
  made of plain letters, digits and punctuation work best: a character typed with a dead key
  (⌥E then E) is not matched. The pasted snippet is never added to your clipboard history.

## Images and the quick-draw wheel

Choose an image folder on the Snippets window's **Images** tab (or the `imageFolder` setting).
Its images and GIFs, subfolders included, show there as a grid.

- **Codenames**: pick an image and give it a codename such as `;cat` (**Suggest** offers one from
  the file name; the `;` keeps an ordinary word from pasting an image). With **Expand Snippet
  Keywords** on, typing the codename anywhere pastes the image, as typing a keyword pastes text.
  The image goes in as the file itself, so chat apps such as Slack, Discord and Messages upload
  it and a GIF stays animated; apps that only take pictures get its pixels.
- **Favourites**: the star on an image, or on a text snippet's editor, puts it on the wheel, up to
  8 (the `favoriteLimit` setting, 1-12).
- **The wheel**: hold ⌃⌥G and your favourites ring the pointer. Release over one to paste it into
  the app you are in. Release over **Search** in the middle (or just tap ⌃⌥G) to search: type, and
  up to twelve matches (text snippets, named images, and images not named yet) fill the ring as
  you go; click one, or ↩ for the one lit, to paste it. Typing while the wheel is open starts a
  search too; ←/→ and Tab move around the ring; esc, a click outside, or ⌃⌥G again closes it.
  **Quick Draw** in the menu opens it without the hotkey.
- **Save to Quick Draw…**: right-click an image in the history (a picture you copied in a browser
  or a screenshot, or a copied image file) to save it into the folder with a name and a codename,
  and optionally star it. When the app you copied from put the GIF itself on the clipboard,
  Stash keeps it, so a saved GIF stays animated.
- Renaming or moving an image inside the folder keeps its codename and star. An image that leaves
  the folder keeps them too, marked missing, and comes back if the file does; it is never pasted
  or listed meanwhile. **Forget** removes an image's codename and star; the file stays.

Stash only reads the folder, except to save the images you save into it.

## Latest Clips widget

A desktop widget for MacHUD (needs MacHUD with widget support, HUDKit contract 0.3): add it from
MacHUD's widget gallery. It comes in two sizes. **Small** shows the newest clip (a text preview, or a thumbnail for an image or file);
**medium** shows the newest three. Click a clip to copy it back onto the clipboard, the same as a
click in the panel: the row flashes "Copied", the order does not change and Stash does not record
its own copy as a new clip. You can place several, each with its own setting:

| Setting | Default | |
|---|---|---|
| Pinned clips only (`pinnedOnly`) | off | show only pinned clips, newest first |

The widget shows what is on your clipboard history on the desktop, to anyone who can see your
screen. Clips from password managers and concealed copies are never recorded in the first place
(see Privacy).

## Privacy

Nothing leaves your Mac. History is stored in `~/Library/Application Support/Stash`
(`history.json` plus `blobs/` for images and rich text, `snippets.json`, `preferences.json` and
`frames.json`).
Stash does not record a copy when:

- secure input is on (a password field has focus; `IsSecureEventInputEnabled()`),
- the frontmost app is on the ignore list (1Password, Bitwarden, LastPass, Dashlane,
  KeePassXC, Enpass, Keychain Access and Passwords by default),
- the copying app marks the content as concealed, transient or auto-generated
  ([nspasteboard.org](http://nspasteboard.org) types),
- recording is paused from the menu.

Snippet expansion watches what you type only while it is switched on, keeps no more than the
last 64 characters in memory, and forgets them on a click, an app switch, a navigation key or a
shortcut. It reads nothing while secure input is on or an ignored app is in front. A snippet's
paste borrows the clipboard (marked so clipboard managers skip it) and gives it back unless you
copied something else in the meantime. The snippet list over the socket never shows what is on
your clipboard: a `{clipboard}` placeholder stays as typed in previews.

## MacHUD contract

Panel `history`, kind `hover`, socket `stash`, plus the widget type `clips` (kind `widget`, served
through HUDKit's `HUDWidgetHost`; see [docs/CONTRACT.md](docs/CONTRACT.md)). Verbs: the HUDKit set (`hello`, `state`,
`subscribe`, `panel show|hide|toggle|frame|mode`, `settings get|set|schema`, `action`, `quit`)
`widget create|update|remove|list|sync|edit|reveal|schema`, plus `action copy`, `copy-clip`,
`paste`, `search`, `list`, `pin`, `delete` and `clear`, and `snippets list|insert|import-alfred|expansion|folder|library|codename|favorite|favorites|save-clip|wheel`.
Full reference: [docs/CONTRACT.md](docs/CONTRACT.md).

```sh
stash list                    # history with indexes, newest first
echo "some text" | stash copy # copy stdin (or: stash copy some text)
stash paste 2                 # paste the second newest clip into the frontmost app
stash search invoice
stash panel mode id=history compact
stash watch                   # state events (badge = clip count)
stash snippets list query=sig # snippets by name, keyword or collection, best first
stash snippets insert id=<id> # paste a snippet into the frontmost app
stash snippets import-alfred dry-run=1   # count Alfred's snippets without importing
stash snippets expansion on   # expand keywords as you type
stash snippets folder path=~/Pictures/Memes   # the image folder
stash snippets codename path=cat.gif keyword=';cat'
stash snippets favorite id=file:cat.gif       # star an image (or id=<snippet id>)
stash snippets save-clip index=1 name='Grumpy cat' keyword=';grumpy' favorite=1
stash wheel                   # open the quick-draw wheel at the pointer
```

## Settings

| Key | Type | Default | |
|---|---|---|---|
| `historyCap` | int | `200` | unpinned clips kept (10-5000); pinned clips are exempt |
| `pollIntervalMs` | int | `250` | how often the pasteboard is checked (50-5000) |
| `ignoreList` | string | password managers | comma-separated bundle ids whose copies are never recorded |
| `pasteOnEnter` | bool | `true` | ↩ pastes into the previous app; off, it only copies |
| `snippetExpansion` | bool | `false` | typed snippet keywords and codenames expand in place (needs Accessibility) |
| `imageFolder` | path | empty | the folder whose images and GIFs are image snippets |
| `favoriteLimit` | int | `8` | favourites the quick-draw wheel holds (1-12) |

Set them in MacHUD's settings window (which reads `settings.json`) or with
`stash settings set key=value`. Stored in `~/Library/Application Support/Stash/preferences.json`.

## Build from source

Needs Swift 5.9+ with HUDKit (`../hudkit`) and Sift (`../sift`) checked out next to this repo.

```sh
swift test                         # StashKitTests + StashTests; never touches the system clipboard
STASH_INTEGRATION=1 swift test     # also the one general-pasteboard test (saves and restores it)
./build.sh                         # build/Stash.app (release; ./build.sh debug for a debug build)
./install.sh                       # build, install to /Applications, link the CLI, launch
build/Stash.app/Contents/MacOS/Stash --demo --snapshot /tmp/full.png --snapshot-quit
build/Stash.app/Contents/MacOS/Stash --demo --snapshot /tmp/strip.png --snapshot-mode compact --snapshot-quit
build/Stash.app/Contents/MacOS/Stash --demo --snapshot-snippets /tmp/snippets.png --snapshot-quit
build/Stash.app/Contents/MacOS/Stash --demo --snapshot-images /tmp/images.png --snapshot-quit
build/Stash.app/Contents/MacOS/Stash --demo --snapshot-wheel /tmp/wheel.png --snapshot-wheel-mode hold --snapshot-quit
build/Stash.app/Contents/MacOS/Stash --demo --snapshot-wheel /tmp/wheel-search.png --snapshot-wheel-query sh --snapshot-quit
```

`--snapshot <png>` writes a picture of the panel without Screen Recording permission. It
takes `--snapshot-mode compact`, `--snapshot-query <q>` and `--snapshot-hover <n>` (draws
clip n, 1 = newest, as hovered), and quits after with `--snapshot-quit`. `--demo` fills a
throwaway history with sample clips and snippets on a private pasteboard. `--snapshot-snippets
<png>` pictures the Snippets window. `--snapshot-widgets <dir>` writes
the Latest Clips widget at each size (`clips-small.png`, `clips-medium.png`, and `-pinned`
variants) the same way.

`build.sh` and `install.sh` call HUDKit's shared `scripts/hud-build.sh` and
`scripts/hud-install.sh` (set `HUDKIT_DIR` if HUDKit lives elsewhere). The version comes from
[VERSION](VERSION); changes are in [CHANGELOG.md](CHANGELOG.md).

Layout: `Sources/StashKit` is the UI-free core (`ClipboardWatcher`, `Clip`, `ClipReader`,
`ClipStore`, `StashSettings`, `EventThrottle`, `ClipsWidgetSelection`, and for snippets
`SnippetStore`, `AlfredSnippetImporter`, `SnippetPlaceholders`, `SnippetSearch`,
`SnippetExpansionEngine` and `SnippetInsertion`). `Sources/Stash` is the app (bundle files in
`Sources/Stash/Resources`), `Sources/StashCLI` the `stash` CLI, and `Tests/` covers StashKit,
the app's host logic (click-copy, hover chrome, parking, frames, environment, the widget, the
`snippets` verb) and the manifest. No test posts a key event: expansion and insertion run
against fake drivers.

## Isolation env vars for testing

| Variable | Effect |
|---|---|
| `STASH_HOME` | base directory for history, blobs, snippets, preferences and frames (default `~/Library/Application Support/Stash`). |
| `STASH_SOCKET` | socket name or absolute path (default `stash`); the CLI honours it too |
| `STASH_NO_HOTKEYS` | `1` skips registering ⌃⌥V |
| `STASH_LOG_KEY_TARGET` | `1` logs, while snippet expansion is on, the app each key goes to (never what was typed) |
| `STASH_PASTEBOARD` | watch and write a private named pasteboard instead of the general one; simulated ⌘V is disabled then (a snippet insert copies only, and an expansion types instead of pasting) |

```sh
STASH_HOME=$(mktemp -d) STASH_SOCKET=stash-test STASH_PASTEBOARD=stash-test STASH_NO_HOTKEYS=1 \
  build/Stash.app/Contents/MacOS/Stash &
STASH_SOCKET=stash-test build/Stash.app/Contents/Helpers/stash hello
STASH_SOCKET=stash-test build/Stash.app/Contents/Helpers/stash quit
```

## License

MIT, see [LICENSE](LICENSE).
