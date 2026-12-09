import Carbon.HIToolbox
import Foundation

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

func rectNear(_ a: CGRect, _ b: CGRect, eps: CGFloat = 0.01) -> Bool {
    abs(a.origin.x - b.origin.x) <= eps &&
    abs(a.origin.y - b.origin.y) <= eps &&
    abs(a.size.width - b.size.width) <= eps &&
    abs(a.size.height - b.size.height) <= eps
}

func testFlipY() {
    let cocoa = CGRect(x: 100, y: 200, width: 600, height: 400)
    let ax = flipY(cocoa, primaryScreenHeight: 1080)
    expect(rectNear(ax, CGRect(x: 100, y: 480, width: 600, height: 400)))
    expect(rectNear(flipY(ax, primaryScreenHeight: 1080), cocoa))

    let upperAX = CGRect(x: 0, y: -900, width: 1440, height: 875)
    expect(rectNear(flipY(flipY(upperAX, primaryScreenHeight: 1080), primaryScreenHeight: 1080), upperAX))
}

func testPlacementFrames() {
    let visible = CGRect(x: 0, y: 25, width: 1440, height: 875)
    let left = placementFrame(visible: visible, placement: .left)
    let right = placementFrame(visible: visible, placement: .right)
    expect(rectNear(left, CGRect(x: 0, y: 25, width: 720, height: 875)))
    expect(rectNear(right, CGRect(x: 720, y: 25, width: 720, height: 875)))

    let top = placementFrame(visible: visible, placement: .top)
    let bottom = placementFrame(visible: visible, placement: .bottom)
    expect(rectNear(top, CGRect(x: 0, y: 25, width: 1440, height: 437)))
    expect(rectNear(bottom, CGRect(x: 0, y: 462, width: 1440, height: 438)))
    expect(top.maxY == bottom.minY)
    expect(bottom.maxY == visible.maxY)

    let oddWidth = CGRect(x: 10, y: 25, width: 1001, height: 600)
    let l = placementFrame(visible: oddWidth, placement: .left)
    let r = placementFrame(visible: oddWidth, placement: .right)
    expect(l.width == 500 && r.width == 501)
    expect(l.maxX == r.minX)

    expect(rectNear(placementFrame(visible: visible, placement: .full), visible))
}

func testPlacementDetection() {
    let visible = CGRect(x: 0, y: 25, width: 1440, height: 875)
    expect(isFramePlaced(CGRect(x: 0, y: 25, width: 720, height: 875), visible: visible, placement: .left))
    expect(isFramePlaced(CGRect(x: 720, y: 25, width: 720, height: 875), visible: visible, placement: .right))
    expect(isFramePlaced(CGRect(x: 0, y: 25, width: 1440, height: 437), visible: visible, placement: .top))
    expect(isFramePlaced(CGRect(x: 0, y: 462, width: 1440, height: 438), visible: visible, placement: .bottom))

    expect(isFramePlaced(CGRect(x: 0, y: 25, width: 710, height: 860), visible: visible, placement: .left))
    expect(isFramePlaced(CGRect(x: 0, y: 25, width: 820, height: 875), visible: visible, placement: .left))
    expect(!isFramePlaced(CGRect(x: 600, y: 25, width: 840, height: 875), visible: visible, placement: .left))
    expect(!isFramePlaced(CGRect(x: 2000, y: 25, width: 720, height: 875), visible: visible, placement: .left))
    expect(!isFramePlaced(CGRect(x: 0, y: 25, width: 0, height: 875), visible: visible, placement: .left))
    expect(!isFramePlaced(CGRect(x: 0, y: 25, width: 720, height: 875), visible: .zero, placement: .left))

    expect(doesFrameFillScreen(visible, visible: visible))
    expect(doesFrameFillScreen(CGRect(x: 0, y: 25, width: 1380, height: 840), visible: visible))
    expect(!doesFrameFillScreen(CGRect(x: 0, y: 25, width: 720, height: 875), visible: visible))
    expect(!doesFrameFillScreen(visible, visible: .zero))
}

