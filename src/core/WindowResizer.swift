import AppKit
import ApplicationServices
import Foundation
import os

private let kFrameMatchTolerancePx: CGFloat = 1.0
private let kPlacementOverlapRatio: CGFloat = 0.75
private let kPlacementEdgeSlackPx: CGFloat = 24.0
private let kFullscreenRatio: CGFloat = 0.95
private let kWaitPollIterations = 125
private let kWaitPollIntervalUs: useconds_t = 2000

private let log = Logger(subsystem: "com.windowresizer.app", category: "windows")

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ identifier: UnsafeMutablePointer<CGWindowID>) -> AXError

struct Window: Equatable {
    let element: AXUIElement
    let pid: pid_t
    var number: CGWindowID = 0

    static func == (lhs: Window, rhs: Window) -> Bool {
        CFEqual(lhs.element, rhs.element)
    }
}

struct WindowState {
    let window: Window
    let frame: CGRect
    let appHidden: Bool
    let minimized: Bool
}

struct WindowInfo {
    let frame: CGRect
    let minimized: Bool
    let title: String
}

struct DisplayInfo {
    let uuid: String
    let visibleFrame: CGRect
}

enum Placement {
    case left, right, top, bottom, full
}

func parallelMap<T, U>(_ items: [T], _ transform: (T) -> U) -> [U] {
    guard items.count > 1 else { return items.map(transform) }
    let buffer = UnsafeMutablePointer<U>.allocate(capacity: items.count)
    defer { buffer.deallocate() }
    DispatchQueue.concurrentPerform(iterations: items.count) { i in
        autoreleasepool {
            buffer.advanced(by: i).initialize(to: transform(items[i]))
        }
    }
    return (0..<items.count).map { buffer.advanced(by: $0).move() }
}

private func isCFTrue(_ value: AnyObject) -> Bool {
    CFGetTypeID(value) == CFBooleanGetTypeID() && CFEqual(value, kCFBooleanTrue)
}

private func copyBool(_ el: AXUIElement, _ attr: String) -> Bool {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, attr as CFString, &value) == .success, let value else {
        return false
    }
    return isCFTrue(value)
}

private func copyAttributes(_ el: AXUIElement, _ names: [String]) -> [AnyObject]? {
    var values: CFArray?
    guard AXUIElementCopyMultipleAttributeValues(el, names as CFArray, [], &values) == .success,
          let array = values as? [AnyObject],
          array.count == names.count else {
        return nil
    }
    return array
}

private func axPoint(_ value: AnyObject) -> CGPoint? {
    guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    var out = CGPoint.zero
    return AXValueGetValue(value as! AXValue, .cgPoint, &out) ? out : nil
}

private func axSize(_ value: AnyObject) -> CGSize? {
    guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    var out = CGSize.zero
    return AXValueGetValue(value as! AXValue, .cgSize, &out) ? out : nil
}

private func setAXPoint(_ el: AXUIElement, _ attr: String, _ point: CGPoint) -> Bool {
    var copy = point
    guard let axVal = AXValueCreate(.cgPoint, &copy) else { return false }
    return AXUIElementSetAttributeValue(el, attr as CFString, axVal) == .success
}

private func setAXSize(_ el: AXUIElement, _ attr: String, _ size: CGSize) -> Bool {
    var copy = size
    guard let axVal = AXValueCreate(.cgSize, &copy) else { return false }
    return AXUIElementSetAttributeValue(el, attr as CFString, axVal) == .success
}

func flipY(_ r: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
    CGRect(x: r.origin.x, y: primaryScreenHeight - r.origin.y - r.size.height, width: r.size.width, height: r.size.height)
}

private func flipY(_ r: CGRect) -> CGRect {
    flipY(r, primaryScreenHeight: NSScreen.screens.first?.frame.size.height ?? 0)
}

