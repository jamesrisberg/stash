import AppKit
import StashKit
import SwiftUI

/// The Snippets window's Images tab: the image folder's pictures in a grid, each with its
/// codename and a star for the quick-draw wheel; the selected one's editor beside it. A history
/// clip being saved ("Save to Quick Draw…") takes the editor's place until it is saved.
struct ImagesView: View {
    @ObservedObject var snippets: SnippetsController
    @ObservedObject var model: AppModel
    @ObservedObject var state: SnippetsViewState
    let image: (URL) -> NSImage?

    var body: some View {
        VStack(spacing: 0) {
            folderBar
            Divider().opacity(0.3)
            HStack(spacing: 0) {
                grid.frame(maxWidth: .infinity)
                Divider().opacity(0.4)
                detail.frame(width: 290)
            }
        }
    }

    // MARK: Folder

    private var folderBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "folder").foregroundStyle(.secondary)
            if let folder = snippets.imageFolder {
                Text(folder.path(percentEncoded: false).replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                    .font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                Text("\(snippets.library.count) images · \(snippets.favorites.count)/\(model.settings.favoriteLimit) on the wheel")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            } else {
                Text("No image folder").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).font(.system(size: 11))
                TextField("Filter", text: $state.imageQuery).textFieldStyle(.plain).font(.system(size: 12)).frame(width: 120)
            }
            if let folder = snippets.imageFolder {
                Button { NSWorkspace.shared.activateFileViewerSelecting([folder]) } label: { Image(systemName: "arrow.up.forward.app") }
                    .controlSize(.small).help("Show the folder in Finder")
            }
            Button(snippets.imageFolder == nil ? "Choose Folder…" : "Change…") { chooseFolder() }.controlSize(.small)
        }
        .padding(.horizontal, 14)
        .frame(height: 34)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use Folder"
        panel.message = "Its images and GIFs become image snippets you can name and put on the quick-draw wheel."
        if let folder = snippets.imageFolder { panel.directoryURL = folder }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try snippets.setImageFolder(url.path(percentEncoded: false).replacingOccurrences(of: NSHomeDirectory(), with: "~"))
            state.message = nil
        } catch {
            state.message = "Could not save: \(error.localizedDescription)"
        }
    }

    // MARK: Grid

    /// The folder's images and the image snippets whose file is missing, filtered.
    private var items: [QuickDrawItem] {
        let all = QuickDraw.items(snippets: snippets.snippets.filter(\.isImage), favorites: snippets.favorites, images: snippets.library)
        let q = state.imageQuery.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? all.sorted { ($0.imagePath ?? "").localizedStandardCompare($1.imagePath ?? "") == .orderedAscending }
            : QuickDraw.search(all, query: q, limit: all.count)
    }

    @ViewBuilder private var grid: some View {
        if snippets.imageFolder == nil {
            empty("Choose your image folder", "Its images and GIFs show here. Give each a codename to paste it by typing, and star up to \(model.settings.favoriteLimit) for the quick-draw wheel (⌃⌥G).", symbol: "photo.on.rectangle.angled")
        } else if snippets.library.isEmpty && snippets.missingImages.isEmpty {
            empty("No images yet", "Add images or GIFs to the folder, or save one from Stash's history (right-click > Save to Quick Draw…).", symbol: "photo")
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 130), spacing: 10)], spacing: 12) {
                    ForEach(items) { tile($0) }
                }
                .padding(12)
            }
        }
    }

    private func tile(_ item: QuickDrawItem) -> some View {
        let selected = state.selectedImagePath == item.imagePath && state.pendingClip == nil
        let missing = item.snippetID.map(snippets.missingImages.contains) ?? false
        return VStack(spacing: 4) {
            ZStack(alignment: .topTrailing) {
                thumbnail(item.imagePath)
                    .frame(height: 78)
                    .frame(maxWidth: .infinity)
                    .background(Color.black.opacity(0.25))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .opacity(missing ? 0.35 : 1)
                Button { toggleFavorite(item) } label: {
                    Image(systemName: item.isFavorite ? "star.fill" : "star")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(item.isFavorite ? Color.yellow : Color.white.opacity(0.8))
                        .padding(5)
                        .background(Circle().fill(.black.opacity(0.45)))
                }
                .buttonStyle(.plain)
                .padding(4)
                .help(item.isFavorite ? "Take off the wheel" : "Put on the wheel")
            }
            Text(item.keyword.isEmpty ? item.title : item.keyword)
                .font(.system(size: 11, weight: item.keyword.isEmpty ? .regular : .semibold, design: item.keyword.isEmpty ? .default : .monospaced))
                .foregroundStyle(item.keyword.isEmpty ? .secondary : .primary)
                .lineLimit(1).truncationMode(.middle)
        }
        .padding(5)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(selected ? Color.accentColor.opacity(0.32) : .clear))
        .contentShape(Rectangle())
        .onTapGesture {
            state.pendingClip = nil
            state.selectedImagePath = item.imagePath
        }
    }

    @ViewBuilder private func thumbnail(_ path: String?) -> some View {
        if let path, let url = snippets.imageURL(path), let nsImage = image(url) {
            Image(nsImage: nsImage).resizable().aspectRatio(contentMode: .fit)
        } else {
            Image(systemName: "photo").font(.system(size: 22, weight: .light)).foregroundStyle(.tertiary)
        }
    }

    private func toggleFavorite(_ item: QuickDrawItem) {
        do {
            try snippets.setFavorite(item.id, !item.isFavorite)
            state.message = nil
        } catch {
            state.message = "\(error)"
        }
    }

    // MARK: Detail

    @ViewBuilder private var detail: some View {
        if let clip = state.pendingClip {
            SaveClipEditor(snippets: snippets, model: model, state: state, clip: clip)
                .id("clip-" + clip.id.uuidString)
        } else if let path = state.selectedImagePath, snippets.library.contains(where: { $0.path == path }) || snippets.imageSnippet(path: path) != nil {
            ImageEditor(snippets: snippets, state: state, path: path, image: image)
                .id("image-" + path + "-" + (snippets.imageSnippet(path: path)?.keyword ?? ""))
        } else {
            empty("Pick an image", "Name it with a codename (like ;cat) and typing that pastes it. The star puts it on the wheel.", symbol: "cursorarrow.click")
        }
    }

    private func empty(_ title: String, _ detail: String, symbol: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 28, weight: .light)).foregroundStyle(.tertiary)
            Text(title).font(.system(size: 14, weight: .semibold))
            Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Edits one image: its codename, name, whether typing the codename pastes it, and its star.
