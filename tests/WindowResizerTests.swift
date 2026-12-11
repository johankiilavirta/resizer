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
    let rightOverlay = CGRect(x: 360, y: 25, width: 1080, height: 875)
    let secondMonitor = CGRect(x: 1440, y: 0, width: 1920, height: 1080)

    func onScreen(_ pairs: [(CGWindowID, CGRect)]) -> [OnScreenWindow] {
        pairs.map { OnScreenWindow(pid: pid_t($0.0), id: $0.0, frame: $0.1) }
    }

    // Fullscreen Ghostty covering Chrome, Discord, Code: only raise Ghostty (index 0).
    let desiredFull: [(id: CGWindowID, frame: CGRect)] = [
        (10, full), (20, full), (30, left), (40, right),
    ]
    expect(
        minimalRaiseIndices(
            desiredFrontToBack: desiredFull,
            screens: screens,
            currentOnScreen: onScreen([(30, left), (20, full), (10, full), (40, right)])
        ) == [0],
        "occluded windows skipped"
    )

    // Already at the top in exact order: zero raises needed.
    expect(
        minimalRaiseIndices(
            desiredFrontToBack: desiredFull,
            screens: screens,
            currentOnScreen: onScreen([(10, full), (20, full), (30, left), (40, right)])
        ) == [],
        "already on top"
    )

    // Split screen (left=10, right=20) covered by picked Chrome (30): raise both back-to-front.
    let desiredSplit: [(id: CGWindowID, frame: CGRect)] = [
        (10, left), (20, right), (30, full),
    ]
    expect(
        minimalRaiseIndices(
            desiredFrontToBack: desiredSplit,
            screens: screens,
            currentOnScreen: onScreen([(30, full), (10, left), (20, right)])
        ) == [1, 0],
        "split covered by chrome"
    )

    // Split screen where right=20 is already ahead of Chrome=30, only left=10 needs raising.
    expect(
        minimalRaiseIndices(
            desiredFrontToBack: desiredSplit,
            screens: screens,
            currentOnScreen: onScreen([(20, right), (10, left), (30, full)])
        ) == [],
        "disjoint split both ahead of background needs zero raises"
    )

    expect(
        minimalRaiseIndices(
            desiredFrontToBack: desiredSplit,
            screens: screens,
            currentOnScreen: onScreen([(99, secondMonitor), (10, left), (20, right), (30, full)])
        ) == [],
        "other monitor window ignored"
    )

    let desiredOverlap: [(id: CGWindowID, frame: CGRect)] = [
        (10, rightOverlay), (20, full), (30, full),
    ]
    expect(
        minimalRaiseIndices(
            desiredFrontToBack: desiredOverlap,
            screens: screens,
            currentOnScreen: onScreen([(20, full), (10, rightOverlay), (30, full)])
        ) == [0],
        "overlapping pair with back ahead raises only front"
    )

    expect(
        minimalRaiseIndices(
            desiredFrontToBack: desiredOverlap,
            screens: screens,
            currentOnScreen: onScreen([(30, full), (10, rightOverlay), (20, full)])
        ) == [1, 0],
        "overlapping pair covered by background raises both back-to-front"
    )
}

func testHidePlan() {
    let screens = [DisplayInfo(uuid: "main", visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 875))]
    let full = CGRect(x: 0, y: 25, width: 1440, height: 875)
    let left = CGRect(x: 0, y: 25, width: 720, height: 875)
    let right = CGRect(x: 720, y: 25, width: 720, height: 875)
    let rightOverlay = CGRect(x: 360, y: 25, width: 1080, height: 875)

    let p1 = planHide(
        windowsFrontToBack: [(1, full), (2, full), (3, left), (4, right)],
        screens: screens
    )
    expect(p1.occludedPids == [4, 3, 2], "occluded pids back-to-front")
    expect(p1.visiblePidsBackToFront == [1], "single visible pid")

    let p2 = planHide(
        windowsFrontToBack: [(1, rightOverlay), (2, full), (2, full), (3, full), (4, full)],
        screens: screens
    )
    expect(p2.occludedPids == [4, 3], "multi-window visible app excluded from occluded")
    expect(p2.visiblePidsBackToFront == [2, 1], "overlapping visible apps back-to-front")

    let p3 = planHide(
        windowsFrontToBack: [(1, left), (2, right), (3, full), (4, full)],
        screens: screens
    )
    expect(p3.occludedPids == [4, 3], "split occluded pids")
    expect(p3.visiblePidsBackToFront == [2, 1], "split visible pids back-to-front")
}

