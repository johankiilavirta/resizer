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

func testSnapAtDock() {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let visible = CGRect(x: 0, y: 33, width: 1512, height: 869)
    var intent = DragIntent(start: CGPoint(x: 560, y: 53))
    let placement = intent.update(
        cursor: CGPoint(x: 126, y: 772), time: 1, screens: [screen],
        original: CGRect(x: 0, y: 33, width: 756, height: 868), visibleFrame: { _ in visible }
    )
    expect(placement == .bottomLeft)
    expect(intent.previewFrame(for: .bottomLeft) == CGRect(x: 0, y: 467, width: 756, height: 435))
    expect(intent.previewFrame(for: .full) == CGRect(x: 0, y: 33, width: 1512, height: 868))

    for zone: Placement in [.bottomLeft, .bottomRight, .bottom, .topLeft, .topRight, .left, .right, .full] {
        let preview = intent.previewFrame(for: zone)
        for height: CGFloat in [250, 435, 515, 868] {
            var window = CGRect(x: -434, y: 752, width: 756, height: height)
            let matched = applyFrame(preview, from: window, in: visible, move: {
                window.origin = $0
                return true
            }, resize: { size in
                // Ghostty accepts the AX write. At the boundary it can keep
                // extending to the physical screen edge or stop a point short.
                let belowDock = window.maxY > visible.maxY
                window.size = size
                if window.maxY == visible.maxY {
                    window.size.height += belowDock ? screen.maxY - visible.maxY : -1
                }
                return true
            }, read: { window })
            expect(matched && window == preview && visible.contains(window), "\(zone) from height \(height)")
        }
    }

    // If the app enforces a minimum, keep both edges on the usable display.
    let external = visible.offsetBy(dx: -1512, dy: -300)
    let target = placementFrame(visible: external, placement: .bottomRight)
    var window = external
    let matched = applyFrame(target, from: window, in: external, move: {
        window.origin = $0
        return true
    }, resize: { _ in
        window.size = CGSize(width: 800, height: 515)
        return true
    }, read: { window })
    expect(!matched, "An accepted write with the wrong size is not an exact match")
    expect(window.maxX == external.maxX && window.maxY == external.maxY)

    _ = intent.update(cursor: CGPoint(x: 0, y: 400), time: 2, screens: [screen])
    expect(intent.previewFrame(for: .full) == screen, "No clearance when the Dock is hidden")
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
    let center = CGPoint(x: screen.midX, y: screen.midY)
    func zone(_ x: CGFloat, _ y: CGFloat) -> Placement? {
        var intent = DragIntent(start: center)
        return intent.update(cursor: CGPoint(x: x, y: y), time: 0, screens: [screen])
    }

    expect(zone(0, 450) == .left)
    expect(zone(18, 450) == .left)
    expect(zone(1439.5, 450) == .right)
    expect(zone(1440, 450) == .right, "the far edge counts")
    expect(zone(0, 10) == .topLeft)
    expect(zone(30, 30) == .topLeft, "diagonal into the corner without touching an edge")
    expect(zone(200, 0) == .topLeft)
    expect(zone(275, 0) == .topLeft, "the upper corners cover the outer 30% of the top edge")
    expect(zone(480, 0) == .full, "pulling straight up near the middle fills the screen")
    expect(zone(1000, 5) == .full)
    expect(zone(1250, 5) == .topRight)
    expect(zone(0, 100) == .topLeft)
    expect(zone(0, 180) == .left)
    expect(zone(0, 700) == .left)
    expect(zone(5, 800) == .bottomLeft)
    expect(zone(1435, 120) == .topRight)
    expect(zone(1435, 780) == .bottomRight)
    expect(zone(1430, 20) == .topRight)
    expect(zone(30, 870) == .bottomLeft)
    expect(zone(1400, 880) == .bottomRight)
    expect(zone(720, 0) == .full)
    expect(zone(500, 6) == .full)
    expect(zone(500, 18) == nil, "filling needs the pointer at the very top")
    expect(zone(500, 24) == nil)
    expect(zone(500, 120) == nil)
    expect(zone(175, 899) == .bottomLeft)
    expect(zone(720, 899.5) == nil, "bottom middle stays clear")
    expect(zone(300, 450) == nil)
    expect(zone(-50, 450) == nil)
    expect(zone(25, 450) == nil)
    expect(zone(75, 75) == nil)
}

func testDragIntent() {
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    var intent = DragIntent(start: CGPoint(x: 720, y: 450))
    func move(_ x: CGFloat, _ y: CGFloat, at time: Double = 0) -> Placement? {
        intent.update(cursor: CGPoint(x: x, y: y), time: time, screens: [screen])
    }

    expect(move(400, 450) == nil)
    expect(move(160, 450, at: 0.016) == nil, "a fast pass cannot trigger an interior snap")
    expect(move(0, 450, at: 0.032) == .left)
    expect(move(31, 450, at: 1) == .left, "a stationary hand keeps its preview")
    expect(move(60, 450, at: 1.01) == nil, "pulling away immediately cancels")
    expect(move(0, 450) == .left)
    expect(move(0, 410) == .left, "a short slide along the side keeps the half")
    expect(move(0, 460) == .left, "jitter along the side keeps the half")
    expect(move(0, 530) == .bottomLeft, "sliding down along the side picks the lower quarter")
    expect(move(0, 470) == .left, "sliding back up returns to the half")
    expect(move(0, 400) == .topLeft, "sliding on up picks the upper quarter")
    expect(move(0, 140) == .topLeft)
    expect(move(0, 110) == .topLeft)
    expect(move(0, 150) == .topLeft, "jitter on the return trip")
    expect(move(0, 180) == .left)
    expect(move(0, 810) == .bottomLeft)
    expect(move(75, 825) == .bottomLeft, "a corner holds diagonally")
    expect(move(100, 800) == nil)
    expect(move(500, 2) == .full)
    expect(move(420, 2) == .full)
    expect(move(400, 2) == .topLeft)
    expect(move(440, 2) == .topLeft)
    expect(move(460, 2) == .full)
    expect(move(720, 35) == .full)
    expect(move(720, 60) == nil)

    for y: CGFloat in [48, 120] {
        for steps in [1, 15, 90] {
            intent = DragIntent(start: CGPoint(x: 720, y: y))
            var previews: [Placement] = []
            for i in 1...steps {
                let x = 720 * (1 - CGFloat(i) / CGFloat(steps))
                if let preview = move(x, y, at: Double(i) / 120), previews.last != preview {
                    previews.append(preview)
                }
            }
            expect(previews == [.left], "horizontal drag at title-bar height never turns into a quarter")
            expect(move(0, y - 4, at: 2) == .left)
            expect(move(0, y - 28, at: 3) == .topLeft, "slide up to opt into a corner")
        }
    }

    intent = DragIntent(start: CGPoint(x: 720, y: 55))
    expect(move(1439, 50) == .right)
    expect(move(1439, 0) == .topRight)
    expect(move(720, 0) == .full, "retarget before releasing")
    expect(move(720, 300) == nil, "release in the interior clears the last target")

    intent = DragIntent(start: CGPoint(x: 10, y: 300))
    expect(move(5, 302) == nil, "small motion on click is ignored")
    expect(move(5, 360) == .left)
    expect(intent.update(cursor: CGPoint(x: 5, y: 360), time: 1, screens: [screen], bypass: true) == nil)
    expect(move(5, 360) == nil, "releasing Option without moving stays bypassed")
    expect(move(12, 368) == nil, "microscopic hand jitter after Option stays bypassed")
    expect(move(32, 360) == nil, "Option clears the wider hold zone")
    expect(move(5, 360) == .left, "deliberate movement after releasing Option re-enables snapping")
    expect(move(10, 300) == nil, "returning to the grab point cancels")
}

