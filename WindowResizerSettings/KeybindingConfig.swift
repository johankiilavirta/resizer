import Foundation
import AppKit
import Carbon.HIToolbox

// MARK: - Keybinding Model

struct Keybinding: Codable, Equatable {
    var keycode: Int          // -1 for a modifiers-only chord (the window picker)
    var modifiers: [String]
    var enabled: Bool? = nil  // nil = on; saved only when it's turned off

    // Convert modifier strings to CGEventFlags
    var cgEventFlags: UInt64 {
        var flags: UInt64 = 0
        for mod in modifiers {
            switch mod.lowercased() {
            case "control", "ctrl": flags |= UInt64(CGEventFlags.maskControl.rawValue)
            case "command", "cmd": flags |= UInt64(CGEventFlags.maskCommand.rawValue)
            case "option", "alt": flags |= UInt64(CGEventFlags.maskAlternate.rawValue)
            case "shift": flags |= UInt64(CGEventFlags.maskShift.rawValue)
            case "leftshift": flags |= UInt64(CGEventFlags.maskShift.rawValue) | Self.leftShiftBit
            case "rightshift": flags |= UInt64(CGEventFlags.maskShift.rawValue) | Self.rightShiftBit
            default: break
            }
        }
        return flags
    }

    // Which Shift key, as device-dependent bits of the modifier flags
    // (NX_DEVICELSHIFTKEYMASK / NX_DEVICERSHIFTKEYMASK), same in NSEvent and CGEvent.
    static let leftShiftBit: UInt64 = 0x2
    static let rightShiftBit: UInt64 = 0x4

    // Same key and same modifiers, regardless of the order they're listed in
    func isSameShortcut(as other: Keybinding) -> Bool {
        keycode == other.keycode && cgEventFlags == other.cgEventFlags
    }

    // Shift + , / . is shown as < / > instead of a separate Shift
    var shiftShownAsSymbol: Bool {
        modifiers.contains { $0.lowercased() == "shift" } &&
            (keycode == kVK_ANSI_Comma || keycode == kVK_ANSI_Period)
    }

    // Modifier symbols to show, in order
    var modifierSymbols: [String] {
        modifiers.compactMap { mod in
            switch mod.lowercased() {
            case "control", "ctrl": return "^"
            case "command", "cmd": return "Cmd"
            case "option", "alt": return "Opt"
            case "shift": return shiftShownAsSymbol ? nil : "Shift"
            case "leftshift": return "L Shift"
            case "rightshift": return "R Shift"
            default: return nil
            }
        }
    }

    // The key caps to show: modifiers, then the key (none for a modifiers-only chord)
    var keyCaps: [String] {
        modifierSymbols + (keycode >= 0 ? [keycodeName] : [])
    }

    // Get key name from keycode
    var keycodeName: String {
        switch keycode {
        case kVK_LeftArrow: return "Left"
        case kVK_RightArrow: return "Right"
        case kVK_UpArrow: return "Up"
        case kVK_DownArrow: return "Down"
        case kVK_Return: return "Enter"
        case kVK_Space: return "Space"
        case kVK_Tab: return "Tab"
        case kVK_Delete: return "Delete"
        case kVK_Escape: return "Esc"
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Comma: return shiftShownAsSymbol ? "<" : ", <"
        case kVK_ANSI_Period: return shiftShownAsSymbol ? ">" : ". >"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_Grave: return "`"
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        default: return "Key \(keycode)"
        }
    }
}

// MARK: - Action Types

enum KeybindingAction: String, CaseIterable, Codable {
    case resizeLeft = "resizeLeft"
    case resizeRight = "resizeRight"
    case splitSideBySide = "splitSideBySide"
    case splitStacked = "splitStacked"
    case hide = "hide"
    case unhide = "unhide"
    case fullscreen = "fullscreen"
    case undo = "undo"
    case redo = "redo"
    case windowPicker = "windowPicker"
    case restoreSnapshot = "restoreSnapshot"

    // Modifiers alone, no key: the picker opens when they're pressed, the
    // snapshot is restored when they're let go.
    var isModifierChord: Bool { self == .windowPicker || self == .restoreSnapshot }

    var displayName: String {
        switch self {
        case .resizeLeft: return "Resize Left"
        case .resizeRight: return "Resize Right"
        case .splitSideBySide: return "Split Side by Side"
        case .splitStacked: return "Split Top / Bottom"
        case .hide: return "Hide Window"
        case .unhide: return "Unhide"
        case .fullscreen: return "Fullscreen"
        case .undo: return "Undo"
        case .redo: return "Redo"
        case .windowPicker: return "Window Picker"
        case .restoreSnapshot: return "Snapshot"
        }
    }

    var icon: String {
        switch self {
        case .resizeLeft: return "rectangle.lefthalf.filled"
        case .resizeRight: return "rectangle.righthalf.filled"
        case .splitSideBySide: return "rectangle.split.2x1"
        case .splitStacked: return "rectangle.split.1x2"
        case .hide: return "eye.slash"
        case .unhide: return "eye"
        case .fullscreen: return "rectangle.fill"
        case .undo: return "arrow.uturn.backward"
        case .redo: return "arrow.uturn.forward"
        case .windowPicker: return "rectangle.stack"
        case .restoreSnapshot: return "rectangle.on.rectangle"
        }
    }

