================================================================================
WINDOW RESIZER - Event-Driven Window Focus Tracking
================================================================================

WHAT'S IN THIS FOLDER
---------------------
A window resizer tool with event-driven window focus tracking using macOS
Accessibility API.

FILES
-----
FocusAppListener.mm              - Server that tracks window focus events
WindowResizerClient.mm           - Client with keyboard controls for window resizing
WindowResizer.mm                 - Window resizing library implementation
WindowResizer.h                  - Window resizing library header
install.sh                       - Install script for auto-start on login
uninstall.sh                     - Uninstall script
README.txt                       - This file


HOW TO BUILD
------------
# Compile Server
clang++ -framework Foundation -framework Cocoa -framework ApplicationServices \
    -o FocusAppListener FocusAppListener.mm

# Compile Client
clang++ -std=c++11 -framework Foundation -framework Cocoa \
    -framework ApplicationServices -framework IOKit \
    -o WindowResizerClient WindowResizerClient.mm WindowResizer.mm


HOW TO RUN
----------
# Run in separate terminals:
./FocusAppListener
./WindowResizerClient


FEATURES
--------
✅ Event-driven window focus tracking
✅ Window resizing with keyboard controls
✅ Split screen support
✅ Window history tracking
✅ Undo functionality


START ON LOGIN (AUTOMATIC STARTUP)
-----------------------------------
Install (run from this directory):
   chmod +x install.sh && ./install.sh

Uninstall:
   chmod +x uninstall.sh && ./uninstall.sh

Check status:
   launchctl list | grep windowresizer


================================================================================