func testWindowOverhang() {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let window = CGRect(x: 0, y: 33, width: 756, height: 515)
    var intent = DragIntent(start: CGPoint(x: 687, y: 50))
    func move(_ x: CGFloat, _ y: CGFloat = 50, bypass: Bool = false) -> Placement? {
        intent.update(cursor: CGPoint(x: x, y: y), time: 0, screens: [screen], original: window, bypass: bypass)
    }

    expect(move(640) == nil, "a small overhang leaves the window free")
    expect(move(623) == .left, "pushing past an outer edge snaps even when grabbed on the far side")
    expect(move(635) == .left, "a little hand motion at the threshold doesn't flicker")
    expect(move(100) == .left, "only 169 points remain visible, with the cursor at x=100")
    expect(move(100) == .left, "holding still keeps the preview")
    expect(move(161) == nil, "pulling back cancels even deep into the overhang")
    expect(move(100) == .left)
    expect(move(100, bypass: true) == nil)
    expect(move(106) == nil, "microscopic drift after Option stays bypassed")
    expect(move(140) == nil, "pulling back onto the desktop after Option does not re-snap")
    expect(move(100, 0) == .topLeft, "explicit corners win")
    expect(move(600, 0) == .full, "the top center still fills the desktop")

    intent = DragIntent(start: CGPoint(x: 687, y: 50))
    expect(move(100) == .left, "quick release without intermediate events")
    intent = DragIntent(start: CGPoint(x: 520, y: 50))
    expect(move(456) == .left, "same overhang from another grab point")
    expect(move(490) == nil, "back inside the exit threshold")
    expect(move(520, 900) == .bottomLeft, "a long vertical drag along the left side chooses a quarter")

    // Grabbing the far side of a full-width or half-width window should snap
    // with nearly the same push past the edge as grabbing the near side.
    let full = CGRect(x: 0, y: 33, width: 1512, height: 869)
    var lhsToRight = DragIntent(start: CGPoint(x: 80, y: 53))
    expect(lhsToRight.update(cursor: CGPoint(x: 144, y: 53), time: 0, screens: [screen], original: full) == .right,
           "grabbing LHS of a wide window and dragging right snaps promptly")
    var rhsToLeft = DragIntent(start: CGPoint(x: 1432, y: 53))
    expect(rhsToLeft.update(cursor: CGPoint(x: 1368, y: 53), time: 0, screens: [screen], original: full) == .left,
           "grabbing RHS of a wide window and dragging left snaps promptly")

    let right = window.offsetBy(dx: 756, dy: 0)
    intent = DragIntent(start: CGPoint(x: 825, y: 50))
    expect(intent.update(cursor: CGPoint(x: 1412, y: 50), time: 0, screens: [screen], original: right) == .right)
    let neighbor = screen.offsetBy(dx: screen.width, dy: 0)
    intent = DragIntent(start: CGPoint(x: 825, y: 50))
    for t in [0.0, 1.0] {
        expect(intent.update(cursor: CGPoint(x: 1412, y: 50), time: t,
                             screens: [screen, neighbor], original: right) == nil, "straddling displays stays free")
        expect(intent.deadline == nil)
    }
    let outside = window.offsetBy(dx: -300, dy: 0)
    intent = DragIntent(start: CGPoint(x: 200, y: 50))
    expect(intent.update(cursor: CGPoint(x: 260, y: 50), time: 0, screens: [screen], original: outside) == nil,
           "bringing a window back onscreen never snaps it to the side it's leaving")
    expect(intent.update(cursor: CGPoint(x: 190, y: 400), time: 0, screens: [screen], original: outside) == nil,
           "a small sideways drift on an already clipped window stays free")
}