func placementFrame(visible: CGRect, placement: Placement) -> CGRect {
    let leftWidth = floor(visible.size.width / 2.0)
    let topHeight = floor(visible.size.height / 2.0)
    var target = visible
    switch placement {
    case .left:
        target.size.width = leftWidth
    case .right:
        target.origin.x += leftWidth
        target.size.width -= leftWidth
    case .top:
        target.size.height = topHeight
    case .bottom:
        target.origin.y += topHeight
        target.size.height -= topHeight
    case .full:
        break
    }
    return target
}

func isFramePlaced(_ frame: CGRect, visible: CGRect, placement: Placement) -> Bool {
    guard visible.width > 0, visible.height > 0 else { return false }
    let target = placementFrame(visible: visible, placement: placement)

    // Only edges on the screen border must line up, so windows with a minimum size still count as placed.
    let shown = frame.intersection(visible)
    guard !shown.isNull, shown.width > 0, shown.height > 0 else { return false }
    let inside = shown.intersection(target)
    guard !inside.isNull,
          inside.width * inside.height >= kPlacementOverlapRatio * shown.width * shown.height else {
        return false
    }

    let near: (CGFloat, CGFloat) -> Bool = { abs($0 - $1) <= kPlacementEdgeSlackPx }
    if near(target.minX, visible.minX) && !near(shown.minX, target.minX) { return false }
    if near(target.maxX, visible.maxX) && !near(shown.maxX, target.maxX) { return false }
    if near(target.minY, visible.minY) && !near(shown.minY, target.minY) { return false }
    if near(target.maxY, visible.maxY) && !near(shown.maxY, target.maxY) { return false }
    return true
}

func doesFrameFillScreen(_ frame: CGRect, visible: CGRect) -> Bool {
    guard visible.width > 0, visible.height > 0 else { return false }
    return frame.width >= visible.width * kFullscreenRatio &&
           frame.height >= visible.height * kFullscreenRatio
}

func runningApp(_ pid: pid_t) -> NSRunningApplication? {
    NSWorkspace.shared.runningApplications.first { $0.processIdentifier == pid }
}

func windowFromElement(_ element: AXUIElement) -> Window? {
    guard let values = copyAttributes(element, [kAXRoleAttribute, kAXSubroleAttribute]),
          (values[0] as? String) == kAXWindowRole else {
        return nil
    }
    if let subrole = values[1] as? String,
       subrole != kAXStandardWindowSubrole,
       subrole != kAXDialogSubrole {
        return nil
    }
    var pid: pid_t = 0
    guard AXUIElementGetPid(element, &pid) == .success, pid > 0 else { return nil }
    return Window(element: element, pid: pid)
}

func focusedWindowOfApp(_ pid: pid_t) -> Window? {
    guard pid > 0 else { return nil }
    let app = AXUIElementCreateApplication(pid)
    var focused: CFTypeRef?
    guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &focused) == .success,
          let focused,
          CFGetTypeID(focused) == AXUIElementGetTypeID() else {
        return nil
    }
    return windowFromElement(focused as! AXUIElement)
}

func frontmostWindow() -> Window? {
    guard let front = NSWorkspace.shared.frontmostApplication,
          front.processIdentifier != getpid() else {
        return nil
    }
    return focusedWindowOfApp(front.processIdentifier)
}

func isWindowAlive(_ w: Window) -> Bool {
    var role: CFTypeRef?
    return AXUIElementCopyAttributeValue(w.element, kAXRoleAttribute as CFString, &role) == .success && role != nil
}

private func screenForWindowFrame(_ axFrame: CGRect) -> NSScreen? {
    let frame = flipY(axFrame)
    let center = NSPoint(x: frame.midX, y: frame.midY)
    var best: NSScreen?
    var bestArea: CGFloat = 0
    for screen in NSScreen.screens {
        if screen.frame.contains(center) { return screen }
        let overlap = frame.intersection(screen.frame)
        if !overlap.isNull {
            let area = overlap.width * overlap.height
            if area > bestArea {
                bestArea = area
                best = screen
            }
        }
    }
    return best ?? NSScreen.main
}

private func displayUUID(_ screen: NSScreen) -> String {
    guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
          let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue(),
          let string = CFUUIDCreateString(kCFAllocatorDefault, uuid) else {
        return ""
    }
    return string as String
}

