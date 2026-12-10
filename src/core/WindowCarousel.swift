import AppKit
import Foundation
import QuartzCore
import ScreenCaptureKit

private let kMaxWindows = 60
private let kMaxSlots = 7
private let kSlotWidth: CGFloat = 262
private let kCardMaxWidth: CGFloat = 216
private let kCardMaxHeight: CGFloat = 144
private let kCaptureScale: CGFloat = 2
private let kPreviewRetentionSec: TimeInterval = 5
private let kPreviewFadeDuration: CFTimeInterval = 0.15
private let kStackOffset: CGFloat = 13
private let kMaxStackBehind = 2
private let kUnselectedScale: CGFloat = 0.86
private let kLabelHeight: CGFloat = 22
private let kLabelGap: CGFloat = 10
private let kGroupHeight: CGFloat = kLabelHeight + kLabelGap + kCardMaxHeight + kStackOffset * CGFloat(kMaxStackBehind)
private let kPadding: CGFloat = 16
private let kMinPanelWidth: CGFloat = 440

private struct CarouselWindow {
    let window: Window
    let title: String
    let frame: CGRect
    let screen: CGRect
    let minimized: Bool
    var mark: Int = 0
    var placement: Placement?
}

private struct CarouselApp {
    let pid: pid_t
    let name: String
    let icon: NSImage
    let hidden: Bool
    var windows: [CarouselWindow] = []
    var selected: Int = 0
    var offset: Int = 0
    var view: NSView?
}

private final class CarouselGroupView: NSView {
    var index: Int = 0
    var onClick: ((Int) -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point, from: superview)) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        onClick?(index)
    }
}

private func layerView(
    frame: NSRect,
    fill: NSColor,
    border: NSColor = .clear,
    borderWidth: CGFloat = 0,
    radius: CGFloat = 0
) -> NSView {
    let v = NSView(frame: frame)
    v.wantsLayer = true
    v.layer?.cornerRadius = radius
    v.layer?.backgroundColor = fill.cgColor
    v.layer?.borderColor = border.cgColor
    v.layer?.borderWidth = borderWidth
    return v
}

private func makeLabel(_ text: String, font: NSFont, color: NSColor) -> NSTextField {
    let l = NSTextField(labelWithString: text)
    l.font = font
    l.textColor = color
    l.usesSingleLineMode = true
    l.maximumNumberOfLines = 1
    return l
}

private func fittedCardSize(screen: CGSize, scale: CGFloat) -> CGSize {
    var aspect = (screen.width > 0 && screen.height > 0) ? screen.width / screen.height : 1.6
    aspect = max(0.6, min(aspect, 3.0))
    var w = kCardMaxWidth
    var h = w / aspect
    if h > kCardMaxHeight {
        h = kCardMaxHeight
        w = h * aspect
    }
    return CGSize(width: round(w * scale), height: round(h * scale))
}

private func rectOnCard(_ frame: CGRect, screen s: CGRect, card: NSSize) -> NSRect {
    guard s.width > 0, s.height > 0, frame.width > 0, frame.height > 0 else {
        return NSRect(origin: .zero, size: card)
    }
    let sx = card.width / s.width
    let sy = card.height / s.height
    let width = max(round(frame.width * sx), 8)
    let height = max(round(frame.height * sy), 6)
    let top = round((frame.origin.y - s.origin.y) * sy)
    return NSRect(
        x: round((frame.origin.x - s.origin.x) * sx),
        y: card.height - top - height,
        width: width,
        height: height
    )
}

private func windowRectOnCard(_ w: CarouselWindow, card: NSSize) -> NSRect {
    rectOnCard(w.frame, screen: w.screen, card: card)
}

private func placementHighlight(_ w: CarouselWindow, card: NSSize) -> NSView? {
    guard let placement = w.placement else { return nil }
    let target = placementFrame(visible: w.screen, placement: placement)
    return layerView(
        frame: rectOnCard(target, screen: w.screen, card: card),
        fill: NSColor.systemYellow.withAlphaComponent(0.22),
        border: NSColor.systemYellow.withAlphaComponent(0.75),
        borderWidth: 1.5,
        radius: 2
    )
}