func testDragWindowCorners() {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let left = CGRect(x: 0, y: 33, width: 756, height: 868)
    let grab = CGPoint(x: 560, y: 53)

    // Approximate window origins from the screen recording. The pointer is
    // still well clear of the corner even after the window has nearly vanished.
    let paths: [[(CGFloat, CGFloat)]] = [
        [(-130, 200), (-148, 248), (-256, 428), (-364, 616), (-434, 752)],
        [(-98, 404), (-250, 586), (-258, 602)],
        [(-330, 634), (-366, 714), (-400, 800), (-414, 844)],
        [(-140, 280), (-248, 546), (-260, 722)],
        [(-202, 778), (-198, 804)]
    ]
    for path in paths {
        for right in [false, true] {
            let original = right ? left.offsetBy(dx: left.width, dy: 0) : left
            let start = CGPoint(x: right ? screen.width - grab.x : grab.x, y: grab.y)
            var intent = DragIntent(start: start)
            for (x, y) in path {
                let p = CGPoint(x: start.x + (right ? -x : x), y: y + 20)
                let result = intent.update(cursor: p, time: 0, screens: [screen], original: original)
                expect(result == (right ? .bottomRight : .bottomLeft), "downward drag at window origin (\(x), \(y))")
            }
        }
    }

    var intent = DragIntent(start: grab)
    func move(_ dx: CGFloat, _ dy: CGFloat, bypass: Bool = false) -> Placement? {
        let cursor = CGPoint(x: grab.x + dx, y: grab.y + dy)
        return intent.update(cursor: cursor, time: 0, screens: [screen], original: left, bypass: bypass)
    }
    expect(move(0, 50) == nil, "ordinary adjustments stay free")
    expect(move(0, 160) == .bottomLeft, "pull a half straight down to quarter it")
    expect(move(0, 400) == .bottomLeft)
    expect(move(0, 410, bypass: true) == nil)
    expect(move(0, 400) == nil, "small motion after releasing Option stays bypassed")
    expect(move(0, 450) == .bottomLeft, "deliberate push after releasing Option re-arms")
    expect(move(0, 300) == nil, "reversing cancels while the window still hangs offscreen")
    expect(move(0, 90) == nil)
    expect(move(-100, 180) == .bottomLeft, "another push works without releasing the mouse")
    expect(move(0, 0) == nil)
    expect(move(-230, 25) == .left)
    expect(move(-230, 220) == .bottomLeft, "promote an active half without hunting for the corner")
    expect(move(-230, 130) == .left, "reverse the vertical movement to return to half")
    expect(move(0, 0) == nil)
    expect(move(200, 400) == nil, "pulling into the middle of the desktop clears the side")
    expect(move(0, 0) == nil)
    expect(move(-550, 220) == .bottomLeft, "a side pointer must not mask a window corner")
    expect(move(-550, 0) == .left, "a horizontal title bar drag still selects half")

    for right in [false, true] {
        let frame = CGRect(x: right ? 756 : 0, y: 467, width: 756, height: 434)
        let start = CGPoint(x: frame.midX, y: 487)
        var upward = DragIntent(start: start)
        let p = CGPoint(x: start.x + (right ? 100 : -100), y: 50)
        let visible = CGRect(x: 0, y: 33, width: 1512, height: 869)
        expect(upward.update(cursor: p, time: 0, screens: [screen], original: frame,
                             visibleFrame: { _ in visible }) == (right ? .topRight : .topLeft),
               "use the work area under the menu bar")
    }
    var shared = DragIntent(start: grab)
    let p = CGPoint(x: grab.x - 200, y: 480)
    for adjacent in [screen.offsetBy(dx: -screen.width, dy: 0), screen.offsetBy(dx: 0, dy: screen.height)] {
        expect(shared.update(cursor: p, time: 0, screens: [screen, adjacent], original: left) != .bottomLeft,
               "an adjacent display keeps the route through the corner open")
    }
}

func testChangingDragDirection() {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let visible = CGRect(x: 0, y: 33, width: 1512, height: 869)

    for right in [false, true] {
        let frame = CGRect(x: right ? 756 : 0, y: 33, width: 756, height: 868)
        let start = CGPoint(x: right ? 912 : 600, y: 53)
        let quarter: Placement = right ? .bottomRight : .bottomLeft
        let half: Placement = right ? .right : .left
        var intent = DragIntent(start: start)
        func drag(_ outward: CGFloat, _ down: CGFloat, time: Double = 0) -> Placement? {
            let p = CGPoint(x: start.x + (right ? outward : -outward), y: start.y + down)
            return intent.update(cursor: p, time: time, screens: [screen], original: frame, visibleFrame: { _ in visible })
        }

        // At 6.2 s, pulling back from a quarter briefly lit up a half while
        // the horizontal overhang was still large enough for the side rule.
        expect(drag(194, 555) == quarter)
        expect(drag(192, 520) == quarter)
        for (x, y) in [(190, 500), (190, 480), (185, 440), (160, 360), (128, 260)] {
            expect(drag(CGFloat(x), CGFloat(y)) == nil, "withdrawing vertically should never flash a half")
        }

        // 7.4–12.6 s: after the downward stroke the pointer pauses, then moves
        // sideways for hundreds of points while y changes by about 20.
        for steps in [1, 12, 120] {
            intent = DragIntent(start: start)
            expect(drag(36, 223) == quarter)
            expect(drag(140, 431) == quarter)
            expect(drag(140, 431, time: 1) == quarter)
            var sequence: [Placement?] = [quarter]
            for i in 1...steps {
                let fraction = CGFloat(i) / CGFloat(steps)
                let result = drag(140 + 444 * fraction, 431 + 22 * fraction, time: 1 + 4 * fraction)
                if sequence.last != result { sequence.append(result) }
            }
            expect(sequence == [quarter, half], "turn once, without intermediate flashes")
            expect(drag(584, 453, time: 10) == half, "release or pause retains the new half")
        }

        // Second turn at 19.7 s, including a small upward wobble.
        intent = DragIntent(start: start)
        expect(drag(90, 225) == quarter)
        expect(drag(128, 277) == quarter)
        expect(drag(178, 279) == quarter, "ignore short side drift")
        expect(drag(224, 285) == half)
        expect(drag(324, 275) == half)
        expect(drag(388, 273) == half)
        expect(drag(472, 305) == half)
        expect(drag(472, 390) == quarter, "a new downward push selects a quarter again")
        expect(drag(360, 390) == nil, "moving back into the desktop cancels")
        expect(drag(0, 0) == nil)

        // The turn should also work before a quarter of the window is outside.
        expect(drag(0, 230) == quarter)
        expect(drag(100, 235) == half)
        expect(drag(100, 235) == half)
        expect(drag(0, 235) == nil)
    }
}

