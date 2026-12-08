================================================================================
WINDOW RESIZER - Keyboard-Driven Window Manager for macOS
================================================================================

A lightweight window manager with keyboard shortcuts and a SwiftUI settings panel.


ARCHITECTURE
------------
One app, WindowResizer.app, with a menu bar icon:
  - the settings panel (SwiftUI), opened from the menu bar icon
  - the shortcut handling (Objective-C++): a keyboard event tap, window focus
    tracking through the Accessibility API, and the window actions

They run in the same process. The settings panel saves
~/.config/windowresizer/config.json and the shortcut handling reloads it.

Universal binary: runs natively on Apple silicon and Intel Macs, macOS 13+.


QUICK START
-----------
0. Once:     ./create-signing-identity.sh   (see SIGNING below)
1. Build:    ./build.sh
2. Run:      open WindowResizer.app
3. Grant Accessibility permission to WindowResizer when prompted
   (System Settings > Privacy & Security > Accessibility > enable WindowResizer)
4. Use keyboard shortcuts to resize windows!


START ON LOGIN
--------------
System Settings > General > Login Items > click "+" > add WindowResizer.app


KEYBOARD SHORTCUTS (default)
----------------------------
Ctrl+Cmd+Left   : Resize to LEFT 50%
Ctrl+Cmd+Right  : Resize to RIGHT 50%
Ctrl+Cmd+/      : SPLIT side by side: the window you're in and the one before
                  it, left and right halves (the one already further left
                  goes left)
Ctrl+Cmd+-      : SPLIT top / bottom: the same two windows, stacked
                  Either split again, while the two windows are still split
                  that way, swaps them (left <-> right, top <-> bottom).
Ctrl+Cmd+Down   : Hide the current app; if you're in a window from the last
                  split, hide both apps of that split