func testOcclusion() {
    let screens = [DisplayInfo(uuid: "main", visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 875))]
    let full = CGRect(x: 0, y: 25, width: 1440, height: 875)
    let left = CGRect(x: 0, y: 25, width: 720, height: 875)
    let right = CGRect(x: 720, y: 25, width: 720, height: 875)

    expect(!isFrameCovered(full, inFront: [], screens: screens))
    expect(!isFrameCovered(full, inFront: [left], screens: screens))
    expect(isFrameCovered(full, inFront: [left, right], screens: screens))
    expect(isFrameCovered(CGRect(x: 2000, y: 25, width: 500, height: 500), inFront: [], screens: screens))
    expect(isFrameCovered(full, inFront: [CGRect(x: 2, y: 25, width: 1438, height: 875)], screens: screens))

    let pieces = subtractRect([CGRect(x: 0, y: 0, width: 100, height: 100)], cover: CGRect(x: 25, y: 25, width: 50, height: 50))
    expect(pieces.count == 4)
}

func testSnapshotDisplayMapping() {
    let laptop = DisplayInfo(uuid: "laptop", visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 875))
    let external = DisplayInfo(uuid: "external", visibleFrame: CGRect(x: 1440, y: 0, width: 2560, height: 1440))
    let s = SnapshotWindow(
        app: "com.test.app",
        title: "Doc",
        frame: SnapshotRect(x: 1440, y: 0, width: 1280, height: 1440),
        display: "external",
        displayFrame: SnapshotRect(external.visibleFrame)
    )

    expect(rectNear(snapshotTargetFrame(s, now: [laptop, external]), s.frame.cgRect))

    let smallerExternal = DisplayInfo(uuid: "external", visibleFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1080))
    expect(rectNear(snapshotTargetFrame(s, now: [laptop, smallerExternal]), CGRect(x: 1440, y: 0, width: 960, height: 1080)))
    expect(rectNear(snapshotTargetFrame(s, now: [laptop]), CGRect(x: 0, y: 25, width: 720, height: 875)))

    var noDisplayFrame = s
    noDisplayFrame.displayFrame = nil
    expect(rectNear(snapshotTargetFrame(noDisplayFrame, now: [laptop]), s.frame.cgRect))
}

func testSnapshotMatching() {
    expect(titleSimilarity("resizer - zsh", "resizer - zsh") == 1.0)
    expect(titleSimilarity("Project: Alpha (Main)", "project alpha main") == 1.0)
    expect(titleSimilarity("src/main.swift - Xcode", "src/app.swift - Xcode") >= 0.5)
    expect(titleSimilarity("", "Anything") == 0.0)

    let snap = [
        SnapshotWindow(app: "com.term", title: "work — zsh", frame: SnapshotRect(x: 0, y: 0, width: 500, height: 500), display: "main"),
        SnapshotWindow(app: "com.term", title: "resizer — git status", frame: SnapshotRect(x: 500, y: 0, width: 500, height: 500), display: "main"),
        SnapshotWindow(app: "com.term", title: "notes", frame: SnapshotRect(x: 0, y: 500, width: 500, height: 500), display: "main"),
        SnapshotWindow(app: "com.closed", title: "Missing", frame: SnapshotRect(x: 0, y: 0, width: 400, height: 400), display: "main"),
    ]
    let open = [
        "com.term": ["resizer — git diff", "scratch", "work — zsh"],
    ]

    let matched = matchSnapshotWindows(snap, openTitlesByApp: open)
    expect(matched.count == 4)
    expect(matched[0] == 2)
    expect(matched[1] == 0)
    expect(matched[2] == 1)
    expect(matched[3] == -1)

    let tieSnap = [
        SnapshotWindow(app: "com.term", title: "foo bar", frame: SnapshotRect(.zero)),
        SnapshotWindow(app: "com.term", title: "foo baz", frame: SnapshotRect(.zero)),
    ]
    let tieOpen = [
        "com.term": ["foo alpha", "foo beta"],
    ]
    let tieMatched = matchSnapshotWindows(tieSnap, openTitlesByApp: tieOpen)
    expect(tieMatched[0] == 0)
    expect(tieMatched[1] == 1)
}