private func displayInfo(_ screen: NSScreen?) -> DisplayInfo {
    guard let screen else { return DisplayInfo(uuid: "", visibleFrame: .zero) }
    return DisplayInfo(uuid: displayUUID(screen), visibleFrame: flipY(screen.visibleFrame))
}

func displays() -> [DisplayInfo] {
    NSScreen.screens.map { displayInfo($0) }
}

func displayForWindowFrame(_ axFrame: CGRect) -> DisplayInfo {
    displayInfo(screenForWindowFrame(axFrame))
}

private func frameFromValues(_ values: [AnyObject]?) -> CGRect? {
    guard let values, values.count >= 2,
          let pos = axPoint(values[0]),
          let size = axSize(values[1]) else {
        return nil
    }
    return CGRect(origin: pos, size: size)
}

func getWindowInfo(_ w: Window) -> WindowInfo? {
    guard let values = copyAttributes(w.element, [
        kAXPositionAttribute,
        kAXSizeAttribute,
        kAXMinimizedAttribute,
        kAXTitleAttribute,
    ]), let frame = frameFromValues(values) else {
        return nil
    }
    return WindowInfo(
        frame: frame,
        minimized: isCFTrue(values[2]),
        title: (values[3] as? String) ?? ""
    )
}

func getWindowFrame(_ w: Window) -> CGRect? {
    frameFromValues(copyAttributes(w.element, [kAXPositionAttribute, kAXSizeAttribute]))
}

private func framesMatch(_ a: CGRect, _ b: CGRect) -> Bool {
    abs(a.origin.x - b.origin.x) < kFrameMatchTolerancePx &&
    abs(a.origin.y - b.origin.y) < kFrameMatchTolerancePx &&
    abs(a.size.width - b.size.width) < kFrameMatchTolerancePx &&
    abs(a.size.height - b.size.height) < kFrameMatchTolerancePx
}

func isWindowMinimized(_ w: Window) -> Bool {
    copyBool(w.element, kAXMinimizedAttribute)
}

