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

private func windowRectOnCard(_ w: CarouselWindow, card: NSSize) -> NSRect {
    let s = w.screen
    guard s.width > 0, s.height > 0, w.frame.width > 0, w.frame.height > 0 else {
        return NSRect(origin: .zero, size: card)
    }
    let sx = card.width / s.width
    let sy = card.height / s.height
    let width = max(round(w.frame.width * sx), 8)
    let height = max(round(w.frame.height * sy), 6)
    let top = round((w.frame.origin.y - s.origin.y) * sy)
    return NSRect(
        x: round((w.frame.origin.x - s.origin.x) * sx),
        y: card.height - top - height,
        width: width,
        height: height
    )
}

final class WindowCarousel {
    var onPick: (([Window]) -> Void)?
    var onVisibilityChange: ((Bool) -> Void)?

    private var panel: NSPanel?
    private var apps: [CarouselApp] = []
    private var current: Window?
    private var selectedApp: Int = 0
    private var marks: Int = 0
    private var slots: Int = 0
    private var panelWidth: CGFloat = 0
    private var previews: [CGWindowID: NSImage] = [:]
    private var awaitingPreviews: Set<CGWindowID> = []
    private var fadingIn: Set<CGWindowID> = []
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
        if let current {
            if let idx = windows.firstIndex(of: current) {
                windows.remove(at: idx)
            }
            windows.insert(current, at: 0)
        }

        for w in windows {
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
                    hidden: isAppHidden(w.pid)
                ))
                appIndex = apps.count - 1
            }

            let info = getWindowInfo(w) ?? WindowInfo(frame: .zero, minimized: false, title: "")
            apps[appIndex].windows.append(CarouselWindow(
                window: w,
                title: info.title,
                frame: info.frame,
                screen: displayForWindowFrame(info.frame).visibleFrame,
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

    // Capture in a child process so ScreenCaptureKit's threads and memory don't stay resident.
    private func capturePreviews() {
        awaitingPreviews.removeAll()
        guard CGPreflightScreenCaptureAccess(), let executableURL = Bundle.main.executableURL else { return }

        var requested = Set<CGWindowID>()
        var args = ["--previews"]
        for a in apps {
            for w in a.windows where w.window.number != 0 {
                let size = windowRectOnCard(w, card: fittedCardSize(screen: w.screen.size, scale: 1)).size
                args.append(String(format: "%u:%.0f:%.0f", w.window.number, size.width * kCaptureScale, size.height * kCaptureScale))
                requested.insert(w.window.number)
            }
        }
        guard !requested.isEmpty else { return }

        let task = Process()
        let pipe = Pipe()
        task.executableURL = executableURL
        task.arguments = args
        task.standardOutput = pipe
        guard (try? task.run()) != nil else { return }
        awaitingPreviews = requested

        let gen = generation
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            var images: [CGWindowID: NSImage] = [:]
            var at = 0
            while at + 8 <= data.count {
                let windowID = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: UInt32.self) }
                let length = Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at + 4, as: UInt32.self) })
                if at + 8 + length > data.count { break }
                if let image = NSImage(data: data.subdata(in: (at + 8)..<(at + 8 + length))) {
                    images[windowID] = image
                }
                at += 8 + length
            }
            DispatchQueue.main.async {
                self?.storePreviews(images, generation: gen)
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
        let changed = Set(images.keys).union(awaitingPreviews)
        awaitingPreviews.removeAll()
        guard isVisible else { return }

        fadingIn = newlyLoaded
        for i in apps.indices {
            if apps[i].windows.contains(where: { changed.contains($0.window.number) }) {
                rebuildGroup(i)
            }
        }
        fadingIn.removeAll()
    }

    func hide() {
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
            marks -= 1
        } else {
            marks += 1
            apps[selectedApp].windows[winIdx].mark = marks
        }
        rebuildGroup(selectedApp)
    }

    func confirm() {
        guard isVisible, !apps.isEmpty else { return }
        var windows = Array<Window?>(repeating: nil, count: marks)
        for a in apps {
            for w in a.windows where w.mark != 0 {
                windows[w.mark - 1] = w.window
            }
        }
        var picked = windows.compactMap { $0 }
        if picked.isEmpty {
            let app = apps[selectedApp]
            picked.append(app.windows[app.selected].window)
        }
        hide()
        if picked.count == 1, picked[0] == current { return }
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
        let awaitingPreview = awaitingPreviews.contains(w.window.number)
        card.layer?.masksToBounds = true

        let window = windowView(w, card: card.frame.size)
        card.addSubview(window)

        if !hasPreview && !awaitingPreview {
            let name = makeLabel(
                app.name,
                font: .systemFont(ofSize: 12, weight: .medium),
                color: stale ? .tertiaryLabelColor : .secondaryLabelColor
            )
            name.alignment = .center
            name.lineBreakMode = .byTruncatingTail
            name.sizeToFit()
            let shown = window.frame.intersection(card.bounds)
            let h = name.frame.height
            let shownRect = shown.isNull ? .zero : shown
            name.frame = NSRect(
                x: shownRect.minX + 4,
                y: round(shownRect.midY - h / 2),
                width: max(shownRect.width - 8, 0),
                height: h
            )
            card.addSubview(name)
        } else if hasPreview && stale {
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