struct ImageEditor: View {
    @ObservedObject var snippets: SnippetsController
    @ObservedObject var state: SnippetsViewState
    let path: String
    let image: (URL) -> NSImage?
    @State private var keyword: String
    @State private var name: String
    @State private var autoExpand: Bool

    init(snippets: SnippetsController, state: SnippetsViewState, path: String, image: @escaping (URL) -> NSImage?) {
        self.snippets = snippets
        self.state = state
        self.path = path
        self.image = image
        let existing = snippets.imageSnippet(path: path)
        _keyword = State(initialValue: existing?.keyword ?? "")
        _name = State(initialValue: existing?.name ?? "")
        _autoExpand = State(initialValue: existing?.autoExpand ?? true)
    }

    private var snippet: Snippet? { snippets.imageSnippet(path: path) }
    private var missing: Bool { snippet.map { snippets.missingImages.contains($0.id) } ?? false }
    private var isFavorite: Bool { snippet.map { snippets.favorites.contains($0.id) } ?? false }
    private var clash: Snippet? { snippets.keywordClash(keyword.trimmingCharacters(in: .whitespaces), excluding: snippet?.id) }
    private var changed: Bool {
        keyword != (snippet?.keyword ?? "") || name != (snippet?.name ?? "") || autoExpand != (snippet?.autoExpand ?? true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            preview
            Text((path as NSString).lastPathComponent).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
            if missing {
                Label("The file is not in the folder any more.", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11)).foregroundStyle(.orange)
            }
            LabeledField("Codename") {
                HStack(spacing: 6) {
                    TextField(ImageLibrary.suggestedCodename(for: (path as NSString).lastPathComponent), text: $keyword)
                        .textFieldStyle(.roundedBorder).font(.system(size: 12.5, design: .monospaced))
                    if keyword.isEmpty {
                        Button("Suggest") { keyword = ImageLibrary.suggestedCodename(for: (path as NSString).lastPathComponent) }
                            .controlSize(.small)
                    }
                }
            }
            LabeledField("Name") {
                TextField(ImageLibrary.displayName(for: (path as NSString).lastPathComponent), text: $name).textFieldStyle(.roundedBorder)
            }
            Toggle("Typing the codename pastes it", isOn: $autoExpand).toggleStyle(.checkbox).font(.system(size: 12))
            if let clash {
                Label("\u{201C}\(clash.name.isEmpty ? clash.keyword : clash.name)\u{201D} has this codename too.", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11)).foregroundStyle(.orange)
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Button { toggleFavorite() } label: {
                    Label(isFavorite ? "On the wheel" : "Put on the wheel", systemImage: isFavorite ? "star.fill" : "star")
                }
                .controlSize(.small)
                Spacer()
                if let snippet {
                    Button("Forget", role: .destructive) { forget(snippet) }.controlSize(.small)
                        .help("Remove the codename and star; the file stays in the folder")
                }
                Button("Save") { save() }
                    .controlSize(.small)
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!changed || missing)
            }
        }
        .padding(14)
    }

    private var preview: some View {
        Group {
            if let url = snippets.imageURL(path), let nsImage = image(url) {
                AnimatedImage(image: nsImage)
            } else {
                Image(systemName: "photo").font(.system(size: 30, weight: .light)).foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 150)
        .background(Color.black.opacity(0.25))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func save() {
        do {
            var s = try snippets.nameImage(path: path, keyword: keyword, name: name)
            if s.autoExpand != autoExpand {
                s.autoExpand = autoExpand
                try snippets.save(s)
            }
            state.message = nil
        } catch {
            state.message = "\(error)"
        }
    }

    private func toggleFavorite() {
        do {
            try snippets.setFavorite(snippet?.id ?? QuickDrawItem.fileID(path), !isFavorite)
            state.message = nil
        } catch {
            state.message = "\(error)"
        }
    }

    private func forget(_ snippet: Snippet) {
        do {
            try snippets.delete(snippet.id)
            keyword = ""
            name = ""
            state.message = nil
        } catch {
            state.message = "\(error)"
        }
    }
}

/// Saves a history clip's image into the image folder with a codename ("Save to Quick Draw…").
struct SaveClipEditor: View {
    @ObservedObject var snippets: SnippetsController
    @ObservedObject var model: AppModel
    @ObservedObject var state: SnippetsViewState
    let clip: Clip
    @State private var name = ""
    @State private var keyword = ""
    @State private var favorite = false

    private var source: URL? { ImageLibrary.source(of: clip, blobURL: model.store.blobURL(for: clip)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Save to Quick Draw").font(.system(size: 13, weight: .semibold))
            Group {
                if let source, let nsImage = NSImage(contentsOf: source) {
                    AnimatedImage(image: nsImage)
                } else {
                    Image(systemName: "photo").font(.system(size: 30, weight: .light)).foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 150)
            .background(Color.black.opacity(0.25))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            if snippets.imageFolder == nil {
                Label("Choose an image folder first (above).", systemImage: "folder.badge.questionmark")
                    .font(.system(size: 11)).foregroundStyle(.orange)
            }
            LabeledField("Name") {
                TextField(SnippetsController.defaultClipName(clip.date), text: $name).textFieldStyle(.roundedBorder)
                    .onChange(of: name) { _, new in
                        if keyword.isEmpty || keyword == ImageLibrary.suggestedCodename(for: lastName) {
                            keyword = new.isEmpty ? "" : ImageLibrary.suggestedCodename(for: new)
                        }
                        lastName = new
                    }
            }
            LabeledField("Codename") {
                TextField(";codename", text: $keyword).textFieldStyle(.roundedBorder).font(.system(size: 12.5, design: .monospaced))
            }
            if let clash = snippets.keywordClash(keyword.trimmingCharacters(in: .whitespaces), excluding: nil) {
                Label("\u{201C}\(clash.name.isEmpty ? clash.keyword : clash.name)\u{201D} has this codename too.", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11)).foregroundStyle(.orange)
            }
            Toggle("Put it on the wheel", isOn: $favorite).toggleStyle(.checkbox).font(.system(size: 12))
            Spacer(minLength: 0)
            HStack {
                Text(source?.pathExtension.lowercased() == "gif" ? "Saved as a GIF" : "Saved as \(source?.pathExtension.uppercased() ?? "an image")")
                    .font(.system(size: 10.5)).foregroundStyle(.tertiary)
                Spacer()
                Button("Cancel") { state.pendingClip = nil }.controlSize(.small)
                Button("Save") { save() }
                    .controlSize(.small)
                    .keyboardShortcut(.defaultAction)
                    .disabled(snippets.imageFolder == nil || source == nil)
            }
        }
        .padding(14)
    }

    @State private var lastName = ""

    private func save() {
        do {
            let snippet = try snippets.saveClip(clip, blobURL: model.store.blobURL(for: clip), name: name, keyword: keyword, favorite: favorite)
            state.pendingClip = nil
            state.selectedImagePath = snippet.image
            state.message = "Saved \((snippet.image ?? "") as String)"
        } catch {
            state.message = "\(error)"
        }
    }
}

/// A small uppercase label over a field.
struct LabeledField<Content: View>: View {
    let label: String
    let content: Content
    init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.system(size: 10.5, weight: .semibold)).textCase(.uppercase).foregroundStyle(.secondary)
            content
        }
    }
}
