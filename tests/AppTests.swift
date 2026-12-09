import Foundation
import Carbon.HIToolbox

var passed = 0
var failed = 0

func expect(_ condition: Bool, _ label: String = "", file: StaticString = #fileID, line: UInt = #line) {
    if condition {
        passed += 1
    } else {
        failed += 1
        fputs("FAIL \(file):\(line) \(label)\n", stderr)
    }
}

func testShortcutEquality() {
    let a = Keybinding(keycode: kVK_LeftArrow, modifiers: ["control", "command"])
    let b = Keybinding(keycode: kVK_LeftArrow, modifiers: ["cmd", "ctrl"])
    let c = Keybinding(keycode: kVK_RightArrow, modifiers: ["control", "command"])
    expect(a.isSameShortcut(as: b), "modifier aliases and order")
    expect(!a.isSameShortcut(as: c), "different keycode")

    let left = Keybinding(keycode: Keybinding.modifierChordKeycode, modifiers: ["control", "option", "leftShift"])
    let right = Keybinding(keycode: Keybinding.modifierChordKeycode, modifiers: ["control", "option", "rightShift"])
    let plain = Keybinding(keycode: Keybinding.modifierChordKeycode, modifiers: ["control", "option", "shift"])
    expect(!left.isSameShortcut(as: right), "left vs right shift")
    expect(!left.isSameShortcut(as: plain), "specific vs plain shift")
}

func testKeyCaps() {
    let chord = Keybinding(keycode: Keybinding.modifierChordKeycode, modifiers: ["control", "option", "leftShift"])
    expect(chord.keyCaps == ["^", "Opt", "L Shift"])

    let arrow = Keybinding(keycode: kVK_LeftArrow, modifiers: ["control", "command"])
    expect(arrow.keyCaps == ["^", "Cmd", "Left"])

    let shiftedAngle = Keybinding(keycode: kVK_ANSI_Comma, modifiers: ["control", "shift"])
    expect(!shiftedAngle.keyCaps.contains("Shift"))
}

func testConfigDataBehavior() {
    var data = KeybindingConfigData.defaults
    expect(data.isEnabled(.resizeLeft))

    data.setEnabled(false, for: .hide)
    expect(!data.isEnabled(.hide))
    expect(data.binding(for: .hide).enabled == false)

    data.setEnabled(true, for: .hide)
    expect(data.isEnabled(.hide))
    expect(data.binding(for: .hide).enabled == nil)

    let resizeLeft = data.binding(for: .resizeLeft)
    expect(data.action(using: resizeLeft, otherThan: .resizeRight) == .resizeLeft)
    expect(data.action(using: resizeLeft, otherThan: .resizeLeft) == nil)

    let customPicker = Keybinding(keycode: Keybinding.modifierChordKeycode, modifiers: ["control", "shift"])
    data.setBinding(customPicker, for: .windowPicker)
    expect(data.windowPicker?.modifiers == ["control", "shift"])
    expect(data.keybindings["windowPicker"] == nil)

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
        expect(decoded.binding(for: .windowPicker).modifiers == ["control", "shift"])
        expect(decoded.snapshots?.first?.windows.count == 1)
        expect(decoded.snapshots?.first?.windows.first?.app == "com.apple.Terminal")
    } catch {
        expect(false, "round-trip: \(error)")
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
