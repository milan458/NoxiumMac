import SwiftUI
import VaultStore

/// Phase 0: plain on purpose. It exists to prove that a notarised build can make a vault, keep
/// its key behind Touch ID, and move a dropped file to the Trash.
struct TestWindow: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 16) {
            switch model.screen {
            case .create:
                pad("Draw a new pattern", "Test build. Use a throwaway pattern and copies of files.")
            case .confirm:
                pad("Draw it again", "To confirm.")
            case .locked:
                pad("Draw your pattern", "")
                if model.hasTouchIDKey {
                    Button("Open main vault with Touch ID") { model.openWithTouchID() }
                        .disabled(model.isBusy)
                }
            case .open:
                OpenVault()
            case .broken(let reason):
                Text("Noxium couldn't open its storage").font(.title2)
                Text(reason)
            }
            if model.isBusy { ProgressView().controlSize(.small) }
            Text(model.message)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func pad(_ title: String, _ detail: String) -> some View {
        Text(title).font(.title2)
        Text(detail).foregroundStyle(.secondary)
        PatternPad { model.drew($0) }.disabled(model.isBusy)
    }
}

private struct OpenVault: View {
    @EnvironmentObject private var model: AppModel
    @State private var selection: Frame.ID?

    var body: some View {
        HStack {
            Button("Add files…") { model.chooseFiles() }
            if TouchID.isAvailable {
                Button("Turn on Touch ID") { model.saveTouchIDKey() }
            } else {
                Text("No Touch ID on this Mac").foregroundStyle(.secondary)
            }
            Spacer()
            Button("Lock") { model.lock() }
        }
        .disabled(model.isBusy)

        Text("Drop files here")
            .frame(maxWidth: .infinity, minHeight: 90)
            .background(RoundedRectangle(cornerRadius: 10).strokeBorder(.secondary, style: StrokeStyle(dash: [6])))
            .overlay(FileDrop { model.add($0) })

        List(model.frames, selection: $selection) { frame in
            HStack {
                Text(frame.meta.originalFilename)
                Spacer()
                Text(Int64(frame.byteSize), format: .byteCount(style: .file)).foregroundStyle(.secondary)
            }
        }
        .frame(minHeight: 120)

        if let frame = model.frames.first(where: { $0.id == selection }), let image = model.image(for: frame) {
            Image(nsImage: image).resizable().scaledToFit().frame(maxHeight: 220)
        }

        Color.clear.frame(height: 0)
            .confirmationDialog("Move \(model.verified.count) checked original(s) to the Trash?", isPresented: $model.asksAboutTrash) {
                Button("Move to Trash") { model.moveOriginalsToTrash() }
                Button("Keep originals", role: .cancel) {}
            } message: {
                Text("Each encrypted copy was opened and matches its original.")
            }
    }
}
