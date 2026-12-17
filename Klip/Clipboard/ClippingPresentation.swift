import Foundation
import ImageIO

/// Pure display information. Never written to the pasteboard as native content.
struct ClippingPresentation: Equatable {
    struct SourceApplication: Equatable {
        let name: String
        let bundleIdentifier: String
    }
    enum Preview: Equatable { case files, image, document, application, code, text }
    enum Thumbnail: Equatable { case none, media, file, application }

    let kind: ClipboardSnapshot.Kind
    let title: String
    let subtitle: String?
    let previewText: String
    let symbol: String
    let sourceApplication: SourceApplication?
    let thumbnail: Thumbnail
    let preview: Preview
    let inspectorMessage: String?
    let searchText: String

    var showsThumbnail: Bool { thumbnail != .none }
    var hasMediaPreview: Bool { thumbnail == .media || thumbnail == .file }
    var usesMonospacedText: Bool { preview == .code }

    init(snapshot: ClipboardSnapshot) {
        let format: ClippingFormat
        let content: String
        if snapshot.items.isEmpty {
            format = Self.legacyFormat(snapshot.kind)
            content = snapshot.content
        } else {
            format = ClippingFormat.recognize(snapshot.items)
            content = Self.summary(of: snapshot.items, format: format)
        }
        kind = format.kind
        title = String(content.prefix(600))
        previewText = content
        symbol = kind.symbol
        let hasMedia = snapshot.items.contains { $0.imageData != nil || $0.pdfData != nil }
        switch format {
        case .figma:
            sourceApplication = SourceApplication(name: "Figma", bundleIdentifier: "com.figma.Desktop")
            subtitle = nil
            thumbnail = hasMedia ? .media : .application
            preview = .application
            inspectorMessage = "Paste into Figma to use this saved selection."
        case .xcode:
            sourceApplication = SourceApplication(name: "Xcode", bundleIdentifier: "com.apple.dt.Xcode")
            subtitle = content == "Xcode clipping" ? nil : "Xcode clipping"
            thumbnail = .application
            preview = .code
            inspectorMessage = nil
        default:
            sourceApplication = nil
            subtitle = nil
            inspectorMessage = format == .data ? "Paste into a compatible app to use this clipping’s original data." : nil
            switch format {
            case .files: thumbnail = .file; preview = .files
            case .image: thumbnail = .media; preview = .image
            case .document: thumbnail = .media; preview = .document
            case .data: thumbnail = hasMedia ? .media : .application; preview = .application
            case .code: thumbnail = .none; preview = .code
            default: thumbnail = .none; preview = .text
            }
        }
        searchText = content + " " + [sourceApplication?.name, subtitle].compactMap { $0 }.joined(separator: " ")
            + " " + snapshot.fileReferences.compactMap { URL(string: $0.originalURL)?.path }.joined(separator: " ")
    }

    static func summary(of items: [ClipboardPayloadItem], format: ClippingFormat) -> String {
        switch format {
        case .files:
            let names = items.flatMap(\.files).compactMap { URL(string: $0.originalURL)?.lastPathComponent }
            let first = names.first ?? "File"
            return names.count <= 1 ? first : "\(first) + \(names.count - 1) other files"
        case .figma: return "Figma selection"
        case .image:
            var title = "Image"
            if let data = items.compactMap(\.imageData).first,
               let source = CGImageSourceCreateWithData(data as CFData, nil),
               let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
               let height = properties[kCGImagePropertyPixelHeight] as? NSNumber {
                title += " · \(width.intValue) × \(height.intValue)"
            }
            if items.count > 1 { title += " · \(items.count) items" }
            return title
        case .document: return "PDF document"
        default:
            let text = items.compactMap(\.text).joined(separator: "\n")
            if !text.isEmpty { return String(text.prefix(ClipboardMonitor.maximumTextBytes)) }
            return format == .xcode ? "Xcode clipping" : format == .code ? "Code clipping" : "Application clipping"
        }
    }

    private static func legacyFormat(_ kind: ClipboardSnapshot.Kind) -> ClippingFormat {
        switch kind {
        case .files: .files
        case .image: .image
        case .document: .document
        case .code: .code
        case .richText: .richText
        case .link: .link
        case .text: .text
        case .data: .data
        }
    }
}
