import AppKit
import Darwin

@main
struct ClippingPresentationChecks {
    @MainActor
    static func main() throws {
        setbuf(stdout, nil)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let writer = ClipboardWriter(pasteboard: board)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Klip.Presentation.\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func bytes(_ value: String) -> Data { Data(value.utf8) }
        func payload(_ representations: [(NSPasteboard.PasteboardType, Data)]) -> ClipboardPayloadItem {
            ClipboardPayloadItem(representations: representations.map { ClipboardRepresentation(type: $0.0.rawValue, data: $0.1) })
        }
        func snapshot(_ items: [ClipboardPayloadItem], label: String = "old label", kind: ClipboardSnapshot.Kind = .text) -> ClipboardSnapshot {
            ClipboardSnapshot(content: label, kind: kind, changeCount: 0, capturedAt: Date(), sourceApplicationID: nil, items: items)
        }
        func preserved(_ value: ClipboardSnapshot) {
            assert(writer.write(value), writer.lastError ?? "Could not restore clipping")
            let output = board.pasteboardItems!
            assert(output.count == value.items.count)
            for (item, restored) in zip(value.items, output) {
                for representation in item.representations {
                    assert(restored.data(forType: NSPasteboard.PasteboardType(representation.type)) == representation.data,
                           "A presentation change must not remove or alter native clipboard formats")
                }
            }
        }

        let code = "\tlet café = \"مرحبا 👋\"\n  return café\n"
        let styled = NSAttributedString(string: code, attributes: [.foregroundColor: NSColor.red])
        let rtf = styled.rtf(from: NSRange(location: 0, length: styled.length), documentAttributes: [:])!
        let xcodeType = NSPasteboard.PasteboardType("com.apple.dt.Xcode.sourceCode")
        let xcode = snapshot([payload([(.string, bytes(code)), (.rtf, rtf), (xcodeType, Data([1, 2, 0xff]))])])
        let x = HistoryItem(snapshot: xcode)
        assert(x.presentation.sourceApplication?.bundleIdentifier == "com.apple.dt.Xcode")
        assert(x.title == code && x.presentation.subtitle == "Xcode clipping" && x.presentation.usesMonospacedText)
        assert(x.hasMedia && x.searchText.contains("Xcode clipping") && x.presentation.thumbnail == .application)
        preserved(xcode)
        let restoredText = (board.readObjects(forClasses: [NSAttributedString.self], options: nil) as? [NSAttributedString])?.first
        assert(restoredText?.string == code && restoredText?.attribute(.foregroundColor, at: 0, effectiveRange: nil) != nil)
        let xcodeBinary = snapshot([payload([(xcodeType, Data([0, 9]))])])
        assert(xcodeBinary.presentation.title == "Xcode clipping" && xcodeBinary.presentation.subtitle == nil)
        preserved(xcodeBinary)
        let genericCode = snapshot([payload([(NSPasteboard.PasteboardType("public.swift-source"), bytes(code))])])
        assert(genericCode.presentation.sourceApplication == nil && genericCode.presentation.usesMonospacedText)
        print("PASS: Xcode keeps its native icon descriptor, caption, searchable code, formatting, and paste formats")

        let figmaHTML = bytes("""
        <span data-metadata="<!--(figmeta)eyJ0ZXN0Ijp0cnVlfQ==(/figmeta)-->"></span>
        <span data-buffer="<!--(figma)ZmlnLXRlc3Q=(/figma)-->"></span>
        """)
        let figma = snapshot([payload([(.html, figmaHTML), (.string, bytes("\"> \">"))])], kind: .richText)
        let f = figma.presentation
        assert(f.title == "Figma selection" && f.subtitle == nil && f.kind == .data)
        assert(f.sourceApplication?.bundleIdentifier == "com.figma.Desktop" && f.thumbnail == .application)
        assert(f.preview == .application && f.inspectorMessage == "Paste into Figma to use this saved selection.")
        assert(HistoryItem(snapshot: figma).presentation == figma.presentation)
        preserved(figma)

        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 4, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        for y in 0..<4 { for x in 0..<8 { bitmap.setColor(NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1), atX: x, y: y) } }
        let png = bitmap.representation(using: .png, properties: [:])!
        let figmaImage = snapshot([payload([(.html, figmaHTML), (.png, png)])], label: "Image", kind: .image)
        assert(figmaImage.presentation == snapshot(figmaImage.items, label: "anything", kind: .text).presentation)
        assert(figmaImage.presentation.title == "Figma selection" && figmaImage.presentation.thumbnail == .media)
        assert(ClipboardMedia.isImageContent(figmaImage) && ClipboardMedia.rowThumbnail(for: figmaImage, maximumPixels: 80) != nil)
        preserved(figmaImage)
        print("PASS: Figma retains its current label and preview, including when old stored labels/kinds disagree")