func testSteeringAlongEdges() {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let visible = CGRect(x: 0, y: 33, width: 1512, height: 869)
    let frames = [
        visible,
        CGRect(x: 0, y: 33, width: 756, height: 869),
        CGRect(x: 0, y: 467, width: 756, height: 435),
        CGRect(x: 260, y: 150, width: 980, height: 600)
    ]
    for right in [false, true] {
        let upper: Placement = right ? .topRight : .topLeft
        let lower: Placement = right ? .bottomRight : .bottomLeft
        let half: Placement = right ? .right : .left
        let edge: CGFloat = right ? screen.maxX - 1 : 0
        for frame in frames {
            let original = right ? frame.offsetBy(dx: screen.maxX - frame.maxX - frame.minX, dy: 0) : frame
            let start = CGPoint(x: original.midX, y: original.minY + 20)
            var intent = DragIntent(start: start)
            func move(_ x: CGFloat, _ y: CGFloat) -> Placement? {
                intent.update(cursor: CGPoint(x: x, y: y), time: 0, screens: [screen],
                              original: original, visibleFrame: { _ in visible })
            }

            // A single diagonal should never flash full-screen on the way to an upper corner,
            // and true diagonals (starting below the top strip) should show a single preview.
            for count in [1, 12, 120] {
                intent = DragIntent(start: start)
                var previews: [Placement?] = []
                for i in 1...count {
                    let t = CGFloat(i) / CGFloat(count)
                    let result = move(start.x + (edge - start.x) * t, start.y * (1 - t))
                    if result != (previews.last ?? nil) { previews.append(result) }
                }
                expect(!previews.contains(.full), "diagonal never flashes fill from \(original)")
                expect(previews.last == upper, "diagonal ends on upper corner from \(original)")
                if original.minY > visible.minY {
                    expect(previews == [upper], "one diagonal, one preview from \(original)")
                }
            }

            intent = DragIntent(start: start)
            let centered = abs(start.x - screen.midX) < screen.width * 0.2
            expect(move(start.x, 0) == (centered ? .full : upper),
                   "a vertical pull fills at the top center and picks the upper corner off to the side")
            intent = DragIntent(start: start)
            _ = move(edge + (right ? -100 : 100), 350)
            expect(move(edge, 490) == half, "the side midpoint wins over window overhang")
            expect(move(edge, 910) == lower)
            expect(move(edge, 480) == half)
            expect(move(edge, 112) == upper)
            expect(move(edge, 460) == half)
        }
    }

    // A diagonal wholly inside the desktop should never light up a corner.
    let small = CGRect(x: 600, y: 475, width: 350, height: 300)
    var free = DragIntent(start: CGPoint(x: 740, y: 495))
    expect(free.update(cursor: CGPoint(x: 340, y: 180), time: 1, screens: [screen],
                       original: small, visibleFrame: { _ in visible }) == nil)

    // Dragging diagonally toward the top-center must still fill instead of
    // snapping to a corner well inside the top maximize band.
    let centered = CGRect(x: 400, y: 200, width: 800, height: 500)
    var toTop = DragIntent(start: CGPoint(x: 800, y: 220))
    expect(toTop.update(cursor: CGPoint(x: 490, y: 5), time: 0, screens: [screen],
                        original: centered, visibleFrame: { _ in visible }) == .full,
           "top-center maximize is not stolen by nearMenu")
    expect(toTop.update(cursor: CGPoint(x: 501, y: 5), time: 0.1, screens: [screen],
                        original: centered, visibleFrame: { _ in visible }) == .full)
    expect(toTop.update(cursor: CGPoint(x: 499, y: 5), time: 0.2, screens: [screen],
                        original: centered, visibleFrame: { _ in visible }) == .full,
           "no flicker around x=500 on the top edge")

    let rightHalf = CGRect(x: 756, y: 33, width: 756, height: 869)
    var fromRight = DragIntent(start: CGPoint(x: 1134, y: 53))
    expect(fromRight.update(cursor: CGPoint(x: 500, y: 5), time: 0, screens: [screen],
                            original: rightHalf, visibleFrame: { _ in visible }) == .full,
           "dragging a right-half window to top-center fills")
    let leftHalf = CGRect(x: 0, y: 33, width: 756, height: 869)
    var fromLeft = DragIntent(start: CGPoint(x: 378, y: 53))
    expect(fromLeft.update(cursor: CGPoint(x: 1012, y: 5), time: 0, screens: [screen],
                           original: leftHalf, visibleFrame: { _ in visible }) == .full,
           "dragging a left-half window to top-center fills")

    // Grabbing near a side edge and pulling inward must not flash that side.
    var pullInLeft = DragIntent(start: CGPoint(x: 10, y: 450))
    expect(pullInLeft.update(cursor: CGPoint(x: 19, y: 450), time: 0, screens: [screen],
                             original: leftHalf, visibleFrame: { _ in visible }) == nil,
           "pulling away from the left edge stays free")
    var pullInRight = DragIntent(start: CGPoint(x: 1502, y: 450))
    expect(pullInRight.update(cursor: CGPoint(x: 1493, y: 450), time: 0, screens: [screen],
                              original: rightHalf, visibleFrame: { _ in visible }) == nil,
           "pulling away from the right edge stays free")
    var pushLeft = DragIntent(start: CGPoint(x: 10, y: 450))
    expect(pushLeft.update(cursor: CGPoint(x: 2, y: 450), time: 0, screens: [screen],
                           original: leftHalf, visibleFrame: { _ in visible }) == .left,
           "pushing further into the left edge still snaps")

    // A wide window grabbed off-center must not mismatch frame side vs cursor side.
    let wide = CGRect(x: 100, y: 200, width: 1100, height: 500)
    var offCenter = DragIntent(start: CGPoint(x: 1050, y: 220))
    expect(offCenter.update(cursor: CGPoint(x: 920, y: 120), time: 0, screens: [screen],
                            original: wide, visibleFrame: { _ in visible }) == nil,
           "off-center grab stays free inside desktop")

    // Dragging a bottom-left window up with a mild leftward lean should easily
    // select top-left without forcing the pointer all the way into the corner.
    let bottomLeft = CGRect(x: 0, y: 467, width: 756, height: 435)
    var riseUpLeft = DragIntent(start: CGPoint(x: 378, y: 487))
    expect(riseUpLeft.update(cursor: CGPoint(x: 340, y: 260), time: 0, screens: [screen],
                             original: bottomLeft, visibleFrame: { _ in visible }) == .topLeft,
           "rising up-left from bottom-left easily selects top-left")
    let bottomRight = CGRect(x: 756, y: 467, width: 756, height: 435)
    var riseUpRight = DragIntent(start: CGPoint(x: 1134, y: 487))
    expect(riseUpRight.update(cursor: CGPoint(x: 1172, y: 260), time: 0, screens: [screen],
                              original: bottomRight, visibleFrame: { _ in visible }) == .topRight,
           "rising up-right from bottom-right easily selects top-right")

    // Dragging a tall window mostly left with mild downward drift should select
    // the full left half, not prematurely hijack into the bottom-left corner.
    let tall = CGRect(x: 200, y: 33, width: 900, height: 869)
    var shallowDownLeft = DragIntent(start: CGPoint(x: 650, y: 53))
    expect(shallowDownLeft.update(cursor: CGPoint(x: 150, y: 203), time: 0, screens: [screen],
                                  original: tall, visibleFrame: { _ in visible }) == .left,
           "dragging left with mild downward drift selects left half")
    var shallowToEdge = DragIntent(start: CGPoint(x: 650, y: 53))
    expect(shallowToEdge.update(cursor: CGPoint(x: 10, y: 210), time: 0, screens: [screen],
                                original: tall, visibleFrame: { _ in visible }) == .left,
           "reaching the upper-left edge with mild downward drift selects left half")
    var steepDownLeft = DragIntent(start: CGPoint(x: 650, y: 53))
    expect(steepDownLeft.update(cursor: CGPoint(x: 420, y: 260), time: 0, screens: [screen],
                                original: tall, visibleFrame: { _ in visible }) == .bottomLeft,
           "a genuinely diagonal down-left push still selects bottom-left")

    // Dragging left-and-slightly-down across the screen should not trigger
    // bottom-left early and get stuck on it while continuing toward the left edge.
    let nearLeft = CGRect(x: 200, y: 100, width: 756, height: 750)
    var curveLeft = DragIntent(start: CGPoint(x: 578, y: 120))
    expect(curveLeft.update(cursor: CGPoint(x: 380, y: 260), time: 0, screens: [screen],
                            original: nearLeft, visibleFrame: { _ in visible }) == nil,
           "moderate down-left pass does not prematurely trigger bottom-left")
    expect(curveLeft.update(cursor: CGPoint(x: 100, y: 310), time: 0.1, screens: [screen],
                            original: nearLeft, visibleFrame: { _ in visible }) == .left,
           "continuing left selects full left half")

    // Pulling a right-half (or left-half) window steeply downward with modest
    // inward hand drift should still easily trigger the lower corner.
    var rightDownDrift = DragIntent(start: CGPoint(x: 1134, y: 53))
    expect(rightDownDrift.update(cursor: CGPoint(x: 1089, y: 240), time: 0, screens: [screen],
                                 original: rightHalf, visibleFrame: { _ in visible }) == .bottomRight,
           "right-half downward pull tolerates slight leftward trackpad drift")
    var leftDownDrift = DragIntent(start: CGPoint(x: 378, y: 53))
    expect(leftDownDrift.update(cursor: CGPoint(x: 423, y: 240), time: 0, screens: [screen],
                                original: leftHalf, visibleFrame: { _ in visible }) == .bottomLeft,
           "left-half downward pull tolerates slight rightward drift symmetrically")

    // Once locked into an upper corner, a flat drag outward widens to the side
    // half; the physical 64x64 corner stays on the upper corner.
    for right in [false, true] {
        let upper: Placement = right ? .topRight : .topLeft
        let lower: Placement = right ? .bottomRight : .bottomLeft
        let half: Placement = right ? .right : .left
        let orig = right ? bottomRight : bottomLeft
        let start = CGPoint(x: orig.midX, y: orig.minY + 20)
        var turnTop = DragIntent(start: start)
        func step(_ x: CGFloat, _ y: CGFloat, _ t: Double) -> Placement? {
            let px = right ? screen.maxX - x : x
            return turnTop.update(cursor: CGPoint(x: px, y: y), time: t, screens: [screen],
                                  original: orig, visibleFrame: { _ in visible })
        }
        expect(step(320, 160, 0.0) == upper, "lock into upper corner")
        expect(step(300, 150, 0.05) == upper, "small drift keeps the upper corner")
        expect(step(220, 152, 0.1) == half, "a flat drag outward widens to the side half")
        expect(step(220, 152, 0.35) == half, "holding still keeps the widened half")
        expect(step(160, 162, 0.45) == half, "continuing outward stays on the half")
        expect(step(5, 110, 0.55) == upper, "the pointer in the upper end of the side edge picks the quarter")
        expect(step(5, 40, 0.65) == upper, "entering the physical corner re-selects the upper corner")

        // Steering up or down out of an active half promotes to the upper/lower quarter.
        let quarterWin = CGRect(x: right ? 757 : 30, y: 415, width: 725, height: 535)
        let qStart = CGPoint(x: quarterWin.midX, y: quarterWin.minY + 25)
        var videoPath = DragIntent(start: qStart)
        func vStep(_ x: CGFloat, _ y: CGFloat, _ t: Double) -> Placement? {
            let px = right ? screen.maxX - x : x
            return videoPath.update(cursor: CGPoint(x: px, y: y), time: t, screens: [screen],
                                    original: quarterWin, visibleFrame: { _ in visible })
        }
        expect(vStep(375, 600, 0.1) == lower, "1/4 window 30pt from edge dragged down snaps to lower quarter")

        // Starting from an active half, moving up promotes to upper quarter and holds all the way up.
        var steerUp = DragIntent(start: qStart)
        func uStep(_ x: CGFloat, _ y: CGFloat, _ t: Double) -> Placement? {
            let px = right ? screen.maxX - x : x
            return steerUp.update(cursor: CGPoint(x: px, y: y), time: t, screens: [screen],
                                  original: quarterWin, visibleFrame: { _ in visible })
        }
        expect(uStep(270, 440, 0.1) == half, "pushing left locks full half")
        expect(uStep(290, 360, 0.3) == upper, "steering up from active half promotes to upper quarter")
        expect(uStep(300, 120, 0.6) == upper, "continuing up holds upper quarter")
        expect(uStep(40, 50, 0.9) == upper, "reaching physical top corner keeps upper quarter")

        // Steering down from an active half promotes to lower quarter; reversing returns to half.
        var steerDown = DragIntent(start: CGPoint(x: right ? screen.maxX - 378 : 378, y: 200))
        let topQuarter = CGRect(x: right ? 756 : 0, y: 33, width: 756, height: 435)
        func dStep(_ x: CGFloat, _ y: CGFloat, _ t: Double) -> Placement? {
            let px = right ? screen.maxX - x : x
            return steerDown.update(cursor: CGPoint(x: px, y: y), time: t, screens: [screen],
                                    original: topQuarter, visibleFrame: { _ in visible })
        }
        expect(dStep(290, 200, 0.1) == half, "pushing 1/4 window left locks full half")
        expect(dStep(290, 290, 0.3) == lower, "steering down from active half promotes to lower quarter")
        expect(dStep(290, 220, 0.5) == half, "reversing back up returns to half")

        // Turning horizontally outward from a steered lower quarter widens promptly
        // back to full half (after ~72pt, not all the way off-screen).
        let midWin = CGRect(x: right ? 772 : 0, y: 240, width: 740, height: 500)
        var steerThenWiden = DragIntent(start: CGPoint(x: right ? screen.maxX - 520 : 520, y: 270))
        func wStep(_ x: CGFloat, _ y: CGFloat, _ t: Double) -> Placement? {
            let px = right ? screen.maxX - x : x
            return steerThenWiden.update(cursor: CGPoint(x: px, y: y), time: t, screens: [screen],
                                         original: midWin, visibleFrame: { _ in visible })
        }
        expect(wStep(450, 285, 0.1) == half, "initial push selects half")
        expect(wStep(420, 460, 0.3) == lower, "steering down promotes to lower quarter")
        expect(wStep(340, 460, 0.5) == half, "turning 80pt horizontally outward widens right back to half")
        expect(wStep(260, 460, 0.7) == half, "continuing horizontally stays on half")
        expect(wStep(260, 540, 0.9) == lower, "a new downward push selects lower quarter again")
    }
}