final class WindowCarousel {
    var onPick: (([PickTarget]) -> Void)?
    var onVisibilityChange: ((Bool) -> Void)?

    private var panel: NSPanel?
    private var apps: [CarouselApp] = []
    private var current: Window?
    private var selectedApp: Int = 0
    private var marks: Int = 0
    private var slots: Int = 0
    private var panelWidth: CGFloat = 0
    private var previews: [CGWindowID: NSImage] = [:]
    private var fadingIn: Set<CGWindowID> = []
    private var previewTask: Process?
    private var generation: UInt = 0
    private var hideCount: UInt = 0

    var isVisible: Bool {
        panel?.isVisible ?? false
    }

    private func refresh() -> Int {
        apps.removeAll()
        selectedApp = 0
        marks = 0
        current = frontmostWindow()

        var windows = windowsFrontToBack(limit: kMaxWindows)
        if var current {
            if let idx = windows.firstIndex(of: current) {
                let existing = windows.remove(at: idx)
                windows.insert(existing, at: 0)
            } else {
                current.number = windowNumber(current)
                windows.insert(current, at: 0)
            }
        }

        var indicesByPid: [pid_t: [Int]] = [:]
        for (idx, w) in windows.enumerated() {
            indicesByPid[w.pid, default: []].append(idx)
        }
        var infos = Array(repeating: WindowInfo(frame: .zero, minimized: false, title: ""), count: windows.count)
        for group in parallelMap(Array(indicesByPid.values), { indices in
            indices.map { ($0, getWindowInfo(windows[$0]) ?? WindowInfo(frame: .zero, minimized: false, title: "")) }
        }) {
            for (idx, info) in group { infos[idx] = info }
        }

        let screens = displays()
        for (idx, w) in windows.enumerated() {
            let appIndex: Int
            if let existing = apps.firstIndex(where: { $0.pid == w.pid }) {
                appIndex = existing
            } else {
                let running = runningApp(w.pid)
                let fallbackIcon = NSImage(named: NSImage.applicationIconName) ?? NSImage()
                apps.append(CarouselApp(
                    pid: w.pid,
                    name: running?.localizedName ?? "Unknown",
                    icon: running?.icon ?? fallbackIcon,
                    hidden: running?.isHidden ?? false
                ))
                appIndex = apps.count - 1
            }

            let info = infos[idx]
            apps[appIndex].windows.append(CarouselWindow(
                window: w,
                title: info.title,
                frame: info.frame,
                screen: displayForWindowFrame(info.frame, in: screens).visibleFrame,
                minimized: info.minimized
            ))
        }
        return windows.count
    }

    func show() {
        guard !isVisible else { return }
        let count = refresh()
        if count == 0 || (count == 1 && current != nil) { return }
        generation &+= 1
        prunePreviews()
        capturePreviews()
        buildPanel()
        guard let panel else { return }
        layoutAnimated(false)
        panel.orderFrontRegardless()
        onVisibilityChange?(true)
    }

    private func prunePreviews() {
        var alive = Set<CGWindowID>()
        for a in apps {
            for w in a.windows where w.window.number != 0 {
                alive.insert(w.window.number)
            }
        }
        previews = previews.filter { alive.contains($0.key) }
    }

    private func cancelPreviewTask() {
        if let task = previewTask, task.isRunning {
            task.terminate()
        }
        previewTask = nil
    }

    // Capture in a child process so ScreenCaptureKit's threads and memory don't stay resident.
    private func capturePreviews() {
        cancelPreviewTask()
        guard CGPreflightScreenCaptureAccess(), let executableURL = Bundle.main.executableURL else { return }

        var args = ["--previews"]
        for a in apps {
            for w in a.windows where w.window.number != 0 {
                let size = windowRectOnCard(w, card: fittedCardSize(screen: w.screen.size, scale: 1)).size
                args.append(String(format: "%u:%.0f:%.0f", w.window.number, size.width * kCaptureScale, size.height * kCaptureScale))
            }
        }
        guard args.count > 1 else { return }

        let task = Process()
        let pipe = Pipe()
        task.executableURL = executableURL
        task.arguments = args
        task.standardOutput = pipe
        guard (try? task.run()) != nil else { return }
        previewTask = task

        let gen = generation
        let handle = pipe.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var buffer = Data()
            var offset = 0
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)

