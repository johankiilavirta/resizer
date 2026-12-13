import AppKit
import ApplicationServices
import Carbon
import CoreServices
import Foundation
import os

private let serviceLog = Logger(subsystem: "com.windowresizer.app", category: "service")

private let kHotKeySignature: OSType = 0x5752737A // 'WRsz'
private let kDigitKeycodes = [
    kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
    kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9,
]
private let kDigitHotKeyBase: UInt32 = 100
private let kTrustRetryInterval: TimeInterval = 2.0

final class WindowResizerService {
    static let shared = WindowResizerService()

    private let carousel = WindowCarousel()
    private let dragSnap = WindowDragSnap()
    private var config: KeybindingConfigData = .defaults
    private var paused = false
    private var hotKeys: [EventHotKeyRef] = []
    private var pickerTap: CFMachPort?
    private var pickerKeysReleased = false
    private var pickerClosedByChord = false
    private var chordHeld: UInt64 = 0
    private var chordStart: TimeInterval = 0
    private var promptedForAccessibility = false
    private var askedForScreenCapture = false
    private var configStream: FSEventStreamRef?

    private init() {}

    func start() {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 1.0)

        dragSnap.isEnabled = { [weak self] in
            guard let self else { return false }
            return DragSnapSettings.isEnabled && !self.paused && !self.carousel.isVisible
        }
        dragSnap.start()
        carousel.onPick = { picks in WindowActions.shared.pickWindows(picks) }
        carousel.onVisibilityChange = { [weak self] visible in self?.pickerVisibilityChanged(visible) }

