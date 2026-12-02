import Foundation
import AppKit
import Carbon.HIToolbox

// MARK: - Keybinding Model

struct Keybinding: Codable, Equatable {
    var keycode: Int
    var modifiers: [String]

    static let defaultModifiers = ["control", "command"]

    // Convert modifier strings to CGEventFlags
    var cgEventFlags: UInt64 {
        var flags: UInt64 = 0
        for mod in modifiers {
            switch mod.lowercased() {
            case "control", "ctrl": flags |= UInt64(CGEventFlags.maskControl.rawValue)
            case "command", "cmd": flags |= UInt64(CGEventFlags.maskCommand.rawValue)
            case "option", "alt": flags |= UInt64(CGEventFlags.maskAlternate.rawValue)
            case "shift": flags |= UInt64(CGEventFlags.maskShift.rawValue)
            default: break
            }
        }
        return flags
    }

    // Convert modifier strings to NSEvent modifier flags
    var nsEventModifiers: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        for mod in modifiers {
            switch mod.lowercased() {
            case "control", "ctrl": flags.insert(.control)
            case "command", "cmd": flags.insert(.command)
            case "option", "alt": flags.insert(.option)
            case "shift": flags.insert(.shift)
            default: break
            }
        }
        return flags
    }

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
            default: return nil
            }
        }
    }

    // Human-readable display string
    var displayString: String {
        (modifierSymbols + [keycodeName]).joined(separator: "+")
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
    case split = "split"
    case hide = "hide"
    case fullscreen = "fullscreen"
    case undo = "undo"
    case redo = "redo"

    var displayName: String {
        switch self {
        case .resizeLeft: return "Resize Left"
        case .resizeRight: return "Resize Right"
        case .split: return "Split Windows"
        case .hide: return "Hide Window"
        case .fullscreen: return "Fullscreen"
        case .undo: return "Undo"
        case .redo: return "Redo"
        }
    }

    var icon: String {
        switch self {
        case .resizeLeft: return "rectangle.lefthalf.filled"
        case .resizeRight: return "rectangle.righthalf.filled"
        case .split: return "rectangle.split.2x1"
        case .hide: return "eye.slash"
        case .fullscreen: return "rectangle.fill"
        case .undo: return "arrow.uturn.backward"
        case .redo: return "arrow.uturn.forward"
        }
    }

    var defaultKeybinding: Keybinding {
        switch self {
        case .resizeLeft: return Keybinding(keycode: kVK_LeftArrow, modifiers: ["control", "command"])
        case .resizeRight: return Keybinding(keycode: kVK_RightArrow, modifiers: ["control", "command"])
        case .split: return Keybinding(keycode: kVK_UpArrow, modifiers: ["control", "command"])
        case .hide: return Keybinding(keycode: kVK_DownArrow, modifiers: ["control", "command"])
        case .fullscreen: return Keybinding(keycode: kVK_Return, modifiers: ["control", "command"])
        case .undo: return Keybinding(keycode: kVK_ANSI_Comma, modifiers: ["control", "command"])   // the < key
        case .redo: return Keybinding(keycode: kVK_ANSI_Period, modifiers: ["control", "command"])  // the > key
        }
    }
}

// MARK: - Window Picker

struct WindowPickerConfig: Codable, Equatable {
    var enabled: Bool? = nil
    var modifiers: [String]? = nil  // default: control + option + command
    var style: String? = nil        // "carousel" (default) or "list"
    var previews: Bool? = nil       // carousel window previews, default on

    static let defaultModifiers = ["control", "option", "command"]
}

// MARK: - Config Container

struct KeybindingConfigData: Codable {
    var keybindings: [String: Keybinding]
    var windowPicker: WindowPickerConfig?

    static var defaults: KeybindingConfigData {
        var bindings: [String: Keybinding] = [:]
        for action in KeybindingAction.allCases {
            bindings[action.rawValue] = action.defaultKeybinding
        }
        return KeybindingConfigData(keybindings: bindings)
    }

    func binding(for action: KeybindingAction) -> Keybinding {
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

    mutating func setBinding(_ binding: Keybinding, for action: KeybindingAction) {
        keybindings[action.rawValue] = binding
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
        config = Self.loadConfig(from: configFile) ?? .defaults
    }

    private static func loadConfig(from url: URL) -> KeybindingConfigData? {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }

        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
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
            let data = try encoder.encode(config)
            try data.write(to: configFile, options: .atomic)

            print("Config saved to: \(configFile.path)")
        } catch {
            print("Failed to save config: \(error)")
        }
    }

    func resetToDefaults() {
        config = .defaults
    }

    var windowPickerEnabled: Bool {
        get { config.windowPicker?.enabled ?? true }
        set {
            var picker = config.windowPicker ?? WindowPickerConfig()
            picker.enabled = newValue
            config.windowPicker = picker
        }
    }

    // "carousel": arrows + Return. "list": numbered list, 1-9.
    var windowPickerStyle: String {
        get { config.windowPicker?.style ?? "carousel" }
        set {
            var picker = config.windowPicker ?? WindowPickerConfig()
            picker.style = newValue
            config.windowPicker = picker
        }
    }

    var windowPickerPreviews: Bool {
        get { config.windowPicker?.previews ?? true }
        set {
            var picker = config.windowPicker ?? WindowPickerConfig()
            picker.previews = newValue
            config.windowPicker = picker
        }
    }

    // e.g. "^ Opt Cmd"
    var windowPickerShortcut: String {
        let mods = config.windowPicker?.modifiers ?? WindowPickerConfig.defaultModifiers
        return Keybinding(keycode: -1, modifiers: mods).modifierSymbols.joined(separator: " ")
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
