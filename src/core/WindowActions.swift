import AppKit
import ApplicationServices
import Foundation
import os

private let kMaxRecentWindows = 10
private let kMaxUndoSteps = 20
private let kMaxPickUndoWindows = 12
private let kMaxHideAllWindows = 60
private let kPickOverlapMinPx: CGFloat = 4.0
private let kPickOverlapMinRatio: CGFloat = 0.05
private let kPickAreaDominanceRatio: CGFloat = 1.05

private let actionsLog = Logger(subsystem: "com.windowresizer.app", category: "actions")

/// Orders picked windows back-to-front so larger windows never bury smaller overlapping ones.
/// Non-overlapping or similarly sized windows preserve the user's original pick order.
func orderPickedIndices(_ frames: [CGRect]) -> [Int] {
    let n = frames.count
    guard n > 1 else { return Array(frames.indices) }

    let areas = frames.map { max(0, $0.width) * max(0, $0.height) }
    var edges = Array(repeating: [Int](), count: n)
    var inDegree = Array(repeating: 0, count: n)

    for i in 0..<n {
        guard areas[i] > 0 else { continue }
        for j in (i + 1)..<n {
            guard areas[j] > 0 else { continue }
            let overlap = frames[i].intersection(frames[j])
            guard !overlap.isNull, overlap.width >= kPickOverlapMinPx, overlap.height >= kPickOverlapMinPx else {
                continue
            }
            let overlapArea = overlap.width * overlap.height
            guard overlapArea >= kPickOverlapMinRatio * min(areas[i], areas[j]) else { continue }

            if areas[i] > areas[j] * kPickAreaDominanceRatio {
                edges[i].append(j)
                inDegree[j] += 1
            } else if areas[j] > areas[i] * kPickAreaDominanceRatio {
                edges[j].append(i)
                inDegree[i] += 1
            }
        }
    }

    var ready = (0..<n).filter { inDegree[$0] == 0 }
    var order: [Int] = []
    order.reserveCapacity(n)
    while !ready.isEmpty {
        ready.sort()
        let u = ready.removeFirst()
        order.append(u)
        for v in edges[u] {
            inDegree[v] -= 1
            if inDegree[v] == 0 { ready.append(v) }
        }
    }
    return order
}

private let kVisibilityPermutationLimit = 7
private let kMinVisibleRatio: CGFloat = 0.25

private func subtract(_ rect: CGRect, _ cut: CGRect) -> [CGRect] {
    let hit = rect.intersection(cut)
    guard !hit.isNull, hit.width > 0, hit.height > 0 else { return [rect] }
    var pieces: [CGRect] = []
    if hit.minY > rect.minY { pieces.append(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: hit.minY - rect.minY)) }
    if hit.maxY < rect.maxY { pieces.append(CGRect(x: rect.minX, y: hit.maxY, width: rect.width, height: rect.maxY - hit.maxY)) }
    if hit.minX > rect.minX { pieces.append(CGRect(x: rect.minX, y: hit.minY, width: hit.minX - rect.minX, height: hit.height)) }
    if hit.maxX < rect.maxX { pieces.append(CGRect(x: hit.maxX, y: hit.minY, width: rect.maxX - hit.maxX, height: hit.height)) }
    return pieces
}

/// Fraction (0...1) of `frame` left uncovered by `cover`.
func visibleFraction(of frame: CGRect, coveredBy cover: [CGRect]) -> CGFloat {
    let area = frame.width * frame.height
    guard area > 0 else { return 1 }
    var remaining = [frame]
    for c in cover where !remaining.isEmpty {
        remaining = remaining.flatMap { subtract($0, c) }
    }
    return remaining.reduce(0) { $0 + $1.width * $1.height } / area
}

