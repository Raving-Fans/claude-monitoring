import Carbon
import Foundation

/// Globaler Hotkey ueber Carbon, braucht keine Bedienungshilfen-Freigabe.
final class HotKey {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let callback: () -> Void

    init?(spec: String, callback: @escaping () -> Void) {
        guard let (code, mods) = HotKey.parse(spec) else { return nil }
        self.callback = callback
        var eventSpec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, _, userData -> OSStatus in
            guard let userData = userData else { return noErr }
            let hk = Unmanaged<HotKey>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async { hk.callback() }
            return noErr
        }, 1, &eventSpec, me, &handler)
        let id = EventHotKeyID(signature: 0x5244_4B31, id: 1)
        let status = RegisterEventHotKey(code, mods, id, GetApplicationEventTarget(), 0, &ref)
        if status != noErr { return nil }
    }

    deinit {
        if let r = ref { UnregisterEventHotKey(r) }
        if let h = handler { RemoveEventHandler(h) }
    }

    /// "ctrl+alt+space", "cmd+shift+k", "alt+space"
    static func parse(_ spec: String) -> (UInt32, UInt32)? {
        var mods: UInt32 = 0
        var key: UInt32?
        for part in spec.lowercased().split(separator: "+").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            switch part {
            case "ctrl", "control", "^": mods |= UInt32(controlKey)
            case "alt", "option", "opt", "⌥": mods |= UInt32(optionKey)
            case "cmd", "command", "⌘": mods |= UInt32(cmdKey)
            case "shift", "⇧": mods |= UInt32(shiftKey)
            default: key = keyCode(part)
            }
        }
        guard let k = key else { return nil }
        return (k, mods)
    }

    static func keyCode(_ name: String) -> UInt32? {
        let map: [String: UInt32] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
            "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "9": 25, "7": 26,
            "8": 28, "0": 29, "o": 31, "u": 32, "i": 34, "p": 35, "return": 36, "enter": 36, "l": 37, "j": 38, "k": 40,
            "n": 45, "m": 46, "tab": 48, "space": 49, "esc": 53, "escape": 53, "f1": 122, "f2": 120, "f3": 99, "f4": 118,
            "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
        ]
        return map[name]
    }

    static func pretty(_ spec: String) -> String {
        spec.lowercased().split(separator: "+").map { p -> String in
            switch p.trimmingCharacters(in: .whitespaces) {
            case "ctrl", "control": return "⌃"
            case "alt", "option", "opt": return "⌥"
            case "cmd", "command": return "⌘"
            case "shift": return "⇧"
            case "space": return "Space"
            case "return", "enter": return "↩"
            default: return String(p).uppercased()
            }
        }.joined()
    }
}
