#ifndef WINDOW_RESIZER_H
#define WINDOW_RESIZER_H

#include <ApplicationServices/ApplicationServices.h>

// Resize window to left half of visible screen
bool resizeWindowLeft(pid_t pid);

// Resize window to right half of visible screen
bool resizeWindowRight(pid_t pid);

// Resize window to full visible screen (keeps Dock visible)
bool resizeWindowFullscreen(pid_t pid);

// Get the focused window for a given PID
AXUIElementRef getWindowForPID(pid_t pid);

#endif