                var batch: [CGWindowID: NSImage] = [:]
                while offset + 8 <= buffer.count {
                    let windowID = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
                    let length = Int(buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self) })
                    guard offset + 8 + length <= buffer.count else { break }
                    let imageData = buffer.subdata(in: (offset + 8)..<(offset + 8 + length))
                    if let image = NSImage(data: imageData) {
                        batch[windowID] = image
                    }
                    offset += 8 + length
                }
                if offset > 0 && (offset == buffer.count || offset >= 65536) {
                    buffer.removeSubrange(0..<offset)
                    offset = 0
                }
                if !batch.isEmpty {
                    let delivered = batch
                    DispatchQueue.main.async {
                        self?.storePreviews(delivered, generation: gen)
                    }
                }
            }
            task.waitUntilExit()
            DispatchQueue.main.async {
                if self?.previewTask === task { self?.previewTask = nil }
            }
        }
    }

    private func storePreviews(_ images: [CGWindowID: NSImage], generation: UInt) {
        guard generation == self.generation else { return }
        var newlyLoaded = Set<CGWindowID>()
        for (number, image) in images {
            if previews[number] == nil { newlyLoaded.insert(number) }
            previews[number] = image
        }
        let changed = Set(images.keys)
        guard isVisible, !changed.isEmpty else { return }

        fadingIn = newlyLoaded
        for i in apps.indices {
            if apps[i].windows.contains(where: { changed.contains($0.window.number) }) {
                rebuildGroup(i)
            }
        }
        fadingIn.removeAll()
    }

    func hide() {
        cancelPreviewTask()
        guard let panel else { return }
        panel.orderOut(nil)
        self.panel = nil
        onVisibilityChange?(false)
        for i in apps.indices { apps[i].view = nil }

        hideCount &+= 1
        let expectedHide = hideCount
        DispatchQueue.main.asyncAfter(deadline: .now() + kPreviewRetentionSec) { [weak self] in
            guard let self, expectedHide == self.hideCount, !self.isVisible else { return }
            self.generation &+= 1
            self.previews.removeAll()
        }
    }

    func containsGlobalPoint(_ point: CGPoint) -> Bool {
        guard isVisible, let panel else { return false }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return panel.frame.contains(NSPoint(x: point.x, y: primaryHeight - point.y))
    }

    func moveApp(_ delta: Int) {
        guard isVisible, apps.count >= 2 else { return }
        let n = apps.count
        let old = selectedApp
        selectedApp = ((selectedApp + delta) % n + n) % n
        rebuildGroup(old)
        rebuildGroup(selectedApp)
        layoutAnimated(true)
    }

    func moveWindow(_ delta: Int) {
        guard isVisible, !apps.isEmpty else { return }
        let n = apps[selectedApp].windows.count
        guard n >= 2 else { return }
        apps[selectedApp].selected = ((apps[selectedApp].selected + delta) % n + n) % n
        rebuildGroup(selectedApp)
    }

    func toggleMark() {
        guard isVisible, !apps.isEmpty else { return }
        let winIdx = apps[selectedApp].selected
        let currentMark = apps[selectedApp].windows[winIdx].mark
        if currentMark != 0 {
            for i in apps.indices {
                for j in apps[i].windows.indices where apps[i].windows[j].mark > currentMark {
                    apps[i].windows[j].mark -= 1
                }
            }
            apps[selectedApp].windows[winIdx].mark = 0
            apps[selectedApp].windows[winIdx].placement = nil
            marks -= 1
        } else {
            marks += 1
            apps[selectedApp].windows[winIdx].mark = marks
        }
        rebuildGroup(selectedApp)
    }

    /// Digits 1-4 send the highlighted window to a quadrant; holding 1 or 2 widens it to the left or right half.
    func assignQuadrant(_ digit: Int, held: Bool) {
        let quadrants: [Placement] = [.topLeft, .topRight, .bottomLeft, .bottomRight]
        guard quadrants.indices.contains(digit - 1) else { return }
        var target = quadrants[digit - 1]
        if held {
            if digit == 1 { target = .left } else if digit == 2 { target = .right }
        }
        assignPlacement(target, held: held)
    }

    /// Sends the highlighted window to `target` and marks it. Pressing the same target again clears it.
    func assignPlacement(_ target: Placement, held: Bool = false) {
        guard isVisible, !apps.isEmpty else { return }
        let winIdx = apps[selectedApp].selected
        let existing = apps[selectedApp].windows[winIdx]

        if existing.placement == target {
            if !held { toggleMark() }
            return
        }

        if existing.mark == 0 {
            marks += 1
            apps[selectedApp].windows[winIdx].mark = marks
        }
        apps[selectedApp].windows[winIdx].placement = target
        rebuildGroup(selectedApp)
    }

    func confirm() {
        guard isVisible, !apps.isEmpty else { return }
        var picks = Array<PickTarget?>(repeating: nil, count: marks)
        for a in apps {
            for w in a.windows where w.mark != 0 {
                picks[w.mark - 1] = PickTarget(window: w.window, placement: w.placement)
            }
        }
        var picked = picks.compactMap { $0 }
        if picked.isEmpty {
            let app = apps[selectedApp]
            picked.append(PickTarget(window: app.windows[app.selected].window, placement: nil))
        }
        hide()
        if picked.count == 1, picked[0].placement == nil, picked[0].window == current { return }
        onPick?(picked)
    }

    private func buildPanel() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let screen else { return }
        let visible = screen.visibleFrame

        let n = apps.count
        var fit = Int(floor((visible.width * 0.94 - kPadding * 2) / kSlotWidth))
        if fit % 2 == 0 { fit -= 1 }
        fit = max(1, min(fit, kMaxSlots))
        slots = min(fit, n % 2 != 0 ? n : n + 1)

        panelWidth = max(kMinPanelWidth, CGFloat(slots) * kSlotWidth + kPadding * 2)
        let height = kPadding + kGroupHeight + kPadding

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

        let background = layerView(
            frame: NSRect(x: 0, y: 0, width: panelWidth, height: height),
            fill: NSColor(white: 0.11, alpha: 0.97),
            border: NSColor(white: 1, alpha: 0.08),
            borderWidth: 1,
            radius: 14
        )
        background.layer?.masksToBounds = true
        panel.contentView = background

        for i in apps.indices {
            let group = CarouselGroupView(frame: NSRect(x: 0, y: kPadding, width: kSlotWidth, height: kGroupHeight))
            group.index = i
            group.wantsLayer = true
            group.isHidden = true
            group.onClick = { [weak self] index in
                guard let self else { return }
                self.selectedApp = index
                self.confirm()
            }
            background.addSubview(group)
            apps[i].view = group
            rebuildGroup(i)
        }

        panel.setFrameOrigin(NSPoint(
            x: visible.midX - panelWidth / 2,
            y: visible.midY - height / 2 + visible.height * 0.1
        ))
        self.panel = panel
    }

    private func layoutAnimated(_ animated: Bool) {
        let n = apps.count
        let half = (slots - 1) / 2
        let y = kPadding

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            for i in 0..<n {
                var d = ((i - selectedApp) % n + n) % n
                if d > n / 2 { d -= n }

                guard let v = apps[i].view else { continue }
                let inView = abs(d) <= half
                let origin = NSPoint(x: round(panelWidth / 2 + CGFloat(d) * kSlotWidth - kSlotWidth / 2), y: y)
                let alpha: CGFloat = d == 0 ? 1.0 : (abs(d) == half && n > slots ? 0.35 : 0.8)
                let jump = !animated || v.isHidden || abs(d - apps[i].offset) > 1
                apps[i].offset = d

                if !inView {
                    v.isHidden = true
                } else if jump {
                    v.setFrameOrigin(origin)
                    v.alphaValue = alpha
                    v.isHidden = false
                } else {
                    v.animator().setFrameOrigin(origin)
                    v.animator().alphaValue = alpha
                }
            }
        }
    }

    private func rebuildGroup(_ index: Int) {
        let app = apps[index]
        guard let group = app.view else { return }
        for sub in group.subviews { sub.removeFromSuperview() }

        let selected = index == selectedApp
        let front = app.windows[app.selected]
        let size = fittedCardSize(screen: front.screen.size, scale: selected ? 1.0 : kUnselectedScale)
        let behind = min(app.windows.count - 1, kMaxStackBehind)

        let frontX = round((kSlotWidth - size.width - CGFloat(behind) * kStackOffset) / 2 + CGFloat(behind) * kStackOffset)
        let frontY = kLabelHeight + kLabelGap
        let count = app.windows.count

        if behind >= 1 {
            for k in stride(from: behind, through: 1, by: -1) {
                let w = app.windows[(app.selected + k) % count]
                let r = NSRect(
                    x: frontX - CGFloat(k) * kStackOffset,
                    y: frontY + CGFloat(k) * kStackOffset,
                    width: size.width,
                    height: size.height
                )
                let back = layerView(
                    frame: r,
                    fill: NSColor(white: 0.20 - 0.03 * CGFloat(k), alpha: 1),
                    border: w.mark != 0 ? .systemYellow : NSColor(white: 1, alpha: 0.45 - 0.1 * CGFloat(k)),
                    borderWidth: w.mark != 0 ? 2 : 1,
                    radius: 8
                )
                back.layer?.masksToBounds = true
                back.addSubview(windowView(w, card: back.bounds.size))
                if let highlight = placementHighlight(w, card: back.bounds.size) { back.addSubview(highlight) }
                back.addSubview(layerView(frame: back.bounds, fill: NSColor(white: 0, alpha: 0.25 + 0.15 * CGFloat(k))))
                group.addSubview(back)
            }

            let shadow = layerView(frame: NSRect(x: frontX, y: frontY, width: size.width, height: size.height), fill: .black, radius: 8)
            shadow.layer?.shadowColor = NSColor.black.cgColor
            shadow.layer?.shadowOpacity = 0.7
            shadow.layer?.shadowRadius = 6
            shadow.layer?.shadowOffset = CGSize(width: -2, height: 2)
            group.addSubview(shadow)
        }

        let border: NSColor = front.mark != 0 ? .systemYellow
            : selected ? .controlAccentColor : NSColor(white: 1, alpha: 0.18)
        let card = layerView(
            frame: NSRect(x: frontX, y: frontY, width: size.width, height: size.height),
            fill: NSColor(white: selected ? 0.19 : 0.15, alpha: 1),
            border: border,
            borderWidth: front.mark != 0 ? 3 : selected ? 2.5 : 1,
            radius: 8
        )
        group.addSubview(card)
        fillCard(card, app: app, window: front, selected: selected)

        let title = makeLabel(
            front.title.isEmpty ? app.name : front.title,
            font: .systemFont(ofSize: 12.5, weight: selected ? .semibold : .regular),
            color: selected ? .labelColor : .secondaryLabelColor
        )
        title.alignment = .center
        title.lineBreakMode = .byTruncatingMiddle
        title.sizeToFit()
        let titleHeight = title.frame.height
        title.frame = NSRect(x: 8, y: round((kLabelHeight - titleHeight) / 2), width: kSlotWidth - 16, height: titleHeight)
        group.addSubview(title)
    }

    private func windowView(_ w: CarouselWindow, card: NSSize) -> NSView {
        let v = layerView(
            frame: windowRectOnCard(w, card: card),
            fill: NSColor(white: 0.36, alpha: 1),
            border: NSColor(white: 1, alpha: 0.28),
            borderWidth: 1,
            radius: 3
        )
        v.layer?.masksToBounds = true
        guard let preview = previews[w.window.number] else { return v }

        let image = CALayer()
        image.frame = v.layer?.bounds ?? v.bounds
        image.contents = preview
        image.contentsGravity = .resizeAspectFill
        if fadingIn.contains(w.window.number) {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = kPreviewFadeDuration
            image.add(fade, forKey: nil)
        }
        v.layer?.addSublayer(image)
        return v
    }

    private func fillCard(_ card: NSView, app: CarouselApp, window w: CarouselWindow, selected: Bool) {
        let height = card.frame.height
        let stale = app.hidden || w.minimized
        let hasPreview = previews[w.window.number] != nil
        card.layer?.masksToBounds = true

        let window = windowView(w, card: card.frame.size)
        card.addSubview(window)
        if let highlight = placementHighlight(w, card: card.frame.size) { card.addSubview(highlight) }

        if hasPreview && stale {
            window.addSubview(layerView(frame: window.bounds, fill: NSColor(white: 0, alpha: 0.3)))
        }

        let iconSize: CGFloat = selected ? 26 : 22
        let icon = NSImageView(image: app.icon)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.frame = NSRect(x: 5, y: height - iconSize - 5, width: iconSize, height: iconSize)
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.6)
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        icon.shadow = shadow
        card.addSubview(icon)
    }
}

