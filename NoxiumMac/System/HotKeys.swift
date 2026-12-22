import AppKit
import Carbon.HIToolbox

/// Control-Option shortcuts that work from any app. `RegisterEventHotKey` hears only these exact
/// combinations, so no permission is needed and no other keystroke is seen.
@MainActor
final class HotKeys: ObservableObject {
    enum Key: UInt32, CaseIterable { case lock = 1, sealCopied, quickOpen }

    static let shared = HotKeys()
    var onPress: ((Key) -> Void)?
    /// Shortcuts another app already holds.
    @Published private(set) var unavailable: Set<Key> = []

    private var refs: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private static let signature: OSType = 0x4E4F_5849 // 'NOXI'

    static let codes: [String: Int] = [
        "A": kVK_ANSI_A, "B": kVK_ANSI_B, "C": kVK_ANSI_C, "D": kVK_ANSI_D, "E": kVK_ANSI_E, "F": kVK_ANSI_F, "G": kVK_ANSI_G,
        "H": kVK_ANSI_H, "I": kVK_ANSI_I, "J": kVK_ANSI_J, "K": kVK_ANSI_K, "L": kVK_ANSI_L, "M": kVK_ANSI_M, "N": kVK_ANSI_N,
        "O": kVK_ANSI_O, "P": kVK_ANSI_P, "Q": kVK_ANSI_Q, "R": kVK_ANSI_R, "S": kVK_ANSI_S, "T": kVK_ANSI_T, "U": kVK_ANSI_U,
        "W": kVK_ANSI_W, "X": kVK_ANSI_X, "Y": kVK_ANSI_Y, "Z": kVK_ANSI_Z, "V": kVK_ANSI_V, "Space": kVK_Space,
    ]
    /// Letters offered for locking. V is taken by "Seal what I copied".
    static let lockLetters = codes.keys.filter { $0.count == 1 && $0 != "V" }.sorted()

    func register(_ keys: [Key: String]) {
        for ref in refs { UnregisterEventHotKey(ref) }
        refs = []
        var taken: Set<Key> = []
        installHandler()
        for (key, name) in keys {
            guard let code = Self.codes[name] else { continue }
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: key.rawValue)
            if RegisterEventHotKey(UInt32(code), UInt32(controlKey | optionKey), id, GetApplicationEventTarget(), 0, &ref) == noErr, let ref {
                refs.append(ref)
            } else {
                taken.insert(key)
            }
        }
        unavailable = taken
    }

    private func installHandler() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr, let key = Key(rawValue: id.id) else { return OSStatus(eventNotHandledErr) }
            DispatchQueue.main.async { MainActor.assumeIsolated { HotKeys.shared.onPress?(key) } }
            return noErr
        }, 1, &spec, nil, &handler)
    }
}
