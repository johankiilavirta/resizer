import AppKit
import ApplicationServices

/// Snapping by dragging replaces macOS's own, so turning it on switches that off and turning it
/// off puts it back exactly as it was. macOS's setting is also restored while the app is not running.
/// The same goes for switching Spaces by holding a window at a screen edge, which would otherwise
/// carry a window away while it rests on a side to preview a half.
enum DragSnapSettings {
    private static let enabledKey = "dragSnapEnabled"
    private static let savedKey = "dragSnapSavedMacOSTiling"
    private static let savedSpaceKey = "dragSnapSavedSpaceEdgeDelay"
    private static let tiling = TilingPreferences()
    private static let spaceEdge = SpaceEdgePreference()

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: enabledKey)
    }

    static func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        let defaults = UserDefaults.standard
        if enabled {
            defaults.set(tiling.capture(), forKey: savedKey)
            saveSpaceEdge()
            tiling.disable()
            if spaceEdge.disable() { reloadDock() }
        } else {
            tiling.restore(saved)
            if spaceEdge.restore(savedSpaceEdge) { reloadDock() }
            defaults.removeObject(forKey: savedKey)
            defaults.removeObject(forKey: savedSpaceKey)
        }
        defaults.set(enabled, forKey: enabledKey)
        reloadWindowManager()
    }

    static func appDidLaunch() {
        guard isEnabled else { return }
        if UserDefaults.standard.object(forKey: savedKey) == nil {
            UserDefaults.standard.set(tiling.capture(), forKey: savedKey)
        }
        if UserDefaults.standard.object(forKey: savedSpaceKey) == nil {
            saveSpaceEdge()
        }
        tiling.disable()
        if spaceEdge.disable() { reloadDock() }
        reloadWindowManager()
    }

    static func appWillQuit() {
        guard isEnabled else { return }
        tiling.restore(saved)
        if spaceEdge.restore(savedSpaceEdge) { reloadDock() }
        reloadWindowManager()
    }

    private static var saved: [String: Bool] {
        UserDefaults.standard.dictionary(forKey: savedKey) as? [String: Bool] ?? [:]
    }

    /// An empty record means the delay was not set, so restoring removes it again.
    private static func saveSpaceEdge() {
        let current = spaceEdge.capture().flatMap { $0 == SpaceEdgePreference.disabledDelay ? nil : $0 }
        UserDefaults.standard.set(current.map { ["delay": $0] } ?? [String: Double](), forKey: savedSpaceKey)
    }

    private static var savedSpaceEdge: Double? {
        (UserDefaults.standard.dictionary(forKey: savedSpaceKey) as? [String: Double])?["delay"]
    }

    private static func reloadWindowManager() {
        killall("WindowManager")
    }

    /// The Dock reads the Space edge delay only when it starts.
    private static func reloadDock() {
        killall("Dock")
    }

    private static func killall(_ process: String) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        task.arguments = [process]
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
        static let nearEdgeEnter: CGFloat = 48
        static let nearEdgeHold: CGFloat = 72
        static let overhangSlack: CGFloat = 24
        static let upwardOptIn: CGFloat = 24
        static let menuBarRise: CGFloat = 18
        static let steepRiseMin: CGFloat = 64
        static let bypassRearm: CGFloat = 24
        static let seamPauseDrift: CGFloat = 8
        static let seamPauseDuration: TimeInterval = 0.22
        // Steering between a half and its quarters once a side is engaged.
        static let steerToCorner: CGFloat = 64
        static let steerToHalf: CGFloat = 72
        static let steerCornerSlope: CGFloat = 0.6
        static let steerHalfSlope: CGFloat = 0.35
        static let steerCancel: CGFloat = 48
        static let steerPinned: CGFloat = 12
        static let physicalCorner: CGFloat = 64
        // Coming back to where a snap was lost brings it back.
        static let restoreReturn: CGFloat = 12
        static let restoreDrift: CGFloat = 64
        static let restoreRetreat: CGFloat = 240
        // Filling the screen needs the pointer at the very top, away from the upper corners.
        static let fillEntry: CGFloat = 8
        static let topCornerShare: CGFloat = 0.30
        static let windowAtTop: CGFloat = 8
    }

    let start: CGPoint
    private(set) var placement: Placement?
    private var sideSteer: SideSteer?
    private var targetFromPointer = false
    private var draggedFrame: CGRect?
    private var leftStartSide = false
    private var lost: LostSnap?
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

    func previewFrame(for placement: Placement) -> CGRect {
        var frame = placementFrame(visible: workArea, placement: placement)
        // Full-height windows cannot move above the menu bar to resize.
        // With a bottom Dock, AppKit can cap them one point short.
        if let display, workArea.maxY < display.maxY, frame.height == workArea.height {
            frame.size.height -= 1
        }
        return frame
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
            sideSteer = nil
            lost = nil
            leftStartSide = false
            horizontalTravel = Travel()
            verticalTravel = Travel()
            placement = nil
            pause = nil
        }
        deadline = nil
        guard let screen else { return nil }
        workArea = visibleFrame(screen)
        let raw = target(cursor: cursor, original: original, screen: screen, screens: screens)
        let steered = steer(raw, cursor: cursor, screen: screen, screens: screens)
        guard let next = restoreLost(steered, cursor: cursor, screen: screen, screens: screens) else {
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
        targetFromPointer = false
        draggedFrame = nil
        let dx = cursor.x - start.x
        let dy = cursor.y - start.y
        let cursorLeft = cursor.x < screen.midX
        let sideDistance = min(cursor.x - screen.minX, screen.maxX - cursor.x)
        let towardEdge = cursorLeft ? -dx : dx
        let pullingAwayFromStartSide = isPullingAwayFromStartSide(
            sideDistance: sideDistance, cursorLeft: cursorLeft, in: screen
        )
        // A drag that starts at a side edge touches it from the first frame, so that
        // contact is not a push into the edge. Until the pointer leaves the edge, a
        // mostly vertical drag is judged by where the window is, not by the pointer.
        let huggingStartSide = startedAtSide(cursor: cursor, in: screen) &&
            original != nil && abs(dy) > abs(dx)

        // Once the pointer reaches the middle of the physical edge, follow
        // that edge directly. The window may be far below its original frame.
        if sideDistance > Metrics.release {
            slidingOnSide = false
        } else if sideDistance <= Metrics.edge, abs(cursor.y - screen.midY) <= screen.height * 0.20,
                  !huggingStartSide,
                  towardEdge >= Metrics.sidePush || (sideSteer == nil && !pullingAwayFromStartSide) {
            slidingOnSide = true
        }
        let pointer = zone(cursor, in: screen, suppressSideEntry: pullingAwayFromStartSide,
                           suppressHalf: huggingStartSide)
        let horizontal = horizontalTravel.update(dx, cross: dy)
        let vertical = verticalTravel.update(dy, cross: dx)
        guard let original, original.width > 0, original.height > 0 else {
            targetFromPointer = pointer != nil
            return pointer
        }
        // Keep the original grab point fixed without waiting for AX on every event.
        let frame = original.offsetBy(dx: dx, dy: dy)
        draggedFrame = frame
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
            // When the pointer itself is in the corner zone, it decides, not the steering.
            targetFromPointer = pointer == upperCorner
            return upperCorner
        }
        if let pointer, slidingOnSide || (pointer != .left && pointer != .right) {
            targetFromPointer = true
            return pointer
        }

        let top = dy < 0
        let half: Placement = left ? .left : .right
        let corner: Placement = top ? (left ? .topLeft : .topRight) : (left ? .bottomLeft : .bottomRight)
        let endGap = top ? frame.minY - visible.minY : visible.maxY - frame.maxY
        let holding = placement == corner
        let shared = isShared(corner, at: cursor, on: screen, screens: screens)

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
        let bottomDistance = visible.maxY - cursor.y
        let inLowerZone = !top &&
            dy >= (holding ? 64 : 96) &&
            bottomDistance <= min(visible.height * 0.30, 280) + (holding ? 32 : 0) &&
            sideDistance <= min(screen.width * 0.30, 440) + (holding ? 32 : 0)
        if horizontal && vertical && !aimingUp && steepEnough && sideReady,
           endGap <= nearEdge || inLowerZone,
           abs(dy) >= (inLowerZone ? (holding ? 64 : 96) : verticalTravelNeeded - (holding ? 32 : 0)),
           !shared {
            return corner
        }

        // A window straddling displays is still on the desktop. Only the
        // pointer can request a snap at a shared edge, after the usual pause.
        if let pointer {
            targetFromPointer = true
            return pointer
        }
        let steepRise = dy <= -Metrics.steepRiseMin && -dy >= towardSide * 0.5
        guard horizontal, !steepRise, towardSide >= 32,
              -sideGap >= halfThreshold - (placement == half ? Metrics.overhangSlack : 0),
              !isShared(half, at: cursor, on: screen, screens: screens) else { return nil }
        return half
    }

    /// Whether the drag began within reach of a side and the pointer has not left that side since.
    private mutating func startedAtSide(cursor: CGPoint, in screen: CGRect) -> Bool {
        guard !leftStartSide, screen.contains(start) else { return false }
        let startLeft = start.x < screen.midX
        let startSideDistance = startLeft ? start.x - screen.minX : screen.maxX - start.x
        guard startSideDistance <= Metrics.release else { return false }
        let fromStartSide = startLeft ? cursor.x - screen.minX : screen.maxX - cursor.x
        if fromStartSide > Metrics.sidePush {
            leftStartSide = true
            return false
        }
        return true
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

    // Once a side is engaged by the window's position (its half or one of its quarters
    // is previewed), the most recent deliberate motion chooses between them: a vertical
    // or diagonal push picks the quarter in that direction, a flat push outward picks
    // the half. Angles in between keep the current choice, so the preview never flickers.
    // Backing off a little past the cancel point and then returning should not require
    // a whole new push: returning to where the snap was lost restores the same snap.
    private struct LostSnap {
        let placement: Placement
        let left: Bool
        let at: CGPoint
        var innermostX: CGFloat
    }

    private mutating func restoreLost(
        _ next: Placement?, cursor: CGPoint, screen: CGRect, screens: [CGRect]
    ) -> Placement? {
        if let next {
            lost = nil
            return next
        }
        if lost == nil, let previous = placement, let left = SideSteer.isLeft(previous) {
            lost = LostSnap(placement: previous, left: left, at: cursor, innermostX: cursor.x)
            return nil
        }
        guard var snap = lost else { return nil }
        snap.innermostX = snap.left ? max(snap.innermostX, cursor.x) : min(snap.innermostX, cursor.x)
        let retreat = snap.left ? snap.innermostX - snap.at.x : snap.at.x - snap.innermostX
        guard abs(cursor.y - snap.at.y) <= Metrics.restoreDrift, retreat <= Metrics.restoreRetreat else {
            lost = nil
            return nil
        }
        let returned = snap.left ? snap.innermostX - cursor.x : cursor.x - snap.innermostX
        let backAtLoss = snap.left ? cursor.x <= snap.at.x : cursor.x >= snap.at.x
        guard returned >= Metrics.restoreReturn, backAtLoss,
              !isShared(snap.placement, at: cursor, on: screen, screens: screens) else {
            lost = snap
            return nil
        }
        lost = nil
        var restored = SideSteer(left: snap.left, choice: snap.placement, anchor: cursor, outermostX: cursor.x)
        restored.releaseX = snap.at.x
        sideSteer = restored
        return snap.placement
    }

    private mutating func steer(
        _ raw: Placement?, cursor: CGPoint, screen: CGRect, screens: [CGRect]
    ) -> Placement? {
        // With the pointer against the physical edge, its position decides:
        // the ends of a side are the quarters. In the middle of a side the half
        // still steers, so sliding up or down along the edge picks that quarter
        // and sliding back returns to the half.
        let rawLeft = raw.flatMap(SideSteer.isLeft)
        if targetFromPointer {
            guard let raw, let rawLeft, raw == (rawLeft ? Placement.left : .right) else {
                sideSteer = nil
                return raw
            }
            // Arriving at the side shows the half. Only travel along the side counts.
            guard let active = sideSteer, active.left == rawLeft, active.alongSide, active.choice != nil else {
                var fresh = SideSteer(left: rawLeft, choice: raw, anchor: cursor, outermostX: cursor.x)
                fresh.alongSide = true
                sideSteer = fresh
                return raw
            }
        }
        guard var active = sideSteer, raw != .full, rawLeft == nil || rawLeft == active.left else {
            sideSteer = nil
            if let raw, let rawLeft {
                sideSteer = SideSteer(left: rawLeft, choice: raw, anchor: cursor, outermostX: cursor.x)
            }
            return raw
        }
        if active.left ? cursor.x <= active.outermostX : cursor.x >= active.outermostX {
            active.outermostX = cursor.x
            active.outermostY = cursor.y
        }
        // Pulling back from the side cancels. Drifting inward while moving along it does not.
        let inward = active.left ? cursor.x - active.outermostX : active.outermostX - cursor.x
        let pulledBack = inward >= Metrics.steerCancel && inward * 2 >= abs(cursor.y - active.outermostY)
        // A restored snap leaves again just past where it was lost, until the base logic takes over.
        if raw != nil { active.releaseX = nil }
        let pastLoss = active.releaseX.map {
            (active.left ? cursor.x - $0 : $0 - cursor.x) >= Metrics.restoreReturn
        } ?? false
        let frame = draggedFrame
        let area = workArea
        let result = pulledBack || pastLoss ? .release : active.advance(
            cursor: cursor, raw: raw, fromPointer: targetFromPointer,
            displaced: abs(cursor.y - start.y) > 24, screen: screen,
            windowAtTop: { frame.map { $0.minY <= area.minY + Metrics.windowAtTop } ?? false }
        ) { !isShared($0, at: cursor, on: screen, screens: screens) }
        switch result {
        case .keep:
            sideSteer = active
            return active.choice
        case .release:
            sideSteer = nil
            // Back on the half along the side: the next slide counts from here.
            if targetFromPointer, let raw, let rawLeft, raw == (rawLeft ? Placement.left : .right) {
                var fresh = SideSteer(left: rawLeft, choice: raw, anchor: cursor, outermostX: cursor.x)
                fresh.alongSide = true
                sideSteer = fresh
            }
            return raw
        }
    }

    private struct SideSteer {
        enum Result { case keep, release }

        let left: Bool
        /// nil while withdrawing from a quarter that was not reached through the half.
        var choice: Placement?
        var anchor: CGPoint
        var outermostX: CGFloat
        var outermostY: CGFloat
        var cameFromHalf = false
        /// Set while a restored snap is held only by its return to the loss point.
        var releaseX: CGFloat?
        /// Started with the pointer against the side, so sliding along it steers.
        var alongSide = false

        init(left: Bool, choice: Placement, anchor: CGPoint, outermostX: CGFloat) {
            self.left = left
            self.choice = choice
            self.anchor = anchor
            self.outermostX = outermostX
            outermostY = anchor.y
            cameFromHalf = choice == (left ? .left : .right)
        }

        static func isLeft(_ placement: Placement) -> Bool? {
            switch placement {
            case .left, .topLeft, .bottomLeft: return true
            case .right, .topRight, .bottomRight: return false
            default: return nil
            }
        }

        var half: Placement { left ? .left : .right }

        func corner(top: Bool) -> Placement {
            top ? (left ? .topLeft : .topRight) : (left ? .bottomLeft : .bottomRight)
        }

        private mutating func choose(_ next: Placement?, at cursor: CGPoint) {
            choice = next
            anchor = cursor
            if next == half { cameFromHalf = true }
        }

        mutating func advance(
            cursor: CGPoint, raw: Placement?, fromPointer: Bool, displaced: Bool, screen: CGRect,
            windowAtTop: () -> Bool, allowed: (Placement) -> Bool
        ) -> Result {
            let sideDistance = left ? cursor.x - screen.minX : screen.maxX - cursor.x
            let topDistance = cursor.y - screen.minY
            let bottomDistance = screen.maxY - cursor.y

            // The physical corner always means the quarter. On the side itself the
            // pointer zones already decide that, and a high title bar there is a half.
            if !fromPointer, sideDistance <= Metrics.physicalCorner && min(topDistance, bottomDistance) <= Metrics.physicalCorner {
                let target = corner(top: topDistance < bottomDistance)
                if allowed(target) {
                    if choice != target { choose(target, at: cursor) }
                    return .keep
                }
            }

            let out = left ? anchor.x - cursor.x : cursor.x - anchor.x
            let outward = max(out, 0)
            let dy = cursor.y - anchor.y
            let rise = abs(dy)
            let diagonal = rise >= outward * Metrics.steerCornerSlope
            let flat = rise <= outward * Metrics.steerHalfSlope

            guard let current = choice else {
                // Withdrawing: wait for a new push, or for the window to return to the grab line.
                if let raw, raw != half { choose(raw, at: cursor); return .keep }
                if !displaced { return .release }
                if outward >= Metrics.steerToHalf && flat { choose(half, at: cursor) }
                return .keep
            }

            if current == half {
                // Pulling straight back from the edge ends the half once the base logic lets it go.
                if raw == nil && -out > rise && releaseX == nil { return .release }
                // The menu bar stops a window that is already at the top, so a short
                // deliberate push up past it is enough. A window can always slide down
                // off the screen, so the bottom keeps the full distance.
                let pushedPastEnd = dy < 0 && rise >= Metrics.upwardOptIn && windowAtTop()
                if (rise >= Metrics.steerToCorner || pushedPastEnd) && diagonal, allowed(corner(top: dy < 0)) {
                    choose(corner(top: dy < 0), at: cursor)
                } else if outward >= 24 && flat {
                    // Straight outward travel is spent, so only later vertical motion counts.
                    anchor = cursor
                }
                return .keep
            }

            let top = current == corner(top: true)
            let toward = top ? -dy : dy
            let endDistance = top ? topDistance : bottomDistance
            // A pointer pressed against the top or bottom cannot move vertically, and a
            // shallow line that still aims at the corner is not a turn away from it.
            let pinned = endDistance <= Metrics.steerPinned
            let anchorSide = left ? anchor.x - screen.minX : screen.maxX - anchor.x
            let anchorEnd = top ? anchor.y - screen.minY : screen.maxY - anchor.y
            let cornerSlope = max(anchorEnd, 0) / max(anchorSide, 1)
            let awayFromCorner = toward <= outward * cornerSlope * 0.5
            if !pinned && outward >= Metrics.steerToHalf && flat && awayFromCorner {
                choose(half, at: cursor)
            } else if -toward >= Metrics.steerCancel && diagonal {
                // Backing out of the quarter returns to the half only if that is where it came from.
                if cameFromHalf { return .release }
                choose(nil, at: cursor)
            } else {
                if out < 0 { anchor.x = cursor.x }
                // Follow a continued diagonal so it never counts as a turn.
                if toward >= 24 && diagonal { anchor = cursor }
            }
            return .keep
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

    private func zone(
        _ p: CGPoint, in screen: CGRect, suppressSideEntry: Bool, suppressHalf: Bool = false
    ) -> Placement? {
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
        let end = y <= (holding ? release : edge)
        let fill = top && y <= (placement == .full ? release : Metrics.fillEntry)
        let alongSide = min(screen.height * 0.16, 160) + (holding ? 16 : placement == half ? -16 : 0)
        let span = top ? screen.width * Metrics.topCornerShare : cornerSpan(screen)
        let alongEnd = span + (holding ? 16 : placement == .full ? -16 : 0)
        let radius: CGFloat = holding ? 84 : 64

        // A title bar often starts high on screen. Moving straight across should
        // give a half. Aim up/down a little or touch the end to choose a quarter.
        let towardEnd = top ? start.y - p.y : p.y - start.y
        if (side && y <= alongSide) || ((end || fill) && x <= alongEnd) || (x <= radius && y <= radius) {
            if slidingOnSide || y <= (holding ? release : edge) || towardEnd >= (holding ? 10 : Metrics.upwardOptIn) {
                return corner
            }
        }
        if side && !suppressHalf { return half }
        if fill { return .full }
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
        session.target = placement.map { session.intent.previewFrame(for: $0) }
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
                        WindowActions.shared.snapDraggedWindow(
                            window, from: original, current: current, to: target, in: session.intent.workArea
                        )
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
        // No fades: the preview appears exactly where and when it is decided,
        // matching the frame the window settles into.
        panel.setFrame(frame, display: true)
        applyStyle()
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
        panel.animationBehavior = .none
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
