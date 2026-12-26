import AppKit
import Combine
import SwiftUI

/// Without a title bar, so the glass can have its own corners and window buttons.
final class GlassWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
final class WindowController {
    let window: GlassWindow
    private let model: AppModel
    private var watching: Set<AnyCancellable> = []
    private var keyMonitor: Any?

    init(model: AppModel) {
        self.model = model
        window = GlassWindow(contentRect: NSRect(origin: .zero, size: Self.size(for: model.stage)),
                             styleMask: [.borderless, .resizable, .miniaturizable, .closable], backing: .buffered, defer: false)
        window.title = "NoxiumVault"
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.collectionBehavior = [.fullScreenNone]
        window.isExcludedFromWindowsMenu = true
        // A small extra only: macOS doesn't promise that this stops every screen recorder.
        window.sharingType = model.preferences.hidesFromCapture ? .none : .readOnly

        let host = NSHostingView(rootView: RootView(window: WindowActions(
            close: { [weak self] in self?.close() },
            minimise: { [weak self] in self?.window.miniaturize(nil) },
            zoom: { [weak self] in self?.window.zoom(nil) }
        )).environmentObject(model))
        host.sizingOptions = []
        window.contentView = host
        fit(model.stage, animated: false)

        model.$stage.map(Self.size).removeDuplicates().dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in
            guard let self else { return }
            self.fit(self.model.stage, animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        }.store(in: &watching)
        model.preferences.$hidesFromCapture.sink { [weak self] in self?.window.sharingType = $0 ? .none : .readOnly }.store(in: &watching)

        // Keys go to the library first. Any key or click also counts as using the vault.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel, .mouseMoved]) { [weak self] event in
            guard let self else { return event }
            self.model.noteActivity()
            guard event.type == .keyDown, event.window === self.window, let library = self.model.library else { return event }
            return library.handleKey(event, isTyping: self.window.firstResponder is NSTextView) ? nil : event
        }
    }

    func show() {
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Closing the window locks: an open vault with no window would be easy to forget.
    func close() {
        model.lock()
        window.orderOut(nil)
    }

    static func size(for stage: AppModel.Stage) -> CGSize {
        switch stage {
        case .open: return CGSize(width: 1220, height: 800)
        case .newPattern, .confirmPattern, .restore, .restoreFromCloud, .locked: return CGSize(width: 500, height: 664)
        default: return CGSize(width: 1060, height: 664)
        }
    }

    private func fit(_ stage: AppModel.Stage, animated: Bool) {
        var size = Self.size(for: stage)
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        size.width = min(size.width, screen.width - 20)
        size.height = min(size.height, screen.height - 20)
        window.contentMinSize = stage == .open ? CGSize(width: min(1000, size.width), height: min(560, size.height)) : size
        window.contentMaxSize = stage == .open ? CGSize(width: 10_000, height: 10_000) : size
        let centre = window.isVisible ? CGPoint(x: window.frame.midX, y: window.frame.midY) : CGPoint(x: screen.midX, y: screen.midY)
        var frame = NSRect(x: centre.x - size.width / 2, y: centre.y - size.height / 2, width: size.width, height: size.height)
        frame.origin.x = min(max(frame.minX, screen.minX + 10), screen.maxX - size.width - 10)
        frame.origin.y = min(max(frame.minY, screen.minY + 10), screen.maxY - size.height - 10)
        window.setFrame(frame, display: true, animate: animated)
        window.invalidateShadow()
    }
}

struct WindowActions {
    var close: () -> Void = {}
    var minimise: () -> Void = {}
    var zoom: () -> Void = {}
}
