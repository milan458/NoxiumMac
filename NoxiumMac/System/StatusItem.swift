import AppKit
import MacCore
import SwiftUI
import UniformTypeIdentifiers
import VaultMedia

/// The menu bar item and its panel. Files can be dropped on the icon or on the open panel.
@MainActor
final class StatusItemController: ObservableObject {
    @Published var note: String?

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let model: AppModel
    private let openWindow: () -> Void
    let panel: PanelWindow
    private var outsideClicks: Any?

    init(model: AppModel, openWindow: @escaping () -> Void) {
        self.model = model
        self.openWindow = openWindow
        panel = PanelWindow(contentRect: NSRect(x: 0, y: 0, width: 372, height: 512), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .statusBar
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.contentView = NSHostingView(rootView: MenuPanel(status: self).environmentObject(model))

        if let button = item.button {
            button.image = NSImage(named: "MenuBarIcon")
            button.image?.accessibilityDescription = "NoxiumVault"
            let drop = StatusDropView(frame: button.bounds)
            drop.autoresizingMask = [.width, .height]
            drop.onClick = { [weak self] in self?.toggle() }
            drop.onTarget = { [weak self] in if $0 { self?.open() } }
            drop.onDrop = { [weak self] in self?.receive($0) }
            button.addSubview(drop)
        }
    }

    private func toggle() { if panel.isVisible { close() } else { open() } }

    func open() {
        guard !panel.isVisible else { return }
        note = nil
        // Under the icon, or in the top right corner when macOS hasn't placed the icon or hides it.
        let icon = item.button?.window?.frame ?? .zero
        let screen = NSScreen.screens.first { $0.frame.intersects(icon) } ?? NSScreen.main
        let area = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1024, height: 740)
        let isPlaced = icon.midY >= area.maxY - 5
        let middle = isPlaced ? icon.midX : area.maxX
        let x = max(area.minX + 10, min(middle - panel.frame.width / 2, area.maxX - 10 - panel.frame.width))
        panel.setFrameTopLeftPoint(NSPoint(x: x, y: area.maxY - 6))
        panel.makeKeyAndOrderFront(nil)
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp, .rightMouseUp]) { [weak self] _ in
            // On mouse up, so a drag from Finder can still reach the panel.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { if self?.note == nil { self?.close() } }
        }
    }

    func close() {
        panel.orderOut(nil)
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        outsideClicks = nil
    }

    func openVault() { close(); openWindow() }

    // MARK: Sealing

    static let sealing = "Sealing…"
    static let sealed = "Sealed"

    var isOpen: Bool { model.stage == .open }

    /// Into the open vault, or sealed until the main vault is next opened. Originals stay put.
    func receive(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if let library = model.library {
            guard library.importing == nil else {
                tell("NoxiumVault is still adding files. Try again when it's done.")
                return
            }
            openVault()
            library.add(urls)
            return
        }
        seal { inbox in
            let files = ImportService.expand(urls)
            guard !files.isEmpty else { throw CocoaError(.fileReadNoSuchFile) }
            // One bad file doesn't stop the rest.
            var problem: Error?
            for url in files {
                let type = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType) ?? .data
                do { try inbox.seal(url, uti: type.identifier) } catch { problem = error }
            }
            if let problem { throw problem }
        }
    }

    func sealCopied() {
        let board = NSPasteboard.general
        let files = FileDropView.files(on: board)
        if !files.isEmpty { receive(files); return }
        let stamp = Date().formatted(.iso8601.year().month().day())
        let content: (Data, String, UTType)
        if let png = board.data(forType: .png) ?? board.data(forType: .tiff).flatMap({ NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }) {
            content = (png, "Copied image \(stamp).png", .png)
        } else if let text = board.string(forType: .string), !text.isEmpty {
            content = (Data(text.utf8), "Copied text \(stamp).txt", .plainText)
        } else {
            tell("Nothing to seal. Copy a file, picture or text first.")
            return
        }
        // Encryption reads from a file, so this one is written for a moment and then removed.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        seal { inbox in
            defer { try? FileManager.default.removeItem(at: url) }
            try content.0.write(to: url)
            try inbox.seal(url, filename: content.1, uti: content.2.identifier)
        }
    }

    private func seal(_ work: @escaping @Sendable (SealedInbox) throws -> Void) {
        let inbox = model.inbox
        guard inbox.isReady else {
            tell(model.stage == .locked ? "Open your vault to add files." : "Make a vault first.")
            return
        }
        open()
        note = Self.sealing
        Task {
            do {
                try await Task.detached(priority: .userInitiated) { try work(inbox) }.value
                // Never how many are waiting.
                tell(Self.sealed)
                if model.library != nil { model.library?.collectSealedFiles() }
            } catch {
                tell("Something couldn't be sealed: \(AppModel.text(for: error))")
            }
        }
    }

    private func tell(_ text: String) {
        open()
        note = text
        Task {
            try? await Task.sleep(for: .seconds(text == Self.sealed ? 3 : 5))
            if note == text { note = nil; close() }
        }
    }
}