    var defaultKeybinding: Keybinding {
        switch self {
        case .resizeLeft: return Keybinding(keycode: kVK_LeftArrow, modifiers: ["control", "command"])
        case .resizeRight: return Keybinding(keycode: kVK_RightArrow, modifiers: ["control", "command"])
        case .splitSideBySide: return Keybinding(keycode: kVK_ANSI_Slash, modifiers: ["control", "command"])
        case .splitStacked: return Keybinding(keycode: kVK_ANSI_Minus, modifiers: ["control", "command"])
        case .hide: return Keybinding(keycode: kVK_DownArrow, modifiers: ["control", "command"])
        case .unhide: return Keybinding(keycode: kVK_UpArrow, modifiers: ["control", "command"])
        case .fullscreen: return Keybinding(keycode: kVK_Return, modifiers: ["control", "command"])
        case .undo: return Keybinding(keycode: kVK_ANSI_Comma, modifiers: ["control", "command"])   // the < key
        case .redo: return Keybinding(keycode: kVK_ANSI_Period, modifiers: ["control", "command"])  // the > key
        case .windowPicker: return Keybinding(keycode: -1, modifiers: ["control", "option", "command"])
        case .restoreSnapshot: return Keybinding(keycode: -1, modifiers: ["control", "option", "leftShift"])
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
        if let binding = keybindings[action.rawValue] {
            return binding
        }
        // Configs from before redo existed: redo = the . key with your undo's
        // modifiers (matches what the background service does).
        if action == .redo, let undo = keybindings[KeybindingAction.undo.rawValue] {
            return Keybinding(keycode: kVK_ANSI_Period, modifiers: undo.modifiers)
        }
        return action.defaultKeybinding
    }

    // Configs from before the two splits: "split" (Up) brought back what Hide
    // hid, so its shortcut becomes Unhide's, and the splits get / and - with
    // the same modifiers. True if it changed anything.
    mutating func migrateSplit() -> Bool {
        guard let old = keybindings.removeValue(forKey: "split") else { return false }
        if keybindings[KeybindingAction.unhide.rawValue] == nil {
            keybindings[KeybindingAction.unhide.rawValue] = old
        }
        for action in [KeybindingAction.splitSideBySide, .splitStacked] where keybindings[action.rawValue] == nil {
            keybindings[action.rawValue] = Keybinding(keycode: action.defaultKeybinding.keycode, modifiers: old.modifiers)
        }
        return true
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
}

// MARK: - Config Manager

class KeybindingConfigManager: ObservableObject {
    static let shared = KeybindingConfigManager()

    @Published var config: KeybindingConfigData {
        didSet {
            saveConfig()
        }
    }

    private let configDirectory: URL
    private let configFile: URL

    init() {
        // Use ~/.config/windowresizer/config.json
        let homeDir = FileManager.default.homeDirectoryForCurrentUser
        configDirectory = homeDir.appendingPathComponent(".config/windowresizer")
        configFile = configDirectory.appendingPathComponent("config.json")

        // Load existing config or use defaults
        var loaded = Self.loadConfig(from: configFile) ?? .defaults
        let migrated = loaded.migrateSplit()
        config = loaded
        if migrated { saveConfig() }
    }

    private static func loadConfig(from url: URL) -> KeybindingConfigData? {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }

        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(KeybindingConfigData.self, from: data)
        } catch {
            print("Failed to load config: \(error)")
            return nil
        }
    }

    private func saveConfig() {
        do {
            // Ensure directory exists
            try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(config)
            try data.write(to: configFile, options: .atomic)

            print("Config saved to: \(configFile.path)")
        } catch {
            print("Failed to save config: \(error)")
        }
    }

    // Shortcuts only; the snapshot stays.
    func resetToDefaults() {
        var defaults = KeybindingConfigData.defaults
        defaults.snapshots = config.snapshots
        config = defaults
    }

    var snapshot: Snapshot? { config.snapshots?.first }

    // Save where the windows on screen are now. False if there are none.
    @discardableResult
    func takeSnapshot() -> Bool {
        guard let json = WindowResizerServiceCaptureSnapshot() else { return false }
        defer { free(json) }
        guard let windows = try? JSONDecoder().decode([SnapshotWindow].self, from: Data(String(cString: json).utf8)),
              !windows.isEmpty else { return false }
        config.snapshots = [Snapshot(name: "Snapshot 1", takenAt: Date(), windows: windows)]
        return true
    }

    func isEnabled(_ action: KeybindingAction) -> Bool {
        config.isEnabled(action)
    }

    func setEnabled(_ enabled: Bool, for action: KeybindingAction) {
        config.setEnabled(enabled, for: action)
    }

    func binding(for action: KeybindingAction) -> Keybinding {
        return config.binding(for: action)
    }

    func setBinding(_ binding: Keybinding, for action: KeybindingAction) {
        config.setBinding(binding, for: action)
    }

    // Another action that already uses this shortcut, if any
    func action(using binding: Keybinding, otherThan action: KeybindingAction) -> KeybindingAction? {
        KeybindingAction.allCases.first { $0 != action && config.binding(for: $0).isSameShortcut(as: binding) }
    }
}