/// Back-to-front order for picked windows that maximizes how many stay visibly uncovered,
/// then how much of each shows. Ties keep the size/overlap order from `orderPickedIndices`.
func orderPickedForVisibility(_ frames: [CGRect]) -> [Int] {
    let baseline = orderPickedIndices(frames)
    let n = frames.count
    guard n > 1, n <= kVisibilityPermutationLimit else { return baseline }

    func score(_ order: [Int]) -> (count: Int, total: CGFloat) {
        var count = 0
        var total: CGFloat = 0
        for (pos, idx) in order.enumerated() {
            let front = order[(pos + 1)...].map { frames[$0] }
            let fraction = visibleFraction(of: frames[idx], coveredBy: front)
            if fraction >= kMinVisibleRatio { count += 1 }
            total += fraction
        }
        return (count, total)
    }

    var best = baseline
    var bestScore = score(baseline)
    var current = Array(0..<n)

    func permute(_ k: Int) {
        if k == n {
            let s = score(current)
            if s.count > bestScore.count || (s.count == bestScore.count && s.total > bestScore.total + 0.001) {
                best = current
                bestScore = s
            }
            return
        }
        for i in k..<n {
            current.swapAt(k, i)
            permute(k + 1)
            current.swapAt(k, i)
        }
    }
    permute(0)
    return best
}

func visibleWindowIndices(framesFrontToBack: [CGRect], screens: [DisplayInfo]) -> [Int] {
    guard !framesFrontToBack.isEmpty else { return [] }
    var visible: [Int] = []
    var inFront: [CGRect] = []
    for i in framesFrontToBack.indices {
        let frame = framesFrontToBack[i]
        if !isFrameCovered(frame, inFront: inFront, screens: screens) {
            visible.append(i)
        }
        inFront.append(frame)
    }
    return visible.isEmpty ? [0] : visible
}

struct HidePlan: Equatable {
    let occludedPids: [pid_t]
    let visiblePidsBackToFront: [pid_t]
}

func planHide(
    windowsFrontToBack: [(pid: pid_t, frame: CGRect)],
    screens: [DisplayInfo]
) -> HidePlan {
    let visible = visibleWindowIndices(framesFrontToBack: windowsFrontToBack.map(\.frame), screens: screens)
    var visiblePidsFrontToBack: [pid_t] = []
    var visiblePidSet = Set<pid_t>()
    for i in visible {
        let pid = windowsFrontToBack[i].pid
        if visiblePidSet.insert(pid).inserted {
            visiblePidsFrontToBack.append(pid)
        }
    }
    var occludedPids: [pid_t] = []
    var occludedPidSet = Set<pid_t>()
    for entry in windowsFrontToBack.reversed() {
        if !visiblePidSet.contains(entry.pid) && occludedPidSet.insert(entry.pid).inserted {
            occludedPids.append(entry.pid)
        }
    }
    return HidePlan(occludedPids: occludedPids, visiblePidsBackToFront: Array(visiblePidsFrontToBack.reversed()))
}

struct RestorePlan: Equatable {
    let leadCoverIndex: Int?
    let batchHiddenPids: [pid_t]
    let waitForBatch: Bool
    let remainingVisibleBackToFront: [Int]
}

func planRestore(
    windowsFrontToBack: [(pid: pid_t, frame: CGRect)],
    hiddenPids: Set<pid_t>,
    screens: [DisplayInfo]
) -> RestorePlan {
    let visible = visibleWindowIndices(framesFrontToBack: windowsFrontToBack.map(\.frame), screens: screens)
    guard let leadCover = visible.last else {
        return RestorePlan(leadCoverIndex: nil, batchHiddenPids: [], waitForBatch: false, remainingVisibleBackToFront: [])
    }
    let leadPid = windowsFrontToBack[leadCover].pid
    var batchHiddenPids: [pid_t] = []
    var seen = Set<pid_t>()
    for entry in windowsFrontToBack.reversed() {
        if entry.pid != leadPid &&
           hiddenPids.contains(entry.pid) &&
           seen.insert(entry.pid).inserted {
            batchHiddenPids.append(entry.pid)
        }
    }
    guard !batchHiddenPids.isEmpty else {
        return RestorePlan(leadCoverIndex: nil, batchHiddenPids: [], waitForBatch: false, remainingVisibleBackToFront: [])
    }
    let remaining = Array(visible.dropLast().reversed())
    return RestorePlan(
        leadCoverIndex: leadCover,
        batchHiddenPids: batchHiddenPids,
        waitForBatch: !remaining.isEmpty,
        remainingVisibleBackToFront: remaining
    )
}

private func rectsOverlapSignificantly(_ a: CGRect, _ b: CGRect) -> Bool {
    let hit = a.intersection(b)
    return !hit.isNull && hit.width >= kPickOverlapMinPx && hit.height >= kPickOverlapMinPx
}

