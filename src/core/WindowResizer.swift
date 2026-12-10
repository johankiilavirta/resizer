import AppKit
import ApplicationServices
import Foundation
import os

private let kFrameMatchTolerancePx: CGFloat = 1.0
private let kPlacementOverlapRatio: CGFloat = 0.75
private let kPlacementEdgeSlackPx: CGFloat = 24.0
private let kFullscreenRatio: CGFloat = 0.95
private let kWaitPollIntervalUs: useconds_t = 2000
private let kUnhideRetryMs = 40

private let log = Logger(subsystem: "com.windowresizer.app", category: "windows")

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ identifier: UnsafeMutablePointer<CGWindowID>) -> AXError

struct Window: Hashable {
    let element: AXUIElement
    let pid: pid_t
    var number: CGWindowID = 0

    static func == (lhs: Window, rhs: Window) -> Bool {
        CFEqual(lhs.element, rhs.element)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(CFHash(element))
    }
}

struct WindowGeometry {
    let frame: CGRect
    let minimized: Bool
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

struct OnScreenWindow {
    let pid: pid_t
    let id: CGWindowID
    let frame: CGRect
}

enum Placement {
    case left, right, top, bottom, full
    case topLeft, topRight, bottomLeft, bottomRight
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

func placementFrame(visible: CGRect, placement: Placement) -> CGRect {
    let leftWidth = floor(visible.size.width / 2.0)
    let topHeight = floor(visible.size.height / 2.0)
    var target = visible

    switch placement {
    case .left, .topLeft, .bottomLeft:
        target.size.width = leftWidth
    case .right, .topRight, .bottomRight:
        target.origin.x += leftWidth
        target.size.width -= leftWidth
    case .top, .bottom, .full:
        break
    }

    switch placement {
    case .top, .topLeft, .topRight:
        target.size.height = topHeight
    case .bottom, .bottomLeft, .bottomRight:
        target.origin.y += topHeight
        target.size.height -= topHeight
    case .left, .right, .full:
        break
    }
    return target
}

private let kDragEdgePx: CGFloat = 12
private let kDragCornerPx: CGFloat = 80
private let kDragStayEdgePx: CGFloat = 28
private let kDragStayCornerPx: CGFloat = 110

/// Where a window dragged until the cursor is `cursor` would snap on `screen` (all in AX coordinates).
/// A square at each corner gives a quadrant, a strip along the left or right edge gives a half, and the
/// top edge between the corners gives the full screen. Edges shared with a neighboring display never
/// snap, and `current` keeps the zone sticky while the cursor drifts slightly out of it.
func dragSnapPlacement(cursor: CGPoint, screen: CGRect, neighbors: [CGRect] = [], current: Placement? = nil) -> Placement? {
    guard screen.insetBy(dx: -1, dy: -1).contains(cursor) else { return nil }

    let left = !neighbors.contains { abs($0.maxX - screen.minX) <= 1 && cursor.y >= $0.minY && cursor.y <= $0.maxY }
    let right = !neighbors.contains { abs($0.minX - screen.maxX) <= 1 && cursor.y >= $0.minY && cursor.y <= $0.maxY }
    let top = !neighbors.contains { abs($0.maxY - screen.minY) <= 1 && cursor.x >= $0.minX && cursor.x <= $0.maxX }
    let bottom = !neighbors.contains { abs($0.minY - screen.maxY) <= 1 && cursor.x >= $0.minX && cursor.x <= $0.maxX }

    func zone(edge: CGFloat, corner: CGFloat) -> Placement? {
        let nearLeft = cursor.x <= screen.minX + corner
        let nearRight = cursor.x >= screen.maxX - corner
        let nearTop = cursor.y <= screen.minY + corner
        let nearBottom = cursor.y >= screen.maxY - corner

        if left && top && nearLeft && nearTop { return .topLeft }
        if right && top && nearRight && nearTop { return .topRight }
        if left && bottom && nearLeft && nearBottom { return .bottomLeft }
        if right && bottom && nearRight && nearBottom { return .bottomRight }
        if left && cursor.x <= screen.minX + edge { return .left }
        if right && cursor.x >= screen.maxX - edge { return .right }
        if top && cursor.y <= screen.minY + edge { return .full }
        return nil
    }

    if let current, zone(edge: kDragStayEdgePx, corner: kDragStayCornerPx) == current { return current }
    return zone(edge: kDragEdgePx, corner: kDragCornerPx)
}

private let kDragOffScreenRatio: CGFloat = 0.3
private let kDragStayOffScreenRatio: CGFloat = 0.2
private let kDragTopPinPx: CGFloat = 6
private let kDragTopReachPx: CGFloat = 70
private let kDragStayTopReachPx: CGFloat = 110

/// Where a window dragged to `window` would snap, judged by how far it hangs off the edges of `visible`
/// (all in AX coordinates). Past about a third off the left or right gives a half, and also being pinned
/// to the top or hanging off the bottom gives that quadrant. Pinned to the top with the cursor still
/// pushing up gives the full screen. Sides shared with a neighboring display never snap.
func windowDragPlacement(window: CGRect, cursor: CGPoint, visible: CGRect, neighbors: [CGRect] = [], current: Placement? = nil) -> Placement? {
    guard window.width > 0, window.height > 0, visible.width > 0, visible.height > 0 else { return nil }

    let left = !neighbors.contains { abs($0.maxX - visible.minX) <= 1 && cursor.y >= $0.minY && cursor.y <= $0.maxY }
    let right = !neighbors.contains { abs($0.minX - visible.maxX) <= 1 && cursor.y >= $0.minY && cursor.y <= $0.maxY }
    let top = !neighbors.contains { abs($0.maxY - visible.minY) <= 1 && cursor.x >= $0.minX && cursor.x <= $0.maxX }
    let bottom = !neighbors.contains { abs($0.minY - visible.maxY) <= 1 && cursor.x >= $0.minX && cursor.x <= $0.maxX }

    let offLeft = max(0, visible.minX - window.minX) / window.width
    let offRight = max(0, window.maxX - visible.maxX) / window.width
    let offBottom = max(0, window.maxY - visible.maxY) / window.height

    func zone(ratio: CGFloat, reach: CGFloat) -> Placement? {
        let pinnedTop = top && window.minY <= visible.minY + kDragTopPinPx && cursor.y <= visible.minY + reach
        let hangingBottom = bottom && offBottom >= ratio
        if left && offLeft >= ratio {
            return pinnedTop ? .topLeft : hangingBottom ? .bottomLeft : .left
        }
        if right && offRight >= ratio {
            return pinnedTop ? .topRight : hangingBottom ? .bottomRight : .right
        }
        return pinnedTop ? .full : nil
    }

    if let current, zone(ratio: kDragStayOffScreenRatio, reach: kDragStayTopReachPx) == current { return current }
    return zone(ratio: kDragOffScreenRatio, reach: kDragTopReachPx)
}

/// The preferences behind macOS's own tiling of windows dragged to screen edges (macOS 15 and later).
struct TilingPreferences {
    static let keys = ["EnableTilingByEdgeDrag", "EnableTopTilingByEdgeDrag", "EnableTilingOptionAccelerator"]