final class PanelWindow: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Sits over the menu bar button: takes drops and passes clicks on.
private final class StatusDropView: FileDropView {
    var onClick: (() -> Void)?
    override func hitTest(_ point: NSPoint) -> NSView? { superview.map { frame.contains($0.convert(point, from: $0.superview)) } == true ? self : nil }
    override func mouseDown(with event: NSEvent) { onClick?() }
}

private struct MenuPanel: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var status: StatusItemController
    @State private var isTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: status.isOpen ? "lock.open" : "lock").font(.system(size: 14, weight: .medium))
                Text(status.isOpen ? "NoxiumVault is open" : "NoxiumVault is locked").font(.system(size: 16, weight: .semibold))
                Spacer()
            }
            .foregroundStyle(Glass.text).padding(.horizontal, 10).frame(height: 44)

            VStack(spacing: 6) {
                if let note = status.note {
                    Image(systemName: note == StatusItemController.sealed ? "checkmark" : note == StatusItemController.sealing ? "lock" : "exclamationmark.triangle").font(.system(size: 24, weight: .medium)).padding(.bottom, 8)
                    Text(note).font(.system(size: 17, weight: .semibold)).multilineTextAlignment(.center)
                    if note == StatusItemController.sealed {
                        Text("Anything you sent from Finder is still there too.").font(.system(size: 14)).foregroundStyle(Glass.quiet).multilineTextAlignment(.center)
                    }
                } else {
                    Page().scaleEffect(1.25).rotationEffect(.degrees(-5)).padding(.bottom, 26)
                    Text(status.isOpen ? "Drop to add it" : "Drop to seal it").font(.system(size: 17, weight: .semibold))
                    Text(status.isOpen ? "It goes into the vault you have open." : "No unlocking needed. It waits in your main vault.")
                        .font(.system(size: 14)).foregroundStyle(Glass.quiet).multilineTextAlignment(.center)
                }
            }
            .foregroundStyle(Glass.text).padding(.horizontal, 34)
            .frame(maxWidth: .infinity).frame(height: 234)
            .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Color(hex: 0x08080A).opacity(0.86)))
            .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(Glass.ring, lineWidth: 2).opacity(isTargeted ? 1 : 0.75))
            .overlay(FileDrop(isTargeted: $isTargeted) { status.receive($0) })
            .accessibilityElement(children: .combine)

            VStack(spacing: 0) {
                row("Seal what I copied", "doc.on.clipboard", "⌃⌥V") { status.sealCopied() }
                row("Quick open", "magnifyingglass", "⌃⌥Space") { status.openVault() }
                row("Lock from any app", "lock", "⌃⌥\(model.preferences.lockKey)") { model.lock(); status.close() }
            }
            .padding(.vertical, 12)
            Button { status.openVault() } label: { Text(status.isOpen ? "Show vault" : "Open vault").frame(maxWidth: .infinity) }.buttonStyle(MainButton())
        }
        .padding(16)
        .frame(width: 372, height: 512)
        .glass(radius: 30, fill: 0.44, backdrop: .window)
        .preferredColorScheme(.dark)
    }

    private func row(_ title: String, _ symbol: String, _ keys: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol).frame(width: 16)
                Text(title).font(.system(size: 14, weight: .medium))
                Spacer()
                Text(keys).font(.system(size: 13)).foregroundStyle(Glass.quiet)
            }
            .foregroundStyle(Glass.text).padding(.horizontal, 14).frame(height: 42).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
