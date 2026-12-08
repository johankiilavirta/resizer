import Foundation
import AppKit
import Carbon.HIToolbox

struct Keybinding: Codable, Equatable {
    static let modifierChordKeycode = -1
    static let leftShiftMask = UInt64(NX_DEVICELSHIFTKEYMASK)
    static let rightShiftMask = UInt64(NX_DEVICERSHIFTKEYMASK)

    var keycode: Int
    var modifiers: [String]
    var enabled: Bool? = nil

    private static let modifierInfo: [String: (flags: UInt64, cap: String)] = {
        let control = CGEventFlags.maskControl.rawValue
        let option = CGEventFlags.maskAlternate.rawValue
        let command = CGEventFlags.maskCommand.rawValue
        let shift = CGEventFlags.maskShift.rawValue
        return [
            "control": (control, "^"),
            "ctrl": (control, "^"),
            "option": (option, "Opt"),
            "alt": (option, "Opt"),
            "command": (command, "Cmd"),
            "cmd": (command, "Cmd"),
            "shift": (shift, "Shift"),
            "leftshift": (shift | leftShiftMask, "L Shift"),
            "rightshift": (shift | rightShiftMask, "R Shift"),
        ]
    }()

    var cgEventFlags: UInt64 {
        modifiers.reduce(0) { $0 | (Self.modifierInfo[$1.lowercased()]?.flags ?? 0) }
    }

    func isSameShortcut(as other: Keybinding) -> Bool {
        keycode == other.keycode && cgEventFlags == other.cgEventFlags
    }

    private var isAngleKey: Bool {
        keycode == kVK_ANSI_Comma || keycode == kVK_ANSI_Period
    }

    private var shiftInKey: Bool {
        isAngleKey && modifiers.contains { $0.lowercased() == "shift" }
    }

    var keyCaps: [String] {
        let mods = modifiers.compactMap { mod -> String? in
            let lower = mod.lowercased()
            if lower == "shift" && shiftInKey { return nil }
            return Self.modifierInfo[lower]?.cap
        }
        return mods + (keycode >= 0 ? [keyName] : [])
    }

    private static let namedKeys: [Int: String] = [
        kVK_LeftArrow: "Left", kVK_RightArrow: "Right", kVK_UpArrow: "Up", kVK_DownArrow: "Down",
        kVK_Return: "Enter", kVK_Space: "Space", kVK_Tab: "Tab", kVK_Delete: "Delete", kVK_Escape: "Esc",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
    ]

    private var keyName: String {
        if let name = Self.namedKeys[keycode] { return name }
        let plain = Self.typed(by: keycode, shift: false) ?? "Key \(keycode)"
        guard isAngleKey, let shifted = Self.typed(by: keycode, shift: true) else { return plain }
        return shiftInKey ? shifted : "\(plain) \(shifted)"
    }

    private static func typed(by keycode: Int, shift: Bool) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let layout = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        let data = Unmanaged<CFData>.fromOpaque(layout).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = data.withUnsafeBytes { bytes -> OSStatus in
            guard let layoutPtr = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else {
                return OSStatus(paramErr)
            }
            return UCKeyTranslate(
                layoutPtr,
                UInt16(keycode),
                UInt16(kUCKeyActionDisplay),
                shift ? UInt32(shiftKey >> 8) : 0,
                UInt32(LMGetKbdType()),
                OptionBits(1 << kUCKeyTranslateNoDeadKeysBit),
                &deadKeys,
                chars.count,
                &length,
                &chars
            )
        }
        let text = String(utf16CodeUnits: chars, count: length).trimmingCharacters(in: .whitespacesAndNewlines)
        return status == noErr && !text.isEmpty ? text.uppercased() : nil
    }
}

enum KeybindingAction: String, CaseIterable {
    case resizeLeft, resizeRight, splitSideBySide, splitStacked, hide, unhide, hideAll, fullscreen, undo, redo
    case windowPicker, restoreSnapshot

    var isModifierChord: Bool {
        self == .windowPicker || self == .restoreSnapshot
    }

    var displayName: String { spec.name }
    var icon: String { spec.icon }
    var defaultKeybinding: Keybinding { Keybinding(keycode: spec.keycode, modifiers: spec.modifiers) }

