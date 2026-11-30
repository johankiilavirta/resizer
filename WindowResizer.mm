#import <Cocoa/Cocoa.h>
#import <ApplicationServices/ApplicationServices.h>
#include <iostream>
#include "WindowResizer.h"

// Get the focused window for a given PID, optionally matching by title
AXUIElementRef getWindowForPID(pid_t pid, const std::string& windowTitle) {
    AXUIElementRef appRef = AXUIElementCreateApplication(pid);
    if (!appRef) {
        std::cerr << "Failed to create AXUIElement for PID: " << pid << std::endl;
        return nullptr;
    }

    // Get the windows array
    CFArrayRef windows = nullptr;
    AXError err = AXUIElementCopyAttributeValue(appRef, kAXWindowsAttribute, (CFTypeRef*)&windows);

    if (err != kAXErrorSuccess || !windows || CFArrayGetCount(windows) == 0) {
        // Try focused window as fallback
        AXUIElementRef focusedWindow = nullptr;
        err = AXUIElementCopyAttributeValue(appRef, kAXFocusedWindowAttribute, (CFTypeRef*)&focusedWindow);
        CFRelease(appRef);

        if (err == kAXErrorSuccess && focusedWindow) {
            return focusedWindow;
        }

        std::cerr << "No windows found for PID: " << pid << std::endl;
        return nullptr;
    }

    CFIndex windowCount = CFArrayGetCount(windows);
    AXUIElementRef matchedWindow = nullptr;

    // If we have a window title to match, search for it
    if (!windowTitle.empty()) {
        for (CFIndex i = 0; i < windowCount; i++) {
            AXUIElementRef windowRef = (AXUIElementRef)CFArrayGetValueAtIndex(windows, i);

            CFStringRef titleRef = nullptr;
            err = AXUIElementCopyAttributeValue(windowRef, kAXTitleAttribute, (CFTypeRef*)&titleRef);

            if (err == kAXErrorSuccess && titleRef) {
                char titleBuffer[512];
                if (CFStringGetCString(titleRef, titleBuffer, sizeof(titleBuffer), kCFStringEncodingUTF8)) {
                    std::string currentTitle(titleBuffer);
                    if (currentTitle == windowTitle) {
                        matchedWindow = windowRef;
                        CFRetain(matchedWindow);
                        CFRelease(titleRef);
                        std::cout << "Matched window by title: " << windowTitle << std::endl;
                        break;
                    }
                }
                CFRelease(titleRef);
            }
        }
    }

    // If no match found by title, try to get the FOCUSED window first
    if (!matchedWindow) {
        AXUIElementRef focusedWindow = nullptr;
        AXError focusErr = AXUIElementCopyAttributeValue(appRef, kAXFocusedWindowAttribute, (CFTypeRef*)&focusedWindow);
        if (focusErr == kAXErrorSuccess && focusedWindow) {
            matchedWindow = focusedWindow;
            std::cout << "No title match, using focused window" << std::endl;
        } else if (windowCount > 0) {
            // Last resort: use first window
            matchedWindow = (AXUIElementRef)CFArrayGetValueAtIndex(windows, 0);
            CFRetain(matchedWindow);
            std::cout << "No title match, no focused window, using first window (of " << windowCount << ")" << std::endl;
        }
    }

    if (!matchedWindow) {
        std::cerr << "Could not find any window for PID: " << pid << std::endl;
    }

    CFRelease(windows);
    CFRelease(appRef);

    return matchedWindow;
}

