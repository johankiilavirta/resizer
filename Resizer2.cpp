#include <ApplicationServices/ApplicationServices.h>
#include <iostream>

void makeAppFullScreen(pid_t pid) {
    // Create an AXUIElementRef for the application based on the PID
    AXUIElementRef appRef = AXUIElementCreateApplication(pid);
    if (!appRef) {
        std::cerr << "Failed to create AXUIElement for PID: " << pid << std::endl;
        return;
    }

    AXError err = kAXErrorSuccess;  // Declare err here
    bool isMinimized = false;
//
    AXUIElementRef windowRef = nullptr;
    CFArrayRef windows = nullptr;
err = AXUIElementCopyAttributeValue(appRef, kAXWindowsAttribute, (CFTypeRef*)&windows);
if (!windowRef) {
    std::cerr << "Failed to get focused window. Error: " << err << std::endl;
    CFRelease(appRef);
    return;
} else {
    std::cout << "Got focused window for pid " << pid << std::endl;
AXUIElementRef windowRef = (AXUIElementRef)CFArrayGetValueAtIndex(windows, 0);
        
        // Try setting the hidden attribute
        err = AXUIElementSetAttributeValue(windowRef, kAXHiddenAttribute, kCFBooleanTrue);
    
if (err != kAXErrorSuccess) {
        std::cerr << "Failed to set window hidden attribute. Error: " << err << std::endl;
    } else {
        std::cout << "Window shown successfully." << std::endl;
    }
}    
// Check if the window is hidden
    bool isHidden = false;
    CFBooleanRef isHiddenRef = nullptr;
    err = AXUIElementCopyAttributeValue(windowRef, kAXHiddenAttribute, (CFTypeRef*)&isHiddenRef);
    if (err == kAXErrorSuccess && isHiddenRef != nullptr) {
        isHidden = (isHiddenRef == kCFBooleanTrue);
        std::cout << "Window is " << (isHidden ? "hidden" : "visible") << std::endl;

        // If the window is hidden, unhide it
        if (isHidden) {
            err = AXUIElementSetAttributeValue(windowRef, kAXHiddenAttribute, kCFBooleanFalse);
            if (err != kAXErrorSuccess) {
                std::cerr << "Failed to unhide the window. Error: " << err << std::endl;
            } else {
                std::cout << "Window successfully unhidden." << std::endl;
            }
        }
    } else {
        std::cerr << "Failed to get window hidden status. Error: " << err << std::endl;
    }

CFArrayRef attributeNames = nullptr;
err = AXUIElementCopyAttributeNames(appRef, &attributeNames);
if (err != kAXErrorSuccess) {
    std::cerr << "Failed to get attribute names. Error: " << err << std::endl;
} else {
    CFIndex count = CFArrayGetCount(attributeNames);
    for (CFIndex i = 0; i < count; ++i) {
        CFStringRef attributeName = (CFStringRef)CFArrayGetValueAtIndex(attributeNames, i);
        char buffer[128];
        if (CFStringGetCString(attributeName, buffer, sizeof(buffer), kCFStringEncodingUTF8)) {
            std::cout << "Supported attribute: " << buffer << std::endl;
        }
    }
    CFRelease(attributeNames);
}

//
    // Get the window minimized status
    err = AXUIElementCopyAttributeValue(appRef, kAXMinimizedAttribute, (CFTypeRef*)&isMinimized);
    if (err == kAXErrorAttributeUnsupported) {
        std::cerr << "No value for minimized status (window may be minimized)." << std::endl;
	isMinimized = false;
    } else if (err != kAXErrorSuccess) {
        std::cerr << "Failed to get window minimized status. Error: " << err << std::endl;
    } else {
        std::cout << "Window minimized: " << isMinimized << std::endl;
    }

    // Check available attributes for debugging
    err = AXUIElementCopyAttributeNames(appRef, &attributeNames);
    if (err != kAXErrorSuccess) {
        std::cerr << "Failed to get attribute names. Error: " << err << std::endl;
    } else {
        CFIndex count = CFArrayGetCount(attributeNames);
        std::cout << "Available attributes for the application:" << std::endl;
        for (CFIndex i = 0; i < count; i++) {
            CFStringRef attributeName = (CFStringRef)CFArrayGetValueAtIndex(attributeNames, i);
            char buffer[256];
            if (CFStringGetCString(attributeName, buffer, sizeof(buffer), kCFStringEncodingUTF8)) {
                std::cout << buffer << std::endl;
            }
        }
        CFRelease(attributeNames);
    }

    // Check if the window has the necessary attributes
    CFTypeRef roleRef;
    err = AXUIElementCopyAttributeValue(windowRef, kAXRoleAttribute, &roleRef);
    if (err != kAXErrorSuccess) {
        std::cerr << "Failed to get window role. Error: " << err << std::endl;
    } else {
        CFStringRef roleName = (CFStringRef)roleRef;
        char roleBuffer[128];
        if (CFStringGetCString(roleName, roleBuffer, sizeof(roleBuffer), kCFStringEncodingUTF8)) {
            std::cout << "Window role: " << roleBuffer << std::endl;
        }
        CFRelease(roleRef);
    }

    // Attempt to set window position and size if the window isn't minimized
    if (!isMinimized) {
        std::cout << "Trying to resize" << std::endl;
        // Get the main screen dimensions
        CGRect screenRect = CGDisplayBounds(CGMainDisplayID());

        // Set the window position to the top-left corner of the screen
        CGPoint topLeft = screenRect.origin;
        CGSize screenSize = screenRect.size;

        // Create AXValues for position and size
        AXValueRef positionValue = AXValueCreate(kAXValueCGPointType, &topLeft);
        AXValueRef sizeValue = AXValueCreate(kAXValueCGSizeType, &screenSize);

        // Attempt to set window position
        err = AXUIElementSetAttributeValue(windowRef, kAXPositionAttribute, positionValue);
        if (err != kAXErrorSuccess) {
            std::cerr << "Failed to set window position. Error: " << err << std::endl;
        }

        // Attempt to set window size
        err = AXUIElementSetAttributeValue(windowRef, kAXSizeAttribute, sizeValue);
        if (err != kAXErrorSuccess) {
            std::cerr << "Failed to set window size. Error: " << err << std::endl;
        }

        // Attempt to bring window to the front using the raise action
        err = AXUIElementPerformAction(windowRef, kAXRaiseAction);
        if (err != kAXErrorSuccess) {
            std::cerr << "Failed to bring window to the front. Error: " << err << std::endl;
        }

        // Release resources
        CFRelease(positionValue);
        CFRelease(sizeValue);
    }

    // Release resources
    CFRelease(windowRef);
    CFRelease(appRef);
}

int main() {
    pid_t pid;
    std::cout << "Enter PID: ";
    std::cin >> pid;
    makeAppFullScreen(pid);
    return 0;
}

