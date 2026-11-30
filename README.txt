================================================================================
WINDOW RESIZER - Keyboard-Driven Window Manager for macOS
================================================================================

A lightweight window manager with keyboard shortcuts and a SwiftUI settings panel.


ARCHITECTURE
------------
Two apps work together:
  - WindowResizerSettings.app  : Menu bar settings panel (what you interact with)
  - WindowResizer.app          : Background service (handles keyboard shortcuts)

The settings app automatically starts and monitors the background service.

No TCP/IPC required - the background service tracks window focus directly using
the Accessibility API and NSWorkspace notifications.


QUICK START
-----------
1. Build:    ./build.sh
2. Run:      open WindowResizerSettings.app
3. Grant Accessibility permission to WindowResizer.app when prompted
   (System Settings > Privacy & Security > Accessibility > enable WindowResizer)
4. Use keyboard shortcuts to resize windows!


START ON LOGIN
--------------
System Settings > General > Login Items > click "+" > add WindowResizerSettings.app

The settings app automatically launches the background service when it starts.


KEYBOARD SHORTCUTS (default)
----------------------------
Ctrl+Cmd+Left   : Resize to LEFT 50%
Ctrl+Cmd+Right  : Resize to RIGHT 50%
Ctrl+Cmd+Up     : Split last 2 windows side-by-side
Ctrl+Cmd+Down   : Hide/minimize window(s)
Ctrl+Cmd+Enter  : Resize to FULLSCREEN
Ctrl+Cmd+/      : UNDO last resize


CUSTOM KEYBINDINGS
------------------
Create ~/.config/windowresizer/config.json:

{
    "resizeLeft": { "keycode": 123, "modifiers": ["control", "command"] },
    "resizeRight": { "keycode": 124, "modifiers": ["control", "command"] },
    "split": { "keycode": 126, "modifiers": ["control", "command"] },
    "hide": { "keycode": 125, "modifiers": ["control", "command"] },
    "fullscreen": { "keycode": 36, "modifiers": ["control", "command"] },
    "undo": { "keycode": 44, "modifiers": ["control", "command"] }
}

Changes are applied automatically (no restart needed).


KEY CODES
---------
Left=123  Right=124  Up=126  Down=125  Enter=36  Space=49  /=44


PERMISSIONS
-----------
WindowResizer.app (the background service) requires Accessibility permission.
Go to: System Settings > Privacy & Security > Accessibility > Enable WindowResizer


FILES
-----
WindowResizerUnified.mm  - Background service (keyboard handling, event loop)
WindowResizerSettings/   - Settings app source (SwiftUI menu bar panel)
  ├── WindowResizerSettingsApp.swift   - App entry, service launcher
  ├── KeybindingSettingsView.swift     - Settings UI
  ├── KeybindingConfig.swift           - Config file management
  └── KeybindingRecorder.swift         - Keyboard shortcut capture
WindowResizer.mm         - Window resizing implementation
WindowResizer.h          - Library header
build.sh                 - Build script


================================================================================