// Get current window state (position, size, and hidden status)
bool getWindowState(pid_t pid, const std::string& windowTitle, WindowState& outState) {
    @autoreleasepool {
        outState.pid = pid;
        outState.windowTitle = windowTitle;
        outState.isHidden = false;

        // Check if app is hidden
        NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
        if (app) {
            outState.isHidden = app.isHidden;
        }

        AXUIElementRef windowRef = getWindowForPID(pid, windowTitle);
        if (!windowRef) {
            // Even if we can't get window, we have the hidden state
            outState.position = {0, 0};
            outState.size = {800, 600};
            return true;
        }

        // Get current position
        AXValueRef positionRef = nullptr;
        AXError err = AXUIElementCopyAttributeValue(windowRef, kAXPositionAttribute, (CFTypeRef*)&positionRef);
        if (err == kAXErrorSuccess && positionRef) {
            AXValueGetValue(positionRef, (AXValueType)kAXValueCGPointType, &outState.position);
            CFRelease(positionRef);
        } else {
            outState.position = {0, 0};
        }

        // Get current size
        AXValueRef sizeRef = nullptr;
        err = AXUIElementCopyAttributeValue(windowRef, kAXSizeAttribute, (CFTypeRef*)&sizeRef);
        if (err == kAXErrorSuccess && sizeRef) {
            AXValueGetValue(sizeRef, (AXValueType)kAXValueCGSizeType, &outState.size);
            CFRelease(sizeRef);
        } else {
            outState.size = {800, 600};
        }

        CFRelease(windowRef);
        return true;
    }
}

// Hide an application (instant, no animation)
bool hideWindow(pid_t pid, const std::string& windowTitle) {
    @autoreleasepool {
        NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
        if (!app) {
            std::cerr << "Could not find app to hide for PID: " << pid << std::endl;
            return false;
        }

        BOOL success = [app hide];
        if (!success) {
            std::cerr << "Failed to hide app for PID: " << pid << std::endl;
            return false;
        }

        std::cout << "App hidden: " << [[app localizedName] UTF8String] << std::endl;
        return true;
    }
}

// Restore a window to a specific position, size, and hidden state
bool restoreWindow(const WindowState& state) {
    @autoreleasepool {
        // If the saved state was hidden, hide the app
        if (state.isHidden) {
            NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:state.pid];
            if (app) {
                [app hide];
                std::cout << "App hidden: " << state.windowTitle << std::endl;
            }
            return true;
        }

        // Otherwise, unhide and activate the app (instant, no animation)
        NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:state.pid];
        if (app && app.isHidden) {
            [app unhide];
        }

        AXUIElementRef windowRef = getWindowForPID(state.pid, state.windowTitle);
        if (!windowRef) {
            std::cerr << "Could not find window to restore" << std::endl;
            return false;
        }

        AXError err;

        // Restore position
        AXValueRef positionValue = AXValueCreate((AXValueType)kAXValueCGPointType, &state.position);
        err = AXUIElementSetAttributeValue(windowRef, kAXPositionAttribute, positionValue);
        CFRelease(positionValue);

        // Restore size
        AXValueRef sizeValue = AXValueCreate((AXValueType)kAXValueCGSizeType, &state.size);
        err = AXUIElementSetAttributeValue(windowRef, kAXSizeAttribute, sizeValue);
        CFRelease(sizeValue);

        // Bring to front
        AXUIElementPerformAction(windowRef, kAXRaiseAction);

        CFRelease(windowRef);

        std::cout << "Window restored: " << state.windowTitle
                  << " to (" << state.position.x << ", " << state.position.y
                  << ") size " << state.size.width << "x" << state.size.height << std::endl;
        return true;
    }
}

