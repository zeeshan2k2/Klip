import AppKit
import UniformTypeIdentifiers

/// Recognizes original clipboard formats independently of their displayed labels.
enum ClippingFormat: Equatable {
    case files, figma, xcode, image, document, code, richText, link, text, data

    var kind: ClipboardSnapshot.Kind {
        switch self {
        case .files: .files
        case .figma, .data: .data
        case .xcode, .code: .code
        case .image: .image
        case .document: .document
        case .richText: .richText
        case .link: .link
        case .text: .text
        }
    }

    static func recognize(_ items: [ClipboardPayloadItem]) -> Self {
        // Specialized handlers precede generic image/text fallbacks.
        if items.contains(where: { !$0.files.isEmpty }) { return .files }
        if items.contains(where: isFigma) { return .figma }
        if items.contains(where: isXcode) { return .xcode }
        if items.contains(where: { $0.imageData != nil }) { return .image }
        if items.contains(where: { $0.pdfData != nil }) { return .document }
        if items.flatMap(\.representations).contains(where: { UTType($0.type)?.conforms(to: .sourceCode) == true }) { return .code }
        if items.contains(where: { $0.data(for: .rtf) != nil || $0.data(for: .rtfd) != nil || $0.data(for: .html) != nil }) { return .richText }
        let text = items.compactMap(\.text).joined(separator: "\n")
        if text.isEmpty { return .data }
        return ContentClassifier().classify(text) == .link ? .link : .text
    }

    private static func isXcode(_ item: ClipboardPayloadItem) -> Bool {
        item.representations.contains {
            let type = $0.type.lowercased()
            return type.hasPrefix("com.apple.dt.xcode.") || type.hasPrefix("com.apple.xcode.")
                || type == "com.apple.dt.sourcecode"
        }
    }

    private static func isFigma(_ item: ClipboardPayloadItem) -> Bool {
        if item.representations.contains(where: {
            let type = $0.type.lowercased()
            return type.hasPrefix("com.figma.") || type == "application/x-figma"
        }) { return true }
        guard let data = item.data(for: .html) else { return false }
        let html = String(decoding: data.prefix(ClipboardMonitor.maximumTextBytes), as: UTF8.self)
        return (html.contains("data-metadata") && html.contains("(figmeta)") && html.contains("(/figmeta)"))
            || (html.contains("data-buffer") && html.contains("(figma)") && html.contains("(/figma)"))
    }
}

/// Only ordinary image copies normalize text fallbacks. Structured and unknown
/// native formats retain every available representation, including HTML.
enum ClipboardRestorationPolicy {
    case original, image

    static func resolve(for items: [ClipboardPayloadItem]) -> [Self] {
        guard ClippingFormat.recognize(items) == .image else { return items.map { _ in .original } }
        let hasOpaqueFormat = items.flatMap(\.representations).contains {
            UTType($0.type)?.conforms(to: .image) != true && !isImageTextFallback($0)
        }
        return items.map { item in
            !hasOpaqueFormat && item.files.isEmpty && item.imageData != nil ? .image : .original
        }
    }

    static func isImageTextFallback(_ representation: ClipboardRepresentation) -> Bool {
        let type = UTType(representation.type)
        if type?.conforms(to: .image) == true { return false }
        return type?.conforms(to: .text) == true || type?.conforms(to: .url) == true
            || [NSPasteboard.PasteboardType.string.rawValue, NSPasteboard.PasteboardType.html.rawValue,
                NSPasteboard.PasteboardType.rtf.rawValue, NSPasteboard.PasteboardType.rtfd.rawValue,
                NSPasteboard.PasteboardType.URL.rawValue, "Apple Web Archive pasteboard type", "com.apple.webarchive"].contains(representation.type)
    }
}
