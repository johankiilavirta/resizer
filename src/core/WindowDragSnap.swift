import AppKit
import ApplicationServices

private let kDragStartPx: CGFloat = 8
private let kSizeTolerancePx: CGFloat = 4
private let kOverlayInset: CGFloat = 4
private let kOverlayRadius: CGFloat = 10
private let kReleaseDelay: TimeInterval = 0.03

private final class DragSession {
    enum State { case pending, windowDrag, other }

    let start: CGPoint
    var state = State.pending
    var window: Window?
    var original: CGRect?
    var resolved = false
    var checking = false
    var placement: Placement?
    var visible = CGRect.zero
    var windowFrame: CGRect?
    var intent = DragIntent()
    var settle: DispatchWorkItem?
    var reading = false

    init(start: CGPoint) {
        self.start = start
    }
}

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

/// Shows where a dragged window will land when it is dropped on a screen edge or corner.
final class WindowDragSnap {
    var isEnabled: () -> Bool = { true }

    private let queue = DispatchQueue(label: "windowresizer.dragsnap", qos: .userInteractive)
    private let overlay = DragSnapOverlay()
    private var monitor: Any?
    private var session: DragSession?

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            switch event.type {
            case .leftMouseDown: self?.mouseDown()
            case .leftMouseDragged: self?.mouseDragged()
            default: self?.mouseUp()
            }
        }
    }

    private func axPoint(_ cocoa: NSPoint) -> CGPoint {
        CGPoint(x: cocoa.x, y: (NSScreen.screens.first?.frame.height ?? 0) - cocoa.y)
    }

    private func mouseDown() {
        session = nil
        overlay.hide()
        guard isEnabled() else { return }

        let session = DragSession(start: axPoint(NSEvent.mouseLocation))
        self.session = session
        queue.async { [weak self] in
            let window = windowAtPoint(session.start)
            let frame = window.flatMap { getWindowGeometry($0)?.frame }
            DispatchQueue.main.async {
                guard let self, self.session === session else { return }
                session.window = window
                session.original = frame
                session.resolved = true
            }
        }
    }

    private func mouseDragged() {
        guard let session, session.state != .other else { return }
        let cursor = axPoint(NSEvent.mouseLocation)

        if session.state == .pending {
            guard session.resolved else { return }
            guard let window = session.window, session.original != nil else {
                session.state = .other
                return
            }
            guard hypot(cursor.x - session.start.x, cursor.y - session.start.y) >= kDragStartPx, !session.checking else { return }
            session.checking = true
            queue.async { [weak self] in
                let frame = getWindowGeometry(window)?.frame
                DispatchQueue.main.async {
                    guard let self, self.session === session else { return }
                    session.checking = false
                    self.classify(session, current: frame, cursor: self.axPoint(NSEvent.mouseLocation))
                }
            }
            return
        }

        refreshWindowFrame(session)
        update(session, cursor: cursor)
    }

    /// Reads the dragged window's frame off the main thread; the zone uses the latest one it has.
    private func refreshWindowFrame(_ session: DragSession) {
        guard let window = session.window, !session.reading else { return }
        session.reading = true
        queue.async { [weak self] in
            let frame = getWindowGeometry(window)?.frame
            DispatchQueue.main.async {
                session.reading = false
                guard let self, self.session === session, session.state == .windowDrag else { return }
                session.windowFrame = frame
                self.update(session, cursor: self.axPoint(NSEvent.mouseLocation))
            }
        }
    }

    /// A window drag moves the window without changing its size. Apps that lag behind the cursor
    /// stay pending until they catch up, so only a resize rules a drag out.
    private func classify(_ session: DragSession, current: CGRect?, cursor: CGPoint) {
        guard let current, let original = session.original else { return }
        let resized = abs(current.width - original.width) > kSizeTolerancePx ||
            abs(current.height - original.height) > kSizeTolerancePx
        let moved = hypot(current.minX - original.minX, current.minY - original.minY)

        if resized {
            session.state = .other
        } else if moved >= kSizeTolerancePx {
            session.state = .windowDrag
            update(session, cursor: cursor)
        }
    }

    /// The screen under the mouse. The far edges of a screen are not inside its frame, so the
    /// cursor pinned to the right or top edge needs a little slack, or the nearest screen.
    private func screen(at mouse: NSPoint) -> NSScreen? {
        let screens = NSScreen.screens
        if let hit = screens.first(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(mouse) }) { return hit }
        return screens.min { distance(from: mouse, to: $0.frame) < distance(from: mouse, to: $1.frame) }
    }

    private func distance(from point: NSPoint, to rect: NSRect) -> CGFloat {
        hypot(max(rect.minX - point.x, 0, point.x - rect.maxX), max(rect.minY - point.y, 0, point.y - rect.maxY))
    }

    private func update(_ session: DragSession, cursor: CGPoint, settling: Bool = false) {
        guard let screen = screen(at: NSEvent.mouseLocation) else {
            hideTarget(session)
            return
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let screenFrame = flipY(screen.frame, primaryScreenHeight: primaryHeight)
        let neighbors = NSScreen.screens.filter { $0 != screen }.map { flipY($0.frame, primaryScreenHeight: primaryHeight) }
        let visible = flipY(screen.visibleFrame, primaryScreenHeight: primaryHeight)
        let intent = session.intent.update(cursor: cursor, time: ProcessInfo.processInfo.systemUptime, screen: screenFrame, neighbors: neighbors)
        if !settling { scheduleSettle(session) }
        guard let placement = intent else {
            hideTarget(session)
            return
        }

        session.placement = placement
        session.visible = visible
        let target = flipY(placementFrame(visible: visible, placement: placement), primaryScreenHeight: primaryHeight)
        overlay.show(frame: target.insetBy(dx: kOverlayInset, dy: kOverlayInset))
    }

    /// A cursor that stops sends no more events, so re-evaluate shortly after the last one to drop a
    /// preview that was only a projection.
    private func scheduleSettle(_ session: DragSession) {
        session.settle?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.session === session, session.state == .windowDrag else { return }
            self.update(session, cursor: self.axPoint(NSEvent.mouseLocation), settling: true)
        }
        session.settle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.07, execute: work)
    }

    private func hideTarget(_ session: DragSession) {
        session.placement = nil
        overlay.hide()
    }

    private func mouseUp() {
        defer {
            session = nil
            overlay.hide()
        }
        guard let session, session.state == .windowDrag,
              let placement = session.placement,
              let window = session.window,
              let original = session.original else {
            return
        }
        let visible = session.visible
        // Let the app finish its own drag before the window is moved.
        DispatchQueue.main.asyncAfter(deadline: .now() + kReleaseDelay) {
            WindowActions.shared.snapDraggedWindow(window, from: original, to: placement, on: visible)
        }
    }
}

private final class DragSnapOverlay {
    private lazy var panel = makePanel()
    private var visible = false
    private var shownFrame = CGRect.zero
    private var generation = 0

    func show(frame: CGRect) {
        generation += 1
        if !visible {
            visible = true
            shownFrame = frame
            panel.setFrame(frame, display: false)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                panel.animator().alphaValue = 1
            }
            return
        }
        guard frame != shownFrame else { return }
        shownFrame = frame
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(frame, display: true)
            panel.animator().alphaValue = 1
        }
    }

    func hide() {
        guard visible else { return }
        visible = false
        generation += 1
        let expected = generation
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.1
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.generation == expected else { return }
            self.panel.orderOut(nil)
        })
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

        let surface = NSView()
        surface.autoresizingMask = [.width, .height]
        surface.wantsLayer = true
        surface.layer?.cornerRadius = kOverlayRadius
        surface.layer?.backgroundColor = NSColor(white: 0.55, alpha: 0.28).cgColor
        surface.layer?.borderWidth = 1
        surface.layer?.borderColor = NSColor(white: 1, alpha: 0.5).cgColor
        panel.contentView = surface
        return panel
    }
}