        let browserImage = snapshot([payload([(.png, png), (.html, bytes("<img src='https://example.invalid/sample.png'>")),
            (.string, bytes("image label")), (.URL, bytes("https://example.invalid/sample.png"))])], label: "text label", kind: .data)
        assert(browserImage.presentation.title == "Image · 8 × 4" && browserImage.presentation.preview == .image)
        assert(writer.write(browserImage))
        assert(board.data(forType: .png) == png && board.data(forType: .tiff) != nil)
        assert(board.data(forType: .html) == nil && board.string(forType: .string) == nil && board.string(forType: .URL) == nil)
        let renamedImage = snapshot(browserImage.items, label: "Different display title", kind: .richText)
        assert(writer.write(renamedImage) && board.data(forType: .png) == png && board.data(forType: .html) == nil)
        print("PASS: ordinary image restoration depends on stored formats, never the display kind or title")

        let native = NSPasteboard.PasteboardType("com.example.design.opaque-selection")
        let unknown = snapshot([payload([(native, Data([0, 0xff, 9])), (.png, png), (.html, bytes("<p>Design preview</p>"))])])
        assert(unknown.presentation.sourceApplication == nil)
        preserved(unknown)
        let unknownGrouped = snapshot([payload([(.png, png), (.html, bytes("<p>Preview</p>"))]), payload([(native, Data([2]))])])
        preserved(unknownGrouped)
        let binary = snapshot([payload([(native, Data([0xff, 0]))])])
        assert(binary.presentation.title == "Application clipping" && binary.presentation.preview == .application)
        preserved(binary)
        print("PASS: unknown native formats and grouped application payloads retain every representation")

        let text = snapshot([payload([(.string, bytes("Just text mentioning Xcode and Figma"))])])
        assert(text.presentation.kind == .text && text.presentation.thumbnail == .none && text.presentation.sourceApplication == nil)
        let html = snapshot([payload([(.html, bytes("<p title='x > y'>Hello &quot;world&quot; &#x1F44B;</p><script>hidden()</script>"))])])
        assert(html.presentation.previewText == "Hello \"world\" 👋" && html.presentation.kind == .richText)
        let link = snapshot([payload([(.string, bytes("https://example.com"))])])
        assert(link.presentation.kind == .link)
        let fileURL = directory.appendingPathComponent("Design.png")
        try png.write(to: fileURL)
        let file = snapshot([ClipboardPayloadItem(representations: [ClipboardRepresentation(type: NSPasteboard.PasteboardType.fileURL.rawValue,
            data: bytes(fileURL.absoluteString))], files: [ClipboardFileReference(originalURL: fileURL.absoluteString, bookmark: nil)])])
        assert(file.presentation.title == "Design.png" && file.presentation.thumbnail == .file && file.presentation.preview == .files)
        assert(file.presentation.searchText.contains(fileURL.path) && ClipboardMedia.isImageContent(file))
        let folderURL = directory.appendingPathComponent("Assets", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let folder = snapshot([ClipboardPayloadItem(representations: [ClipboardRepresentation(type: NSPasteboard.PasteboardType.fileURL.rawValue,
            data: bytes(folderURL.absoluteString))], files: [ClipboardFileReference(originalURL: folderURL.absoluteString, bookmark: nil)])])
        let display = PopupDisplay(id: 99, frame: NSRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: NSRect(x: 0, y: 0, width: 1512, height: 950), topInset: 32, scale: 2, notchWidth: 185)
        let popup = PopupController(displays: { [display] }, pointer: { .zero }, reduceMotion: { true }, autoExpandProvider: { true })
        for value in [figma, figmaImage, xcode, folder] {
            popup.setPreview(value)
            popup.showCopied()
            assert(popup.state.previewText == String(value.presentation.previewText.prefix(500)))
            assert(popup.state.previewSymbol == value.presentation.symbol)
            if value.presentation.hasMediaPreview { assert(popup.state.previewImage != nil) }
        }
        assert(!popup.state.previewIsImage && popup.state.previewImage != nil,
               "Folder previews keep their small native icon without using full-image layout")
        popup.stop()
        print("PASS: notch previews use the shared Figma/Xcode presentation and preserve native folder icons")

        let legacy = snapshot([], label: "Old saved text", kind: .text)
        assert(legacy.presentation.title == "Old saved text" && writer.write(legacy))
        let lostImage = snapshot([], label: "Image preview label", kind: .image)
        let unchanged = board.changeCount
        assert(!writer.write(lostImage) && board.changeCount == unchanged)
        print("PASS: generic text, links, files, rich HTML, and legacy missing-payload protections")

        let saved = [xcode, xcodeBinary, figma, figmaImage, unknown, unknownGrouped, binary, browserImage, file].map { HistoryItem(snapshot: $0) }
        let archive = JSONHistoryPersistence(fileURL: directory.appendingPathComponent("History.json"))
        try archive.save(saved)
        let loaded = try archive.load()
        for (before, after) in zip(saved, loaded) {
            assert(before.id == after.id && before.presentation == after.presentation)
            assert(before.snapshot.items == after.snapshot.items && before.snapshot.kind == after.snapshot.kind)
        }
        assert(saved.count == loaded.count)
        preserved(loaded[3].snapshot)
        preserved(loaded[4].snapshot)
        print("PASS: shared presentation is regenerated after reload while original native data and archived kinds remain intact")
    }
}
