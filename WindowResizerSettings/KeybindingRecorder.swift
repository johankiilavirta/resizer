import SwiftUI
import AppKit
import Carbon.HIToolbox

// MARK: - Keybinding Button (click to record, click again or Esc to cancel)

struct KeybindingButton: View {
    @Binding var keybinding: Keybinding
    @Binding var isRecording: Bool
    /// Record modifiers alone (e.g. ^ Opt Cmd) instead of modifiers + a key.
    var modifiersOnly = false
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
                    Text(message ?? (modifiersOnly ? "Hold modifiers… (Esc to cancel)" : "Press keys… (Esc to cancel)"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(message == nil ? Color.orange : Color.red)
                } else {
                    ForEach(keybinding.keyCaps, id: \.self) { keyCap($0) }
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
        .help("Click to change the shortcut")
        .background(
            KeyEventCaptureView(
                isRecording: $isRecording,
                modifiersOnly: modifiersOnly,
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

}

// MARK: - Pausing the shortcuts while recording

/// While a shortcut is being recorded, hotkeys pass through to the panel
/// instead of being acted on (and swallowed). Counted, so switching directly
/// from one row to another stays paused.
enum ServicePause {
    private static var activeRecorders = 0

    static func recordingChanged(_ recording: Bool) {
        activeRecorders = max(0, activeRecorders + (recording ? 1 : -1))
        WindowResizerServiceSetPaused(activeRecorders > 0)
    }
}

// MARK: - Key Event Capture (NSViewRepresentable)

struct KeyEventCaptureView: NSViewRepresentable {
    @Binding var isRecording: Bool
    let modifiersOnly: Bool
    let onCapture: (Keybinding) -> Void
    let onCancel: () -> Void

    func makeNSView(context: Context) -> KeyCaptureNSView {
        KeyCaptureNSView()
    }

    func updateNSView(_ nsView: KeyCaptureNSView, context: Context) {
        nsView.onCapture = onCapture
        nsView.onCancel = onCancel
        nsView.modifiersOnly = modifiersOnly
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
    var modifiersOnly = false
    private var heldChord: NSEvent.ModifierFlags = []  // every modifier held since the last release
    private var heldShiftSides: UInt64 = 0             // which Shift keys, left and/or right

    var isRecording = false {
        didSet {
            guard isRecording != oldValue else { return }
            heldChord = []
            heldShiftSides = 0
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
        let modifiers = Self.names(of: event.modifierFlags)

        // A bare Esc cancels.
        if modifiers.isEmpty && keycode == kVK_Escape {
            onCancel?()
            return
        }
        // Key shortcuts need at least one modifier; a modifier chord takes no key.
        if modifiers.isEmpty || modifiersOnly {
            NSSound.beep()
            return
        }

        onCapture?(Keybinding(keycode: keycode, modifiers: modifiers))
    }

    // A modifier chord is recorded when it's let go: everything that was held.
    // It needs at least two, or a single held key would keep opening the picker.
    override func flagsChanged(with event: NSEvent) {
        guard isRecording, modifiersOnly else { return }
        let held = event.modifierFlags.intersection([.control, .option, .command, .shift])
        if !held.isEmpty {
            heldChord.formUnion(held)
            heldShiftSides |= UInt64(event.modifierFlags.rawValue) & (Keybinding.leftShiftBit | Keybinding.rightShiftBit)
            return
        }
        // A chord remembers which Shift it was held with, if only one.
        var chord = Self.names(of: heldChord)
        if let i = chord.firstIndex(of: "shift") {
            if heldShiftSides == Keybinding.leftShiftBit { chord[i] = "leftShift" }
            if heldShiftSides == Keybinding.rightShiftBit { chord[i] = "rightShift" }
        }
        heldChord = []
        heldShiftSides = 0
        if chord.count >= 2 {
            onCapture?(Keybinding(keycode: -1, modifiers: chord))
        } else if !chord.isEmpty {
            NSSound.beep()
        }
    }

    private static func names(of flags: NSEvent.ModifierFlags) -> [String] {
        var modifiers: [String] = []
        if flags.contains(.control) { modifiers.append("control") }
        if flags.contains(.option) { modifiers.append("option") }
        if flags.contains(.command) { modifiers.append("command") }
        if flags.contains(.shift) { modifiers.append("shift") }
        return modifiers
    }
}