func testRestorePlan() {
    let screens = [DisplayInfo(uuid: "main", visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 875))]
    let full = CGRect(x: 0, y: 25, width: 1440, height: 875)
    let left = CGRect(x: 0, y: 25, width: 720, height: 875)
    let right = CGRect(x: 720, y: 25, width: 720, height: 875)
    let rightOverlay = CGRect(x: 360, y: 25, width: 1080, height: 875)

    let r1 = planRestore(
        windowsFrontToBack: [(1, full), (2, full), (3, left), (4, right)],
        hiddenPids: [1, 2, 3, 4],
        screens: screens
    )
    expect(r1.leadCoverIndex == 0, "single fullscreen leads")
    expect(r1.batchHiddenPids == [4, 3, 2], "occluded hidden pids batched")
    expect(!r1.waitForBatch, "single covering window needs no batch wait")
    expect(r1.remainingVisibleBackToFront == [], "no remaining visible windows")

    let r2 = planRestore(
        windowsFrontToBack: [(1, rightOverlay), (2, full), (2, full), (3, full), (4, full)],
        hiddenPids: [1, 2, 3, 4],
        screens: screens
    )
    expect(r2.leadCoverIndex == 1, "backmost visible Chrome leads to cover batch apps")
    expect(r2.batchHiddenPids == [4, 3, 1], "all non-lead hidden apps batched in parallel")
    expect(r2.waitForBatch, "multi-visible restore waits once for parallel batch before focusing front")
    expect(r2.remainingVisibleBackToFront == [0], "Discord focused after batch unhide")

    let r3 = planRestore(
        windowsFrontToBack: [(1, left), (2, right), (3, full)],
        hiddenPids: [1, 2, 3],
        screens: screens
    )
    expect(r3.leadCoverIndex == 1, "split backmost visible leads")
    expect(r3.batchHiddenPids == [3, 1], "non-lead hidden apps batched")
    expect(r3.waitForBatch, "split waits once for batch")
    expect(r3.remainingVisibleBackToFront == [0], "left raised last")

    let r4 = planRestore(
        windowsFrontToBack: [(1, right), (2, rightOverlay), (3, full)],
        hiddenPids: [1, 2, 3],
        screens: screens
    )
    expect(r4.leadCoverIndex == 2, "backmost visible full window leads")
    expect(r4.batchHiddenPids == [2, 1], "remaining visible hidden apps unhide in parallel")
    expect(r4.remainingVisibleBackToFront == [1, 0], "remaining visible raised back-to-front")

    let r5 = planRestore(
        windowsFrontToBack: [(1, full), (2, full)],
        hiddenPids: [],
        screens: screens
    )
    expect(r5.leadCoverIndex == nil, "no lead cover when nothing is hidden")
    expect(r5.batchHiddenPids.isEmpty, "no batch hidden pids")
}