        var hotKeyEvent = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ in WindowResizerService.shared.handleHotKey(event) },
            1,
            &hotKeyEvent,
            nil,
            nil
        )

        applyConfig(KeybindingConfigManager.shared.config)
        startConfigWatcher()

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { note in
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                WindowActions.shared.followApp(app.processIdentifier)
            }
        }

        startWhenTrusted()
    }

    func setPaused(_ paused: Bool) {
        guard paused != self.paused else { return }
        self.paused = paused
        if paused { dragSnap.cancel() }
        chordHeld = 0
        registerHotKeys()
    }

    func applyConfig(_ newConfig: KeybindingConfigData) {
        config = newConfig
        registerHotKeys()
        let pickerState = config.isEnabled(.windowPicker) ? "on" : "off"
        serviceLog.notice("Config loaded: picker \(pickerState, privacy: .public), snapshot of \(newConfig.snapshot?.count ?? 0) windows")
    }

    func captureCurrentSnapshot() -> [SnapshotWindow]? {
        guard AXIsProcessTrusted() else { return nil }
        let windows = captureSnapshot()
        serviceLog.notice("Snapshot: \(windows.isEmpty ? "no windows on screen" : "taken", privacy: .public)")
        return windows.isEmpty ? nil : windows
    }

    private func requestScreenCaptureIfNeeded() {
        guard !askedForScreenCapture, config.isEnabled(.windowPicker), !CGPreflightScreenCaptureAccess() else { return }
        askedForScreenCapture = true
        serviceLog.notice("Requesting Screen Recording permission for window previews")
        DispatchQueue.main.async { CGRequestScreenCaptureAccess() }
    }

    private func pickerModifiersHeld(_ flags: UInt64) -> Bool {
        guard config.isEnabled(.windowPicker) else { return false }
        let pickerMods = config.binding(for: .windowPicker).cgEventFlags
        return pickerMods != 0 && Keybinding.modifiersMatch(held: flags, wanted: pickerMods)
    }

    private func handleHotKey(_ event: EventRef?) -> OSStatus {
        var hotKey = EventHotKeyID()
        guard GetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hotKey
        ) == noErr else {
            return noErr
        }
        if carousel.isVisible, (kDigitHotKeyBase + 1)...(kDigitHotKeyBase + 4) ~= hotKey.id {
            carousel.assignQuadrant(Int(hotKey.id - kDigitHotKeyBase), held: false)
            return noErr
        }
        carousel.hide()
        if hotKey.id < kDigitHotKeyBase {
            let index = Int(hotKey.id) - 1
            let actions = KeybindingAction.executableActions
            if actions.indices.contains(index) {
                WindowActions.shared.runAction(actions[index], snapshot: config.snapshot ?? [])
            }
        } else if let target = WindowActions.shared.recentWindow(Int(hotKey.id - kDigitHotKeyBase)) {
            WindowActions.shared.pickWindows([target])
        } else {
            NSSound.beep()
        }
        return noErr
    }

    private func registerHotKeys() {
        for ref in hotKeys { UnregisterEventHotKey(ref) }
        hotKeys.removeAll()
        guard !paused else { return }

        func add(keycode: Int, flags: UInt64, hotKeyID: UInt32) {
            var mods: UInt32 = 0
            if flags & CGEventFlags.maskControl.rawValue != 0 { mods |= UInt32(controlKey) }
            if flags & CGEventFlags.maskAlternate.rawValue != 0 { mods |= UInt32(optionKey) }
            if flags & CGEventFlags.maskCommand.rawValue != 0 { mods |= UInt32(cmdKey) }
            if flags & CGEventFlags.maskShift.rawValue != 0 { mods |= UInt32(shiftKey) }

            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: kHotKeySignature, id: hotKeyID)
            if RegisterEventHotKey(UInt32(keycode), mods, id, GetApplicationEventTarget(), 0, &ref) == noErr, let ref {
                hotKeys.append(ref)
            } else {
                serviceLog.notice("Hotkey conflict: keycode \(keycode) modifiers 0x\(String(flags, radix: 16), privacy: .public)")
            }
        }

        for (index, action) in KeybindingAction.executableActions.enumerated() {
            let kb = config.binding(for: action)
            if kb.isEnabled && kb.keycode >= 0 {
                add(keycode: kb.keycode, flags: kb.cgEventFlags, hotKeyID: UInt32(index + 1))
            }
        }
        if config.isEnabled(.windowPicker) {
            let pickerMods = config.binding(for: .windowPicker).cgEventFlags
            for d in 1...9 {
                add(keycode: kDigitKeycodes[d - 1], flags: pickerMods, hotKeyID: kDigitHotKeyBase + UInt32(d))
            }
        }
    }

    private func handleCarouselKey(keycode: Int, flags: CGEventFlags, autorepeat: Bool) -> Bool {
        switch keycode {
        case kVK_LeftArrow: carousel.moveApp(-1); return true
        case kVK_RightArrow: carousel.moveApp(+1); return true
        case kVK_UpArrow: carousel.moveWindow(-1); return true
        case kVK_DownArrow: carousel.moveWindow(+1); return true
        case kVK_Tab: carousel.moveApp(flags.contains(.maskShift) ? -1 : +1); return true
        case kVK_Space:
            if !autorepeat { carousel.toggleMark() }
            return true
        case kVK_ANSI_A: carousel.assignPlacement(.left, held: autorepeat); return true
        case kVK_ANSI_D: carousel.assignPlacement(.right, held: autorepeat); return true
        case kVK_ANSI_1: carousel.assignQuadrant(1, held: autorepeat); return true
        case kVK_ANSI_2: carousel.assignQuadrant(2, held: autorepeat); return true
        case kVK_ANSI_3: carousel.assignQuadrant(3, held: autorepeat); return true
        case kVK_ANSI_4: carousel.assignQuadrant(4, held: autorepeat); return true
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if !autorepeat { carousel.confirm() }
            return true
        case kVK_Escape: carousel.hide(); return true
        default: return false
        }
    }

    private func handlePickerTap(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = pickerTap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard carousel.isVisible else { return Unmanaged.passUnretained(event) }
        if type == .keyDown {
            let flags = event.flags
            let autorepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            let keycode = Int(event.getIntegerValueField(.keyboardEventKeycode))
            if handleCarouselKey(keycode: keycode, flags: flags, autorepeat: autorepeat) {
                return nil
            }
            carousel.hide()
        } else if !carousel.containsGlobalPoint(event.location) {
            carousel.hide()
        }
        return Unmanaged.passUnretained(event)
    }

    private func pickerVisibilityChanged(_ visible: Bool) {
        if visible { dragSnap.cancel() }
        if visible && pickerTap == nil {
            let mask: CGEventMask =
                (1 << CGEventType.keyDown.rawValue) |
                (1 << CGEventType.leftMouseDown.rawValue) |
                (1 << CGEventType.rightMouseDown.rawValue)
            guard let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: { _, type, event, _ in
                    WindowResizerService.shared.handlePickerTap(type: type, event: event)
                },
                userInfo: nil
            ) else {
                return
            }
            pickerTap = tap
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        } else if !visible, let tap = pickerTap {
            // This can run inside the tap's own callback, so invalidate it later.
            pickerTap = nil
            CGEvent.tapEnable(tap: tap, enable: false)
            DispatchQueue.main.async {
                CFMachPortInvalidate(tap)
            }
        }
    }

    private func eventHappenedSince(_ type: CGEventType, time: TimeInterval) -> Bool {
        ProcessInfo.processInfo.systemUptime -
            CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: type) > time
    }

    private func chordModifiersChanged(flags: UInt64, time: TimeInterval) {
        if flags & Keybinding.modifierMask != 0 {
            if chordHeld == 0 { chordStart = time }
            chordHeld |= flags & (Keybinding.modifierMask | Keybinding.shiftSideMask)
            return
        }
        let chord = chordHeld
        chordHeld = 0
        guard chord != 0 else { return }

        let interrupted = eventHappenedSince(.keyDown, time: chordStart) ||
            eventHappenedSince(.leftMouseDown, time: chordStart) ||
            eventHappenedSince(.rightMouseDown, time: chordStart)
        if !interrupted {
            for action in KeybindingAction.executableActions {
                let kb = config.binding(for: action)
                if kb.isEnabled && kb.keycode < 0 && Keybinding.modifiersMatch(held: chord, wanted: kb.cgEventFlags) {
                    WindowActions.shared.runAction(action, snapshot: config.snapshot ?? [])
                    return
                }
            }
        }
        serviceLog.debug("Chord released: 0x\(String(chord, radix: 16), privacy: .public) (\(interrupted ? "interrupted" : "unbound", privacy: .public))")
    }

    private func modifiersChanged(_ event: NSEvent) {
        guard !paused else { return }
        let flags = UInt64(event.modifierFlags.rawValue)
        let mods = flags & Keybinding.modifierMask
        chordModifiersChanged(flags: flags, time: event.timestamp)

        if !carousel.isVisible {
            if mods == 0 { pickerClosedByChord = false }
            if pickerModifiersHeld(flags) && !pickerClosedByChord {
                requestScreenCaptureIfNeeded()
                carousel.show()
                pickerKeysReleased = false
            }
            return
        }

        if mods == 0 {
            pickerKeysReleased = true
            return
        }

        let resizeMods = config.binding(for: .resizeLeft).cgEventFlags & Keybinding.modifierMask
        if pickerKeysReleased && (pickerModifiersHeld(flags) || (resizeMods != 0 && (mods & resizeMods) == resizeMods)) {
            carousel.hide()
            pickerClosedByChord = true
        }
    }

    private func startWhenTrusted() {
        if !AXIsProcessTrusted() {
            if !promptedForAccessibility {
                promptedForAccessibility = true
                serviceLog.notice("Waiting for Accessibility permission")
                let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                AXIsProcessTrustedWithOptions(options)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + kTrustRetryInterval) { [weak self] in
                self?.startWhenTrusted()
            }
            return
        }

        NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            self?.modifiersChanged(e)
        }
        NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            self?.modifiersChanged(e)
            return e
        }

        if let front = NSWorkspace.shared.frontmostApplication {
            WindowActions.shared.followApp(front.processIdentifier)
        }
        serviceLog.notice("WindowResizer started")
    }

    private func startConfigWatcher() {
        let dir = KeybindingConfigManager.configDirectory.path
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        // Watch the directory so atomic saves and first-time creation are seen.
        let callback: FSEventStreamCallback = { _, _, _, eventPaths, _, _ in
            guard let paths = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as? [String] else { return }
            if paths.contains(where: { URL(fileURLWithPath: $0).lastPathComponent == "config.json" }) {
                KeybindingConfigManager.shared.reloadFromDisk()
            }
        }
        guard let stream = FSEventStreamCreate(
            nil,
            callback,
            nil,
            [dir] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.2,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes)
        ) else {
            serviceLog.notice("Cannot watch \(dir, privacy: .public)")
            return
        }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        configStream = stream
    }
}
