import AppKit
import StashKit
import SwiftUI

/// The wheel's content: the ring of items around the hub, on the blurred field the window
/// draws beneath. No tiles and no hard edges: each item is its picture (or a text card) with
/// its codename under it, upright; the one under the pointer grows and glows, the rest step
/// back a little.
struct QuickDrawWheelView: View {
    @ObservedObject var state: WheelState
    let setQuery: (String) -> Void

    var body: some View {
        let side = WheelState.window.side
        let geometry = state.geometry
        ZStack {
            ForEach(Array(state.ring.enumerated()), id: \.element.id) { index, item in
                let p = geometry.position(index)
                WheelCell(item: item, lit: state.highlight == .item(index), image: state.image)
                    .position(x: side / 2 + p.x, y: side / 2 - p.y)
            }
            hub.position(x: side / 2, y: side / 2)
            Text(state.hint)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.78))
                .shadow(color: .black.opacity(0.6), radius: 2, y: 1)
                .lineLimit(1)
                .frame(width: max(240, geometry.radius * 1.4))
                .position(x: side / 2, y: side / 2 + geometry.hintOffset)
        }
        .frame(width: side, height: side)
        .animation(.spring(response: 0.22, dampingFraction: 0.78), value: state.highlight)
        .animation(.easeOut(duration: 0.16), value: state.ring.map(\.id))
    }

    private var hubLit: Bool { state.highlight == .search || state.mode == .search }

    private var hub: some View {
        let d = WheelGeometry.hubRadius * 2
        return ZStack {
            Circle()
                .fill(.black.opacity(hubLit ? 0.42 : 0.3))
                .overlay(Circle().strokeBorder(.white.opacity(hubLit ? 0.55 : 0.24), lineWidth: hubLit ? 1.2 : 0.6))
                .shadow(color: hubLit ? Color.accentColor.opacity(0.75) : .clear, radius: 14)
            if state.mode == .search {
                VStack(spacing: 3) {
                    Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    WheelSearchField(text: state.query, onChange: setQuery)
                        .frame(width: d - 20, height: 22)
                }
            } else {
                VStack(spacing: 4) {
                    Image(systemName: "magnifyingglass").font(.system(size: 17, weight: .semibold))
                    Text("Search").font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundStyle(.white.opacity(hubLit ? 1 : 0.82))
            }
        }
        .frame(width: d, height: d)
        .scaleEffect(state.highlight == .search && state.mode != .search ? 1.08 : 1)
    }
}

/// One item on the ring: its picture or a text card over its codename (or title).
struct WheelCell: View {
    let item: QuickDrawItem
    let lit: Bool
    let image: (String) -> NSImage?

    static let picture = CGSize(width: 80, height: 66)

    var body: some View {
        VStack(spacing: 5) {
            picture
                .frame(width: Self.picture.width, height: Self.picture.height)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(.white.opacity(lit ? 0.85 : 0.18), lineWidth: lit ? 1.5 : 0.5))
                .shadow(color: lit ? Color.accentColor.opacity(0.9) : .black.opacity(0.35), radius: lit ? 12 : 4)
            Text(item.keyword.isEmpty ? item.title : item.keyword)
                .font(.system(size: 11.5, weight: lit ? .bold : .semibold, design: item.keyword.isEmpty ? .default : .monospaced))
                .foregroundStyle(.white)
                .shadow(color: lit ? Color.accentColor : .black.opacity(0.7), radius: lit ? 6 : 2, y: lit ? 0 : 1)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: WheelGeometry.cell.width + (lit ? 30 : 0))
        }
        .frame(width: WheelGeometry.cell.width, height: WheelGeometry.cell.height)
        .scaleEffect(lit ? 1.2 : 1)
        .opacity(lit ? 1 : 0.88)
        .zIndex(lit ? 1 : 0)
    }

    @ViewBuilder private var picture: some View {
        switch item.kind {
        case .image(let path):
            if let nsImage = image(path) {
                AnimatedImage(image: nsImage)
            } else {
                ZStack {
                    Color.black.opacity(0.35)
                    Image(systemName: "photo").foregroundStyle(.secondary)
                }
            }
        case .text(let preview):
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [Color(white: 0.24), Color(white: 0.14)], startPoint: .top, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 3) {
                    Image(systemName: "text.quote").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    Text(preview)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                }
                .padding(7)
            }
        }
    }
}

/// An image that plays when it is a GIF (SwiftUI's `Image` shows one frame).
struct AnimatedImage: NSViewRepresentable {
    let image: NSImage

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyUpOrDown
        view.animates = true
        view.imageFrameStyle = .none
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        view.image = image
        return view
    }

    func updateNSView(_ view: NSImageView, context: Context) {
        if view.image !== image { view.image = image }
    }
}

/// A field that takes the keyboard as soon as it is in a window (SwiftUI adds it to the window
/// after `makeNSView` returns, so focusing it there finds no window).
final class FocusingTextField: NSTextField {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focus()
    }

    func focus() {
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            if !window.isKeyWindow { window.makeKey() }
            guard window.firstResponder !== self.currentEditor() else { return }
            window.makeFirstResponder(self)
            self.currentEditor()?.selectedRange = NSRange(location: (self.stringValue as NSString).length, length: 0)
        }
    }
}

/// The hub's field while searching: focused as it appears, every edit sent on.
struct WheelSearchField: NSViewRepresentable {
    let text: String
    let onChange: (String) -> Void

    func makeNSView(context: Context) -> NSTextField {
        let field = FocusingTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.alignment = .center
        field.font = .systemFont(ofSize: 13, weight: .semibold)
        field.textColor = .white
        field.placeholderString = "Search"
        field.cell?.lineBreakMode = .byTruncatingHead
        field.delegate = context.coordinator
        field.stringValue = text
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.onChange = onChange
        if field.stringValue != text { field.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onChange: onChange) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var onChange: (String) -> Void
        init(onChange: @escaping (String) -> Void) { self.onChange = onChange }
        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            onChange(field.stringValue)
        }
    }
}
