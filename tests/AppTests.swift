import Foundation
import Carbon.HIToolbox

var passed = 0
var failed = 0

func expect(_ condition: Bool, _ message: String, file: StaticString = #file, line: UInt = #line) {
    if condition {
        passed += 1
    } else {
        failed += 1
        fputs("FAIL \(file):\(line): \(message)\n", stderr)
    }
}

func testShortcutEquality() {
    let a = Keybinding(keycode: kVK_LeftArrow, modifiers: ["control", "command"])
    let b = Keybinding(keycode: kVK_LeftArrow, modifiers: ["cmd", "ctrl"])
    let c = Keybinding(keycode: kVK_RightArrow, modifiers: ["control", "command"])
    expect(a.isSameShortcut(as: b), "Modifier order and aliases should match")
    expect(!a.isSameShortcut(as: c), "Different keycodes should not match")

    let left = Keybinding(keycode: Keybinding.modifierChordKeycode, modifiers: ["control", "option", "leftShift"])
    let right = Keybinding(keycode: Keybinding.modifierChordKeycode, modifiers: ["control", "option", "rightShift"])
    let plain = Keybinding(keycode: Keybinding.modifierChordKeycode, modifiers: ["control", "option", "shift"])
    expect(!left.isSameShortcut(as: right), "Left and right shift chords should differ")
    expect(!left.isSameShortcut(as: plain), "Specific shift side should differ from plain shift")
}

func testKeyCaps() {
    let chord = Keybinding(keycode: Keybinding.modifierChordKeycode, modifiers: ["control", "option", "leftShift"])
    expect(chord.keyCaps == ["^", "Opt", "L Shift"], "Modifier chord caps should omit key name")

    let arrow = Keybinding(keycode: kVK_LeftArrow, modifiers: ["control", "command"])
    expect(arrow.keyCaps == ["^", "Cmd", "Left"], "Named arrow key cap")

    let shiftedAngle = Keybinding(keycode: kVK_ANSI_Comma, modifiers: ["control", "shift"])
    expect(!shiftedAngle.keyCaps.contains("Shift"), "Shift should fold into shifted angle key")
}

func testConfigDataBehavior() {
    var data = KeybindingConfigData.defaults
    expect(KeybindingAction.allCases.count == 12, "Expected 12 actions")
    expect(data.isEnabled(.resizeLeft), "Actions default to enabled")

    data.setEnabled(false, for: .hide)
    expect(!data.isEnabled(.hide), "Disabling action updates enabled state")
    expect(data.binding(for: .hide).enabled == false, "Disabled binding stores explicit false")

    data.setEnabled(true, for: .hide)
    expect(data.isEnabled(.hide), "Re-enabling action works")
    expect(data.binding(for: .hide).enabled == nil, "Enabled binding omits redundant true")

    let resizeLeft = data.binding(for: .resizeLeft)
    expect(data.action(using: resizeLeft, otherThan: .resizeRight) == .resizeLeft, "Detects conflicting shortcut")
    expect(data.action(using: resizeLeft, otherThan: .resizeLeft) == nil, "Ignores self when checking conflicts")

    let customPicker = Keybinding(keycode: Keybinding.modifierChordKeycode, modifiers: ["control", "shift"])
    data.setBinding(customPicker, for: .windowPicker)
    expect(data.windowPicker?.modifiers == ["control", "shift"], "Window picker saves to dedicated field")
    expect(data.keybindings["windowPicker"] == nil, "Window picker is not duplicated in keybindings map")

    let snapshot = Snapshot(
        name: "Snapshot 1",
        takenAt: Date(timeIntervalSince1970: 1_700_000_000),
        windows: [
            SnapshotWindow(
                app: "com.apple.Terminal",
                appName: "Terminal",
                title: "zsh",
                frame: SnapshotRect(x: 0, y: 25, width: 720, height: 875),
                display: "main",
                displayFrame: SnapshotRect(x: 0, y: 25, width: 1440, height: 875)
            )
        ]
    )
    data.snapshots = [snapshot]

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601

    do {
        let encoded = try encoder.encode(data)
        let decoded = try decoder.decode(KeybindingConfigData.self, from: encoded)
        expect(decoded.binding(for: .windowPicker).modifiers == ["control", "shift"], "Picker modifiers round-trip")
        expect(decoded.snapshots?.first?.windows.count == 1, "Snapshot round-trips")
        expect(decoded.snapshots?.first?.windows.first?.app == "com.apple.Terminal", "Snapshot window bundle ID round-trips")
    } catch {
        expect(false, "JSON round-trip failed: \(error)")
    }
}

@main
enum AppTests {
    static func main() {
        testShortcutEquality()
        testKeyCaps()
        testConfigDataBehavior()

        print("AppTests: \(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