func testResizeOrderAndWindowAbove() {
    let full = CGRect(x: 0, y: 33, width: 1512, height: 869)
    let right = CGRect(x: 756, y: 33, width: 756, height: 869)
    let left = CGRect(x: 0, y: 33, width: 756, height: 869)
    let bottom = CGRect(x: 0, y: 467, width: 1512, height: 435)

    expect(shouldResizeBeforeMove(from: full, to: right), "fullscreen to right shrinks and shifts right")
    expect(shouldResizeBeforeMove(from: full, to: bottom), "fullscreen to bottom shrinks and shifts down")
    expect(!shouldResizeBeforeMove(from: full, to: left), "fullscreen to left keeps origin")
    expect(!shouldResizeBeforeMove(from: right, to: full), "right to fullscreen moves left before growing")

    expect(isWindowAbove(10, others: [20, 30], in: [99, 10, 20, 30]), "immune to leading overlay")
    expect(!isWindowAbove(10, others: [20, 30], in: [99, 20, 10, 30]), "fails when other is ahead")
    expect(!isWindowAbove(10, others: [20], in: [20, 30]), "fails when target not on screen")
    expect(isWindowAbove(10, others: [], in: [99, 10]), "succeeds on screen with no others")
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
    expect(chord.keyCaps == ["⌃", "⌥", "L⇧"])

    let arrow = Keybinding(keycode: kVK_LeftArrow, modifiers: ["control", "command"])
    expect(arrow.keyCaps == ["⌃", "⌘", "←"])

    let shiftedAngle = Keybinding(keycode: kVK_ANSI_Comma, modifiers: ["control", "shift"])
    expect(!shiftedAngle.keyCaps.contains("⇧"))

    let grouped = KeybindingAction.groups.flatMap(\.actions)
    expect(grouped.count == KeybindingAction.allCases.count && Set(grouped) == Set(KeybindingAction.allCases), "every action is in exactly one group")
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

func testQuadrantPlacements() {
    let v = CGRect(x: 0, y: 25, width: 1440, height: 875)
    expect(rectNear(placementFrame(visible: v, placement: .topLeft), CGRect(x: 0, y: 25, width: 720, height: 437)))
    expect(rectNear(placementFrame(visible: v, placement: .topRight), CGRect(x: 720, y: 25, width: 720, height: 437)))
    expect(rectNear(placementFrame(visible: v, placement: .bottomLeft), CGRect(x: 0, y: 462, width: 720, height: 438)))
    expect(rectNear(placementFrame(visible: v, placement: .bottomRight), CGRect(x: 720, y: 462, width: 720, height: 438)))
    expect(isFramePlaced(CGRect(x: 0, y: 25, width: 720, height: 437), visible: v, placement: .topLeft))
    expect(!isFramePlaced(CGRect(x: 0, y: 25, width: 720, height: 437), visible: v, placement: .bottomLeft))
}

func testDragSnapPlacement() {
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    func zone(_ x: CGFloat, _ y: CGFloat, current: Placement? = nil) -> Placement? {
        dragSnapPlacement(cursor: CGPoint(x: x, y: y), screen: screen, current: current)
    }

    expect(zone(0, 450) == .left)
    expect(zone(10, 450) == .left, "near the edge, not on it")
    expect(zone(1439.5, 450) == .right)
    expect(zone(1440, 450) == .right, "the far edge counts")
    expect(zone(0, 10) == .topLeft)
    expect(zone(30, 30) == .topLeft, "diagonal into the corner without touching an edge")
    expect(zone(250, 0) == .topLeft, "outer quarter of the top edge is a quadrant")
    expect(zone(400, 0) == .full, "middle of the top edge")
    expect(zone(1000, 5) == .full)
    expect(zone(1200, 5) == .topRight)
    expect(zone(0, 100) == .topLeft, "upper quarter of the left edge")
    expect(zone(0, 450) == .left)
    expect(zone(0, 700) == .bottomLeft, "lower quarter of the left edge")
    expect(zone(5, 800) == .bottomLeft)
    expect(zone(1435, 120) == .topRight)
    expect(zone(1435, 780) == .bottomRight)
    expect(zone(0, 300) == .left, "just below the upper band")
    expect(zone(1430, 20) == .topRight)
    expect(zone(5, 880) == .bottomLeft)
    expect(zone(30, 870) == .bottomLeft, "diagonal into the bottom corner")
    expect(zone(1400, 880) == .bottomRight)
    expect(zone(720, 0) == .full, "top middle is the full screen")
    expect(zone(500, 8) == .full)
    expect(zone(500, 20) == nil, "below the top strip")
    expect(zone(500, 120) == nil, "cursor well down from the top never means full screen")
    expect(zone(40, 5) == .topLeft, "top edge near the corner")
    expect(zone(1420, 5) == .topRight)
    expect(zone(40, 899) == .bottomLeft, "bottom edge near the corner")
    expect(zone(720, 899.5) == nil, "bottom middle does nothing")
    expect(zone(300, 450) == nil, "away from edges")
    expect(zone(-50, 450) == nil, "outside the screen")

    expect(zone(12, 450) == .left)
    expect(zone(15, 450) == nil, "outside the strip")
    expect(zone(25, 450, current: .left) == .left, "sticky once active")
    expect(zone(40, 450, current: .left) == nil, "released once well clear")
    expect(zone(100, 100, current: .topLeft) == .topLeft, "sticky corner")
    expect(zone(100, 100) == nil)
    expect(zone(500, 20, current: .full) == .full, "sticky full screen")

    let primary = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let secondary = CGRect(x: 1440, y: -200, width: 1920, height: 1080)
    func zone(_ x: CGFloat, _ y: CGFloat, on frame: CGRect, beside other: CGRect) -> Placement? {
        dragSnapPlacement(cursor: CGPoint(x: x, y: y), screen: frame, neighbors: [other])
    }
    expect(zone(1440, 300, on: secondary, beside: primary) == nil, "shared edge never snaps")
    expect(zone(1439.5, 300, on: primary, beside: secondary) == nil, "shared edge never snaps")
    expect(zone(3359.5, 300, on: secondary, beside: primary) == .right, "outer edge still snaps")
    expect(zone(0, 300, on: primary, beside: secondary) == .left)
}

func testDragIntent() {
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)

    func drag(from start: CGPoint, velocity: CGVector, seconds: Double, restFor rest: Double = 0) -> Placement? {
        var intent = DragIntent()
        var result: Placement?
        var t = 0.0
        while t <= seconds {
            let point = CGPoint(x: start.x + velocity.dx * t, y: start.y + velocity.dy * t)
            result = intent.update(cursor: point, time: t, screen: screen)
            t += 0.016
        }
        if rest > 0 {
            let end = CGPoint(x: start.x + velocity.dx * seconds, y: start.y + velocity.dy * seconds)
            var r = 0.0
            while r <= rest {
                result = intent.update(cursor: end, time: seconds + r, screen: screen)
                r += 0.016
            }
        }
        return result
    }

    expect(drag(from: CGPoint(x: 700, y: 450), velocity: CGVector(dx: -1500, dy: -1500), seconds: 0.30) == .topLeft, "flick toward the top-left corner previews before arriving")
    expect(drag(from: CGPoint(x: 700, y: 450), velocity: CGVector(dx: 1500, dy: 1500), seconds: 0.30) == .bottomRight, "flick toward the bottom-right corner")
    expect(drag(from: CGPoint(x: 700, y: 450), velocity: CGVector(dx: -1500, dy: 1500), seconds: 0.30) == .bottomLeft, "flick toward the bottom-left corner")
    expect(drag(from: CGPoint(x: 700, y: 450), velocity: CGVector(dx: -1800, dy: 0), seconds: 0.30) == .left, "flick left")
    expect(drag(from: CGPoint(x: 700, y: 450), velocity: CGVector(dx: 1800, dy: 0), seconds: 0.30) == .right, "flick right")
    expect(drag(from: CGPoint(x: 700, y: 500), velocity: CGVector(dx: 0, dy: -1800), seconds: 0.26) == .full, "flick straight up")

    expect(drag(from: CGPoint(x: 700, y: 120), velocity: CGVector(dx: -1200, dy: 0), seconds: 0.5) == .left, "sliding left with the cursor high is a half, not a quadrant or full screen")
    expect(drag(from: CGPoint(x: 700, y: 120), velocity: CGVector(dx: -1200, dy: -150), seconds: 0.5) == .left, "mostly left, slightly up")
    expect(drag(from: CGPoint(x: 300, y: 400), velocity: CGVector(dx: 1500, dy: 0), seconds: 0.10) == nil, "crossing the middle never previews")
    expect(drag(from: CGPoint(x: 700, y: 450), velocity: CGVector(dx: -1500, dy: -1500), seconds: 0.22, restFor: 0.2) == nil, "stopping short drops the projected preview")
    expect(drag(from: CGPoint(x: 700, y: 450), velocity: CGVector(dx: -100, dy: -100), seconds: 1.0) == nil, "slow drifts never project")
    expect(drag(from: CGPoint(x: 100, y: 450), velocity: CGVector(dx: 1500, dy: 0), seconds: 0.20) == nil, "moving away from an edge")

    var intent = DragIntent()
    expect(intent.update(cursor: CGPoint(x: 5, y: 450), time: 0, screen: screen) == .left, "an idle cursor on the edge still snaps")
    expect(intent.update(cursor: CGPoint(x: 5, y: 120), time: 0.016, screen: screen) == .topLeft)
}

