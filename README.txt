================================================================================
WINDOW RESIZER - Keyboard-Driven Window Manager for macOS
================================================================================

A single menu bar app for resizing and managing windows with keyboard shortcuts.


QUICK START
-----------
1. Build:    ./build.sh
2. Run both apps:
   open WindowResizer.app
   open WindowResizerSettings.app
3. Click the rectangle icon in your menu bar for the settings panel


START ON LOGIN
--------------
Add BOTH apps to Login Items:
  System Settings > General > Login Items > click "+"
  - Add WindowResizer.app (runs in background, handles keyboard shortcuts)
  - Add WindowResizerSettings.app (menu bar icon with settings panel)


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
The app requires Accessibility permission to capture keyboard shortcuts.
Go to: System Settings > Privacy & Security > Accessibility > Enable WindowResizer


FILES
-----
WindowResizerUnified.mm  - Main app (background, keyboard handling)
WindowResizerSettings/   - Settings app source (SwiftUI menu bar panel)
WindowResizer.mm         - Window resizing library
WindowResizer.h          - Library header
build.sh                 - Build script


================================================================================
