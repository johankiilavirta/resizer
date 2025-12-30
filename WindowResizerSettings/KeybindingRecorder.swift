import SwiftUI
import AppKit
import Carbon.HIToolbox

// MARK: - Keybinding Recorder View

struct KeybindingRecorderView: View {
    let action: KeybindingAction
    @Binding var keybinding: Keybinding
    @State private var isRecording = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: action.icon)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 24)

            Text(action.displayName)
                .font(.system(size: 14, weight: .medium))

            Spacer()

            KeybindingButton(
                keybinding: $keybinding,
                isRecording: $isRecording
            )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

// MARK: - Keybinding Button (Clickable to Record)

struct KeybindingButton: View {
    @Binding var keybinding: Keybinding
    @Binding var isRecording: Bool

    var body: some View {
        Button(action: {
            isRecording = true
        }) {
            HStack(spacing: 4) {
                if isRecording {
                    Text("Press keys...")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.orange)
                } else {
                    ForEach(modifierSymbols, id: \.self) { symbol in
                        Text(symbol)
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(.quaternary)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }

                    Text(keybinding.keycodeName)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(.quaternary)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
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
            KeyEventCaptureView(isRecording: $isRecording, keybinding: $keybinding)
                .frame(width: 0, height: 0)
        )
    }

    private var modifierSymbols: [String] {
        var symbols: [String] = []
        for mod in keybinding.modifiers {
            switch mod.lowercased() {
            case "control", "ctrl": symbols.append("^")
            case "command", "cmd": symbols.append("Cmd")
            case "option", "alt": symbols.append("Opt")
            case "shift": symbols.append("Shift")
            default: break
            }
        }
        return symbols
    }
}

// MARK: - Key Event Capture (NSViewRepresentable)

struct KeyEventCaptureView: NSViewRepresentable {
    @Binding var isRecording: Bool
    @Binding var keybinding: Keybinding

    func makeNSView(context: Context) -> KeyCaptureNSView {
        let view = KeyCaptureNSView()
        view.onKeyCapture = { keycode, modifiers in
            self.keybinding = Keybinding(keycode: keycode, modifiers: modifiers)
            self.isRecording = false
        }
        return view
    }

    func updateNSView(_ nsView: KeyCaptureNSView, context: Context) {
        nsView.isRecording = isRecording
    }
}

// MARK: - Key Capture NSView

class KeyCaptureNSView: NSView {
    var isRecording = false {
        didSet {
            if isRecording {
                window?.makeFirstResponder(self)
            }
        }
    }

    var onKeyCapture: ((Int, [String]) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        guard isRecording else {
            super.keyDown(with: event)
            return
        }

        let keycode = Int(event.keyCode)
        var modifiers: [String] = []

        if event.modifierFlags.contains(.control) {
            modifiers.append("control")
        }
        if event.modifierFlags.contains(.command) {
            modifiers.append("command")
        }
        if event.modifierFlags.contains(.option) {
            modifiers.append("option")
        }
        if event.modifierFlags.contains(.shift) {
            modifiers.append("shift")
        }

        // Require at least one modifier
        if modifiers.isEmpty {
            NSSound.beep()
            return
        }

        // Ignore pure modifier keys
        let modifierKeycodes = [kVK_Control, kVK_RightControl, kVK_Command, kVK_RightCommand,
                               kVK_Option, kVK_RightOption, kVK_Shift, kVK_RightShift]
        if modifierKeycodes.contains(keycode) {
            return
        }

        onKeyCapture?(keycode, modifiers)
    }

    override func flagsChanged(with event: NSEvent) {
        // Just show visual feedback but don't capture modifiers alone
    }
}