func testSnapshotParsing() {
    let json = """
    {
        "snapshot": [
            {
                "app": "com.apple.Terminal",
                "title": "zsh",
                "display": "main",
                "frame": {"x": 10, "y": 20, "width": 800, "height": 600},
                "displayFrame": {"x": 0, "y": 25, "width": 1440, "height": 875}
            },
            {"app": "com.invalid.missingFrame"},
            {"app": "com.apple.Safari", "frame": {"x": 0, "y": 0, "width": 500, "height": 500}}
        ]
    }
    """
    let parsed = KeybindingConfigData.decode(from: Data(json.utf8)).snapshot ?? []
    expect(parsed.count == 2)
    expect(parsed[0].app == "com.apple.Terminal")
    expect(parsed[0].title == "zsh")
    expect(rectNear(parsed[0].frame.cgRect, CGRect(x: 10, y: 20, width: 800, height: 600)))
    expect(rectNear(parsed[0].displayFrame?.cgRect ?? .null, CGRect(x: 0, y: 25, width: 1440, height: 875)))
    expect(parsed[1].app == "com.apple.Safari")
    expect(parsed[1].displayFrame == nil)
}

func testConfigAndModifiers() {
    let ctrlOpt = CGEventFlags.maskControl.rawValue | CGEventFlags.maskAlternate.rawValue
    expect(Keybinding.parseModifierList(["control", "option"]) == ctrlOpt)
    expect(Keybinding.parseModifierList(["CTRL", "Alt"]) == ctrlOpt)

    let leftShift = Keybinding.parseModifierList(["control", "leftShift"])
    let rightShift = Keybinding.parseModifierList(["control", "rightShift"])
    let eitherShift = Keybinding.parseModifierList(["control", "shift"])

    expect(Keybinding.modifiersMatch(held: leftShift, wanted: leftShift))
    expect(!Keybinding.modifiersMatch(held: rightShift, wanted: leftShift))
    expect(!Keybinding.modifiersMatch(held: eitherShift, wanted: leftShift))
    expect(Keybinding.modifiersMatch(held: leftShift, wanted: eitherShift))
    expect(Keybinding.modifiersMatch(held: rightShift, wanted: eitherShift))

    let defaults = KeybindingConfigData.decode(from: nil)
    expect(defaults.isEnabled(.windowPicker))
    expect(defaults.binding(for: .resizeLeft).keycode == kVK_LeftArrow)
    expect(defaults.binding(for: .restoreSnapshot).keycode == Keybinding.modifierChordKeycode)
    expect(KeybindingAction.executableActions.count == KeybindingAction.allCases.count - 1)
    expect(!KeybindingAction.executableActions.contains(.windowPicker))

    let bad = KeybindingConfigData.decode(from: Data("{not json".utf8))
    expect(bad.binding(for: .hideAll).keycode == kVK_ANSI_Z)

    let emptySnap = KeybindingConfigData.decode(from: Data("{\"snapshot\": [{\"app\": \"bad\"}]}".utf8))
    expect(emptySnap.snapshot == nil)

    let emptyPickerMods = KeybindingConfigData.decode(from: Data("{\"windowPicker\": {\"modifiers\": []}}".utf8))
    expect(emptyPickerMods.binding(for: .windowPicker).cgEventFlags == KeybindingAction.windowPicker.defaultKeybinding.cgEventFlags)

    let json = """
    {
        "windowPicker": {"enabled": false, "modifiers": ["control", "shift"]},
        "snapshot": [{"app": "com.apple.Terminal", "frame": {"x": 0, "y": 25, "width": 720, "height": 875}}],
        "keybindings": {
            "resizeLeft": {"keycode": 0, "modifiers": ["command", "option"]},
            "hide": {"keycode": 125, "modifiers": ["control", "command"], "enabled": false}
        }
    }
    """
    let custom = KeybindingConfigData.decode(from: Data(json.utf8))
    expect(!custom.isEnabled(.windowPicker))
    expect(custom.binding(for: .windowPicker).cgEventFlags == (CGEventFlags.maskControl.rawValue | CGEventFlags.maskShift.rawValue))
    expect(custom.binding(for: .resizeLeft).keycode == 0)
    expect(custom.binding(for: .resizeLeft).cgEventFlags == (CGEventFlags.maskCommand.rawValue | CGEventFlags.maskAlternate.rawValue))
    expect(!custom.isEnabled(.hide))
    expect(custom.isEnabled(.fullscreen))
    expect(custom.snapshot?.count == 1)
    expect(custom.snapshot?[0].app == "com.apple.Terminal")
}

func testParallelMap() {
    expect(parallelMap([Int]()) { $0 * 2 } == [])
    expect(parallelMap([42]) { $0 * 2 } == [84])
    let input = Array(0..<50)
    expect(parallelMap(input) { $0 * 3 + 1 } == input.map { $0 * 3 + 1 })
}

