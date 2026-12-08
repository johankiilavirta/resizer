import Foundation
import AppKit
import Carbon.HIToolbox

// MARK: - Keybinding Model

struct Keybinding: Codable, Equatable {
    var keycode: Int          // -1 for a modifiers-only chord (window picker, snapshot)
    var modifiers: [String]
    var enabled: Bool? = nil  // nil = on; saved only when it's turned off

    // Which Shift key, as device-dependent bits of the modifier flags
    // (NX_DEVICELSHIFTKEYMASK / NX_DEVICERSHIFTKEYMASK), same in NSEvent and CGEvent.
    static let leftShiftBit: UInt64 = 0x2
    static let rightShiftBit: UInt64 = 0x4

    // Each modifier name: its CGEventFlags bits and its key cap.
    private static let modifierInfo: [String: (flags: UInt64, cap: String)] = {
        let control = CGEventFlags.maskControl.rawValue, option = CGEventFlags.maskAlternate.rawValue
        let command = CGEventFlags.maskCommand.rawValue, shift = CGEventFlags.maskShift.rawValue
        return ["control": (control, "^"), "ctrl": (control, "^"), "option": (option, "Opt"), "alt": (option, "Opt"),
                "command": (command, "Cmd"), "cmd": (command, "Cmd"), "shift": (shift, "Shift"),
                "leftshift": (shift | leftShiftBit, "L Shift"), "rightshift": (shift | rightShiftBit, "R Shift")]
    }()

    var cgEventFlags: UInt64 {
        modifiers.reduce(0) { $0 | (Self.modifierInfo[$1.lowercased()]?.flags ?? 0) }
    }

    // Same key and same modifiers, regardless of the order they're listed in
    func isSameShortcut(as other: Keybinding) -> Bool {
        keycode == other.keycode && cgEventFlags == other.cgEventFlags
    }

    // , and . are the < and > keys: Shift + , shows as < instead of a separate Shift
    private var isAngleKey: Bool { keycode == kVK_ANSI_Comma || keycode == kVK_ANSI_Period }
    private var shiftInKey: Bool { isAngleKey && modifiers.contains { $0.lowercased() == "shift" } }

    // The key caps to show: modifiers, then the key (none for a modifiers-only chord)
    var keyCaps: [String] {
        let mods = modifiers.compactMap { mod -> String? in
            mod.lowercased() == "shift" && shiftInKey ? nil : Self.modifierInfo[mod.lowercased()]?.cap
        }
        return mods + (keycode >= 0 ? [keyName] : [])
    }

    private static let namedKeys: [Int: String] = [
        kVK_LeftArrow: "Left", kVK_RightArrow: "Right", kVK_UpArrow: "Up", kVK_DownArrow: "Down",
        kVK_Return: "Enter", kVK_Space: "Space", kVK_Tab: "Tab", kVK_Delete: "Delete", kVK_Escape: "Esc",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
    ]

    // What the key types on the current keyboard layout, e.g. "A" or "/".
    private var keyName: String {
        if let name = Self.namedKeys[keycode] { return name }
        let plain = Self.typed(by: keycode, shift: false) ?? "Key \(keycode)"
        guard isAngleKey, let shifted = Self.typed(by: keycode, shift: true) else { return plain }
        return shiftInKey ? shifted : "\(plain) \(shifted)"
    }

    private static func typed(by keycode: Int, shift: Bool) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let layout = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(layout).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = data.withUnsafeBytes { bytes in
            UCKeyTranslate(bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress!, UInt16(keycode),
                           UInt16(kUCKeyActionDisplay), shift ? UInt32(shiftKey >> 8) : 0, UInt32(LMGetKbdType()),
                           OptionBits(1 << kUCKeyTranslateNoDeadKeysBit), &deadKeys, chars.count, &length, &chars)
        }
        let text = String(utf16CodeUnits: chars, count: length).trimmingCharacters(in: .whitespacesAndNewlines)
        return status == noErr && !text.isEmpty ? text.uppercased() : nil
    }
}

// MARK: - Action Types

enum KeybindingAction: String, CaseIterable {
    case resizeLeft, resizeRight, splitSideBySide, splitStacked, hide, unhide, hideAll, fullscreen, undo, redo
    case windowPicker, restoreSnapshot

    // Modifiers alone, no key: the picker opens when they're pressed, the
    // snapshot is restored when they're let go.
    var isModifierChord: Bool { self == .windowPicker || self == .restoreSnapshot }

    var displayName: String { spec.name }
    var icon: String { spec.icon }
    var defaultKeybinding: Keybinding { Keybinding(keycode: spec.keycode, modifiers: spec.modifiers) }