// One steering rule once a side is engaged by window overhang: the latest deliberate
// motion picks the target. Diagonal or vertical picks a quarter, flat outward the half,
// angles in between keep the current choice.
func testSteeringByDirection() {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let visible = CGRect(x: 0, y: 33, width: 1512, height: 869)
    for right in [false, true] {
        let half: Placement = right ? .right : .left
        let upper: Placement = right ? .topRight : .topLeft
        let lower: Placement = right ? .bottomRight : .bottomLeft
        let window = CGRect(x: 212, y: 300, width: 600, height: 420)
        let original = right ? window.offsetBy(dx: screen.maxX - window.maxX - window.minX, dy: 0) : window
        let grab = CGPoint(x: original.midX, y: original.minY + 15)
        func path(_ points: [(CGFloat, CGFloat)]) -> [Placement?] {
            var intent = DragIntent(start: grab)
            var previews: [Placement?] = []
            var from = CGPoint(x: right ? screen.maxX - grab.x : grab.x, y: grab.y)
            var time = 0.0
            for (x, y) in points {
                for k in 1...30 {
                    let f = CGFloat(k) / 30
                    let p = CGPoint(x: from.x + (x - from.x) * f, y: from.y + (y - from.y) * f)
                    time += 0.008
                    let result = intent.update(cursor: CGPoint(x: right ? screen.maxX - p.x : p.x, y: p.y),
                                               time: time, screens: [screen], original: original,
                                               visibleFrame: { _ in visible })
                    if previews.isEmpty || previews.last! != result { previews.append(result) }
                }
                from = CGPoint(x: x, y: y)
            }
            return previews
        }
        // Points are written for the left side and mirrored for the right.
        expect(path([(362, 315), (162, 515)]) == [nil, half, lower],
               "a 45° diagonal from the half reaches the lower quarter before the edge")
        expect(path([(112, 600)]) == [nil, half, lower], "one steady diagonal toward the lower corner")
        expect(path([(362, 315), (62, 420)]) == [nil, half], "a shallow drift outward stays on the half")
        expect(path([(212, 315), (212, 520)]) == [nil, half, lower], "straight down from the half")
        expect(path([(212, 315), (212, 120)]) == [nil, half, upper], "straight up from the half")
        expect(path([(212, 315), (212, 520), (72, 525)]) == [nil, half, lower, half],
               "a flat push outward widens the quarter back to the half")
        expect(path([(212, 315), (212, 335), (207, 300), (212, 330), (202, 310)]) == [nil, half],
               "vertical jitter never flashes a quarter")
        expect(path([(212, 80), (62, 85)]) == [nil, upper, half],
               "after rising into the upper quarter, a flat drag outward picks the half")
        expect(path([(212, 80), (12, 5)]) == [nil, upper], "pushing into the physical corner keeps the quarter")

        // A window already at the top cannot rise further, so a short push up from its half is enough.
        let tall = right ? CGRect(x: 756, y: 33, width: 756, height: 869) : CGRect(x: 0, y: 33, width: 756, height: 869)
        let tallGrab = CGPoint(x: right ? screen.maxX - 378 : 378, y: 45)
        func tallPath(_ points: [(CGFloat, CGFloat)]) -> [Placement?] {
            var intent = DragIntent(start: tallGrab)
            var previews: [Placement?] = []
            var from = CGPoint(x: 378, y: 45)
            for (x, y) in points {
                for k in 1...30 {
                    let f = CGFloat(k) / 30
                    let p = CGPoint(x: from.x + (x - from.x) * f, y: from.y + (y - from.y) * f)
                    let result = intent.update(cursor: CGPoint(x: right ? screen.maxX - p.x : p.x, y: p.y),
                                               time: 0, screens: [screen], original: tall,
                                               visibleFrame: { _ in visible })
                    if previews.isEmpty || previews.last! != result { previews.append(result) }
                }
                from = CGPoint(x: x, y: y)
            }
            return previews
        }
        expect(tallPath([(250, 47), (240, 20)]) == [nil, half, upper], "half at the top, nudged up, picks the upper quarter")
        expect(tallPath([(250, 47), (120, 47)]) == [nil, half], "sliding along the top stays on the half")
        expect(tallPath([(290, 33), (247, 5), (72, 5)]).suffix(2) == [half, upper],
               "dragging along the menu bar inside the corner zone picks the upper quarter right away")
        expect(tallPath([(250, 300), (250, 60), (250, 30)]).last == upper,
               "returning to the top from below and nudging up picks the upper quarter")
        expect(!tallPath([(250, 47), (240, 300), (240, 60), (240, 2)]).contains(.full),
               "rising from the half into the upper corner never flashes full")
        expect(tallPath([(378, 2)]) == [nil, upper], "a half window pulled straight up picks its upper quarter")
        expect(tallPath([(200, 70)]) == [nil, half], "a slight downward drift while pushing out stays on the half")
        expect(path([(212, 315), (462, 320)]) == [nil, half, nil], "pulling back inward cancels")
        expect(path([(212, 315), (302, 318), (262, 316)]) == [nil, half, nil, half],
               "returning to where the snap was lost brings it back")
        expect(path([(212, 315), (302, 318), (282, 316)]) == [nil, half, nil],
               "a partial return short of the loss point stays free")
        expect(path([(212, 315), (290, 316), (282, 316), (290, 316), (282, 316)]) == [nil, half, nil],
               "jitter past the cancel point never flickers the snap back")
        expect(path([(212, 315), (512, 318), (452, 316)]) == [nil, half, nil],
               "a long retreat is a new gesture")
    }
}

