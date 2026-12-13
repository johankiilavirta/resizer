import AppKit
import ApplicationServices

/// Snapping by dragging replaces macOS's own, so turning it on switches that off and turning it
/// off puts it back exactly as it was. macOS's setting is also restored while the app is not running.
enum DragSnapSettings {
    private static let enabledKey = "dragSnapEnabled"
    private static let savedKey = "dragSnapSavedMacOSTiling"
    private static let tiling = TilingPreferences()

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: enabledKey)
    }

    static func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        let defaults = UserDefaults.standard
        if enabled {
            defaults.set(tiling.capture(), forKey: savedKey)
            tiling.disable()
        } else {
            tiling.restore(saved)
            defaults.removeObject(forKey: savedKey)
        }
        defaults.set(enabled, forKey: enabledKey)
        reloadWindowManager()
    }

    static func appDidLaunch() {
        guard isEnabled else { return }
        if UserDefaults.standard.object(forKey: savedKey) == nil {
            UserDefaults.standard.set(tiling.capture(), forKey: savedKey)
        }
        tiling.disable()
        reloadWindowManager()
    }

    static func appWillQuit() {
        guard isEnabled else { return }
        tiling.restore(saved)
        reloadWindowManager()
    }

    private static var saved: [String: Bool] {
        UserDefaults.standard.dictionary(forKey: savedKey) as? [String: Bool] ?? [:]
    }

    private static func reloadWindowManager() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        task.arguments = ["WindowManager"]
        try? task.run()
    }
}

// All coordinates here are global Accessibility points, with y increasing downwards.
struct DragIntent {
    private enum Metrics {
        static let minDrag: CGFloat = 8
        static let edge: CGFloat = 20
        static let release: CGFloat = 40
        static let sidePush: CGFloat = 64
        static let nearEdgeEnter: CGFloat = 24
        static let nearEdgeHold: CGFloat = 48
        static let overhangSlack: CGFloat = 24
        static let upwardOptIn: CGFloat = 24
        static let menuBarRise: CGFloat = 18
        static let steepRiseMin: CGFloat = 64
        static let bypassRearm: CGFloat = 24
        static let seamPauseDrift: CGFloat = 8
        static let seamPauseDuration: TimeInterval = 0.22
    }

    let start: CGPoint
    private(set) var placement: Placement?
    private var turn: CornerTurn?
    private var slidingOnSide = false
    private var horizontalTravel = Travel()
    private var verticalTravel = Travel()
    private(set) var display: CGRect?
    private(set) var workArea: CGRect = .zero
    private var pause: (anchor: CGPoint, since: TimeInterval)?
    private var bypassAnchor: CGPoint?
    private(set) var deadline: TimeInterval?

    init(start: CGPoint) {
        self.start = start
    }

    mutating func update(
        cursor: CGPoint, time: TimeInterval, screens: [CGRect],
        original: CGRect? = nil, bypass: Bool = false,
        visibleFrame: (CGRect) -> CGRect = { $0 }
    ) -> Placement? {
        if bypass {
            let priorDisplay = display
            let priorWorkArea = workArea
            self = DragIntent(start: start)
            display = priorDisplay
            workArea = priorWorkArea
            bypassAnchor = cursor
            return nil
        }
        if let anchor = bypassAnchor {
            guard hypot(cursor.x - anchor.x, cursor.y - anchor.y) >= Metrics.bypassRearm else {
                return nil
            }
            bypassAnchor = nil
            // Mark existing travel as retreating so pulling back onto the desktop
            // after releasing Option does not re-trigger an overhang snap.
            let anchorDx = anchor.x - start.x
            let anchorDy = anchor.y - start.y
            horizontalTravel.markRetreating(at: anchorDx, cross: anchorDy)
            verticalTravel.markRetreating(at: anchorDy, cross: anchorDx)
        }
        guard hypot(cursor.x - start.x, cursor.y - start.y) >= Metrics.minDrag else {
            self = DragIntent(start: start)
            return nil
        }
        // Prefer a real hit over rounding tolerance at a seam.
        let screen = screens.first { $0.contains(cursor) }
            ?? screens.first { $0.insetBy(dx: -1, dy: -1).contains(cursor) }
        if screen != display {
            display = screen
            slidingOnSide = false
            turn = nil
            horizontalTravel = Travel()
            verticalTravel = Travel()
            placement = nil
            pause = nil
        }
        deadline = nil
        guard let screen else { return nil }
        workArea = visibleFrame(screen)
        guard let next = target(cursor: cursor, original: original, screen: screen, screens: screens) else {
            placement = nil
            pause = nil
            return nil
        }

        // A seam doubles as a route to another display. Require a brief pause there,
        // then let the user slide along it just like an outside edge.
        if isShared(next, at: cursor, on: screen, screens: screens) {
            let drift = pause.map { hypot(cursor.x - $0.anchor.x, cursor.y - $0.anchor.y) } ?? .infinity
            if pause == nil || (placement == nil && drift > Metrics.seamPauseDrift) {
                pause = (cursor, time)
            }
            if let ready = pause.map({ $0.since + Metrics.seamPauseDuration }), time < ready {
                deadline = ready
                placement = nil
                return nil
            }
        } else {
            pause = nil
        }
        placement = next
        return next
    }

