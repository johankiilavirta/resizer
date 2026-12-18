import Foundation
import AppKit
import Carbon.HIToolbox

struct Keybinding: Codable, Equatable {
    static let modifierChordKeycode = -1
    static let modifierMask: UInt64 =
        CGEventFlags.maskControl.rawValue |
        CGEventFlags.maskCommand.rawValue |
        CGEventFlags.maskAlternate.rawValue |
        CGEventFlags.maskShift.rawValue
    static let leftShiftMask = UInt64(NX_DEVICELSHIFTKEYMASK)
    static let rightShiftMask = UInt64(NX_DEVICERSHIFTKEYMASK)
    static let shiftSideMask = leftShiftMask | rightShiftMask

    var keycode: Int
    var modifiers: [String]
    var enabled: Bool?

    private static let modifierInfo: [String: (flags: UInt64, cap: String)] = {
        let control = CGEventFlags.maskControl.rawValue
        let option = CGEventFlags.maskAlternate.rawValue
        let command = CGEventFlags.maskCommand.rawValue
        let shift = CGEventFlags.maskShift.rawValue
        return [
            "control": (control, "⌃"),
            "ctrl": (control, "⌃"),
            "option": (option, "⌥"),
            "alt": (option, "⌥"),
            "command": (command, "⌘"),
            "cmd": (command, "⌘"),
            "shift": (shift, "⇧"),
            "leftshift": (shift | leftShiftMask, "L⇧"),
            "rightshift": (shift | rightShiftMask, "R⇧"),
        ]
    }()

    static func parseModifierList(_ mods: [String]) -> UInt64 {
        mods.reduce(0) { $0 | (modifierInfo[$1.lowercased()]?.flags ?? 0) }
    }

    static func modifiersMatch(held: UInt64, wanted: UInt64) -> Bool {
        if (held & modifierMask) != (wanted & modifierMask) { return false }
        let side = wanted & shiftSideMask
        return side == 0 || (held & shiftSideMask) == side
    }

    var cgEventFlags: UInt64 {
        Self.parseModifierList(modifiers)
    }

    var isEnabled: Bool {
        enabled ?? true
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
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Return: "↩", kVK_Space: "Space", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_Escape: "⎋",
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

    static let executableActions: [KeybindingAction] = allCases.filter { $0 != .windowPicker }

    var isModifierChord: Bool {
        self == .windowPicker || self == .restoreSnapshot
    }

    static let groups: [(title: String, actions: [KeybindingAction])] = [
        ("Snap", [.resizeLeft, .resizeRight, .splitSideBySide, .splitStacked, .fullscreen]),
        ("Hide", [.hide, .unhide, .hideAll]),
        ("History", [.undo, .redo]),
        ("Carousel", [.windowPicker, .restoreSnapshot]),
    ]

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
        case .hide: return ("Down / Hide", "arrow.down.square", kVK_DownArrow, ctrlCmd)
        case .unhide: return ("Up / Unhide", "arrow.up.square", kVK_UpArrow, ctrlCmd)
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
    var enabled: Bool?
    var modifiers: [String]?

    init(enabled: Bool? = nil, modifiers: [String]? = nil) {
        self.enabled = enabled
        self.modifiers = modifiers
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, modifiers
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = try? c.decodeIfPresent(Bool.self, forKey: .enabled)
        self.modifiers = try? c.decodeIfPresent([String].self, forKey: .modifiers)
    }
}

struct SnapshotWindow: Codable, Equatable {
    var app: String
    var appName: String
    var title: String
    var frame: SnapshotRect
    var display: String
    var displayFrame: SnapshotRect?

    init(
        app: String,
        appName: String? = nil,
        title: String = "",
        frame: SnapshotRect,
        display: String = "",
        displayFrame: SnapshotRect? = nil
    ) {
        self.app = app
        self.appName = appName ?? app
        self.title = title
        self.frame = frame
        self.display = display
        self.displayFrame = displayFrame
    }

    private enum CodingKeys: String, CodingKey {
        case app, appName, title, frame, display, displayFrame
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let app = try c.decode(String.self, forKey: .app)
        guard !app.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .app, in: c, debugDescription: "Empty app bundle ID")
        }
        self.app = app
        self.appName = (try? c.decodeIfPresent(String.self, forKey: .appName)) ?? app
        self.title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
        self.frame = try c.decode(SnapshotRect.self, forKey: .frame)
        self.display = (try? c.decodeIfPresent(String.self, forKey: .display)) ?? ""
        self.displayFrame = try? c.decodeIfPresent(SnapshotRect.self, forKey: .displayFrame)
    }
}

struct SnapshotRect: Codable, Equatable {
    var x, y, width, height: Double

    init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    init(_ rect: CGRect) {
        self.x = rect.origin.x
        self.y = rect.origin.y
        self.width = rect.size.width
        self.height = rect.size.height
    }

    var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}

private struct LossyDecodable<T: Decodable>: Decodable {
    let value: T?

    init(from decoder: Decoder) {
        self.value = try? T(from: decoder)
    }
}

struct KeybindingConfigData: Codable, Equatable {
    var keybindings: [String: Keybinding]
    var windowPicker: WindowPickerConfig?
    var snapshot: [SnapshotWindow]?

    init(keybindings: [String: Keybinding], windowPicker: WindowPickerConfig? = nil, snapshot: [SnapshotWindow]? = nil) {
        self.keybindings = keybindings
        self.windowPicker = windowPicker
        self.snapshot = snapshot
    }

    private enum CodingKeys: String, CodingKey {
        case keybindings, windowPicker, snapshot
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var bindings: [String: Keybinding] = [:]
        if let rawBindings = try? c.decodeIfPresent([String: LossyDecodable<Keybinding>].self, forKey: .keybindings) {
            for (k, v) in rawBindings {
                if let binding = v.value { bindings[k] = binding }
            }
        }
        self.keybindings = bindings
        self.windowPicker = try? c.decodeIfPresent(WindowPickerConfig.self, forKey: .windowPicker)
        if let rawSnapshot = try? c.decodeIfPresent([LossyDecodable<SnapshotWindow>].self, forKey: .snapshot) {
            let valid = rawSnapshot.compactMap(\.value)
            self.snapshot = valid.isEmpty ? nil : valid
        } else {
            self.snapshot = nil
        }
    }

    static func decode(from data: Data?) -> KeybindingConfigData {
        guard let data, let decoded = try? JSONDecoder().decode(KeybindingConfigData.self, from: data) else {
            return .defaults
        }
        return decoded
    }

    static var defaults: KeybindingConfigData {
        var bindings: [String: Keybinding] = [:]
        for action in KeybindingAction.allCases where action != .windowPicker {
            bindings[action.rawValue] = action.defaultKeybinding
        }
        return KeybindingConfigData(keybindings: bindings)
    }

    func binding(for action: KeybindingAction) -> Keybinding {
        if action == .windowPicker {
            let validMods = windowPicker?.modifiers.flatMap { Keybinding.parseModifierList($0) != 0 ? $0 : nil }
            return Keybinding(
                keycode: Keybinding.modifierChordKeycode,
                modifiers: validMods ?? action.defaultKeybinding.modifiers,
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