// Grabbing a window right at a side edge touches that edge from the first frame.
// That contact is not a push into the edge, so dragging down or up is judged by the
// window, and the lower and upper quarters lock instead of the half.
func testDragStartingAtSideEdge() {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let visible = CGRect(x: 0, y: 33, width: 1512, height: 869)
    for right in [false, true] {
        let half: Placement = right ? .right : .left
        let upper: Placement = right ? .topRight : .topLeft
        let lower: Placement = right ? .bottomRight : .bottomLeft
        func mirror(_ p: CGPoint) -> CGPoint { right ? CGPoint(x: screen.maxX - p.x, y: p.y) : p }
        func path(_ window: CGRect, grab: CGPoint, _ points: [(CGFloat, CGFloat)]) -> [Placement?] {
            let original = right ? CGRect(x: screen.maxX - window.maxX, y: window.minY,
                                          width: window.width, height: window.height) : window
            var intent = DragIntent(start: mirror(grab))
            var previews: [Placement?] = []
            var from = grab
            for (x, y) in points {
                for k in 1...40 {
                    let f = CGFloat(k) / 40
                    let p = CGPoint(x: from.x + (x - from.x) * f, y: from.y + (y - from.y) * f)
                    let result = intent.update(cursor: mirror(p), time: 0, screens: [screen],
                                               original: original, visibleFrame: { _ in visible })
                    if previews.isEmpty || previews.last! != result { previews.append(result) }
                }
                from = CGPoint(x: x, y: y)
            }
            return previews
        }
        let low = CGRect(x: -25, y: 530, width: 620, height: 500)
        let grab = CGPoint(x: 10, y: 545)
        expect(path(low, grab: grab, [(8, 700), (5, 850)]) == [nil, lower],
               "dragging down from an edge grab locks the lower quarter without a half first")
        expect(path(low, grab: grab, [(2, 640), (0, 760)]) == [nil, lower],
               "drifting into the edge while dragging down still locks the lower quarter")
        expect(path(low, grab: grab, [(5, 300), (3, 120)]) == [nil, upper],
               "dragging up along the edge reaches the upper quarter")
        expect(path(low, grab: grab, [(1, 548)]) == [nil, half], "a sideways push into the edge still picks the half")
        expect(path(low, grab: grab, [(200, 545), (2, 500)]) == [nil, half],
               "leaving the edge and coming back follows the edge again")
        let mid = CGRect(x: -25, y: 200, width: 620, height: 600)
        expect(path(mid, grab: CGPoint(x: 10, y: 215), [(6, 500), (4, 700)]) == [nil, lower],
               "a mid-height window dragged down from an edge grab locks the lower quarter")

        // The pointer stops on the last pixel of either side (x 0 or 1511).
        let free = CGRect(x: 500, y: 200, width: 600, height: 400)
        let edge: CGFloat = right ? 1 : 0
        expect(path(free, grab: CGPoint(x: 712, y: 215), [(edge, 400), (edge, 520)]) == [nil, half, lower],
               "sliding down along the side from its half picks the lower quarter well before the bottom")
        expect(path(free, grab: CGPoint(x: 712, y: 215), [(edge, 400), (edge, 520), (edge, 460)]) ==
               [nil, half, lower, half], "sliding back up returns to the half")
        expect(path(free, grab: CGPoint(x: 712, y: 215), [(edge, 400), (30, 520), (45, 640)]) == [nil, half, lower],
               "drifting inward while sliding down keeps the lower quarter")
    }
}