    // A title bar can be almost a window-height away from the bottom edge.
    // Test both axes of the window before accepting a single-edge pointer hit.
    private mutating func target(
        cursor: CGPoint, original: CGRect?, screen: CGRect, screens: [CGRect]
    ) -> Placement? {
        let visible = workArea
        let dx = cursor.x - start.x
        let dy = cursor.y - start.y
        let cursorLeft = cursor.x < screen.midX
        let sideDistance = min(cursor.x - screen.minX, screen.maxX - cursor.x)
        let towardEdge = cursorLeft ? -dx : dx
        let pullingAwayFromStartSide = isPullingAwayFromStartSide(
            sideDistance: sideDistance, cursorLeft: cursorLeft, in: screen
        )

        // Once the pointer reaches the middle of the physical edge, follow
        // that edge directly. The window may be far below its original frame.
        if sideDistance > Metrics.release {
            slidingOnSide = false
        } else if sideDistance <= Metrics.edge, abs(cursor.y - screen.midY) <= screen.height * 0.20,
                  towardEdge >= Metrics.sidePush || (turn == nil && !pullingAwayFromStartSide) {
            slidingOnSide = true
        }
        let pointer = zone(cursor, in: screen, suppressSideEntry: pullingAwayFromStartSide)
        let horizontal = horizontalTravel.update(dx, cross: dy)
        let vertical = verticalTravel.update(dy, cross: dx)
        guard let original, original.width > 0, original.height > 0 else { return pointer }
        // Keep the original grab point fixed without waiting for AX on every event.
        let frame = original.offsetBy(dx: dx, dy: dy)
        let left = frame.midX < visible.midX
        let sideGap = left ? frame.minX - visible.minX : visible.maxX - frame.maxX
        let originalSideGap = left ? original.minX - visible.minX : visible.maxX - original.maxX
        let towardSide = left ? -dx : dx
        let halfThreshold = min(frame.width * 0.15, 64)
        let alongside = frame.width <= visible.width * 0.75 && towardSide >= -24

        // Pushing a window toward an upper outer corner should light up the
        // upper quarter smoothly, whether rising from the lower desktop or
        // arcing across the top strip from a high title bar.
        let upperCorner: Placement = left ? .topLeft : .topRight
        let upperHolding = placement == upperCorner
        let upperNearEdge: CGFloat = upperHolding ? Metrics.nearEdgeHold : Metrics.nearEdgeEnter
        let upperTopGap = frame.minY - visible.minY
        let topDistance = cursor.y - visible.minY
        let upperShared = isShared(upperCorner, at: cursor, on: screen, screens: screens)
        let deliberateRise = dy <= -Metrics.upwardOptIn || (dy <= -Metrics.menuBarRise && topDistance <= 6)
        let upperOverhang = towardSide >= Metrics.sidePush && deliberateRise &&
            -sideGap >= halfThreshold - (upperHolding ? Metrics.overhangSlack : 0) &&
            upperTopGap <= upperNearEdge
        let risingToUpperCorner = dy <= -(upperHolding ? 48 : 64) &&
            (towardSide >= Metrics.sidePush || (alongside && towardSide >= 24)) &&
            sideGap <= upperNearEdge &&
            topDistance <= min(visible.height * 0.30, 280) + (upperHolding ? 32 : 0) &&
            sideDistance <= min(screen.width * 0.30, 440) + (upperHolding ? 32 : 0)
        if !slidingOnSide, horizontal, vertical, !upperShared, upperOverhang || risingToUpperCorner {
            turn = nil
            return upperCorner
        }
        if let pointer, slidingOnSide || (pointer != .left && pointer != .right) {
            turn = nil
            return pointer
        }

        let top = dy < 0
        let half: Placement = left ? .left : .right
        let corner: Placement = top ? (left ? .topLeft : .topRight) : (left ? .bottomLeft : .bottomRight)
        let endGap = top ? frame.minY - visible.minY : visible.maxY - frame.maxY
        let holding = placement == corner
        let shared = isShared(corner, at: cursor, on: screen, screens: screens)
        if turn?.corner != corner || shared || sideGap > Metrics.nearEdgeHold || !horizontal {
            turn = nil
        }
        if var active = turn {
            active.update(cursor: cursor, left: left, top: top)
            turn = active
            if active.widened { return half }
            // Backing out of a corner must not briefly select a half just
            // because the window still hangs over the side.
            if !vertical && !active.cameFromHalf && abs(dy) > 24 { return nil }
        }

        // A window already alongside an edge can move straight down or up,
        // tolerating modest natural inward drift on steep downward pulls.
        // Shallow sideways drags with mild downward drift should stay a half.
        let nearEdge: CGFloat = holding ? Metrics.nearEdgeHold : Metrics.nearEdgeEnter
        let verticalTravelNeeded = min(visible.height * 0.15, 160)
        let aimingUp = top && towardSide < Metrics.sidePush && sideDistance > cornerSpan(screen)
        let steepSlope: CGFloat = holding ? 0.70 : 0.85
        let steepEnough = abs(dy) >= min(max(0, towardSide) * steepSlope, 220)
        let pullingDownAlongSide = !top &&
            frame.width <= visible.width * 0.75 &&
            originalSideGap <= Metrics.nearEdgeEnter &&
            sideGap <= 72 && towardSide >= -64 &&
            dy >= abs(dx) * 2
        let sideReady = pullingDownAlongSide ||
            ((alongside || towardSide >= Metrics.sidePush) && sideGap <= nearEdge)
        if horizontal && vertical && !aimingUp && steepEnough && sideReady,
           endGap <= nearEdge,
           abs(dy) >= verticalTravelNeeded - (holding ? 32 : 0),
           !shared {
            if turn == nil {
                turn = CornerTurn(corner: corner, cameFromHalf: placement == half, anchor: cursor)
            }
            return corner
        }

        // A window straddling displays is still on the desktop. Only the
        // pointer can request a snap at a shared edge, after the usual pause.
        if let pointer { return pointer }
        let steepRise = dy <= -Metrics.steepRiseMin && -dy >= towardSide * 0.5
        guard horizontal, !steepRise, towardSide >= 32,
              -sideGap >= halfThreshold - (placement == half ? Metrics.overhangSlack : 0),
              !isShared(half, at: cursor, on: screen, screens: screens) else { return nil }
        return half
    }

