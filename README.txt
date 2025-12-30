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
com.windowresizer.server.plist   - Launch agent for server (FocusAppListener)
com.windowresizer.client.plist   - Launch agent for client (WindowResizerClient)
com.windowresizer.toolbar.plist  - Launch agent for toolbar (WindowResizerSettings)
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
1. Copy all plist files to LaunchAgents:
   cp com.windowresizer.*.plist ~/Library/LaunchAgents/

2. Replace __INSTALL_PATH__ with your actual path in all files:
   sed -i '' "s|__INSTALL_PATH__|$(pwd)|g" ~/Library/LaunchAgents/com.windowresizer.*.plist

3. Load all launch agents:
   launchctl load ~/Library/LaunchAgents/com.windowresizer.server.plist
   launchctl load ~/Library/LaunchAgents/com.windowresizer.client.plist
   launchctl load ~/Library/LaunchAgents/com.windowresizer.toolbar.plist

To stop auto-start:
   launchctl unload ~/Library/LaunchAgents/com.windowresizer.*.plist

To check status:
   launchctl list | grep windowresizer


================================================================================
