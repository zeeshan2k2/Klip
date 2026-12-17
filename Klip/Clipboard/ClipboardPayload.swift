import AppKit
import ImageIO
import UniformTypeIdentifiers

struct ClipboardRepresentation: Codable, Equatable {
    let type: String
    let data: Data
}

struct ClipboardFileReference: Codable, Equatable {
    let originalURL: String
    let bookmark: Data?

    static func capture(_ url: URL) -> ClipboardFileReference {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let bookmark = (try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil))
            ?? (try? url.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil))
        return ClipboardFileReference(originalURL: url.absoluteString, bookmark: bookmark)
    }

    func resolve() -> URL? {
        if let bookmark {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale), url.isFileURL { return url }
            if let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale), url.isFileURL { return url }
        }
        guard let url = URL(string: originalURL), url.isFileURL else { return nil }
        return url
    }
}

struct ClipboardPayloadItem: Codable, Equatable {
    let representations: [ClipboardRepresentation]
    var files: [ClipboardFileReference] = []

    func data(for type: NSPasteboard.PasteboardType) -> Data? {
        representations.first { $0.type == type.rawValue }?.data
    }
    var byteCount: Int {
        representations.reduce(0) { $0 + $1.data.count + $1.type.utf8.count }
            + files.reduce(0) { $0 + $1.originalURL.utf8.count + ($1.bookmark?.count ?? 0) }
    }
    var text: String? {
        if let data = data(for: .string) { return ClipboardPayloadSummary.decodeText(data, type: NSPasteboard.PasteboardType.string.rawValue) }
        if let value = representations.first(where: { UTType($0.type)?.conforms(to: .plainText) == true }) {
            return ClipboardPayloadSummary.decodeText(value.data, type: value.type)
        }
        if let attributed = attributedText { return String(attributed.string.prefix(ClipboardMonitor.maximumTextBytes)) }
        if let data = data(for: .html), let html = String(data: data.prefix(ClipboardMonitor.maximumTextBytes), encoding: .utf8) {
            return ClipboardPayloadSummary.plainText(fromHTML: html)
        }
        if let data = data(for: .URL) { return ClipboardPayloadSummary.decodeText(data, type: NSPasteboard.PasteboardType.URL.rawValue) }
        return nil
    }
    var attributedText: NSAttributedString? {
        if let data = data(for: .rtf) { return NSAttributedString(rtf: data, documentAttributes: nil) }
        if let data = data(for: .rtfd) { return NSAttributedString(rtfd: data, documentAttributes: nil) }
        return nil
    }
    var imageData: Data? {
        representations.first { UTType($0.type)?.conforms(to: .image) == true }?.data
    }
    var pdfData: Data? { data(for: .pdf) }


}

enum ClipboardPayloadSummary {
    static func decodeText(_ data: Data, type: String) -> String? {
        let limited = data.prefix(ClipboardMonitor.maximumTextBytes)
        if type.contains("utf16") { return String(data: limited, encoding: .utf16) ?? String(data: limited, encoding: .utf16LittleEndian) }
        return String(decoding: limited, as: UTF8.self)
    }

    /// Plain text for display only. Quoted attributes may themselves contain >.
    /// Keep the original HTML bytes for paste-back; never load HTML in WebKit.
    static func plainText(fromHTML html: String) -> String {
        let cleaned = html
            .replacingOccurrences(of: "(?s)<!--.*?-->", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?is)<(script|style|head)\\b[^>]*>.*?</\\1\\s*>", with: "", options: .regularExpression)
        var output = ""
        var inTag = false
        var quote: Character?
        for character in cleaned {
            if inTag {
                if let current = quote {
                    if character == current { quote = nil }
                } else if character == "\"" || character == "'" {
                    quote = character
                } else if character == ">" {
                    inTag = false
                    output.append(" ")
                }
            } else if character == "<" {
                inTag = true
            } else {
                output.append(character)
            }
        }
        // Decode numeric entities without executing markup or resolving URLs.
        if let expression = try? NSRegularExpression(pattern: "&#(x[0-9a-fA-F]+|[0-9]+);") {
            for match in expression.matches(in: output, range: NSRange(output.startIndex..., in: output)).reversed() {
                guard let valueRange = Range(match.range(at: 1), in: output),
                      let fullRange = Range(match.range, in: output) else { continue }
                let value = String(output[valueRange])
                let number = value.hasPrefix("x") ? UInt32(value.dropFirst(), radix: 16) : UInt32(value)
                if let number, let scalar = UnicodeScalar(number) { output.replaceSubrange(fullRange, with: String(scalar)) }
            }
        }
        for (entity, value) in [("&nbsp;", " "), ("&quot;", "\""), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
            output = output.replacingOccurrences(of: entity, with: value)
        }
        return output.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func describe(_ items: [ClipboardPayloadItem]) -> (String, ClipboardSnapshot.Kind) {
        let format = ClippingFormat.recognize(items)
        return (ClippingPresentation.summary(of: items, format: format), format.kind)
    }

}

/// Security-scoped access lasts for the explicit copy/share/reveal operation only.
@MainActor
final class ClipboardFileAccess {
    let urls: [URL]
    let missingFiles: Bool
    private var accessed: [URL]

    init(references: [ClipboardFileReference]) {
        let resolved = references.compactMap { $0.resolve() }
        urls = resolved
        accessed = resolved.filter { $0.startAccessingSecurityScopedResource() }
        missingFiles = resolved.count != references.count || resolved.contains { !FileManager.default.fileExists(atPath: $0.path) }
    }

    func stop() {
        let active = accessed
        accessed = []
        active.forEach { $0.stopAccessingSecurityScopedResource() }
    }
}