    private func isPullingAwayFromStartSide(
        sideDistance: CGFloat, cursorLeft: Bool, in screen: CGRect
    ) -> Bool {
        guard screen.contains(start) else { return false }
        let startLeft = start.x < screen.midX
        guard startLeft == cursorLeft else { return false }
        let startSideDistance = startLeft ? start.x - screen.minX : screen.maxX - start.x
        return startSideDistance <= Metrics.release && sideDistance > startSideDistance
    }

    // Measure a change in direction from the most recent vertical movement
    // so a long downward drag does not mask a later sideways turn.
    private struct CornerTurn {
        let corner: Placement
        let cameFromHalf: Bool
        var anchor: CGPoint
        var widened = false

        mutating func update(cursor: CGPoint, left: Bool, top: Bool) {
            let outward = left ? anchor.x - cursor.x : cursor.x - anchor.x
            let vertical = top ? anchor.y - cursor.y : cursor.y - anchor.y

            if widened {
                // A new vertical push can choose the quarter again.
                if vertical >= 64 {
                    widened = false
                    anchor = cursor
                } else if vertical < 0 {
                    anchor.y = cursor.y
                }
            } else if outward >= 72 && abs(vertical) <= outward * 0.4 {
                widened = true
                anchor = cursor
            } else if abs(vertical) > max(28, outward * 0.4) || outward < 0 {
                // Follow a continued diagonal, so it never counts as a turn.
                anchor = cursor
            }
        }
    }