func testTilingPreferences() {
    let tiling = TilingPreferences(domain: "com.windowresizer.tests.tiling" as CFString)
    let keys = TilingPreferences.keys
    tiling.restore([:])
    expect(tiling.capture().isEmpty, "starts unset")

    tiling.restore([keys[0]: true, keys[1]: false])
    let original = tiling.capture()
    expect(original == [keys[0]: true, keys[1]: false], "captures only what is set")

    tiling.disable()
    expect(tiling.capture() == Dictionary(uniqueKeysWithValues: keys.map { ($0, false) }), "all off")

    tiling.restore(original)
    expect(tiling.capture() == original, "restored exactly, unset keys stay unset")

    tiling.restore([:])
    expect(tiling.capture().isEmpty, "cleaned up")
}

func testVisibilityOrdering() {
    let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let topLeft = placementFrame(visible: screen, placement: .topLeft)
    let leftHalf = placementFrame(visible: screen, placement: .left)

    expect(abs(visibleFraction(of: screen, coveredBy: []) - 1) < 0.001)
    expect(abs(visibleFraction(of: screen, coveredBy: [topLeft]) - 0.75) < 0.001)
    expect(abs(visibleFraction(of: leftHalf, coveredBy: [topLeft, screen]) - 0) < 0.001)

    let order = orderPickedForVisibility([topLeft, screen])
    expect(order == [1, 0], "full goes behind quadrant")

    let halfOrder = orderPickedForVisibility([leftHalf, topLeft])
    expect(halfOrder == [0, 1], "quadrant above half")

    let topRight = placementFrame(visible: screen, placement: .topRight)
    let three = orderPickedForVisibility([screen, topLeft, topRight])
    expect(three.first == 0, "full-screen window is at the back")
}

@main
enum WindowResizerTests {
    static func main() {
        testFlipY()
        testPlacementFrames()
        testPlacementDetection()
        testQuadrantPlacements()
        testVisibilityOrdering()
        testDragSnapPlacement()
        testDragIntent()
        testTilingPreferences()
        testOcclusion()
        testSnapshotDisplayMapping()
        testSnapshotMatching()
        testSnapshotParsing()
        testConfigAndModifiers()
        testParallelMap()
        testOrderPickedIndices()
        testMinimalRaiseIndices()
        testHidePlan()
        testRestorePlan()
        testResizeOrderAndWindowAbove()
        testShortcutEquality()
        testKeyCaps()
        testConfigDataBehavior()

        print("WindowResizerTests: \(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