func minimalRaiseIndices(
    desiredFrontToBack: [(id: CGWindowID, frame: CGRect)],
    screens: [DisplayInfo],
    currentOnScreen: [OnScreenWindow]
) -> [Int] {
    guard !desiredFrontToBack.isEmpty else { return [] }
    let visible = visibleWindowIndices(framesFrontToBack: desiredFrontToBack.map(\.frame), screens: screens)
    let visibleIDs = visible.map { desiredFrontToBack[$0].id }

    for k in 0...visible.count {
        let suffix = visible[k...]
        if visibleIDs[k...].contains(0) { continue }
        let raisedIDs = Set(visibleIDs[..<k].filter { $0 != 0 })
        let remaining = currentOnScreen.filter { !raisedIDs.contains($0.id) }

        var suffixMatches = true
        var allowedInFront = Set<CGWindowID>()
        for idx in suffix {
            let target = desiredFrontToBack[idx]
            guard let pos = remaining.firstIndex(where: { $0.id == target.id }) else {
                suffixMatches = false
                break
            }
            for ahead in remaining[..<pos] {
                if !allowedInFront.contains(ahead.id) && rectsOverlapSignificantly(ahead.frame, target.frame) {
                    suffixMatches = false
                    break
                }
            }
            if !suffixMatches { break }
            allowedInFront.insert(target.id)
        }
        if suffixMatches {
            return Array(visible[..<k].reversed())
        }
    }
    return Array(visible.reversed())
}

enum ArrowStep: Equatable {
    case place(Placement)
    case stay
    case hide
    /// Bring back what the last step down hid.
    case unhide
}

/// The up and down arrows climb a side: its lower quarter, its half, its upper quarter.
/// Down from the lower quarter, or from anywhere off a side, hides; up undoes that.
func verticalStep(from current: Placement?, up: Bool) -> ArrowStep {
    switch (current, up) {
    case (.left?, true): return .place(.topLeft)
    case (.right?, true): return .place(.topRight)
    case (.left?, false): return .place(.bottomLeft)
    case (.right?, false): return .place(.bottomRight)
    case (.topLeft?, true), (.topRight?, true): return .stay
    case (.topLeft?, false): return .place(.left)
    case (.topRight?, false): return .place(.right)
    case (.bottomLeft?, true): return .place(.left)
    case (.bottomRight?, true): return .place(.right)
    case (_, true): return .unhide
    case (_, false): return .hide
    }
}

/// Left and right move a quarter across to the other quarter on the same row, and keep
/// it when it is already on that side. Anything else takes the half on that side.
func horizontalStep(from current: Placement?, right: Bool) -> ArrowStep {
    switch (current, right) {
    case (.topLeft?, true): return .place(.topRight)
    case (.topRight?, false): return .place(.topLeft)
    case (.bottomLeft?, true): return .place(.bottomRight)
    case (.bottomRight?, false): return .place(.bottomLeft)
    case (.topLeft?, false), (.topRight?, true), (.bottomLeft?, false), (.bottomRight?, true): return .stay
    default: return .place(right ? .right : .left)
    }
}

/// The side or quarter a window fills, quarters first since a quarter also lies inside its half.
func sidePlacement(of frame: CGRect, visible: CGRect) -> Placement? {
    let order: [Placement] = [.topLeft, .bottomLeft, .topRight, .bottomRight, .left, .right]
    return order.first { isFramePlaced(frame, visible: visible, placement: $0) }
}

private struct HistoryStep {
    var windows: [WindowState] = []
    var focused: Window?
}

struct PickTarget {
    let window: Window
    var placement: Placement?
}

final class WindowActions {
    static let shared = WindowActions()

    private var recentWindows: [Window] = []
    private var undoStack: [HistoryStep] = []
    private var redoStack: [HistoryStep] = []
    private var lastSplit: [Window] = []
    private var lastHide = HistoryStep()
    /// Set while the last action was a step down that hid a window, so the next step up brings it back.
    private var justHid = false
    private var observer: AXObserver?

    private init() {}

    private func isFinder(_ pid: pid_t) -> Bool {
        runningApp(pid)?.bundleIdentifier == "com.apple.finder"
    }

    private func noteFocusedWindow(_ w: Window?) {
        guard let w, w.pid != getpid() else { return }
        recentWindows.removeAll { $0 == w }
        recentWindows.insert(w, at: 0)
        if recentWindows.count > kMaxRecentWindows {
            recentWindows.removeLast()
        }
    }

