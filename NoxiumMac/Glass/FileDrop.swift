import AppKit
import SwiftUI

/// Accepts files dropped from Finder. AppKit rather than SwiftUI's drop support, because reading
/// the pasteboard's own file URLs is what gives a sandboxed app access to the original, which it
/// needs to move that original to the Trash.
struct FileDrop: NSViewRepresentable {
    @Binding var isTargeted: Bool
    var onDrop: ([URL]) -> Void

    func makeNSView(context: Context) -> FileDropView { FileDropView() }
    func updateNSView(_ view: FileDropView, context: Context) {
        view.onDrop = onDrop
        view.onTarget = { isTargeted = $0 }
    }
}

class FileDropView: NSView {
    var onDrop: (([URL]) -> Void)?
    var onTarget: ((Bool) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // Lets clicks through to what is underneath; drags still arrive.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    static func files(on pasteboard: NSPasteboard) -> [URL] {
        pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    // Always a copy: an original only ever leaves through the Trash question. Drags that began in
    // this app are ignored.
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard sender.draggingSource == nil else { return [] }
        onTarget?(true)
        return .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { onTarget?(false) }
    override func draggingEnded(_ sender: NSDraggingInfo) { onTarget?(false) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = Self.files(on: sender.draggingPasteboard)
        guard sender.draggingSource == nil, !urls.isEmpty else { return false }
        onDrop?(urls)
        return true
    }
}
