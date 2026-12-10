import AppKit
import ImageIO
import StashKit
import UniformTypeIdentifiers

/// A sample image folder for `--demo` (pictures and docs): drawn here, never real images.
/// Some get codenames, some are starred, and one GIF has two frames.
@MainActor
enum DemoImages {
    private struct Sample {
        var file: String
        var label: String
        var colors: (NSColor, NSColor)
        var keyword: String?
        var favorite: Bool
    }

    private static let samples: [Sample] = [
        Sample(file: "ship-it.gif", label: "SHIP IT", colors: (.systemGreen, .systemTeal), keyword: ";shipit", favorite: true),
        Sample(file: "this-is-fine.png", label: "fine.", colors: (.systemOrange, .systemRed), keyword: ";fine", favorite: true),
        Sample(file: "thumbs-up.png", label: "👍", colors: (.systemBlue, .systemIndigo), keyword: ";ty", favorite: true),
        Sample(file: "mind-blown.gif", label: "🤯", colors: (.systemPurple, .systemPink), keyword: ";blown", favorite: true),
        Sample(file: "nope.png", label: "NOPE", colors: (.systemRed, .black), keyword: ";nope", favorite: true),
        Sample(file: "reactions/shrug.png", label: "¯\\_(ツ)_/¯", colors: (.systemGray, .darkGray), keyword: ";shrug", favorite: false),
        Sample(file: "reactions/party.gif", label: "🎉", colors: (.systemYellow, .systemOrange), keyword: nil, favorite: false),
        Sample(file: "reactions/eyes.png", label: "👀", colors: (.systemTeal, .systemBlue), keyword: nil, favorite: false),
    ]

    static func seed(_ snippets: SnippetsController, in directory: URL) {
        let folder = directory.appending(path: "Demo Images")
        for sample in samples {
            let url = folder.appending(path: sample.file)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { continue }
            if sample.file.hasSuffix(".gif") {
                writeGIF(sample, to: url)
            } else if let png = frame(sample, phase: 0).representation(using: .png, properties: [:]) {
                try? png.write(to: url)
            }
        }
        try? snippets.setImageFolder(folder.path(percentEncoded: false))
        snippets.rescanImages()
        for sample in samples {
            guard let keyword = sample.keyword,
                  let snippet = try? snippets.nameImage(path: sample.file, keyword: keyword) else { continue }
            if sample.favorite { try? snippets.setFavorite(snippet.id, true) }
        }
        // Two text snippets on the wheel too.
        for id in ["demo-sig", "demo-addr"] { try? snippets.setFavorite(id, true) }
    }

    private static func frame(_ sample: Sample, phase: Int) -> NSBitmapImageRep {
        let size = CGSize(width: 240, height: 180)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let colors = phase == 0 ? [sample.colors.0, sample.colors.1] : [sample.colors.1, sample.colors.0]
        NSGradient(colors: colors)?.draw(in: CGRect(origin: .zero, size: size), angle: 35)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let font = NSFont.systemFont(ofSize: sample.label.count <= 2 ? 84 : 40, weight: .heavy)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white, .paragraphStyle: style]
        let text = sample.label as NSString
        let height = text.size(withAttributes: attrs).height
        text.draw(in: CGRect(x: 0, y: (size.height - height) / 2 + (phase == 0 ? 0 : 6), width: size.width, height: height), withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    private static func writeGIF(_ sample: Sample, to url: URL) {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 2, nil) else { return }
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for phase in 0..<2 {
            guard let image = frame(sample, phase: phase).cgImage else { continue }
            CGImageDestinationAddImage(dest, image, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.4]] as CFDictionary)
        }
        CGImageDestinationFinalize(dest)
    }
}