func testOrderPickedIndices() {
    let full = CGRect(x: 0, y: 25, width: 1440, height: 875)
    let left = CGRect(x: 0, y: 25, width: 720, height: 875)
    let right = CGRect(x: 720, y: 25, width: 720, height: 875)
    let rightSmaller = CGRect(x: 720, y: 25, width: 600, height: 875)
    let popup = CGRect(x: 100, y: 100, width: 300, height: 200)

    // Full + half: full always behind half regardless of pick order.
    expect(orderPickedIndices([full, left]) == [0, 1], "full then half")
    expect(orderPickedIndices([left, full]) == [1, 0], "half then full")

    // Three nested overlapping windows: full -> half -> popup.
    expect(orderPickedIndices([popup, full, left]) == [1, 2, 0], "nested 3 windows")

    // Disjoint windows preserve user pick order even if sizes differ.
    expect(orderPickedIndices([left, right]) == [0, 1], "disjoint equal")
    expect(orderPickedIndices([rightSmaller, left]) == [0, 1], "disjoint smaller first")

    // Nearly-equal overlapping windows preserve pick order.
    expect(orderPickedIndices([full, full]) == [0, 1], "equal overlapping")

    // Tiny sliver overlap (<5% area) does not override pick order.
    let slightOverlap = CGRect(x: 0, y: 25, width: 730, height: 875)
    expect(orderPickedIndices([rightSmaller, slightOverlap]) == [0, 1], "tiny overlap ignored")
}

func testMinimalRaiseIndices() {
    let screens = [DisplayInfo(uuid: "main", visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 875))]
    let full = CGRect(x: 0, y: 25, width: 1440, height: 875)
    let left = CGRect(x: 0, y: 25, width: 720, height: 875)
    let right = CGRect(x: 720, y: 25, width: 720, height: 875)

    // Fullscreen Ghostty covering Chrome, Discord, Code: only raise Ghostty (index 0).
    let desiredFull: [(id: CGWindowID, frame: CGRect)] = [
        (10, full), (20, full), (30, left), (40, right),
    ]
    expect(
        minimalRaiseIndices(desiredFrontToBack: desiredFull, screens: screens, currentOnScreen: [30, 20, 10, 40]) == [0],
        "occluded windows skipped"
    )

    // Already at the top in exact order: zero raises needed.
    expect(
        minimalRaiseIndices(desiredFrontToBack: desiredFull, screens: screens, currentOnScreen: [10, 20, 30, 40]) == [],
        "already on top"
    )

    // Split screen (left=10, right=20) covered by picked Chrome (30): raise both back-to-front.
    let desiredSplit: [(id: CGWindowID, frame: CGRect)] = [
        (10, left), (20, right), (30, full),
    ]
    expect(
        minimalRaiseIndices(desiredFrontToBack: desiredSplit, screens: screens, currentOnScreen: [30, 10, 20]) == [1, 0],
        "split covered by chrome"
    )

    // Split screen where right=20 is already ahead of Chrome=30, only left=10 needs raising.
    expect(
        minimalRaiseIndices(desiredFrontToBack: desiredSplit, screens: screens, currentOnScreen: [20, 10, 30]) == [0],
        "only top window needs raise"
    )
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

    data.snapshot = [
        SnapshotWindow(
            app: "com.apple.Terminal",
            appName: "Terminal",
            title: "zsh",
            frame: SnapshotRect(x: 0, y: 25, width: 720, height: 875),
            display: "main",
            displayFrame: SnapshotRect(x: 0, y: 25, width: 1440, height: 875)
        )
    ]

    do {
        let encoded = try JSONEncoder().encode(data)
        let decoded = try JSONDecoder().decode(KeybindingConfigData.self, from: encoded)
        expect(decoded.binding(for: .windowPicker).modifiers == ["control", "shift"])
        expect(decoded.snapshot == data.snapshot)
    } catch {
        expect(false, "round-trip: \(error)")
    }
}

@main
enum WindowResizerTests {
    static func main() {
        testFlipY()
        testPlacementFrames()
        testPlacementDetection()
        testOcclusion()
        testSnapshotDisplayMapping()
        testSnapshotMatching()
        testSnapshotParsing()
        testConfigAndModifiers()
        testParallelMap()
        testOrderPickedIndices()
        testMinimalRaiseIndices()
        testShortcutEquality()
        testKeyCaps()
        testConfigDataBehavior()

        print("WindowResizerTests: \(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
