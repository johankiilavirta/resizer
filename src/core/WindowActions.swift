import AppKit
import ApplicationServices
import Foundation
import os

private let kMaxRecentWindows = 10
private let kMaxUndoSteps = 20
private let kMaxPickUndoWindows = 12
private let kMaxHideAllWindows = 60

private let actionsLog = Logger(subsystem: "com.windowresizer.app", category: "actions")

private struct HistoryStep {
    var windows: [WindowState] = []
    var focused: Window?
}

final class WindowActions {
    static let shared = WindowActions()

    private var recentWindows: [Window] = []
    private var undoStack: [HistoryStep] = []
    private var redoStack: [HistoryStep] = []
    private var lastSplit: [Window] = []
    private var lastHide = HistoryStep()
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
        let order = onScreenWindowIDs()
        let rankOf: (WindowState) -> Int = { s in
            order.firstIndex(of: windowNumber(s.window)) ?? order.count
        }
        states.sort { rankOf($0) < rankOf($1) }
    }

    private func captureStep(_ windows: [Window]) -> HistoryStep {
        var states: [WindowState] = []
        for w in windows {
            if !states.contains(where: { $0.window == w }), let state = getWindowState(w) {
                states.append(state)
            }
        }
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
    private func pushUndo(_ windows: [Window]) -> HistoryStep {
        let step = captureStep(windows)
        pushBounded(&undoStack, step)
        redoStack.removeAll()
        return step
    }

    @discardableResult
    private func restoreStep(_ step: HistoryStep) -> Int {
        let restored = restoreWindowStates(step.windows)
        let visible = step.windows.reversed().filter { !$0.appHidden && !$0.minimized && isWindowAlive($0.window) }
        if visible.count == 1 {
            raiseWindow(visible[0].window)
        } else if visible.count > 1 {
            for (index, s) in visible.enumerated() {
                focusWindow(s.window)
                if index < visible.count - 1 {
                    waitUntilOnTop(s.window)
                }
            }
        }
        if let f = step.focused, isWindowAlive(f), !isAppHidden(f.pid), !isWindowMinimized(f) {
            focusWindow(f)
        }
        return restored
    }

    private func place(_ placement: Placement) {
        guard let w = frontmostWindow() else { return }
        pushUndo([w])
        placeWindow(w, placement)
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

        let alreadySplitAB = !isAppHidden(b.pid) && windowIsPlaced(a, firstHalf) && windowIsPlaced(b, secondHalf)
        let alreadySplitBA = !isAppHidden(b.pid) && windowIsPlaced(b, firstHalf) && windowIsPlaced(a, secondHalf)
        var bIsFirst = false
        if alreadySplitAB {
            bIsFirst = true
        } else if !alreadySplitBA, let fa = getWindowFrame(a), let fb = getWindowFrame(b) {
            bIsFirst = stacked ? fa.midY > fb.midY : fa.midX > fb.midX
        }

        let first = bIsFirst ? b : a
        let second = bIsFirst ? a : b

        pushUndo([first, second])
        unhideApp(b.pid)
        placeWindow(first, firstHalf)
        placeWindow(second, secondHalf)
        raiseWindow(a)
        lastSplit = [first, second]
    }

    private func unhide() {
        let hidden = lastHide
        lastHide = HistoryStep()
        var windows: [Window] = []
        var anyStillHidden = false
        for s in hidden.windows where isWindowAlive(s.window) {
            windows.append(s.window)
            anyStillHidden = anyStillHidden || isAppHidden(s.window.pid) || (!s.minimized && isWindowMinimized(s.window))
        }
        guard anyStillHidden else {
            actionsLog.notice("Unhide: nothing hidden by the last hide")
            NSSound.beep()
            return
        }
        pushUndo(windows)
        restoreStep(hidden)
    }

    private func hide() {
        guard let current = frontmostWindow() else { return }

        var targets = [current]
        if lastSplit.contains(current) && !windowFillsScreen(current) {
            targets = lastSplit.filter { isWindowAlive($0) }
        }

        var toHide: [Window] = []
        var pids = Set<pid_t>()
        for w in targets {
            if isFinder(w.pid) || !pids.insert(w.pid).inserted { continue }
            toHide.append(w)
        }
        guard !toHide.isEmpty else { return }

        lastHide = pushUndo(toHide)
        for w in toHide { hideApp(w.pid) }
    }

    private func hideAll() {
        let windows = onScreenWindowsFrontToBack(limit: kMaxHideAllWindows)
        guard !windows.isEmpty else { return }
        lastHide = pushUndo(windows)
        var hidden = Set<pid_t>()
        for w in windows {
            // macOS unhides Finder as soon as no other app is visible, so minimize its windows instead.
            if isFinder(w.pid) {
                minimizeWindow(w)
            } else if hidden.insert(w.pid).inserted {
                hideApp(w.pid)
            }
        }
    }

    private func moveInHistory(from: inout [HistoryStep], to: inout [HistoryStep]) {
        while !from.isEmpty {
            let saved = from.removeFirst()
            let windows = saved.windows.map(\.window).filter { isWindowAlive($0) }
            if windows.isEmpty { continue }

            pushBounded(&to, captureStep(windows))
            let restored = restoreStep(saved)
            actionsLog.notice("Restored \(restored) of \(saved.windows.count) window(s)")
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
        pushUndo(targets.map(\.window))
        restoreStep(HistoryStep(windows: targets, focused: targets.first?.window))
        actionsLog.notice("Snapshot: placed \(targets.count) of \(snapshot.count) windows")
    }

    func runAction(_ action: KeybindingAction, snapshot: [SnapshotWindow]) {
        actionsLog.notice("Action: \(action.rawValue, privacy: .public)")
        switch action {
        case .resizeLeft: place(.left)
        case .resizeRight: place(.right)
        case .fullscreen: place(.full)
        case .splitSideBySide: split(stacked: false)
        case .splitStacked: split(stacked: true)
        case .hide: hide()
        case .unhide: unhide()
        case .hideAll: hideAll()
        case .undo: moveInHistory(from: &undoStack, to: &redoStack)
        case .redo: moveInHistory(from: &redoStack, to: &undoStack)
        case .restoreSnapshot: restoreSnapshot(snapshot)
        case .windowPicker: break
        }
    }

    private func windowsAffectedByPick(_ target: Window) -> [Window] {
        var result: [Window] = frontmostWindow().map { [$0] } ?? []
        if !isAppHidden(target.pid) && !isWindowMinimized(target) {
            let list = onScreenWindowsFrontToBack(limit: kMaxPickUndoWindows + 1)
            if let idx = list.firstIndex(of: target) {
                result.append(contentsOf: list[..<idx])
            }
        }
        result.append(target)
        return result
    }

    func pickWindows(_ targets: [Window]) {
        let affected = targets.flatMap { windowsAffectedByPick($0) }
        pushUndo(affected)
        for target in targets {
            actionsLog.notice("Picker: focusing \(runningApp(target.pid)?.localizedName ?? "", privacy: .public)")
            bringToFront(target)
            if !waitUntilOnTop(target) {
                focusWindow(target)
                waitUntilOnTop(target)
            }
            noteFocusedWindow(target)
        }
    }

    func recentWindow(_ number: Int) -> Window? {
        let current = frontmostWindow()
        var n = 0
        for w in windowsFrontToBack(limit: kMaxRecentWindows) {
            if let current, w == current { continue }
            n += 1
            if n == number { return w }
        }
        return nil
    }
}