    private func pruneRecentWindows() {
        recentWindows.removeAll { !isWindowAlive($0) }
    }

    fileprivate func focusedWindowChanged(_ element: AXUIElement) {
        var w = windowFromElement(element)
        if w == nil {
            var pid: pid_t = 0
            if AXUIElementGetPid(element, &pid) == .success {
                w = focusedWindowOfApp(pid)
            }
        }
        noteFocusedWindow(w)
    }

    private func observeApp(_ pid: pid_t) {
        if let old = observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(old), .defaultMode)
            observer = nil
        }

        var newObserver: AXObserver?
        let callback: AXObserverCallback = { _, element, _, _ in
            WindowActions.shared.focusedWindowChanged(element)
        }
        guard AXObserverCreate(pid, callback, &newObserver) == .success, let newObserver else { return }
        let app = AXUIElementCreateApplication(pid)
        guard AXObserverAddNotification(newObserver, app, kAXFocusedWindowChangedNotification as CFString, nil) == .success else {
            return
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(newObserver), .defaultMode)
        observer = newObserver
    }

    func followApp(_ pid: pid_t) {
        noteFocusedWindow(focusedWindowOfApp(pid))
        observeApp(pid)
    }

    private func sortFrontToBack(_ states: inout [WindowState]) {
        guard states.count > 1 else { return }
        let order = onScreenWindowIDs()
        var rank: [CGWindowID: Int] = [:]
        rank.reserveCapacity(order.count)
        for (idx, id) in order.enumerated() where rank[id] == nil {
            rank[id] = idx
        }
        let fallback = order.count
        states.sort {
            (rank[windowNumber($0.window)] ?? fallback) < (rank[windowNumber($1.window)] ?? fallback)
        }
    }

    private func captureStep(_ windows: [Window], known: [Window: WindowGeometry] = [:]) -> HistoryStep {
        var seen = Set<Window>()
        var byApp: [pid_t: [Window]] = [:]
        for w in windows where seen.insert(w).inserted {
            byApp[w.pid, default: []].append(w)
        }
        var states = parallelMap(Array(byApp.values)) { group -> [WindowState] in
            let hidden = group.first.map { isAppHidden($0.pid) } ?? false
            return group.compactMap { w in
                guard let geom = known[w] ?? getWindowGeometry(w) else { return nil }
                return WindowState(window: w, frame: geom.frame, appHidden: hidden, minimized: geom.minimized)
            }
        }.flatMap { $0 }
        sortFrontToBack(&states)
        return HistoryStep(windows: states, focused: frontmostWindow())
    }

    private func pushBounded(_ stack: inout [HistoryStep], _ step: HistoryStep) {
        guard !step.windows.isEmpty else { return }
        stack.insert(step, at: 0)
        if stack.count > kMaxUndoSteps {
            stack.removeLast()
        }
    }

    @discardableResult
    private func pushUndo(_ windows: [Window], known: [Window: WindowGeometry] = [:]) -> HistoryStep {
        let step = captureStep(windows, known: known)
        pushBounded(&undoStack, step)
        redoStack.removeAll()
        return step
    }

    @discardableResult
    private func hideWindowStates(_ states: [WindowState]) -> Int {
        guard !states.isEmpty else { return 0 }
        let plan = planHide(
            windowsFrontToBack: states.map { ($0.window.pid, $0.frame) },
            screens: displays()
        )
        var byPid: [pid_t: [WindowState]] = [:]
        for s in states {
            byPid[s.window.pid, default: []].append(s)
        }

        func hideOnePid(_ pid: pid_t) -> Int {
            guard let group = byPid[pid] else { return 0 }
            // macOS unhides Finder as soon as no other app is visible, so minimize its windows instead.
            if isFinder(pid) || group.allSatisfy({ !$0.appHidden && $0.minimized }) {
                return group.reduce(0) { $0 + (minimizeWindow($1.window) ? 1 : 0) }
            }
            return hideApp(pid) ? group.count : 0
        }

        var count = 0
        if !plan.occludedPids.isEmpty {
            var occludedIDs = Set<CGWindowID>()
            for pid in plan.occludedPids {
                count += hideOnePid(pid)
                for s in byPid[pid] ?? [] {
                    let id = windowNumber(s.window)
                    if id != 0 { occludedIDs.insert(id) }
                }
            }
            if !plan.visiblePidsBackToFront.isEmpty && !occludedIDs.isEmpty {
                waitUntilOffScreen(occludedIDs, timeoutMs: 100)
            }
        }

        let visiblePids = plan.visiblePidsBackToFront
        for (idx, pid) in visiblePids.enumerated() {
            count += hideOnePid(pid)
            guard idx < visiblePids.count - 1 else { continue }
            let currentFrames = (byPid[pid] ?? []).map(\.frame)
            let frontFrames = visiblePids[(idx + 1)...].flatMap { (byPid[$0] ?? []).map(\.frame) }
            if currentFrames.contains(where: { cur in frontFrames.contains { rectsOverlapSignificantly(cur, $0) } }) {
                let ids = Set((byPid[pid] ?? []).map { windowNumber($0.window) }.filter { $0 != 0 })
                waitUntilOffScreen(ids, timeoutMs: 80)
            }
        }
        return count
    }

    @discardableResult
    private func showWindowStates(
        _ toShow: [WindowState],
        focused: Window?,
        restoreFrames: Bool,
        known: [Window: WindowGeometry],
        currentFocused: Window?
    ) -> Int {
        guard !toShow.isEmpty else { return 0 }
        let screens = displays()
        let hiddenPids = Set(toShow.map(\.window.pid)).filter { isAppHidden($0) }
        let plan = planRestore(
            windowsFrontToBack: toShow.map { ($0.window.pid, $0.frame) },
            hiddenPids: hiddenPids,
            screens: screens
        )

        var restored = 0
        var lastFocused: Window?

        func isMinimized(_ w: Window) -> Bool {
            known[w]?.minimized ?? isWindowMinimized(w)
        }

        func offScreenTargets(_ states: [WindowState], pids: Set<pid_t>) -> [(pid: pid_t, id: CGWindowID)] {
            states.compactMap { s in
                guard pids.contains(s.window.pid) || isMinimized(s.window) else { return nil }
                let id = windowNumber(s.window)
                return id != 0 ? (s.window.pid, id) : nil
            }
        }

        func prepare(_ states: [WindowState]) {
            if restoreFrames {
                restored += restoreWindowPlacements(states, known: known)
            } else {
                for s in states where isMinimized(s.window) { unminimize(s.window) }
                restored += states.count
            }
        }

        func focusInOrder(_ indices: [Int], othersFor: (Int, CGWindowID) -> Set<CGWindowID>) {
            for (pos, idx) in indices.enumerated() {
                let w = toShow[idx].window
                focusWindow(w)
                lastFocused = w
                if pos < indices.count - 1 {
                    waitUntilAbove(w, others: othersFor(idx, windowNumber(w)), timeoutMs: 150)
                }
            }
        }

        if let leadIdx = plan.leadCoverIndex {
            let lead = toShow[leadIdx]
            let leadPid = lead.window.pid
            if hiddenPids.contains(leadPid) { unhideApp(leadPid, force: true) }
            prepare(toShow.filter { $0.window.pid == leadPid })
            let leadID = windowNumber(lead.window)
            if leadID != 0 { waitUntilOnScreen([(leadPid, leadID)], timeoutMs: 150) }
            focusWindow(lead.window)
            lastFocused = lead.window

            let existingOthers = Set(
                regularOnScreenWindowList()
                    .filter { $0.id != leadID && rectsOverlapSignificantly($0.frame, lead.frame) }
                    .map(\.id)
            )
            waitUntilAbove(lead.window, others: existingOthers, requireActive: true, timeoutMs: 150)

            for pid in plan.batchHiddenPids { unhideApp(pid, force: true) }
            let rest = toShow.filter { $0.window.pid != leadPid }
            prepare(rest)
            if plan.waitForBatch {
                waitUntilOnScreen(offScreenTargets(rest, pids: Set(plan.batchHiddenPids)), timeoutMs: 150)
            }

            let allShowIDs = Set(toShow.map { windowNumber($0.window) }.filter { $0 != 0 })
            focusInOrder(plan.remainingVisibleBackToFront) { _, id in allShowIDs.subtracting([id]) }
        } else {
            for pid in hiddenPids { unhideApp(pid, force: true) }
            let targets = offScreenTargets(toShow, pids: hiddenPids)
            prepare(toShow)
            if !targets.isEmpty { waitUntilOnScreen(targets, timeoutMs: 150) }

            let currentOnScreen = regularOnScreenWindowList()
            let raiseOrder = minimalRaiseIndices(
                desiredFrontToBack: toShow.map { (windowNumber($0.window), $0.frame) },
                screens: screens,
                currentOnScreen: currentOnScreen
            )
            let allCurrentIDs = Set(currentOnScreen.map(\.id))
            focusInOrder(raiseOrder) { idx, id in
                let frame = toShow[idx].frame
                let overlapping = Set(
                    currentOnScreen
                        .filter { $0.id != id && rectsOverlapSignificantly($0.frame, frame) }
                        .map(\.id)
                )
                return overlapping.isEmpty ? allCurrentIDs.subtracting([id]) : overlapping
            }
        }

        if let f = focused, f != lastFocused,
           toShow.contains(where: { $0.window == f }),
           lastFocused != nil || currentFocused != f {
            focusWindow(f)
        }
        return restored
    }

    @discardableResult
    private func restoreStep(_ step: HistoryStep, current: HistoryStep) -> Int {
        let start = CFAbsoluteTimeGetCurrent()
        let known = Dictionary(uniqueKeysWithValues: current.windows.map {
            ($0.window, WindowGeometry(frame: $0.frame, minimized: $0.minimized))
        })
        let alive = step.windows.filter { known[$0.window] != nil }

        let restored = hideWindowStates(alive.filter { $0.appHidden || $0.minimized })
            + showWindowStates(
                alive.filter { !$0.appHidden && !$0.minimized },
                focused: step.focused,
                restoreFrames: true,
                known: known,
                currentFocused: current.focused
            )

        let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
        actionsLog.notice("Restored \(restored) of \(step.windows.count) window(s) in \(elapsedMs) ms")
        return restored
    }

    private func place(_ placement: Placement) {
        guard let w = frontmostWindow(), let geom = getWindowGeometry(w) else { return }
        pushUndo([w], known: [w: geom])
        placeWindow(w, placement, geometry: geom)
    }

    private func split(stacked: Bool) {
        noteFocusedWindow(frontmostWindow())
        pruneRecentWindows()

        guard recentWindows.count >= 2 else {
            place(.full)
            return
        }

        let a = recentWindows[0]
        let b = recentWindows[1]
        let firstHalf: Placement = stacked ? .top : .left
        let secondHalf: Placement = stacked ? .bottom : .right

        let geoms = parallelMap([a, b]) { getWindowGeometry($0) }
        guard let ga = geoms[0], let gb = geoms[1] else { return }
        let screens = displays()
        let visA = displayForWindowFrame(ga.frame, in: screens).visibleFrame
        let visB = displayForWindowFrame(gb.frame, in: screens).visibleFrame

        let bHidden = isAppHidden(b.pid)
        let alreadySplitAB = !bHidden && isFramePlaced(ga.frame, visible: visA, placement: firstHalf) && isFramePlaced(gb.frame, visible: visB, placement: secondHalf)
        let alreadySplitBA = !bHidden && isFramePlaced(gb.frame, visible: visB, placement: firstHalf) && isFramePlaced(ga.frame, visible: visA, placement: secondHalf)
        var bIsFirst = false
        if alreadySplitAB {
            bIsFirst = true
        } else if !alreadySplitBA {
            bIsFirst = stacked ? ga.frame.midY > gb.frame.midY : ga.frame.midX > gb.frame.midX
        }

        let first = bIsFirst ? b : a
        let second = bIsFirst ? a : b
        let firstGeom = bIsFirst ? gb : ga
        let secondGeom = bIsFirst ? ga : gb

        pushUndo([first, second], known: [a: ga, b: gb])
        if bHidden {
            unhideApp(b.pid, force: true)
            let bID = windowNumber(b)
            if bID != 0 {
                waitUntilOnScreen([(b.pid, bID)], timeoutMs: 150)
            }
        }
        placeWindows([(first, firstHalf, firstGeom), (second, secondHalf, secondGeom)], screens: screens)

        let bTarget = placementFrame(visible: visB, placement: bIsFirst ? firstHalf : secondHalf)
        let current = regularOnScreenWindowList()
        let bID = windowNumber(b)
        let aID = windowNumber(a)
        let bPos = current.firstIndex(where: { $0.id == bID })
        let bBuried = !gb.minimized && (bPos.map { pos in
            current[..<pos].contains { $0.id != aID && rectsOverlapSignificantly($0.frame, bTarget) }
        } ?? true)
        if bBuried {
            focusWindow(b)
            waitUntilAbove(b, others: Set(current.filter { $0.id != aID && $0.id != bID && rectsOverlapSignificantly($0.frame, bTarget) }.map(\.id)), timeoutMs: 150)
            focusWindow(a)
        } else {
            raiseWindow(a)
        }
        lastSplit = [first, second]
    }

    private func unhide() {
        let hidden = lastHide
        lastHide = HistoryStep()
        let current = captureStep(hidden.windows.map(\.window))
        let currentByWin = Dictionary(uniqueKeysWithValues: current.windows.map { ($0.window, $0) })
        let anyStillHidden = hidden.windows.contains { s in
            guard let now = currentByWin[s.window] else { return false }
            return now.appHidden || (!s.minimized && now.minimized)
        }
        guard anyStillHidden else {
            actionsLog.notice("Unhide: nothing hidden by the last hide")
            NSSound.beep()
            return
        }
        pushBounded(&undoStack, current)
        redoStack.removeAll()
        restoreStep(hidden, current: current)
    }

    private func step(right: Bool) {
        guard let w = frontmostWindow(), let geom = getWindowGeometry(w) else { return }
        let visible = displayForWindowFrame(geom.frame, in: displays()).visibleFrame
        let current = geom.minimized ? nil : sidePlacement(of: geom.frame, visible: visible)
        guard case .place(let placement) = horizontalStep(from: current, right: right) else { return }
        pushUndo([w], known: [w: geom])
        placeWindow(w, placement, geometry: geom)
    }

    private func step(up: Bool) {
        if up && justHid {
            justHid = false
            unhide()
            return
        }
        guard let w = frontmostWindow(), let geom = getWindowGeometry(w), !geom.minimized else {
            if up { unhide() } else { NSSound.beep() }
            return
        }
        let visible = displayForWindowFrame(geom.frame, in: displays()).visibleFrame
        switch verticalStep(from: sidePlacement(of: geom.frame, visible: visible), up: up) {
        case .place(let placement):
            pushUndo([w], known: [w: geom])
            placeWindow(w, placement, geometry: geom)
        case .stay:
            break
        case .hide:
            justHid = hide()
        case .unhide:
            unhide()
        }
    }

    /// Hides the app instead of minimizing, so the window goes at once without the Dock's animation.
    @discardableResult
    private func hide() -> Bool {
        guard let current = frontmostWindow(), let curGeom = getWindowGeometry(current) else { return false }
        let screens = displays()
        var known: [Window: WindowGeometry] = [current: curGeom]
        var targets = [current]

        let curVisible = displayForWindowFrame(curGeom.frame, in: screens).visibleFrame
        if lastSplit.contains(current) && !doesFrameFillScreen(curGeom.frame, visible: curVisible) {
            targets = lastSplit.filter { w in
                if w == current { return true }
                guard !isAppHidden(w.pid), let g = getWindowGeometry(w), !g.minimized else { return false }
                let vis = displayForWindowFrame(g.frame, in: screens).visibleFrame
                guard !doesFrameFillScreen(g.frame, visible: vis) else { return false }
                known[w] = g
                return true
            }
        }

        var toHide: [Window] = []
        var pids = Set<pid_t>()
        for w in targets {
            if !isFinder(w.pid) && !pids.insert(w.pid).inserted { continue }
            toHide.append(w)
        }
        guard !toHide.isEmpty else { return false }

        let saved = pushUndo(toHide, known: known)
        lastHide = saved
        return hideWindowStates(saved.windows) > 0
    }

    private func hideAll() {
        let windows = onScreenWindowsFrontToBack(limit: kMaxHideAllWindows)
        guard !windows.isEmpty else { return }
        let saved = pushUndo(windows)
        lastHide = saved
        hideWindowStates(saved.windows)
    }

    private func moveInHistory(from: inout [HistoryStep], to: inout [HistoryStep]) {
        while !from.isEmpty {
            let saved = from.removeFirst()
            let current = captureStep(saved.windows.map(\.window))
            if current.windows.isEmpty { continue }

            pushBounded(&to, current)
            restoreStep(saved, current: current)
            return
        }
    }

    private func restoreSnapshot(_ snapshot: [SnapshotWindow]) {
        guard !snapshot.isEmpty else {
            actionsLog.notice("Snapshot: none taken yet")
            NSSound.beep()
            return
        }
        let targets = snapshotTargets(snapshot)
        guard !targets.isEmpty else {
            actionsLog.notice("Snapshot: none of its windows are open")
            NSSound.beep()
            return
        }
        let current = pushUndo(targets.map(\.window))
        restoreStep(HistoryStep(windows: targets, focused: targets.first?.window), current: current)
        actionsLog.notice("Snapshot: placed \(targets.count) of \(snapshot.count) windows")
    }

    func runAction(_ action: KeybindingAction, snapshot: [SnapshotWindow]) {
        actionsLog.notice("Action: \(action.rawValue, privacy: .public)")
        if action != .unhide { justHid = false }
        switch action {
        case .resizeLeft: step(right: false)
        case .resizeRight: step(right: true)
        case .fullscreen: place(.full)
        case .splitSideBySide: split(stacked: false)
        case .splitStacked: split(stacked: true)
        case .hide: step(up: false)
        case .unhide: step(up: true)
        case .hideAll: hideAll()
        case .undo: moveInHistory(from: &undoStack, to: &redoStack)
        case .redo: moveInHistory(from: &redoStack, to: &undoStack)
        case .restoreSnapshot: restoreSnapshot(snapshot)
        case .windowPicker: break
        }
    }

    func pickWindows(_ windows: [Window]) {
        pickWindows(windows.map { PickTarget(window: $0, placement: nil) })
    }

    func pickWindows(_ picks: [PickTarget]) {
        guard !picks.isEmpty else { return }
        justHid = false
        let start = CFAbsoluteTimeGetCurrent()
        let targets = picks.map(\.window)
        let geoms = parallelMap(targets) { getWindowGeometry($0) }
        let screens = displays()
        var known: [Window: WindowGeometry] = [:]
        let frames: [CGRect] = zip(picks, geoms).map { pick, g in
            guard let g else { return .zero }
            known[pick.window] = g
            guard let placement = pick.placement else { return g.frame }
            return placementFrame(visible: displayForWindowFrame(g.frame, in: screens).visibleFrame, placement: placement)
        }
        let placed = picks.contains { $0.placement != nil }
        let order = placed ? orderPickedForVisibility(frames) : orderPickedIndices(frames)
        let ordered = order.map { (window: targets[$0], frame: frames[$0]) }

        let front = frontmostWindow()
        let anyVisible = ordered.contains { !isAppHidden($0.window.pid) && !(known[$0.window]?.minimized ?? false) }
        let onScreen = anyVisible ? onScreenWindowsFrontToBack(limit: kMaxPickUndoWindows + 1) : []
        var affected: [Window] = front.map { [$0] } ?? []
        for item in ordered {
            if let idx = onScreen.firstIndex(of: item.window) {
                affected.append(contentsOf: onScreen[..<idx])
            }
            affected.append(item.window)
        }
        pushUndo(affected, known: known)

        let desiredFrontToBack = ordered.reversed().map {
            WindowState(window: $0.window, frame: $0.frame, appHidden: false, minimized: false)
        }
        showWindowStates(desiredFrontToBack, focused: ordered.last?.window, restoreFrames: placed, known: known, currentFocused: front)
        for item in ordered { noteFocusedWindow(item.window) }

        let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
        actionsLog.notice("Picker: opened \(ordered.count) window(s) in \(elapsedMs) ms")
    }

    func snapDraggedWindow(_ window: Window, from original: CGRect, current: CGRect, to target: CGRect, in visible: CGRect) {
        justHid = false
        if target != original {
            pushUndo([window], known: [window: WindowGeometry(frame: original, minimized: false)])
        }
        moveWindow(window, to: target, from: current, in: visible)
        noteFocusedWindow(window)
    }

    func recentWindow(_ number: Int) -> Window? {
        let current = frontmostWindow()
        var n = 0
        for w in windowsFrontToBack(limit: number + 1) {
            if let current, w == current { continue }
            n += 1
            if n == number { return w }
        }
        return nil
    }
}
