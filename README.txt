================================================================================
WINDOW RESIZER CLAUDE - Clean Development Workspace
================================================================================

WHAT'S IN THIS FOLDER
---------------------
This is a clean workspace for developing Window Resizer V6 with event-driven
window focus tracking.

FILES
-----
FocusAppListenerServer4.mm    - Working server (app-level tracking)
FocusAppListenerClient4.cpp   - Working client (simple query)
FocusAppListenerServer5.mm    - Broken server (window-level, crashes)
FocusAppListenerClient5.cpp   - Advanced client (keyboard events)
Resizer.cpp                   - Window resizer v1
Resizer2.cpp                  - Window resizer v2 (enhanced)
MIGRATION_PLAN_V6.txt         - Detailed plan for building V6
README.txt                    - This file


QUICK START
-----------
1. Read MIGRATION_PLAN_V6.txt for the full plan
2. Build V6 based on V4 (stable) + V5 features (window tracking)
3. Use event-driven Accessibility API instead of polling


CURRENT STATUS
--------------
✅ V4 works perfectly (app-level tracking only)
❌ V5 crashes with segfault (window-level but polling)
🎯 V6 goal: Event-driven window-level tracking


HOW TO TEST V4 (Working Version)
---------------------------------
# Compile Server
clang++ -framework Foundation -framework Cocoa -framework ApplicationServices \
    -o FocusAppListenerServer4 FocusAppListenerServer4.mm

# Compile Client
clang++ -framework Foundation -framework ApplicationServices -framework IOKit \
    -o FocusAppListenerClient4 FocusAppListenerClient4.cpp

# Run (in separate terminals)
./FocusAppListenerServer4
./FocusAppListenerClient4


GOAL FOR V6
-----------
Combine the best of V4 (stability, event-driven) with V5 (window-level tracking)
using the macOS Accessibility API's AXObserver for true event-driven window
focus detection.

See MIGRATION_PLAN_V6.txt for full implementation details.


================================================================================
