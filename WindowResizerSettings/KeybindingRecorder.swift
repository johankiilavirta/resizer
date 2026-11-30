import SwiftUI
import AppKit
import Carbon.HIToolbox

// MARK: - Keybinding Button (click to record, click again or Esc to cancel)

struct KeybindingButton: View {
    @Binding var keybinding: Keybinding
    @Binding var isRecording: Bool
    /// Name of another action that already uses this shortcut, or nil if it's free.
    var conflict: (Keybinding) -> String? = { _ in nil }

    @State private var message: String?

    var body: some View {
        Button(action: {
            message = nil
            isRecording.toggle()
        }) {
            HStack(spacing: 4) {
                if isRecording {
                    Text(message ?? "Press keys… (Esc to cancel)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(message == nil ? Color.orange : Color.red)
                } else {
                    ForEach(modifierSymbols, id: \.self) { symbol in
                        keyCap(symbol)
                    }
                    keyCap(keybinding.keycodeName)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(isRecording ? Color.orange.opacity(0.15) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(isRecording ? Color.orange : Color.secondary.opacity(0.3), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .background(
            KeyEventCaptureView(
                isRecording: $isRecording,
                onCapture: capture,
                onCancel: { isRecording = false }
            )
            .frame(width: 0, height: 0)
        )
    }

    private func capture(_ newBinding: Keybinding) {
        if let other = conflict(newBinding) {
            NSSound.beep()
            message = "Already used by \(other)"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                if message == "Already used by \(other)" { message = nil }
            }
            return  // keep recording so you can try another shortcut
        }
        keybinding = newBinding
        isRecording = false
    }

    private func keyCap(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(.quaternary)
            .clipShape(RoundedRectangle(cornerRadius: 4))
    }

    private var modifierSymbols: [String] {
        keybinding.modifiers.compactMap { mod in
            switch mod.lowercased() {
            case "control", "ctrl": return "^"
            case "command", "cmd": return "Cmd"
            case "option", "alt": return "Opt"
            case "shift": return "Shift"
            default: return nil
            }
        }
    }
}

// MARK: - Pausing the background service while recording

/// While a shortcut is being recorded, the background service lets hotkeys
/// through instead of acting on them (and swallowing them), so they reach this
/// app. Counted, so switching directly from one row to another stays paused.
enum ServicePause {
    private static var activeRecorders = 0

    static func recordingChanged(_ recording: Bool) {
        let before = activeRecorders
        activeRecorders = max(0, activeRecorders + (recording ? 1 : -1))
        if before == 0 && activeRecorders > 0 {
            post("com.windowresizer.recordingStarted")
        } else if before > 0 && activeRecorders == 0 {
            post("com.windowresizer.recordingStopped")
        }
    }

    private static func post(_ name: String) {
        DistributedNotificationCenter.default().postNotificationName(
            NSNotification.Name(name), object: nil, userInfo: nil, deliverImmediately: true)
    }
}

// MARK: - Key Event Capture (NSViewRepresentable)

struct KeyEventCaptureView: NSViewRepresentable {
    @Binding var isRecording: Bool
    let onCapture: (Keybinding) -> Void
    let onCancel: () -> Void

    func makeNSView(context: Context) -> KeyCaptureNSView {
        KeyCaptureNSView()
    }

    func updateNSView(_ nsView: KeyCaptureNSView, context: Context) {
        nsView.onCapture = onCapture
        nsView.onCancel = onCancel
        nsView.isRecording = isRecording
    }

    static func dismantleNSView(_ nsView: KeyCaptureNSView, coordinator: ()) {
        nsView.isRecording = false
    }
}

// MARK: - Key Capture NSView

final class KeyCaptureNSView: NSView {
    var onCapture: ((Keybinding) -> Void)?
    var onCancel: (() -> Void)?

    var isRecording = false {
        didSet {
            guard isRecording != oldValue else { return }
            ServicePause.recordingChanged(isRecording)
            if isRecording {
                window?.makeFirstResponder(self)
            }
        }
    }

    private var resignKeyObserver: NSObjectProtocol?

    override var acceptsFirstResponder: Bool { true }

    // Clicking another row's button, or closing the panel, cancels recording.
    override func resignFirstResponder() -> Bool {
        if isRecording { onCancel?() }
        return true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let observer = resignKeyObserver {
            NotificationCenter.default.removeObserver(observer)
            resignKeyObserver = nil
        }
        guard let window else {
            if isRecording { onCancel?() }
            return
        }
        resignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: window, queue: .main
        ) { [weak self] _ in
            guard let self, self.isRecording else { return }
            self.onCancel?()
        }
    }

    deinit {
        if let observer = resignKeyObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if isRecording { ServicePause.recordingChanged(false) }
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else {
            super.keyDown(with: event)
            return
        }

        let keycode = Int(event.keyCode)
        let flags = event.modifierFlags
        var modifiers: [String] = []
        if flags.contains(.control) { modifiers.append("control") }
        if flags.contains(.command) { modifiers.append("command") }
        if flags.contains(.option) { modifiers.append("option") }
        if flags.contains(.shift) { modifiers.append("shift") }

        // Shortcuts need at least one modifier; a bare Esc cancels.
        if modifiers.isEmpty {
            if keycode == kVK_Escape {
                onCancel?()
            } else {
                NSSound.beep()
            }
            return
        }

        onCapture?(Keybinding(keycode: keycode, modifiers: modifiers))
    }

    override func flagsChanged(with event: NSEvent) {
        // Modifier keys alone are never a shortcut.
    }
}