    // Ignore hand jitter, but let the user back out of either axis separately.
    private struct Travel {
        private var extreme: CGFloat = 0
        private var crossAtPeak: CGFloat = 0
        private var retreating = false

        mutating func markRetreating(at distance: CGFloat, cross: CGFloat) {
            extreme = distance
            crossAtPeak = cross
            retreating = distance != 0
        }

        mutating func update(_ distance: CGFloat, cross: CGFloat) -> Bool {
            // Returning to the grab line alone should not re-arm a cancelled
            // target. Moving along it is a new gesture on the other axis.
            if distance * extreme < 0 || (abs(distance) < 24 && abs(cross - crossAtPeak) >= 64) {
                retreating = false
                extreme = distance
            } else if retreating {
                // A second push can select the same target again without
                // having to exceed the furthest point of the previous push.
                if abs(distance) < abs(extreme) { extreme = distance }
                if abs(distance) - abs(extreme) >= 32 {
                    retreating = false
                    extreme = distance
                }
            } else {
                if abs(distance) > abs(extreme) { extreme = distance }
                if abs(extreme) - abs(distance) > 48 {
                    retreating = true
                    extreme = distance
                }
            }
            if !retreating && extreme == distance { crossAtPeak = cross }
            return !retreating
        }
    }

    private func cornerSpan(_ screen: CGRect) -> CGFloat {
        min(screen.width * 0.18, 224)
    }

    private func zone(_ p: CGPoint, in screen: CGRect, suppressSideEntry: Bool) -> Placement? {
        let left = p.x < screen.midX
        let top = p.y < screen.midY
        let x = left ? p.x - screen.minX : screen.maxX - p.x
        let y = top ? p.y - screen.minY : screen.maxY - p.y
        let half: Placement = left ? .left : .right
        let corner: Placement = top ? (left ? .topLeft : .topRight) : (left ? .bottomLeft : .bottomRight)

        // Enter close to the edge, leave further out. Give adjacent targets a
        // little overlap so a few points of jitter cannot alternate two previews.
        let edge = Metrics.edge
        let release = Metrics.release
        let holding = placement == corner
        let side = x <= (holding || placement == half ? release : (suppressSideEntry ? -1 : edge))
        let end = y <= (holding || (top && placement == .full) ? release : edge)
        let alongSide = min(screen.height * 0.16, 160) + (holding ? 16 : placement == half ? -16 : 0)
        let alongEnd = cornerSpan(screen) + (holding ? 16 : placement == .full ? -16 : 0)
        let radius: CGFloat = holding ? 84 : 64

        // A title bar often starts high on screen. Moving straight across should
        // give a half. Aim up/down a little or touch the end to choose a quarter.
        let towardEnd = top ? start.y - p.y : p.y - start.y
        if (side && y <= alongSide) || (end && x <= alongEnd) || (x <= radius && y <= radius) {
            if slidingOnSide || y <= (holding ? release : edge) || towardEnd >= (holding ? 10 : Metrics.upwardOptIn) {
                return corner
            }
        }
        if side { return half }
        if top && end { return .full }
        return nil
    }

    private func isShared(_ zone: Placement, at p: CGPoint, on screen: CGRect, screens: [CGRect]) -> Bool {
        let left = zone == .left || zone == .topLeft || zone == .bottomLeft
        let x = left ? screen.minX - 1 : screen.maxX + 1
        let bottom = zone == .bottomLeft || zone == .bottomRight
        let y = bottom ? screen.maxY + 1 : screen.minY - 1
        return screens.contains { other in
            (zone != .full && other.contains(CGPoint(x: x, y: p.y))) ||
            (zone != .left && zone != .right && other.contains(CGPoint(x: p.x, y: y)))
        }
    }
}

enum WindowMotion {
    case pending, moved, resized