func testDragAcrossDisplays() {
    let a = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let b = CGRect(x: 1440, y: -200, width: 1920, height: 1080)
    let c = CGRect(x: -400, y: -900, width: 1440, height: 900)
    var intent = DragIntent(start: CGPoint(x: 720, y: 450))
    func move(_ x: CGFloat, _ y: CGFloat, _ time: Double) -> Placement? {
        intent.update(cursor: CGPoint(x: x, y: y), time: time, screens: [a, b, c])
    }

    expect(move(1439.5, 300, 0) == nil, "no flash while crossing a shared edge")
    expect(intent.deadline != nil)
    expect(move(1440, 300, 0.15) == nil)
    expect(intent.display == b, "exact seam belongs to the destination")
    expect(move(1442, 300, 0.24) == nil, "a new display starts a fresh pause")
    expect(move(1442, 330, 0.32) == nil)
    expect(move(1445, 331, 0.39) == nil, "sliding does not count as pausing")
    expect(move(1445, 331, 0.55) == .left, "pause despite small hand movements")
    expect(intent.deadline == nil)
    expect(move(1445, -120, 0.6) == .topLeft, "unshared part of the edge")
    expect(move(1430, 250, 0.61) == nil, "no preview carries back across a seam")
    expect(move(1500, 250, 0.62) == nil)
    expect(intent.deadline == nil, "leaving cancels the wakeup")
    expect(move(3359, 300, 0.7) == .right)
    expect(move(1439, 890, 0.8) == .bottomRight, "exposed part of a staggered display")
    expect(move(720, 0, 0.9) == nil, "stacked displays")
    expect(move(720, 0, 1.2) == .full)
    expect(move(720, -1, 1.21) == nil)
    expect(move(-400, -400, 1.3) == .left, "negative display origin")
    expect(move(320, -900, 1.4) == .full)
    expect(move(2000, -500, 1.5) == nil, "no target inside a gap")
    expect(intent.display == nil)
    expect(move(1439, 300, 2) == nil)
    expect(intent.update(cursor: CGPoint(x: 1439, y: 300), time: 2.1, screens: [a, b, c], bypass: true) == nil)
    expect(intent.deadline == nil, "Option cancels a pending pause")
    expect(move(1439, 300, 2.5) == nil, "releasing Option starts a fresh pause")

    // Rising diagonally toward an adjacent display must not trigger a shared-edge
    // corner snap or pause timer while the pointer is still well inside display a.
    let visA = CGRect(x: 0, y: 33, width: 1440, height: 867)
    let winOnA = CGRect(x: 640, y: 260, width: 800, height: 500)
    var acrossTop = DragIntent(start: CGPoint(x: 840, y: 280))
    for t in [0.0, 0.5, 1.0] {
        expect(acrossTop.update(cursor: CGPoint(x: 1120, y: 90), time: t, screens: [a, b],
                                original: winOnA, visibleFrame: { $0 == a ? visA : $0 }) == nil,
               "diagonal rise toward a shared seam stays free inside display a")
        expect(acrossTop.deadline == nil, "no premature seam pause well inside display a")
    }
    expect(acrossTop.update(cursor: CGPoint(x: 900, y: 5), time: 1.5, screens: [a, b],
                            original: winOnA, visibleFrame: { $0 == a ? visA : $0 }) == .full,
           "top edge near a shared side still fills instead of pausing for a corner")
    expect(acrossTop.deadline == nil)
    expect(acrossTop.update(cursor: CGPoint(x: 1439, y: 10), time: 2.0, screens: [a, b],
                            original: winOnA, visibleFrame: { $0 == a ? visA : $0 }) == nil,
           "pointer at the shared corner begins the seam pause")
    expect(acrossTop.deadline != nil)
    expect(acrossTop.update(cursor: CGPoint(x: 1439, y: 10), time: 2.3, screens: [a, b],
                            original: winOnA, visibleFrame: { $0 == a ? visA : $0 }) == .topRight,
           "pausing at the shared corner snaps")
}