Ctrl+Cmd+Up     : UNHIDE: bring back what the last Hide hid, where it was
                  (beeps if those apps aren't hidden anymore)
Ctrl+Opt+Z      : HIDE ALL: clear the screen by hiding every app with a window
                  you can see (this Space, all displays), instantly, with no
                  Dock animation. Finder's windows are minimized instead
                  (macOS won't keep Finder hidden). Undo or Unhide brings it
                  all back; so does picking a window in the picker, app by app.
Ctrl+Cmd+Enter  : Resize to FULLSCREEN (visible area, Dock stays visible)
Ctrl+Cmd+,      : UNDO (the < key, no Shift); again to go further back (20 steps).
                  Puts windows back as they were: size and place, minimized or
                  hidden, which ones were in front, and the window you were in.
                  Switching windows with the picker can be undone too.
Ctrl+Cmd+.      : REDO (the > key, no Shift); cleared by any new action

WINDOW PICKER
Ctrl+Opt+Cmd    : Open the window picker (stays open after you let go).
One card per app, the current window in the middle.
  Left / Right  : move between apps (wraps around; Tab / Shift+Tab work too)
  Up / Down     : flip through that app's windows (shown as a stack)
  Space         : mark (or unmark) the chosen window; mark as many as you like,
                  several of one app too. Marked cards get a yellow border.
  Return        : bring the chosen window forward and focus it, same size and
                  place; if any are marked, bring up all the marked ones instead,
                  in the order you marked them: each lands above the one
                  before, so the last one marked ends up in front and focused.
                  One step for Undo / Redo.
  click a card  : same as Return for that app
  Esc / Ctrl+Opt+Cmd again / click outside : close it (Ctrl+Cmd also closes it;
                  it doesn't reopen until you let go of the keys)
  Cards show a live preview of each window when WindowResizer has Screen
  Recording permission (asked for once; otherwise a sketch with the app icon).
  Minimized windows and hidden apps can show a cached preview, dimmed.
  Previews expire five seconds after the carousel closes.
Ctrl+Opt+Cmd+1-9: Switch directly to the Nth most recent other window.
Change the chord in the settings panel (hold the new modifiers, at least two,
then let go), or in config.json:
  "windowPicker": { "modifiers": ["control", "shift"] }

SNAPSHOT
Camera button in the settings panel's Snapshot row: save where the windows you
can see are (current desktop, not fully hidden behind others, at most 20):
which app, title, size and place, display, and which is in front of which.
The button shows a check mark when it's saved. Pressing it again replaces the
snapshot.
Ctrl+Opt+Left Shift : Put the snapshot back. Runs when you let go of the keys,
                  and only if you didn't press another key or click in between.
                  Right Shift doesn't count. In the config the chord is
                  ["control", "option", "leftShift"]; "rightShift" and "shift"
                  (either) work too. Recording a chord in the settings panel
                  keeps the side of Shift you held.
  Each saved window goes to its best match among the windows open now: same
  title, else a similar title, else the next window of that app front to back.
  Matched windows come back if minimized or hidden and end up above everything
  else, stacked as saved, the front one focused. Windows that aren't in the
  snapshot stay where they are, behind.
  Apps that aren't running are skipped (not started). An app with fewer windows
  than saved fills what it can; extra windows are left alone.
  If a display was moved or resized, windows keep their place relative to it;
  if it's gone, they go to the same place on the main display.
  Windows on other desktops (Spaces) can't be moved there; they're skipped.
  Undo (Ctrl+Cmd+,) puts everything back as it was before.

Windows are placed on the display they're currently on.
Shortcuts are system hotkeys: macOS matches them and only tells WindowResizer
about a hit, so ordinary typing never reaches it, and the frontmost app doesn't
also receive a shortcut. If another app already registered the same keys, the
log says so ("taken by another app").


CUSTOM KEYBINDINGS
------------------
Easiest: click the menu bar icon, click a shortcut and press the new keys
(Esc or clicking it again cancels). A shortcut already used by another action
is rejected.

Click an action's name to turn it off (shown struck through) and again to turn
it back on. Recording a new shortcut for it also turns it back on. A turned-off
shortcut is left alone, so the frontmost app gets those keys.

Or edit ~/.config/windowresizer/config.json by hand:

{
  "keybindings": {
    "resizeLeft":  { "keycode": 123, "modifiers": ["control", "command"] },
    "resizeRight": { "keycode": 124, "modifiers": ["control", "command"] },
    "splitSideBySide": { "keycode": 44, "modifiers": ["control", "command"] },
    "splitStacked": { "keycode": 27, "modifiers": ["control", "command"] },
    "hide":        { "keycode": 125, "modifiers": ["control", "command"] },
    "unhide":      { "keycode": 126, "modifiers": ["control", "command"] },
    "hideAll":     { "keycode": 6,   "modifiers": ["control", "option"] },
    "fullscreen":  { "keycode": 36,  "modifiers": ["control", "command"] },
    "undo":        { "keycode": 43,  "modifiers": ["control", "command"] },
    "redo":        { "keycode": 47,  "modifiers": ["control", "command"] }
  }
}

Turn one off with "enabled": false, e.g.
    "splitStacked": { "keycode": 27, "modifiers": ["control", "command"], "enabled": false }
and the window picker with "windowPicker": { "enabled": false }.

Changes are applied automatically (no restart needed). Actions left out keep
their defaults.


KEY CODES
---------
Left=123  Right=124  Up=126  Down=125  Enter=36  Space=49  /=44  -=27  ,=43  .=47
(Key codes are physical keys, U.S. layout positions.)


PERMISSIONS
-----------
WindowResizer requires Accessibility permission.
Go to: System Settings > Privacy & Security > Accessibility > Enable WindowResizer

It asks once at startup and then waits; shortcuts start working as soon as
the permission is granted, no restart needed.

Screen Recording is only used for the carousel's window previews. macOS asks
once; after allowing it, restart WindowResizer (Quit in the menu bar panel,
then open it again) so it takes effect. Without it everything else works and
cards show sketches.


SIGNING
-------
macOS ties the Accessibility permission to the app's code signature. Ad-hoc
signatures change on every build, so macOS would forget the permission each
time. ./create-signing-identity.sh creates a self-signed certificate
("WindowResizer Local Signing") in your login keychain; build.sh signs the
app with it so the signature stays the same across rebuilds.
Without the certificate, build.sh falls back to ad-hoc signing.

Anything that can sign with that key can make an app macOS treats as
WindowResizer, with its permissions. So make the key ask before each use:

  security set-key-partition-list -S teamid:none -s \
      -l "WindowResizer Local Signing" ~/Library/Keychains/login.keychain-db

Each build then asks for your login password. Click "Allow", never "Always
Allow": that lets codesign (and so any program) use the key silently again.


FILES
-----
WindowResizerUnified.mm  - Shortcut handling (event tap, focus tracking, actions)
WindowResizerService.h   - How the Swift side starts and pauses it
WindowResizerSettings/   - Settings panel source (SwiftUI menu bar panel)
  ├── WindowResizerApp.swift           - App entry point
  ├── KeybindingSettingsView.swift     - Settings UI
  ├── KeybindingConfig.swift           - Config file management
  └── KeybindingRecorder.swift         - Keyboard shortcut capture
WindowResizer.mm         - Window resizing implementation
WindowCarousel.mm        - Window picker (carousel)
Snapshot.mm              - Snapshots: capture and matching windows back up
WindowResizer.h          - Library header
Info.plist               - The app's Info.plist
build.sh                 - Build script
create-signing-identity.sh - One-time local signing certificate setup


================================================================================