    var domain = "com.apple.WindowManager" as CFString

    /// The values that are set explicitly. A missing key means the macOS default.
    func capture() -> [String: Bool] {
        CFPreferencesAppSynchronize(domain)
        var values: [String: Bool] = [:]
        for key in Self.keys {
            if let value = CFPreferencesCopyAppValue(key as CFString, domain) as? Bool { values[key] = value }
        }
        return values
    }

    func disable() {
        for key in Self.keys { set(key, false) }
        CFPreferencesAppSynchronize(domain)
    }

    func restore(_ saved: [String: Bool]) {
        for key in Self.keys { set(key, saved[key]) }
        CFPreferencesAppSynchronize(domain)
    }

    private func set(_ key: String, _ value: Bool?) {
        var object: CFBoolean?
        if let value { object = value ? kCFBooleanTrue : kCFBooleanFalse }
        CFPreferencesSetAppValue(key as CFString, object, domain)
    }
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
    NSRunningApplication(processIdentifier: pid)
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
    var number: CGWindowID = 0
    _ = _AXUIElementGetWindow(element, &number)
    return Window(element: element, pid: pid, number: number)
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

private func displayUUID(_ screen: NSScreen) -> String {
    guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
          let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue(),
          let string = CFUUIDCreateString(kCFAllocatorDefault, uuid) else {
        return ""
    }
    return string as String
}

func displays() -> [DisplayInfo] {
    let screens = NSScreen.screens
    let primaryHeight = screens.first?.frame.size.height ?? 0
    return screens.map {
        DisplayInfo(uuid: displayUUID($0), visibleFrame: flipY($0.visibleFrame, primaryScreenHeight: primaryHeight))
    }
}

func displayForWindowFrame(_ axFrame: CGRect, in screens: [DisplayInfo]) -> DisplayInfo {
    let center = CGPoint(x: axFrame.midX, y: axFrame.midY)
    var best: DisplayInfo?
    var bestArea: CGFloat = 0
    for d in screens {
        if d.visibleFrame.contains(center) { return d }
        let overlap = axFrame.intersection(d.visibleFrame)
        if !overlap.isNull {
            let area = overlap.width * overlap.height
            if area > bestArea {
                bestArea = area
                best = d
            }
        }
    }
    return best ?? screens.first ?? DisplayInfo(uuid: "", visibleFrame: .zero)
}

private func frameFromValues(_ values: [AnyObject]?) -> CGRect? {
    guard let values, values.count >= 2,
          let pos = axPoint(values[0]),
          let size = axSize(values[1]) else {
        return nil
    }
    return CGRect(origin: pos, size: size)
}

func getWindowGeometry(_ w: Window) -> WindowGeometry? {
    guard let values = copyAttributes(w.element, [
        kAXPositionAttribute,
        kAXSizeAttribute,
        kAXMinimizedAttribute,
    ]), let frame = frameFromValues(values) else {
        return nil
    }
    return WindowGeometry(frame: frame, minimized: isCFTrue(values[2]))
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

private func getWindowFrame(_ w: Window) -> CGRect? {
    frameFromValues(copyAttributes(w.element, [kAXPositionAttribute, kAXSizeAttribute]))
}

private func originsMatch(_ a: CGPoint, _ b: CGPoint) -> Bool {
    abs(a.x - b.x) < kFrameMatchTolerancePx &&
    abs(a.y - b.y) < kFrameMatchTolerancePx
}

private func sizesMatch(_ a: CGSize, _ b: CGSize) -> Bool {
    abs(a.width - b.width) < kFrameMatchTolerancePx &&
    abs(a.height - b.height) < kFrameMatchTolerancePx
}

private func framesMatch(_ a: CGRect, _ b: CGRect) -> Bool {
    originsMatch(a.origin, b.origin) && sizesMatch(a.size, b.size)
}

func shouldResizeBeforeMove(from current: CGRect, to target: CGRect) -> Bool {
    (target.width < current.width && target.origin.x > current.origin.x) ||
    (target.height < current.height && target.origin.y > current.origin.y)
}

func isWindowMinimized(_ w: Window) -> Bool {
    copyBool(w.element, kAXMinimizedAttribute)
}

@discardableResult
func minimizeWindow(_ w: Window) -> Bool {
    isWindowMinimized(w) ||
    AXUIElementSetAttributeValue(w.element, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success
}

func unminimize(_ w: Window) {
    if isWindowMinimized(w) {
        AXUIElementSetAttributeValue(w.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
    }
}

private func withEnhancedUIDisabled(_ pid: pid_t, _ body: () -> Void) {
    // Chrome/Electron animate or ignore frame updates while AXEnhancedUserInterface is enabled.
    let app = AXUIElementCreateApplication(pid)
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
    body()
}

private func applyWindowFrame(_ w: Window, _ frame: CGRect, currentFrame: CGRect?, knownNotMinimized: Bool) -> Bool {
    if !knownNotMinimized {
        unminimize(w)
    }

    var posOK: Bool
    var sizeOK: Bool
    if let currentFrame, shouldResizeBeforeMove(from: currentFrame, to: frame) {
        sizeOK = setAXSize(w.element, kAXSizeAttribute, frame.size)
        posOK = setAXPoint(w.element, kAXPositionAttribute, frame.origin)
    } else {
        posOK = setAXPoint(w.element, kAXPositionAttribute, frame.origin)
        sizeOK = setAXSize(w.element, kAXSizeAttribute, frame.size)
    }

    if posOK && sizeOK, let now = getWindowFrame(w), !framesMatch(now, frame) {
        if !originsMatch(now.origin, frame.origin) {
            posOK = setAXPoint(w.element, kAXPositionAttribute, frame.origin)
        }
        if !sizesMatch(now.size, frame.size) {
            sizeOK = setAXSize(w.element, kAXSizeAttribute, frame.size)
        }
    }

    if !posOK || !sizeOK {
        log.notice("Failed to set frame for pid \(w.pid) (pos: \(posOK), size: \(sizeOK))")
    }
    return posOK && sizeOK
}

private func setWindowFrame(_ w: Window, _ frame: CGRect, currentFrame: CGRect? = nil, knownNotMinimized: Bool = false) -> Bool {
    var ok = false
    withEnhancedUIDisabled(w.pid) {
        ok = applyWindowFrame(w, frame, currentFrame: currentFrame, knownNotMinimized: knownNotMinimized)
    }
    return ok
}

func windowAtPoint(_ point: CGPoint) -> Window? {
    var element: AXUIElement?
    guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &element) == .success,
          let element else {
        return nil
    }
    var pid: pid_t = 0
    guard AXUIElementGetPid(element, &pid) == .success, pid != getpid() else { return nil }
    if let window = windowFromElement(element) { return window }

    var owner: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &owner) == .success,
          let owner,
          CFGetTypeID(owner) == AXUIElementGetTypeID() else {
        return nil
    }
    return windowFromElement(owner as! AXUIElement)
}

@discardableResult
func moveWindow(_ w: Window, to frame: CGRect, from current: CGRect?) -> Bool {
    setWindowFrame(w, frame, currentFrame: current, knownNotMinimized: true)
}

func raiseWindow(_ w: Window) {
    AXUIElementPerformAction(w.element, kAXRaiseAction as CFString)
}

func focusWindow(_ w: Window) {
    let app = AXUIElementCreateApplication(w.pid)
    AXUIElementSetAttributeValue(w.element, kAXMainAttribute as CFString, kCFBooleanTrue)
    AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    AXUIElementPerformAction(w.element, kAXRaiseAction as CFString)
}

@discardableResult
func placeWindow(
    _ w: Window,
    _ placement: Placement,
    geometry: WindowGeometry? = nil,
    screens: [DisplayInfo]? = nil,
    raise: Bool = true
) -> Bool {
    guard let geom = geometry ?? getWindowGeometry(w) else { return false }
    let visible = displayForWindowFrame(geom.frame, in: screens ?? displays()).visibleFrame
    guard visible.width > 0, visible.height > 0 else { return false }
    let ok = setWindowFrame(w, placementFrame(visible: visible, placement: placement), currentFrame: geom.frame, knownNotMinimized: !geom.minimized)
    if raise { raiseWindow(w) }
    return ok
}

func placeWindows(_ placements: [(window: Window, placement: Placement, geometry: WindowGeometry?)], screens: [DisplayInfo]) {
    let distinctPids = Set(placements.map(\.window.pid)).count == placements.count
    if distinctPids && placements.count > 1 {
        _ = parallelMap(placements) { item in
            placeWindow(item.window, item.placement, geometry: item.geometry, screens: screens, raise: false)
        }
    } else {
        for item in placements {
            placeWindow(item.window, item.placement, geometry: item.geometry, screens: screens, raise: false)
        }
    }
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
func unhideApp(_ pid: pid_t, force: Bool = false) -> Bool {
    guard let app = runningApp(pid) else { return false }
    if !force && !app.isHidden { return true }
    return app.unhide() || setHiddenAX(pid, hidden: false)
}

private func restoreAppPlacements(_ group: [WindowState], known: [Window: WindowGeometry]) -> Int {
    guard let pid = group.first?.window.pid else { return 0 }
    var restored = 0
    var needsFrame: [(state: WindowState, currentFrame: CGRect?, minimized: Bool)] = []
    for s in group {
        let geom = known[s.window] ?? getWindowGeometry(s.window)
        let currentFrame = geom?.frame
        let minimized = geom?.minimized ?? isWindowMinimized(s.window)

        if s.minimized {
            if minimized || AXUIElementSetAttributeValue(s.window.element, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success {
                restored += 1
            }
        } else if s.frame.isEmpty {
            if minimized { unminimize(s.window) }
            restored += 1
        } else if !minimized, let currentFrame, framesMatch(currentFrame, s.frame) {
            restored += 1
        } else {
            needsFrame.append((s, currentFrame, minimized))
        }
    }

    guard !needsFrame.isEmpty else { return restored }
    withEnhancedUIDisabled(pid) {
        for item in needsFrame {
            if applyWindowFrame(item.state.window, item.state.frame, currentFrame: item.currentFrame, knownNotMinimized: !item.minimized) {
                restored += 1
            }
        }
    }
    return restored
}

func restoreWindowPlacements(_ states: [WindowState], known: [Window: WindowGeometry] = [:]) -> Int {
    var byApp: [pid_t: [WindowState]] = [:]
    for s in states {
        byApp[s.window.pid, default: []].append(s)
    }
    let groups = Array(byApp.values)
    return parallelMap(groups) { restoreAppPlacements($0, known: known) }.reduce(0, +)
}

func windowNumber(_ w: Window) -> CGWindowID {
    if w.number != 0 { return w.number }
    var number: CGWindowID = 0
    guard _AXUIElementGetWindow(w.element, &number) == .success else { return 0 }
    return number
}

func isWindowAbove(_ id: CGWindowID, others: Set<CGWindowID>, in onScreen: [CGWindowID]) -> Bool {
    guard id != 0 else { return false }
    for winID in onScreen {
        if winID == id { return true }
        if others.contains(winID) { return false }
    }
    return false
}

private func waitFor(timeoutMs: Int, _ done: () -> Bool) -> Bool {
    let deadline = CFAbsoluteTimeGetCurrent() + Double(timeoutMs) / 1000.0
    while true {
        if done() { return true }
        if CFAbsoluteTimeGetCurrent() >= deadline { return false }
        usleep(kWaitPollIntervalUs)
    }
}

@discardableResult
func waitUntilAbove(_ w: Window, others: Set<CGWindowID>, requireActive: Bool = false, timeoutMs: Int = 250) -> Bool {
    let number = windowNumber(w)
    guard number != 0 else { return false }
    let ok = waitFor(timeoutMs: timeoutMs) {
        (!requireActive || runningApp(w.pid)?.isActive == true) &&
        isWindowAbove(number, others: others, in: onScreenWindowIDs())
    }
    if !ok {
        log.notice("Timed out waiting for window \(number) (pid \(w.pid)) above \(others.count) window(s)")
    }
    return ok
}

@discardableResult
func waitUntilOnScreen(_ targets: [(pid: pid_t, id: CGWindowID)], timeoutMs: Int = 150) -> Bool {
    let wanted = Set(targets.map(\.id).filter { $0 != 0 })
    guard !wanted.isEmpty else { return true }
    let start = CFAbsoluteTimeGetCurrent()
    let retryTime = start + Double(kUnhideRetryMs) / 1000.0
    var retried = false
    let ok = waitFor(timeoutMs: timeoutMs) {
        let onScreen = Set(onScreenWindowIDs())
        if wanted.isSubset(of: onScreen) { return true }
        if !retried && CFAbsoluteTimeGetCurrent() >= retryTime {
            retried = true
            var retriedPids = Set<pid_t>()
            for target in targets where target.id != 0 && !onScreen.contains(target.id) {
                if retriedPids.insert(target.pid).inserted {
                    _ = setHiddenAX(target.pid, hidden: false)
                }
            }
        }
        return false
    }
    if !ok {
        let onScreen = Set(onScreenWindowIDs())
        let missing = targets.filter { $0.id != 0 && !onScreen.contains($0.id) }
        let desc = missing.map { "\(runningApp($0.pid)?.localizedName ?? "pid:\($0.pid)")(#\($0.id))" }.joined(separator: ", ")
        log.notice("Timed out waiting on screen (\(timeoutMs)ms): \(desc, privacy: .public)")
    }
    return ok
}

@discardableResult
func waitUntilOffScreen(_ ids: Set<CGWindowID>, timeoutMs: Int = 100) -> Bool {
    let tracked = ids.filter { $0 != 0 }
    guard !tracked.isEmpty else { return true }
    return waitFor(timeoutMs: timeoutMs) {
        tracked.isDisjoint(with: onScreenWindowIDs())
    }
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

func regularAppPids() -> Set<pid_t> {
    let selfPid = getpid()
    return Set(NSWorkspace.shared.runningApplications.compactMap { app in
        app.activationPolicy == .regular && app.processIdentifier != selfPid ? app.processIdentifier : nil
    })
}

private func onScreenRegularPids(from list: [OnScreenWindow], regular: Set<pid_t>) -> [pid_t] {
    var seen = Set<pid_t>()
    var result: [pid_t] = []
    for entry in list {
        if regular.contains(entry.pid) && seen.insert(entry.pid).inserted {
            result.append(entry.pid)
        }
    }
    return result
}

private func fetchWindows(_ pids: [pid_t]) -> [pid_t: [Window]] {
    let fetched = parallelMap(pids) { windowsOfApp($0) }
    return Dictionary(uniqueKeysWithValues: zip(pids, fetched))
}

func onScreenWindowList() -> [OnScreenWindow] {
    guard let list = CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
    ) as? [[String: Any]] else {
        return []
    }
    return list.compactMap { info in
        guard (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
              ((info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0) > 0,
              let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
              let id = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
              let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: boundsDict),
              frame.width > 0, frame.height > 0 else {
            return nil
        }
        return OnScreenWindow(pid: pid, id: id, frame: frame)
    }
}

func regularOnScreenWindowList() -> [OnScreenWindow] {
    let regular = regularAppPids()
    return onScreenWindowList().filter { regular.contains($0.pid) }
}

func onScreenWindowIDs() -> [CGWindowID] {
    onScreenWindowList().map(\.id)
}

private func onScreenWindows(
    from list: [OnScreenWindow],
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
    let onScreen = onScreenRegularPids(from: list, regular: regularAppPids())
    return onScreenWindows(from: list, limit: limit, byApp: fetchWindows(onScreen))
}

func windowsFrontToBack(limit: Int) -> [Window] {
    let list = onScreenWindowList()
    let regular = regularAppPids()
    let onScreenPids = onScreenRegularPids(from: list, regular: regular)
    var byApp = fetchWindows(onScreenPids)
    var result = onScreenWindows(from: list, limit: limit, byApp: byApp)
    if result.count >= limit { return result }

    let offScreenPids = Array(regular.subtracting(onScreenPids))
    for (pid, windows) in fetchWindows(offScreenPids) {
        byApp[pid] = windows
    }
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
