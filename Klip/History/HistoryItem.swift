import Foundation

struct HistoryItem: Identifiable, Equatable {
    let id: UUID
    let snapshot: ClipboardSnapshot
    let presentation: ClippingPresentation

    init(id: UUID = UUID(), snapshot: ClipboardSnapshot) {
        self.id = id
        self.snapshot = snapshot
        self.presentation = snapshot.presentation
    }

    var content: String { snapshot.content }
    var kind: ClipboardSnapshot.Kind { presentation.kind }
    var title: String { presentation.title }
    var searchText: String { presentation.searchText }
    var hasMedia: Bool { presentation.showsThumbnail }

    /// Xcode previews only. The running app always starts with an empty store.
    static let examples: [HistoryItem] = [
        "A native Swift app using AppKit for system integration and SwiftUI for the interface.",
        "https://developer.apple.com/documentation/swiftui",
        "git config --local user.name \"Alex Morgan\"",
        "/Users/alex/Documents/Projects/Klip"
    ].map {
        HistoryItem(snapshot: ClipboardSnapshot(content: $0, kind: ContentClassifier().classify($0),
                                               changeCount: 0, capturedAt: Date(), sourceApplicationID: nil))
    }
}