private func encodePNG(_ image: CGImage) -> Data? {
    NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
}

private func parsePreviewRequests(_ arguments: [String]) -> [CGWindowID: NSSize] {
    var sizes: [CGWindowID: NSSize] = [:]
    for arg in arguments.dropFirst(2) {
        let parts = arg.split(separator: ":")
        guard parts.count == 3,
              let number = UInt32(parts[0]),
              let width = Double(parts[1]),
              let height = Double(parts[2]),
              width >= 1, height >= 1 else {
            continue
        }
        sizes[number] = NSSize(width: width, height: height)
    }
    return sizes
}

@available(macOS 14.0, *)
private func previewConfiguration(_ size: NSSize) -> SCStreamConfiguration {
    let config = SCStreamConfiguration()
    config.width = Int(size.width)
    config.height = Int(size.height)
    config.showsCursor = false
    config.scalesToFit = true
    config.preservesAspectRatio = true
    config.ignoreShadowsSingleWindow = true
    return config
}

func runPreviewHelper(arguments: [String]) {
    autoreleasepool {
        guard #available(macOS 14.0, *) else { return }
        let wanted = parsePreviewRequests(arguments)
        guard !wanted.isEmpty else { return }

        // SCContentFilter aborts with CGS_REQUIRE_INIT without a window server connection.
        _ = NSApplication.shared

        let done = DispatchSemaphore(value: 0)
        Task.detached {
            defer { done.signal() }
            guard let content = try? await SCShareableContent.excludingDesktopWindows(
                true, onScreenWindowsOnly: false
            ) else {
                return
            }
            await withTaskGroup(of: (CGWindowID, Data)?.self) { group in
                for window in content.windows {
                    guard let size = wanted[window.windowID] else { continue }
                    group.addTask {
                        let filter = SCContentFilter(desktopIndependentWindow: window)
                        guard let image = try? await SCScreenshotManager.captureImage(
                            contentFilter: filter,
                            configuration: previewConfiguration(size)
                        ), let png = encodePNG(image) else {
                            return nil
                        }
                        return (window.windowID, png)
                    }
                }
                for await result in group {
                    guard let (windowID, png) = result else { continue }
                    let header: [UInt32] = [windowID, UInt32(png.count)]
                    header.withUnsafeBytes { buf in
                        _ = fwrite(buf.baseAddress, 1, buf.count, stdout)
                    }
                    png.withUnsafeBytes { buf in
                        _ = fwrite(buf.baseAddress, 1, buf.count, stdout)
                    }
                    fflush(stdout)
                }
            }
        }
        _ = done.wait(timeout: .now() + .seconds(5))
    }
}