    init(original: CGRect, current: CGRect) {
        if abs(current.width - original.width) > 4 || abs(current.height - original.height) > 4 {
            self = .resized
        } else if hypot(current.minX - original.minX, current.minY - original.minY) >= 4 {
            self = .moved
        } else {
            self = .pending
        }
    }
}

func isMenuBarClampedDrag(
    start: CGPoint,
    cursor: CGPoint,
    original: CGRect,
    workArea: CGRect,
    isDraggableChrome: Bool
) -> Bool {
    isDraggableChrome &&
        original.minY <= workArea.minY + 2 &&
        (5...56).contains(start.y - original.minY) &&
        start.y - cursor.y >= 8 &&
        cursor.y <= workArea.minY + 6 &&
        abs(cursor.x - start.x) < 16
}

private struct DragSource {
    let window: Window
    let original: CGRect
    let isDraggableChrome: Bool

    init?(at point: CGPoint) {
        guard let hit = windowHitAtPoint(point), let geometry = getWindowGeometry(hit.window),
              !geometry.minimized else { return nil }
        window = hit.window
        original = geometry.frame
        isDraggableChrome = hit.isDraggableChrome
    }

    enum Check {
        case pending, rejected
        case moved(Window, original: CGRect, current: CGRect, stationary: Bool)
    }

    func check(allowStationary: Bool = false) -> Check {
        guard let geometry = getWindowGeometry(window), !geometry.minimized else { return .rejected }
        let stationary: Bool
        switch WindowMotion(original: original, current: geometry.frame) {
        case .resized:
            return .rejected
        case .pending:
            guard allowStationary else { return .pending }
            stationary = true
        case .moved:
            stationary = false
        }
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(window.element, kAXSizeAttribute as CFString, &settable) == .success,
              settable.boolValue else { return .rejected }
        return .moved(window, original: original, current: geometry.frame, stationary: stationary)
    }
}

private final class DragSession {
    var intent: DragIntent
    var cursor: CGPoint
    var target: CGRect?
    enum Phase { case waiting, checking, dragging, released }
    var phase = Phase.waiting

    var source: DragSource?
    var confirmedDrag = false
    var checkedEarly = false
    var releasedAt: TimeInterval?
    var bypass = false
    var wakeup: DispatchWorkItem?

    init(start: CGPoint, bypass: Bool = false) {
        cursor = start
        self.bypass = bypass
        intent = DragIntent(start: start)
    }
}

final class WindowDragSnap {
    var isEnabled: () -> Bool = { true }