// Helper function to resize a window to specified position and size
static bool resizeWindow(pid_t pid, const std::string& windowTitle, CGPoint position, CGSize size) {
    @autoreleasepool {
        if (pid <= 0) {
            std::cerr << "Invalid PID: " << pid << std::endl;
            return false;
        }

        // Unhide the app if hidden (instant, no animation)
        NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
        if (app && app.isHidden) {
            [app unhide];
        }

        AXUIElementRef windowRef = getWindowForPID(pid, windowTitle);
        if (!windowRef) {
            return false;
        }

        AXError err;

        // Create AXValues for position and size
        AXValueRef positionValue = AXValueCreate((AXValueType)kAXValueCGPointType, &position);
        AXValueRef sizeValue = AXValueCreate((AXValueType)kAXValueCGSizeType, &size);

        // Set window position
        err = AXUIElementSetAttributeValue(windowRef, kAXPositionAttribute, positionValue);
        if (err != kAXErrorSuccess) {
            std::cerr << "Failed to set window position. Error: " << err << std::endl;
        }

        // Set window size
        err = AXUIElementSetAttributeValue(windowRef, kAXSizeAttribute, sizeValue);
        if (err != kAXErrorSuccess) {
            std::cerr << "Failed to set window size. Error: " << err << std::endl;
        }

        // Bring window to front
        err = AXUIElementPerformAction(windowRef, kAXRaiseAction);
        if (err != kAXErrorSuccess) {
            std::cerr << "Failed to raise window. Error: " << err << std::endl;
        }

        std::cout << "Resize complete for PID " << pid << std::endl;

        // Cleanup
        CFRelease(positionValue);
        CFRelease(sizeValue);
        CFRelease(windowRef);

        return true;
    }
}

// Resize window to left half of visible screen
bool resizeWindowLeft(pid_t pid, const std::string& windowTitle) {
    @autoreleasepool {
        // Get visible screen area (excludes menu bar and Dock)
        NSRect visibleFrame = [[NSScreen mainScreen] visibleFrame];

        // macOS screen coordinates: origin is bottom-left
        // Accessibility API uses top-left origin, so we need to convert
        NSRect screenFrame = [[NSScreen mainScreen] frame];

        CGFloat x = visibleFrame.origin.x;
        CGFloat width = visibleFrame.size.width / 2.0;
        CGFloat height = visibleFrame.size.height;

        // Convert y coordinate: screen top-left origin for Accessibility API
        // visibleFrame.origin.y is from bottom, we need from top
        CGFloat y = screenFrame.size.height - visibleFrame.origin.y - visibleFrame.size.height;

        CGPoint position = {x, y};
        CGSize size = {width, height};

        std::cout << "Resizing to LEFT: x=" << x << ", y=" << y
                  << ", width=" << width << ", height=" << height << std::endl;

        return resizeWindow(pid, windowTitle, position, size);
    }
}

// Resize window to right half of visible screen
bool resizeWindowRight(pid_t pid, const std::string& windowTitle) {
    @autoreleasepool {
        // Get visible screen area (excludes menu bar and Dock)
        NSRect visibleFrame = [[NSScreen mainScreen] visibleFrame];
        NSRect screenFrame = [[NSScreen mainScreen] frame];

        CGFloat width = visibleFrame.size.width / 2.0;
        CGFloat x = visibleFrame.origin.x + width;
        CGFloat height = visibleFrame.size.height;

        // Convert y coordinate for Accessibility API (top-left origin)
        CGFloat y = screenFrame.size.height - visibleFrame.origin.y - visibleFrame.size.height;

        CGPoint position = {x, y};
        CGSize size = {width, height};

        std::cout << "Resizing to RIGHT: x=" << x << ", y=" << y
                  << ", width=" << width << ", height=" << height << std::endl;

        return resizeWindow(pid, windowTitle, position, size);
    }
}

// Resize window to full visible screen (keeps Dock visible)
bool resizeWindowFullscreen(pid_t pid, const std::string& windowTitle) {
    @autoreleasepool {
        // Get visible screen area (excludes menu bar and Dock)
        NSRect visibleFrame = [[NSScreen mainScreen] visibleFrame];
        NSRect screenFrame = [[NSScreen mainScreen] frame];

        CGFloat x = visibleFrame.origin.x;
        CGFloat width = visibleFrame.size.width;
        CGFloat height = visibleFrame.size.height;

        // Convert y coordinate for Accessibility API (top-left origin)
        CGFloat y = screenFrame.size.height - visibleFrame.origin.y - visibleFrame.size.height;

        CGPoint position = {x, y};
        CGSize size = {width, height};

        std::cout << "Resizing to FULLSCREEN: x=" << x << ", y=" << y
                  << ", width=" << width << ", height=" << height << std::endl;

        return resizeWindow(pid, windowTitle, position, size);
    }
}
