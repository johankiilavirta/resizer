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

    // If no match found by title, use the first window
    if (!matchedWindow && windowCount > 0) {
        matchedWindow = (AXUIElementRef)CFArrayGetValueAtIndex(windows, 0);
        CFRetain(matchedWindow);
    }

    CFRelease(windows);
    CFRelease(appRef);

    return matchedWindow;
}

// Helper function to resize a window to specified position and size
static bool resizeWindow(pid_t pid, const std::string& windowTitle, CGPoint position, CGSize size) {
    if (pid <= 0) {
        std::cerr << "Invalid PID: " << pid << std::endl;
        return false;
    }

    AXUIElementRef windowRef = getWindowForPID(pid, windowTitle);
    if (!windowRef) {
        return false;
    }

    AXError err;

    // Check if window is minimized
    CFBooleanRef isMinimizedRef = nullptr;
    err = AXUIElementCopyAttributeValue(windowRef, kAXMinimizedAttribute, (CFTypeRef*)&isMinimizedRef);
    if (err == kAXErrorSuccess && isMinimizedRef == kCFBooleanTrue) {
        // Unminimize the window
        err = AXUIElementSetAttributeValue(windowRef, kAXMinimizedAttribute, kCFBooleanFalse);
        if (err != kAXErrorSuccess) {
            std::cerr << "Failed to unminimize window. Error: " << err << std::endl;
        }
        if (isMinimizedRef) CFRelease(isMinimizedRef);
    }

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

    // Cleanup
    CFRelease(positionValue);
    CFRelease(sizeValue);
    CFRelease(windowRef);

    return true;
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