    private let queue = DispatchQueue(label: "windowresizer.dragsnap", qos: .userInteractive)
    private let overlay = DragSnapOverlay()
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var session: DragSession?

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .flagsChanged]
        ) { [weak self] event in
            self?.handle(event)
        }
        observers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in self?.cancel() }
        )
        observers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in self?.cancel() }
        )
    }

    func cancel() {
        session?.wakeup?.cancel()
        session = nil
        overlay.hide()
    }

    private func isOptionHeld(for event: NSEvent) -> Bool {
        if event.type == .flagsChanged {
            return event.modifierFlags.contains(.option)
        }
        return event.modifierFlags.contains(.option) ||
            CGEventSource.flagsState(.hidSystemState).contains(.maskAlternate)
    }

    private func handle(_ event: NSEvent) {
        // Read the position that belongs to this event, even if the pointer has
        // already moved again by the time AppKit delivers it.
        if event.type == .leftMouseDown {
            cancel()
            guard isEnabled(), let point = event.cgEvent?.location else { return }
            let session = DragSession(start: point, bypass: isOptionHeld(for: event))
            self.session = session
            queue.async { [weak self, weak session] in
                guard let session else { return }
                let source = DragSource(at: point)
                DispatchQueue.main.async {
                    guard let self, self.session === session else { return }
                    guard let source, self.isEnabled() else { self.cancel(); return }
                    session.source = source
                    // The pointer may already be stationary, or even released,
                    // when the initial Accessibility lookup completes.
                    self.updateTarget(session)
                }
            }
            return
        }
        guard let session, session.releasedAt == nil else { return }
        guard isEnabled() else { cancel(); return }
        if event.type != .flagsChanged {
            guard let point = event.cgEvent?.location else { cancel(); return }
            session.cursor = point
        }

        session.bypass = isOptionHeld(for: event)
        if event.type == .leftMouseUp { session.releasedAt = ProcessInfo.processInfo.systemUptime }
        updateTarget(session)
    }

    private func updateTarget(_ session: DragSession) {
        let releasing = session.releasedAt != nil
        let screens = NSScreen.screens
        guard let height = screens.first?.frame.height else { cancel(); return }
        let frames = screens.map { flipY($0.frame, primaryScreenHeight: height) }
        let previous = session.intent.deadline
        let now = ProcessInfo.processInfo.systemUptime
        func visibleFrame(_ display: CGRect) -> CGRect {
            guard let index = frames.firstIndex(of: display) else { return display }
            return flipY(screens[index].visibleFrame, primaryScreenHeight: height)
        }
        let placement = session.intent.update(
            cursor: session.cursor, time: now, screens: frames, original: session.source?.original,
            bypass: session.bypass, visibleFrame: visibleFrame
        )
        if previous != session.intent.deadline {
            session.wakeup?.cancel()
            if let deadline = session.intent.deadline, !releasing {
                let work = DispatchWorkItem { [weak self, weak session] in
                    guard let self, let session, self.session === session, session.phase != .released else { return }
                    guard self.isEnabled() else { self.cancel(); return }
                    self.updateTarget(session)
                }
                session.wakeup = work
                DispatchQueue.main.asyncAfter(deadline: .now() + (deadline - now), execute: work)
            }
        }

        guard let source = session.source else { return }
        let previousTarget = session.target
        session.target = placement.map { placementFrame(visible: session.intent.workArea, placement: $0) }
        if let released = session.releasedAt {
            guard session.target != nil else { cancel(); return }
            if session.target == previousTarget {
                overlay.finish()
            } else {
                overlay.hide()
            }
            session.wakeup?.cancel()
            session.phase = .released
            // Give the native mouse-up one frame to finish. The outline stays
            // in place until the frame is applied, including the final AX check.
            checkWindow(session, after: max(0, 1.0 / 60 - (now - released)))
            return
        }
        if session.phase == .dragging && !session.confirmedDrag && !isMenuBarClampedUpwardDrag(session) {
            session.phase = .waiting
            overlay.hide()
        }
        if session.target == nil { overlay.hide() }
        if session.phase == .dragging, let target = session.target {
            overlay.show(frame: flipY(target, primaryScreenHeight: height))
        } else if session.phase == .waiting {
            // Confirm likely title-bar drags before the first preview. Content
            // drags outside this band are still eligible at a real target.
            let start = session.intent.start
            let inTitleBar = (0...64).contains(start.y - source.original.minY)
            let moved = hypot(session.cursor.x - start.x, session.cursor.y - start.y) >= 16
            guard session.target != nil || (!session.checkedEarly && !session.bypass && inTitleBar && moved) else { return }
            session.checkedEarly = true
            session.phase = .checking
            checkWindow(session, after: 0)
        }
    }

    private func isMenuBarClampedUpwardDrag(_ session: DragSession) -> Bool {
        guard let source = session.source, session.target != nil,
              let placement = session.intent.placement,
              placement == .full || placement == .topLeft || placement == .topRight else { return false }
        return isMenuBarClampedDrag(
            start: session.intent.start,
            cursor: session.cursor,
            original: source.original,
            workArea: session.intent.workArea,
            isDraggableChrome: source.isDraggableChrome
        )
    }

    // A content drag leaves the window still. Allow a few frames for slow
    // apps to catch up, then stay idle until the pointer moves again.
    private func checkWindow(_ session: DragSession, after delay: TimeInterval, retries: Int = 3) {
        guard let source = session.source else { return }
        let phase = session.phase
        let allowStationary = (phase == .released && session.confirmedDrag) || isMenuBarClampedUpwardDrag(session)
        let expires = (session.releasedAt ?? ProcessInfo.processInfo.systemUptime) + 0.3
        queue.asyncAfter(deadline: .now() + delay) { [weak self, weak session] in
            guard let session else { return }
            let result = source.check(allowStationary: allowStationary)
            DispatchQueue.main.async {
                guard let self, self.session === session, session.phase == phase else { return }
                guard self.isEnabled() else { self.cancel(); return }
                if phase == .released {
                    switch result {
                    case let .moved(window, original, current, _):
                        defer { self.cancel() }
                        guard let target = session.target, ProcessInfo.processInfo.systemUptime <= expires else { return }
                        WindowActions.shared.snapDraggedWindow(window, from: original, current: current, to: target)
                    case .pending:
                        if retries > 0, ProcessInfo.processInfo.systemUptime <= expires {
                            self.checkWindow(session, after: 0.025, retries: retries - 1)
                        } else {
                            self.cancel()
                        }
                    case .rejected:
                        self.cancel()
                    }
                    return
                }
                switch result {
                case .rejected:
                    self.cancel()
                case .pending:
                    if retries > 0, session.target != nil {
                        self.checkWindow(session, after: 0.025, retries: retries - 1)
                    } else {
                        session.phase = .waiting
                    }
                case let .moved(_, _, _, stationary):
                    if !stationary { session.confirmedDrag = true }
                    session.phase = .dragging
                    if let target = session.target, let height = NSScreen.screens.first?.frame.height {
                        self.overlay.show(frame: flipY(target, primaryScreenHeight: height))
                    }
                }
            }
        }
    }
}