    private var spec: (name: String, icon: String, keycode: Int, modifiers: [String]) {
        let mods = ["control", "command"]
        switch self {
        case .resizeLeft: return ("Resize Left", "rectangle.lefthalf.filled", kVK_LeftArrow, mods)
        case .resizeRight: return ("Resize Right", "rectangle.righthalf.filled", kVK_RightArrow, mods)
        case .splitSideBySide: return ("Split Side by Side", "rectangle.split.2x1", kVK_ANSI_Slash, mods)
        case .splitStacked: return ("Split Top / Bottom", "rectangle.split.1x2", kVK_ANSI_Minus, mods)
        case .hide: return ("Hide Window", "eye.slash", kVK_DownArrow, mods)
        case .unhide: return ("Unhide", "eye", kVK_UpArrow, mods)
        case .hideAll: return ("Hide All", "eye.slash.circle", kVK_ANSI_Z, ["control", "option"])
        case .fullscreen: return ("Fullscreen", "rectangle.fill", kVK_Return, mods)
        case .undo: return ("Undo", "arrow.uturn.backward", kVK_ANSI_Comma, mods)  // the < key
        case .redo: return ("Redo", "arrow.uturn.forward", kVK_ANSI_Period, mods)  // the > key
        case .windowPicker: return ("Window Picker", "rectangle.stack", -1, ["control", "option", "command"])
        case .restoreSnapshot: return ("Snapshot", "rectangle.on.rectangle", -1, ["control", "option", "leftShift"])
        }
    }
}

// MARK: - Window Picker

// Saved as "windowPicker": {"enabled": ..., "modifiers": [...]}, apart from
// the key shortcuts, since it has no key.
struct WindowPickerConfig: Codable, Equatable {
    var enabled: Bool? = nil
    var modifiers: [String]? = nil  // default: control + option + command
}

// MARK: - Snapshots

// Where the windows on screen were. Taken by the shortcut service
// (WindowResizerServiceCaptureSnapshot), which also restores it.
struct Snapshot: Codable, Equatable {
    var id = UUID().uuidString
    var name: String
    var takenAt: Date
    var windows: [SnapshotWindow]  // front to back
}

struct SnapshotWindow: Codable, Equatable {
    var app: String      // bundle ID
    var appName: String
    var title: String
    var frame: SnapshotRect
    var display: String  // display UUID
    var displayFrame: SnapshotRect
}

struct SnapshotRect: Codable, Equatable {
    var x, y, width, height: Double
}

// MARK: - Config Container

struct KeybindingConfigData: Codable {
    var keybindings: [String: Keybinding]
    var windowPicker: WindowPickerConfig?
    var snapshots: [Snapshot]?  // only the first is used for now

    static var defaults: KeybindingConfigData {
        var bindings: [String: Keybinding] = [:]
        for action in KeybindingAction.allCases where action != .windowPicker {
            bindings[action.rawValue] = action.defaultKeybinding
        }
        return KeybindingConfigData(keybindings: bindings)
    }

    func binding(for action: KeybindingAction) -> Keybinding {
        if action == .windowPicker {
            return Keybinding(keycode: -1,
                              modifiers: windowPicker?.modifiers ?? action.defaultKeybinding.modifiers,
                              enabled: windowPicker?.enabled)
        }
        return keybindings[action.rawValue] ?? action.defaultKeybinding
    }

    mutating func setBinding(_ binding: Keybinding, for action: KeybindingAction) {
        if action == .windowPicker {
            windowPicker = WindowPickerConfig(enabled: binding.enabled, modifiers: binding.modifiers)
        } else {
            keybindings[action.rawValue] = binding
        }
    }

    func isEnabled(_ action: KeybindingAction) -> Bool {
        binding(for: action).enabled ?? true
    }

    mutating func setEnabled(_ enabled: Bool, for action: KeybindingAction) {
        var b = binding(for: action)
        b.enabled = enabled ? nil : false
        setBinding(b, for: action)
    }

    // Another action that already uses this shortcut, if any
    func action(using binding: Keybinding, otherThan action: KeybindingAction) -> KeybindingAction? {
        KeybindingAction.allCases.first { $0 != action && self.binding(for: $0).isSameShortcut(as: binding) }
    }
}

// MARK: - Config Manager

// Owns ~/.config/windowresizer/config.json: every change to `config` is saved,
// and the shortcut service reloads it.
class KeybindingConfigManager: ObservableObject {
    static let shared = KeybindingConfigManager()

    @Published var config: KeybindingConfigData {
        didSet { save() }
    }

    private let configFile = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/windowresizer/config.json")

    init() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        config = (try? Data(contentsOf: configFile)).flatMap { try? decoder.decode(KeybindingConfigData.self, from: $0) }
            ?? .defaults
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try? FileManager.default.createDirectory(at: configFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encoder.encode(config).write(to: configFile, options: .atomic)
    }

    // Shortcuts only; the snapshot stays.
    func resetToDefaults() {
        var defaults = KeybindingConfigData.defaults
        defaults.snapshots = config.snapshots
        config = defaults
    }

    var snapshot: Snapshot? { config.snapshots?.first }

    // Save where the windows on screen are now. False if there are none.
    func takeSnapshot() -> Bool {
        guard let json = WindowResizerServiceCaptureSnapshot() else { return false }
        defer { free(json) }
        guard let windows = try? JSONDecoder().decode([SnapshotWindow].self, from: Data(String(cString: json).utf8)),
              !windows.isEmpty else { return false }
        config.snapshots = [Snapshot(name: "Snapshot 1", takenAt: Date(), windows: windows)]
        return true
    }
}
