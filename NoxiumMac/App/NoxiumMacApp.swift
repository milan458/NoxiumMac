import SwiftUI

@main
struct NoxiumMacApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("Noxium", id: "main") {
            TestWindow()
                .environmentObject(model)
                .frame(minWidth: 520, minHeight: 620)
        }
        .windowResizability(.contentMinSize)
        .commands {
            CommandMenu("Vault") {
                Button("Lock") { model.lock() }
                    .keyboardShortcut("l", modifiers: [.command])
                    .disabled(model.screen != .open)
            }
        }
    }
}
