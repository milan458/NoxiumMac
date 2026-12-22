import AppKit
import SwiftUI

/// Accepts files dropped from Finder. AppKit rather than SwiftUI's drop support, because reading
/// the pasteboard's own file URLs is what gives a sandboxed app access to the original, which it
/// needs to move that original to the Trash.
struct FileDrop: NSViewRepresentable {
    var onDrop: ([URL]) -> Void

    func makeNSView(context: Context) -> DropView { DropView() }
    func updateNSView(_ view: DropView, context: Context) { view.onDrop = onDrop }

    final class DropView: NSView {
        var onDrop: (([URL]) -> Void)?

        override init(frame: NSRect) {
            super.init(frame: frame)
            registerForDraggedTypes([.fileURL])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        private func urls(_ sender: NSDraggingInfo) -> [URL] {
            sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        }

        // Always a copy: the original only ever leaves through the Trash question.
        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            let urls = urls(sender)
            guard !urls.isEmpty else { return false }
            onDrop?(urls)
            return true
        }
    }
}
