import AppKit
import Carbon
import Darwin
import SwiftUI

/// Uses a named pasteboard only. Never reads or changes the user's general clipboard.
@main
struct Phase2Checks {
    @MainActor
    static func main() {
        setbuf(stdout, nil)
        let statusIcon = MenuBarController.makeStatusIcon()
        assert(statusIcon.size == NSSize(width: 18, height: 18) && statusIcon.isTemplate)
        assert(statusIcon.accessibilityDescription == "Klip clipboard")
        let bitmap = NSBitmapImageRep(data: statusIcon.tiffRepresentation!)!
        var ink = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                let color = bitmap.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
                if color.alphaComponent > 0.1 {
                    ink += 1
                    assert(abs(color.redComponent - color.greenComponent) < 0.01
                           && abs(color.greenComponent - color.blueComponent) < 0.01)
                }
            }
        }
        assert(ink > 0 && ink < bitmap.pixelsWide * bitmap.pixelsHigh / 2,
               "The menu-bar icon must contain only the paperclip silhouette, not the app-icon tile")
        assert(bitmap.colorAt(x: 0, y: 0)!.alphaComponent == 0)
        try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "/tmp/klip-menu-template.png"))
        print("PASS: monochrome 18-point vector paperclip template, transparent background, and native menu-bar tinting")
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        func externalCopy(_ text: String, type: NSPasteboard.PasteboardType = .string) {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: type)
        }
        func snapshot(_ text: String) -> ClipboardSnapshot {
            ClipboardSnapshot(content: text, kind: ContentClassifier().classify(text),
                              changeCount: pasteboard.changeCount, capturedAt: Date(), sourceApplicationID: "test.source")
        }

        externalCopy("pre-launch contents")
        let store = ClipboardHistoryStore()
        let privacy = PrivacyPolicy()
        let writer = ClipboardWriter(pasteboard: pasteboard)
        var source = "test.source"
        var access = NSPasteboard.AccessBehavior.alwaysAllow
        var reads = 0
        var failRead = false
        var changeDuringRead = false
        let monitor = ClipboardMonitor(pasteboard: pasteboard, writer: writer, privacy: privacy,
                                       sourceApplication: { source }, accessBehavior: { access }, readString: { type in
            reads += 1
            let value = pasteboard.string(forType: type)
            if changeDuringRead {
                changeDuringRead = false
                externalCopy("newest generation")
            }
            return failRead ? nil : value
        }, onCapture: { store.record($0) })
        monitor.poll()
        assert(store.items.isEmpty && reads == 0, "Do not import the clipboard present before monitoring")
        externalCopy("alpha")
        monitor.poll()
        assert(store.items.map(\.content) == ["alpha"])
        assert(pasteboard.string(forType: .string) == "alpha", "Observation must not alter the clipboard")
        externalCopy("alpha")
        monitor.poll()
        assert(store.items.count == 1, "Consecutive duplicates must collapse")
        externalCopy("beta")
        monitor.poll()
        externalCopy("alpha")
        monitor.poll()
        assert(store.items.map(\.content) == ["alpha", "beta", "alpha"], "Nonconsecutive copies are distinct")
        print("PASS: startup baseline, nonmutating capture, ordering, and consecutive deduplication")

        let exact = "  Line one\nLine two\t👋 مرحبا\n"
        externalCopy(exact)
        monitor.poll()
        let count = store.items.count
        assert(writer.write(store.items[0].snapshot))
        assert(pasteboard.string(forType: .string) == exact)
        monitor.poll()
        assert(store.items.count == count, "Own writes must not become history entries")
        externalCopy("https://example.com/path?x=1", type: .URL)
        monitor.poll()
        assert(store.items[0].kind == .link)
        assert(writer.write(store.items[0].snapshot))
        assert(pasteboard.string(forType: .URL) == "https://example.com/path?x=1")
        monitor.poll()
        print("PASS: exact Unicode/whitespace copy-back, URL-only pasteboards, and self-write suppression")

        var before = reads
        privacy.isPaused = true
        externalCopy("paused contents")
        monitor.poll()
        assert(reads == before && monitor.status == .paused)
        privacy.isPaused = false
        monitor.rebaseline()
        monitor.poll()
        assert(reads == before, "Resume must not import a copy made while paused")
        privacy.excludedApplicationIDs.insert("test.excluded")
        source = "test.excluded"
        externalCopy("excluded contents")
        monitor.poll()
        assert(reads == before)
        source = "test.source"
        access = .alwaysDeny
        externalCopy("permission denied")
        monitor.poll()
        assert(reads == before && monitor.status == .accessDenied)
        access = .alwaysAllow
        monitor.poll()
        assert(reads == before, "Permission recovery must not import previously blocked data")
        for type in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType", "com.klip.internal-write"] {
            let item = NSPasteboardItem()
            item.setString("private contents", forType: .string)
            item.setString("1", forType: NSPasteboard.PasteboardType(type))
            pasteboard.clearContents()
            pasteboard.writeObjects([item])
            monitor.poll()
            assert(reads == before)
        }
        print("PASS: pause/resume, exclusions, denied access, sensitive markers skip payload reads")

        externalCopy("unavailable contents")
        failRead = true
        monitor.poll()
        assert(monitor.status == .unavailable)
        failRead = false
        before = store.items.count
        externalCopy("outdated generation")
        changeDuringRead = true
        monitor.poll()
        assert(store.items.count == before, "A changing pasteboard must not produce a mismatched capture")
        monitor.poll()
        assert(store.items[0].content == "newest generation")
        let beyondPreview = String(repeating: "x", count: ClipboardMonitor.maximumTextBytes + 1)
        externalCopy(beyondPreview)
        monitor.poll()
        assert(monitor.status == .monitoring)
        assert(store.items[0].content.utf8.count <= ClipboardMonitor.maximumTextBytes)
        assert(writer.write(store.items[0].snapshot))
        assert(pasteboard.string(forType: .string) == beyondPreview, "A bounded preview must not truncate copy-back")
        monitor.poll()
        let largeText = String(repeating: "y", count: 1024 * 1024)
        externalCopy(largeText)
        monitor.poll()
        assert(store.items[0].content == largeText && monitor.status == .monitoring)
        print("PASS: unavailable reads, clipboard-generation races, latest-copy recovery, and text size limits")

        let classifier = ContentClassifier()
        assert(classifier.classify("https://example.com/a?b=1") == .link)
        for text in ["example.com", "hello", "javascript:alert(1)", "https://example.com has text", "https://", " https://example.com"] {
            assert(classifier.classify(text) == .text)
        }
        let bounded = ClipboardHistoryStore(capacity: 3, byteLimit: 10)
        bounded.record(snapshot("aaaa"))
        bounded.record(snapshot("bbbb"))
        bounded.record(snapshot("cccc"))
        assert(bounded.items.map(\.content) == ["cccc", "bbbb"])
        let limited = ClipboardHistoryStore(capacity: 3)
        for text in ["one", "two", "three", "four"] { limited.record(snapshot(text)) }
        assert(limited.items.map(\.content) == ["four", "three", "two"])
        let model = HistoryViewModel(store: limited, privacy: privacy)
        model.query = "THREE"
        assert(model.selectedItem?.content == "three")
        var copied: String?
        model.onCopy = { copied = $0.content }
        model.copySelection()
        assert(copied == "three")
        model.query = "no matching content"
        assert(model.filteredItems.isEmpty && model.selectedID == nil)
        model.query = ""
        model.moveSelection(by: 500)
        assert(model.selectedItem?.content == "two")
        model.remove(model.selectedItem!)
        assert(model.selectedItem?.content == "three")
        model.clearHistory()
        assert(limited.items.isEmpty && model.selectedID == nil)
        assert(ClipboardHistoryStore().items.isEmpty, "A fresh process/store has no history to restore")
        print("PASS: conservative URL classification, count/byte bounds, filtered copy, deletion, clear, and fresh-store state")

        // Exercise the real panel against the named pasteboard, never the general one.
        let uiStore = ClipboardHistoryStore(items: HistoryItem.examples)
        let uiModel = HistoryViewModel(store: uiStore)
        let frameName = "Klip.Phase2.Checks.\(UUID().uuidString)"
        let panel = HistoryPanelController(model: uiModel, frameAutosaveName: frameName)
        defer {
            panel.dismiss()
            panel.window?.setFrameAutosaveName("")
            UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(frameName)")
        }
        assert(panel.window!.level == .popUpMenu)
        assert(HistoryPanelController.presentationLevel(spotlightLayers: [25]).rawValue > 25)
        assert(HistoryPanelController.presentationLevel(spotlightLayers: [101, 102]).rawValue > 102)
        var copyCount = 0
        uiModel.onPaste = { item in
            copyCount += 1
            assert(writer.write(item.snapshot))
            panel.dismiss()
        }
        func openPanel() {
            uiModel.query = ""
            uiModel.selectedID = uiStore.items.first?.id
            panel.showWindow(nil)
            panel.window!.makeKeyAndOrderFront(nil)
            app.activate(ignoringOtherApps: true)
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        }
        func key(_ text: String, code: UInt16, modifiers: NSEvent.ModifierFlags = []) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: panel.window!.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                                         isARepeat: false, keyCode: code)!
            app.sendEvent(event)
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        }
        openPanel()
        key("2", code: 19)
        assert(uiModel.query == "2" && copyCount == 0, "Ordinary numbers should type into search")
        uiModel.query = ""
        key("2", code: 19, modifiers: .command)
        assert(copyCount == 1 && !panel.window!.isVisible)
        assert(pasteboard.string(forType: .string) == uiStore.items[1].content)
        openPanel()
        key("\u{f701}", code: 125)
        assert(uiModel.selectedID == uiStore.items[1].id, "Down arrow must select the next clipping")
        key("\r", code: 36)
        assert(pasteboard.string(forType: .string) == uiStore.items[1].content)
        assert(copyCount == 2 && !panel.window!.isVisible, "Return activates the selected clipping and dismisses")
        openPanel()
        panel.window!.setContentSize(NSSize(width: 480, height: 520))
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let position = NSPoint(x: 80, y: panel.window!.contentView!.bounds.height - 135)
        for clickCount in [1, 2] {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: position, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: panel.window!.windowNumber, context: nil, eventNumber: 1, clickCount: clickCount, pressure: 1)!
                app.sendEvent(event)
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        assert(uiModel.inspectedItem?.id == uiStore.items[0].id && copyCount == 2, "Double-click previews without copying")
        key("\u{1B}", code: 53)
        assert(!panel.window!.isVisible && uiModel.inspectedItem == nil)
        openPanel()
        assert(panel.window!.contentView!.bounds.size == NSSize(width: 480, height: 520))
        key("\u{1B}", code: 53)
        print("PASS: history above Spotlight levels; typing, ⌘2 and arrow/Enter activation, double-click preview, Escape, and retained resize")

        openPanel()
        let child = NSPanel(contentRect: NSRect(x: 100, y: 100, width: 160, height: 100),
                            styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        child.level = .popUpMenu
        panel.window!.addChildWindow(child, ordered: .above)
        child.makeKeyAndOrderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        assert(panel.window!.isVisible, "A child preview/share panel must not dismiss history")
        child.orderOut(nil)
        panel.window!.removeChildWindow(child)
        panel.window!.makeKey()
        let outside = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 180, height: 120),
                               styleMask: [.titled], backing: .buffered, defer: false)
        outside.isReleasedWhenClosed = false
        outside.level = .popUpMenu
        outside.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary]
        outside.makeKeyAndOrderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        assert(!panel.window!.isVisible && !uiModel.isPanelPresented,
               "Taking key focus outside history must close it without needing a mouse click")
        outside.orderOut(nil)
        openPanel()
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        assert(!panel.window!.isVisible && !uiModel.isPanelPresented, "Changing Spaces must dismiss history")
        openPanel()
        if let otherApp = NSWorkspace.shared.runningApplications.first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification,
                object: nil, userInfo: [NSWorkspace.applicationUserInfoKey: otherApp])
            assert(!panel.window!.isVisible && !uiModel.isPanelPresented, "Switching to another app must dismiss history")
        }
        panel.dismiss()
        print("PASS: focus loss, external app activation, and Space changes dismiss history; child panels remain usable")

        for index in 0..<80 {
            uiStore.record(snapshot("Scroll regression item \(index)"))
        }
        uiModel.historyDidChange()
        openPanel()
        func scrollViews(in view: NSView) -> [NSScrollView] {
            (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap { scrollViews(in: $0) }
        }
        let historyScroll = scrollViews(in: panel.window!.contentView!).first {
            ($0.documentView?.bounds.height ?? 0) > $0.contentView.bounds.height + 200
        }!
        let document = historyScroll.documentView!
        uiModel.selectedID = uiStore.items.last!.id
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let top = document.isFlipped ? 0 : document.bounds.height - historyScroll.contentView.bounds.height
        assert(abs(historyScroll.contentView.bounds.minY - top) > 100,
               "Selecting an older row must first scroll away from the latest entries")
        let reusedSelection = uiModel.selectedItem!
        uiStore.promote(reusedSelection, changeCount: 99)
        uiModel.historyDidChange()
        panel.dismiss()
        openPanel()
        assert(uiModel.selectedID == reusedSelection.id && uiModel.selectedID == uiStore.items.first?.id)
        let reopenedScroll = scrollViews(in: panel.window!.contentView!).first {
            ($0.documentView?.bounds.height ?? 0) > $0.contentView.bounds.height + 200
        }!
        let reopenedDocument = reopenedScroll.documentView!
        let reopenedTop = reopenedDocument.isFlipped ? 0 : reopenedDocument.bounds.height - reopenedScroll.contentView.bounds.height
        assert(abs(reopenedScroll.contentView.bounds.minY - reopenedTop) < 2,
               "Reopening must put ⌘1 at the top even when the selected ID is unchanged")
        panel.dismiss()
        print("PASS: reopening a scrolled retained panel resets the viewport to the latest row")

        monitor.start()
        externalCopy("timer-driven capture")
        RunLoop.main.run(until: Date().addingTimeInterval(0.20))
        assert(store.items.first?.content == "timer-driven capture")
        monitor.stop()
        before = reads
        externalCopy("after monitoring stops")
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        assert(reads == before)
        print("PASS: scheduled monitoring and stopping the timer")

        // Inspect real generated events without sending input to any app.
        let pasteEvents = ClipboardPaster.makePasteEvents()!
        assert(pasteEvents.map(\.type) == [.flagsChanged, .keyDown, .keyUp, .flagsChanged])
        assert(pasteEvents.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [55, 9, 9, 55])
        assert(pasteEvents.prefix(3).allSatisfy { $0.flags.contains(.maskCommand) },
               "Command must be pressed before V and held through V release")
        assert(pasteEvents.last!.flags.isEmpty, "Always release Command after Paste")
        print("PASS: complete Command-V shortcut with modifier press and release")

        // Exercise automatic paste without requesting system access or posting keyboard events.
        var trusted = false
        var prompts = 0
        var targetAlive = true
        var targetActive = false
        var keysReleased = false
        var clipboardCurrent = true
        var posts = 0
        var activations = 0
        var failures: [String] = []
        let paste = ClipboardPaster(permission: { prompt in
            if prompt { prompts += 1 }
            return trusted
        }, frontmost: {
            ClipboardPaster.Destination(isRunning: { targetAlive }, isActive: { targetActive }, activate: { activations += 1 })
        }, modifiersReleased: { keysReleased }, clipboardUnchanged: { _ in clipboardCurrent }, postPaste: {
            posts += 1
            return true
        })
        func settlePaste(_ seconds: TimeInterval = 0.1) {
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        }
        paste.captureDestination()
        assert(paste.preparationError() != nil && prompts == 1 && posts == 0)
        trusted = true
        assert(paste.preparationError() == nil)
        paste.paste(changeCount: 1) { failures.append($0) }
        settlePaste()
        assert(activations == 1 && posts == 0, "Paste must wait for the original app to regain focus")
        targetActive = true
        settlePaste()
        assert(posts == 0, "Paste must wait until shortcut modifiers are released")
        keysReleased = true
        settlePaste()
        assert(posts == 1 && failures.isEmpty)
        settlePaste()
        assert(posts == 1, "Send exactly one Paste per selection")
        paste.captureDestination()
        paste.paste(changeCount: 1) { failures.append($0) }
        settlePaste()
        assert(posts == 2 && activations == 1,
               "Do not reactivate an already-frontmost app: that dismisses Spotlight before Paste")
        paste.paste(changeCount: 1) { failures.append($0) }
        clipboardCurrent = false
        settlePaste()
        assert(posts == 2 && failures.count == 1, "Never paste a clipboard replaced during focus restoration")
        clipboardCurrent = true
        paste.paste(changeCount: 2) { failures.append($0) }
        paste.cancel()
        settlePaste()
        assert(posts == 2 && failures.count == 1)
        paste.paste(changeCount: 2) { failures.append($0) }
        targetAlive = false
        settlePaste()
        assert(posts == 2 && failures.count == 2)
        assert(paste.preparationError() != nil)
        targetAlive = true
        trusted = false
        paste.paste(changeCount: 2) { failures.append($0) }
        settlePaste()
        assert(posts == 2 && failures.count == 3, "Recheck permission immediately before posting")
        let noDestination = ClipboardPaster(permission: { _ in true }, frontmost: { nil },
            modifiersReleased: { true }, clipboardUnchanged: { _ in true }, postPaste: { assertionFailure("No destination"); return false })
        noDestination.captureDestination()
        assert(noDestination.preparationError() != nil)
        print("PASS: paste permission, destination focus, modifier release, single delivery, cancellation, changed clipboard, and terminated destination")

        var invocations = 0
        let hotKey = HistoryHotKey { invocations += 1 }
        if hotKey.register() {
            var event: EventRef?
            assert(CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), GetCurrentEventTime(), 0, &event) == noErr)
            var identifier = EventHotKeyID(signature: 0x4B4C4950, id: 1)
            assert(SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                     MemoryLayout<EventHotKeyID>.size, &identifier) == noErr)
            assert(SendEventToEventTarget(event, GetApplicationEventTarget()) == noErr)
            if let event { ReleaseEvent(event) }
            assert(invocations == 1)
            hotKey.stop()
            var occupied: EventHotKeyRef?
            let reserved = RegisterEventHotKey(UInt32(kVK_ANSI_V), UInt32(cmdKey | shiftKey), EventHotKeyID(signature: 0x54455354, id: 2),
                                              GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &occupied)
            if reserved == noErr {
                assert(!hotKey.register(), "An occupied global shortcut must report failure")
                if let occupied { UnregisterEventHotKey(occupied) }
            }
            assert(hotKey.register())
            hotKey.stop()
            print("PASS: system hotkey registration, event dispatch, conflict handling, and cleanup")
        } else {
            print("SKIP: ⌘⇧V is already reserved by another running app; verify opening from the menu bar")
        }
        print("All Phase 2 checks passed. No general clipboard access was used.")
    }
}
