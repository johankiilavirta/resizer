#ifndef WINDOW_RESIZER_H
#define WINDOW_RESIZER_H

#include <ApplicationServices/ApplicationServices.h>
#include <string>
#include <vector>

// Window state for undo functionality
struct WindowState {
    pid_t pid;
    std::string windowTitle;
    CGPoint position;
    CGSize size;
    bool isMinimized;
};

// Resize window to left half of visible screen
bool resizeWindowLeft(pid_t pid, const std::string& windowTitle = "");

// Resize window to right half of visible screen
bool resizeWindowRight(pid_t pid, const std::string& windowTitle = "");

// Resize window to full visible screen (keeps Dock visible)
bool resizeWindowFullscreen(pid_t pid, const std::string& windowTitle = "");

// Hide/minimize a window
bool hideWindow(pid_t pid, const std::string& windowTitle = "");

// Restore a window to a specific position and size
bool restoreWindow(const WindowState& state);

// Get current window state (position and size)
bool getWindowState(pid_t pid, const std::string& windowTitle, WindowState& outState);

// Get the focused window for a given PID, optionally matching by title
AXUIElementRef getWindowForPID(pid_t pid, const std::string& windowTitle = "");

#endif