    private var spec: (name: String, icon: String, keycode: Int, modifiers: [String]) {
        let ctrlCmd = ["control", "command"]
        switch self {
        case .resizeLeft: return ("Resize Left", "rectangle.lefthalf.filled", kVK_LeftArrow, ctrlCmd)
        case .resizeRight: return ("Resize Right", "rectangle.righthalf.filled", kVK_RightArrow, ctrlCmd)
        case .splitSideBySide: return ("Split Side by Side", "rectangle.split.2x1", kVK_ANSI_Slash, ctrlCmd)
        case .splitStacked: return ("Split Top / Bottom", "rectangle.split.1x2", kVK_ANSI_Minus, ctrlCmd)
        case .hide: return ("Hide Window", "eye.slash", kVK_DownArrow, ctrlCmd)
        case .unhide: return ("Unhide", "eye", kVK_UpArrow, ctrlCmd)
        case .hideAll: return ("Hide All", "eye.slash.circle", kVK_ANSI_Z, ["control", "option"])
        case .fullscreen: return ("Fullscreen", "rectangle.fill", kVK_Return, ctrlCmd)
        case .undo: return ("Undo", "arrow.uturn.backward", kVK_ANSI_Comma, ctrlCmd)
        case .redo: return ("Redo", "arrow.uturn.forward", kVK_ANSI_Period, ctrlCmd)
        case .windowPicker: return ("Window Picker", "rectangle.stack", Keybinding.modifierChordKeycode, ["control", "option", "command"])
        case .restoreSnapshot: return ("Snapshot", "rectangle.on.rectangle", Keybinding.modifierChordKeycode, ["control", "option", "leftShift"])
        }
    }
}

struct WindowPickerConfig: Codable, Equatable {
    var enabled: Bool? = nil
    var modifiers: [String]? = nil
}

struct Snapshot: Codable, Equatable {
    var id = UUID().uuidString
    var name: String
    var takenAt: Date
    var windows: [SnapshotWindow]
}

struct SnapshotWindow: Codable, Equatable {
    var app: String
    var appName: String
    var title: String
    var frame: SnapshotRect
    var display: String
    var displayFrame: SnapshotRect
}

struct SnapshotRect: Codable, Equatable {
    var x, y, width, height: Double
}

struct KeybindingConfigData: Codable {
    var keybindings: [String: Keybinding]
    var windowPicker: WindowPickerConfig?
    var snapshots: [Snapshot]?

    static var defaults: KeybindingConfigData {
        var bindings: [String: Keybinding] = [:]
        for action in KeybindingAction.allCases where action != .windowPicker {
            bindings[action.rawValue] = action.defaultKeybinding
        }
        return KeybindingConfigData(keybindings: bindings)
    }

    func binding(for action: KeybindingAction) -> Keybinding {
        if action == .windowPicker {
            return Keybinding(
                keycode: Keybinding.modifierChordKeycode,
                modifiers: windowPicker?.modifiers ?? action.defaultKeybinding.modifiers,
                enabled: windowPicker?.enabled
            )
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

    func action(using binding: Keybinding, otherThan action: KeybindingAction) -> KeybindingAction? {
        KeybindingAction.allCases.first { $0 != action && self.binding(for: $0).isSameShortcut(as: binding) }
    }
}

final class KeybindingConfigManager: ObservableObject {
    static let shared = KeybindingConfigManager()

    @Published var config: KeybindingConfigData {
        didSet { save() }
    }

    private let configFile = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/windowresizer/config.json")

    init() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        config = (try? Data(contentsOf: configFile))
            .flatMap { try? decoder.decode(KeybindingConfigData.self, from: $0) }
            ?? .defaults
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try? FileManager.default.createDirectory(at: configFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encoder.encode(config).write(to: configFile, options: .atomic)
    }

    func resetToDefaults() {
        var defaults = KeybindingConfigData.defaults
        defaults.snapshots = config.snapshots
        config = defaults
    }

    var snapshot: Snapshot? { config.snapshots?.first }

    func takeSnapshot() -> Bool {
        guard let json = WindowResizerServiceCaptureSnapshot() else { return false }
        defer { free(json) }
        guard let windows = try? JSONDecoder().decode([SnapshotWindow].self, from: Data(String(cString: json).utf8)),
              !windows.isEmpty else {
            return false
        }
        config.snapshots = [Snapshot(name: "Snapshot 1", takenAt: Date(), windows: windows)]
        return true
    }
}
