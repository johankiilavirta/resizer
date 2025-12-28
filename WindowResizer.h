#ifndef WINDOW_RESIZER_H
#define WINDOW_RESIZER_H

#include <ApplicationServices/ApplicationServices.h>
#include <string>

// Resize window to left half of visible screen
bool resizeWindowLeft(pid_t pid, const std::string& windowTitle = "");

// Resize window to right half of visible screen
bool resizeWindowRight(pid_t pid, const std::string& windowTitle = "");

// Resize window to full visible screen (keeps Dock visible)
bool resizeWindowFullscreen(pid_t pid, const std::string& windowTitle = "");

// Get the focused window for a given PID, optionally matching by title
AXUIElementRef getWindowForPID(pid_t pid, const std::string& windowTitle = "");

#endif