@discardableResult
func minimizeWindow(_ w: Window) -> Bool {
    isWindowMinimized(w) ||
    AXUIElementSetAttributeValue(w.element, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success
}

private func unminimize(_ w: Window) {
    if isWindowMinimized(w) {
        AXUIElementSetAttributeValue(w.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
    }
}

private func setWindowFrame(_ w: Window, _ frame: CGRect) -> Bool {
    unminimize(w)

    // Chrome/Electron animate or ignore frame updates while AXEnhancedUserInterface is enabled.
    let app = AXUIElementCreateApplication(w.pid)
    let enhancedAttr = "AXEnhancedUserInterface"
    let hadEnhanced = copyBool(app, enhancedAttr)
    if hadEnhanced {
        AXUIElementSetAttributeValue(app, enhancedAttr as CFString, kCFBooleanFalse)
    }
    defer {
        if hadEnhanced {
            AXUIElementSetAttributeValue(app, enhancedAttr as CFString, kCFBooleanTrue)
        }
    }

    // A move that only fits at the new size gets clamped, so retry once after resizing.
    var posOK = setAXPoint(w.element, kAXPositionAttribute, frame.origin)
    var sizeOK = setAXSize(w.element, kAXSizeAttribute, frame.size)
    if posOK && sizeOK, let now = getWindowFrame(w), !framesMatch(now, frame) {
        posOK = setAXPoint(w.element, kAXPositionAttribute, frame.origin)
        sizeOK = setAXSize(w.element, kAXSizeAttribute, frame.size)
    }

    if !posOK || !sizeOK {
        log.notice("Failed to set frame for pid \(w.pid) (pos: \(posOK), size: \(sizeOK))")
    }
    return posOK && sizeOK
}

func raiseWindow(_ w: Window) {
    AXUIElementPerformAction(w.element, kAXRaiseAction as CFString)
}

func focusWindow(_ w: Window) {
    let app = AXUIElementCreateApplication(w.pid)
    AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    AXUIElementSetAttributeValue(w.element, kAXMainAttribute as CFString, kCFBooleanTrue)
    AXUIElementPerformAction(w.element, kAXRaiseAction as CFString)
}

private func getFrameAndScreen(_ w: Window) -> (frame: CGRect, visible: CGRect)? {
    guard let frame = getWindowFrame(w), let screen = screenForWindowFrame(frame) else {
        return nil
    }
    return (frame, flipY(screen.visibleFrame))
}

@discardableResult
func placeWindow(_ w: Window, _ placement: Placement) -> Bool {
    guard let (_, visible) = getFrameAndScreen(w) else { return false }
    let ok = setWindowFrame(w, placementFrame(visible: visible, placement: placement))
    raiseWindow(w)
    return ok
}

func windowIsPlaced(_ w: Window, _ placement: Placement) -> Bool {
    guard let (frame, visible) = getFrameAndScreen(w) else { return false }
    return isFramePlaced(frame, visible: visible, placement: placement)
}

func windowFillsScreen(_ w: Window) -> Bool {
    guard let (frame, visible) = getFrameAndScreen(w) else { return false }
    return doesFrameFillScreen(frame, visible: visible)
}

func isAppHidden(_ pid: pid_t) -> Bool {
    runningApp(pid)?.isHidden ?? false
}

// Some apps (e.g. Ghostty) ignore -[NSRunningApplication hide/unhide].
private func setHiddenAX(_ pid: pid_t, hidden: Bool) -> Bool {
    let app = AXUIElementCreateApplication(pid)
    return AXUIElementSetAttributeValue(app, kAXHiddenAttribute as CFString, hidden ? kCFBooleanTrue : kCFBooleanFalse) == .success
}

@discardableResult
func hideApp(_ pid: pid_t) -> Bool {
    guard let app = runningApp(pid) else { return false }
    if app.hide() || setHiddenAX(pid, hidden: true) { return true }
    log.notice("Failed to hide \(app.localizedName ?? "", privacy: .public)")
    return false
}

@discardableResult
func unhideApp(_ pid: pid_t) -> Bool {
    guard let app = runningApp(pid) else { return false }
    return !app.isHidden || app.unhide() || setHiddenAX(pid, hidden: false)
}

func getWindowState(_ w: Window) -> WindowState? {
    guard let info = getWindowInfo(w) else { return nil }
    return WindowState(window: w, frame: info.frame, appHidden: isAppHidden(w.pid), minimized: info.minimized)
}

private func restoreWindowPlacement(_ s: WindowState) -> Bool {
    if s.minimized { return minimizeWindow(s.window) }
    if !isWindowMinimized(s.window), let now = getWindowFrame(s.window), framesMatch(now, s.frame) {
        return true
    }
    return setWindowFrame(s.window, s.frame)
}

func restoreWindowStates(_ states: [WindowState]) -> Int {
    var restored = 0
    var byApp: [pid_t: [WindowState]] = [:]
    var unhiddenPids = Set<pid_t>()
    var needsOnScreen: [CGWindowID] = []
    for s in states.reversed() {
        guard isWindowAlive(s.window) else { continue }
        if s.appHidden {
            if hideApp(s.window.pid) { restored += 1 }
        } else {
            if isAppHidden(s.window.pid) { unhiddenPids.insert(s.window.pid) }
            let wasOffScreen = unhiddenPids.contains(s.window.pid) || (!s.minimized && isWindowMinimized(s.window))
            unhideApp(s.window.pid)
            byApp[s.window.pid, default: []].append(s)
            if wasOffScreen && !s.minimized {
                let id = windowNumber(s.window)
                if id != 0 { needsOnScreen.append(id) }
            }
        }
    }

    let groups = Array(byApp.values)
    let placedCounts = parallelMap(groups) { group in
        group.reduce(0) { $0 + (restoreWindowPlacement($1) ? 1 : 0) }
    }
    if !needsOnScreen.isEmpty {
        let wanted = Set(needsOnScreen)
        _ = waitFor {
            let onScreen = Set(onScreenWindowIDs())
            return wanted.isSubset(of: onScreen)
        }
    }
    return restored + placedCounts.reduce(0, +)
}

func windowNumber(_ w: Window) -> CGWindowID {
    if w.number != 0 { return w.number }
    var number: CGWindowID = 0
    guard _AXUIElementGetWindow(w.element, &number) == .success else { return 0 }
    return number
}

private func waitFor(_ done: () -> Bool) -> Bool {
    for _ in 0..<kWaitPollIterations {
        if done() { return true }
        usleep(kWaitPollIntervalUs)
    }
    return done()
}

@discardableResult
func waitUntilOnTop(_ w: Window) -> Bool {
    let number = windowNumber(w)
    return number != 0 && waitFor {
        onScreenWindowIDs().first == number
    }
}

@discardableResult
func bringToFront(_ w: Window) -> Bool {
    guard isWindowAlive(w) else { return false }
    if isAppHidden(w.pid) {
        // Raising before the window is back on screen leaves it at its old z-order.
        unhideApp(w.pid)
        let number = windowNumber(w)
        if number != 0 && !isWindowMinimized(w) {
            _ = waitFor { onScreenWindowIDs().contains(number) }
        }
    }
    unminimize(w)
    focusWindow(w)
    return true
}

func windowsOfApp(_ pid: pid_t) -> [Window] {
    let app = AXUIElementCreateApplication(pid)
    var windows: CFTypeRef?
    guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows) == .success,
          let array = windows as? [AnyObject] else {
        return []
    }
    return array.compactMap { item in
        CFGetTypeID(item) == AXUIElementGetTypeID() ? windowFromElement(item as! AXUIElement) : nil
    }
}

private func regularApps() -> [pid_t] {
    let selfPid = getpid()
    return NSWorkspace.shared.runningApplications.compactMap { app in
        app.activationPolicy == .regular && app.processIdentifier != selfPid ? app.processIdentifier : nil
    }
}

private func fetchWindows(_ pids: [pid_t]) -> [pid_t: [Window]] {
    let fetched = parallelMap(pids) { pid in
        windowsOfApp(pid).map { w -> Window in
            var copy = w
            copy.number = windowNumber(w)
            return copy
        }
    }
    return Dictionary(uniqueKeysWithValues: zip(pids, fetched))
}

private func onScreenWindowList() -> [(pid: pid_t, id: CGWindowID)] {
    guard let list = CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
    ) as? [[String: Any]] else {
        return []
    }
    return list.compactMap { info in
        guard (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
              let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
              let id = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value else {
            return nil
        }
        return (pid, id)
    }
}

func onScreenWindowIDs() -> [CGWindowID] {
    onScreenWindowList().map(\.id)
}

private func onScreenWindows(
    from list: [(pid: pid_t, id: CGWindowID)],
    limit: Int,
    byApp: [pid_t: [Window]]
) -> [Window] {
    var result: [Window] = []
    for entry in list {
        if result.count >= limit { break }
        guard let appWindows = byApp[entry.pid] else { continue }
        if let match = appWindows.first(where: { $0.number == entry.id }) {
            result.append(match)
        }
    }
    return result
}

func onScreenWindowsFrontToBack(limit: Int) -> [Window] {
    let list = onScreenWindowList()
    let regular = Set(regularApps())
    var seen = Set<pid_t>()
    var onScreen: [pid_t] = []
    for entry in list {
        if regular.contains(entry.pid) && seen.insert(entry.pid).inserted {
            onScreen.append(entry.pid)
        }
    }
    return onScreenWindows(from: list, limit: limit, byApp: fetchWindows(onScreen))
}

func windowsFrontToBack(limit: Int) -> [Window] {
    let byApp = fetchWindows(regularApps())
    var result = onScreenWindows(from: onScreenWindowList(), limit: limit, byApp: byApp)
    for pid in byApp.keys.sorted() {
        for w in byApp[pid] ?? [] {
            if result.count >= limit { return result }
            if !result.contains(w) {
                result.append(w)
            }
        }
    }
    return result
}