func testWindowMotion() {
    let original = CGRect(x: 240, y: 100, width: 800, height: 500)
    expect(WindowMotion(original: original, current: original) == .pending, "text selection or a slow app")
    expect(WindowMotion(original: original, current: original.offsetBy(dx: 1, dy: 1)) == .pending)
    expect(WindowMotion(original: original, current: original.offsetBy(dx: -400, dy: 0)) == .moved)
    expect(WindowMotion(original: original, current: original.offsetBy(dx: 0, dy: 300)) == .moved)
    expect(WindowMotion(original: original, current: original.insetBy(dx: 50, dy: 0)) == .resized)
    expect(WindowMotion(original: original, current: original.insetBy(dx: 0, dy: 12)) == .resized)

    let workArea = CGRect(x: 0, y: 33, width: 1512, height: 869)
    let pinned = CGRect(x: 0, y: 33, width: 756, height: 869)
    expect(isMenuBarClampedDrag(start: CGPoint(x: 378, y: 53), cursor: CGPoint(x: 378, y: 5),
                                original: pinned, workArea: workArea, isDraggableChrome: true),
           "straight-up title bar drag from a menu-bar-pinned window is clamped")
    expect(!isMenuBarClampedDrag(start: CGPoint(x: 378, y: 53), cursor: CGPoint(x: 378, y: 5),
                                 original: pinned, workArea: workArea, isDraggableChrome: false),
           "interactive controls are not treated as clamped drags")
    expect(!isMenuBarClampedDrag(start: CGPoint(x: 378, y: 35), cursor: CGPoint(x: 378, y: 5),
                                 original: pinned, workArea: workArea, isDraggableChrome: true),
           "top resize border is excluded")
    expect(!isMenuBarClampedDrag(start: CGPoint(x: 378, y: 53), cursor: CGPoint(x: 410, y: 5),
                                 original: pinned, workArea: workArea, isDraggableChrome: true),
           "horizontal motion can move the window, so it must prove motion")
    expect(!isMenuBarClampedDrag(start: CGPoint(x: 378, y: 120), cursor: CGPoint(x: 378, y: 5),
                                 original: CGRect(x: 0, y: 100, width: 756, height: 500),
                                 workArea: workArea, isDraggableChrome: true),
           "unpinned windows are not clamped")
    expect(!isMenuBarClampedDrag(start: CGPoint(x: 378, y: 53), cursor: CGPoint(x: 378, y: 44),
                                 original: pinned, workArea: workArea, isDraggableChrome: true),
           "tiny upward twitch inside title bar does not qualify")

    expect(isDraggableChromeRole(kAXWindowRole, parentRole: nil))
    expect(isDraggableChromeRole(kAXToolbarRole, parentRole: nil))
    expect(isDraggableChromeRole(kAXGroupRole, parentRole: nil))
    expect(isDraggableChromeRole(kAXTabGroupRole, parentRole: nil))
    expect(isDraggableChromeRole("AXWebArea", parentRole: nil))
    expect(isDraggableChromeRole(kAXStaticTextRole, parentRole: kAXWindowRole))
    expect(!isDraggableChromeRole(kAXStaticTextRole, parentRole: kAXRadioButtonRole))
    expect(!isDraggableChromeRole(kAXButtonRole, parentRole: kAXWindowRole))
    expect(!isDraggableChromeRole(kAXTextFieldRole, parentRole: kAXToolbarRole))
    expect(!isDraggableChromeRole(kAXRadioButtonRole, parentRole: kAXGroupRole))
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

func testVerticalSteps() {
    for right in [false, true] {
        let half: Placement = right ? .right : .left
        let upper: Placement = right ? .topRight : .topLeft
        let lower: Placement = right ? .bottomRight : .bottomLeft
        expect(verticalStep(from: half, up: true) == .place(upper), "half up is the upper quarter")
        expect(verticalStep(from: upper, up: true) == .stay, "upper quarter up stays")
        expect(verticalStep(from: upper, up: false) == .place(half), "upper quarter down is the half")
        expect(verticalStep(from: half, up: false) == .place(lower), "half down is the lower quarter")
        expect(verticalStep(from: lower, up: false) == .hide, "lower quarter down hides")
        expect(verticalStep(from: lower, up: true) == .place(half), "lower quarter up is the half")
    }
    for other: Placement? in [nil, .full, .top, .bottom] {
        expect(verticalStep(from: other, up: false) == .hide, "off a side, down hides")
        expect(verticalStep(from: other, up: true) == .unhide, "off a side, up undoes the hide")
    }

    expect(horizontalStep(from: .topLeft, right: true) == .place(.topRight), "top-left right is top-right")
    expect(horizontalStep(from: .topRight, right: false) == .place(.topLeft), "top-right left is top-left")
    expect(horizontalStep(from: .bottomLeft, right: true) == .place(.bottomRight), "bottom-left right is bottom-right")
    expect(horizontalStep(from: .bottomRight, right: false) == .place(.bottomLeft), "bottom-right left is bottom-left")
    for (quarter, right) in [(Placement.topLeft, false), (.topRight, true), (.bottomLeft, false), (.bottomRight, true)] {
        expect(horizontalStep(from: quarter, right: right) == .stay, "a quarter already on that side stays")
    }
    for other: Placement? in [nil, .full, .left, .right] {
        expect(horizontalStep(from: other, right: false) == .place(.left), "otherwise left is the left half")
        expect(horizontalStep(from: other, right: true) == .place(.right), "otherwise right is the right half")
    }

    let visible = CGRect(x: 0, y: 33, width: 1512, height: 869)
    for placement: Placement in [.left, .right, .topLeft, .topRight, .bottomLeft, .bottomRight] {
        expect(sidePlacement(of: placementFrame(visible: visible, placement: placement), visible: visible) == placement,
               "recognizes \(placement)")
    }
    expect(sidePlacement(of: visible, visible: visible) == nil, "a full window is on no side")
    expect(sidePlacement(of: CGRect(x: 300, y: 200, width: 700, height: 500), visible: visible) == nil)
}

func testSpaceEdgePreference() {
    let edge = SpaceEdgePreference(domain: "com.windowresizer.tests.spaceedge" as CFString)
    edge.restore(nil)
    expect(edge.capture() == nil, "starts unset")
    expect(edge.disable(), "disabling changes an unset delay")
    expect(edge.capture() == SpaceEdgePreference.disabledDelay)
    expect(!edge.disable(), "disabling twice changes nothing, so the Dock is not restarted")
    expect(edge.restore(nil) && edge.capture() == nil, "an unset delay is removed again")
    edge.restore(0.5)
    expect(edge.capture() == 0.5, "a delay the user chose is kept")
    edge.disable()
    expect(edge.restore(0.5) && edge.capture() == 0.5, "and restored exactly")
    edge.restore(nil)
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
        testSnapAtDock()
        testPlacementDetection()
        testQuadrantPlacements()
        testVisibilityOrdering()
        testDragSnapPlacement()
        testDragIntent()
        testWindowOverhang()
        testDragWindowCorners()
        testChangingDragDirection()
        testSteeringAlongEdges()
        testSteeringByDirection()
        testDragStartingAtSideEdge()
        testDragAcrossDisplays()
        testWindowMotion()
        testTilingPreferences()
        testSpaceEdgePreference()
        testVerticalSteps()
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