private final class DragSnapOverlay {
    private lazy var panel = makePanel()
    private weak var keylineView: NSView?
    private var shownFrame: CGRect?
    private var hapticWork: DispatchWorkItem?
    private var hideWork: DispatchWorkItem?

    func show(frame: CGRect) {
        hideWork?.cancel()
        hideWork = nil
        guard shownFrame != frame else { return }
        // Keep the destination exact from the first frame. Soften only the
        // fill, leaving a clear outline even during a quick change of mind.
        panel.setFrame(frame.insetBy(dx: 4, dy: 4), display: true)
        applyStyle()
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer = panel.contentView?.layer {
            var fromColor: CGColor?
            panel.effectiveAppearance.performAsCurrentDrawingAppearance {
                fromColor = NSColor.controlAccentColor.withAlphaComponent(0.035).cgColor
            }
            let tint = CABasicAnimation(keyPath: "backgroundColor")
            tint.fromValue = fromColor
            tint.toValue = layer.backgroundColor
            tint.duration = 0.09
            layer.add(tint, forKey: "snapTint")
        }
        if shownFrame == nil { panel.orderFrontRegardless() }
        shownFrame = frame
        hapticWork?.cancel()
        let tick = DispatchWorkItem {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        hapticWork = tick
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09, execute: tick)
    }

    func finish() {
        hapticWork?.cancel()
        hapticWork = nil
        hideWork?.cancel()
        guard shownFrame != nil else { return }
        // Bound the hold if the destination app stops answering.
        let timeout = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: timeout)
    }

    func hide() {
        hapticWork?.cancel()
        hapticWork = nil
        hideWork?.cancel()
        hideWork = nil
        guard shownFrame != nil else { return }
        panel.orderOut(nil)
        shownFrame = nil
    }

    private func applyStyle() {
        guard let surface = panel.contentView else { return }
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let inset: CGFloat = contrast ? 4 : 2
        keylineView?.frame = surface.bounds.insetBy(dx: inset, dy: inset)
        panel.effectiveAppearance.performAsCurrentDrawingAppearance {
            let accent = NSColor.controlAccentColor
            surface.layer?.backgroundColor = accent.withAlphaComponent(contrast ? 0.18 : 0.12).cgColor
            surface.layer?.borderWidth = contrast ? 4 : 2
            surface.layer?.borderColor = accent.cgColor
            keylineView?.layer?.borderWidth = contrast ? 2 : 1
            keylineView?.layer?.borderColor = NSColor.white.withAlphaComponent(0.8).cgColor
        }
    }

    private func makePanel() -> NSPanel {
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
        let panel = NSPanel(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

        let surface = NSView(frame: bounds)
        surface.autoresizingMask = [.width, .height]
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 12
        surface.layer?.cornerCurve = .continuous

        let keyline = NSView(frame: surface.bounds.insetBy(dx: 2, dy: 2))
        keyline.autoresizingMask = [.width, .height]
        keyline.wantsLayer = true
        keyline.layer?.cornerRadius = 10
        keyline.layer?.cornerCurve = .continuous
        surface.addSubview(keyline)
        keylineView = keyline
        panel.contentView = surface
        return panel
    }
}
