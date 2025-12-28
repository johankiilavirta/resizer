#include <ApplicationServices/ApplicationServices.h>
#include <iostream>

void makeAppFullScreen(pid_t pid) {
    AXUIElementRef appRef = AXUIElementCreateApplication(pid);
    if (!appRef) {
        std::cerr << "Failed to create AXUIElement for PID: " << pid << std::endl;
        return;
    }

    AXUIElementRef windowRef = nullptr;
    AXError err = AXUIElementCopyAttributeValue(appRef, kAXFocusedWindowAttribute, (CFTypeRef*)&windowRef);
    if (err != kAXErrorSuccess || !windowRef) {
        std::cerr << "Failed to get focused window." << std::endl;
        CFRelease(appRef);
        return;
    }

    // Get the main screen dimensions
    CGRect screenRect = CGDisplayBounds(CGMainDisplayID());

    // Set the window position to the top-left corner of the screen
    CGPoint topLeft = screenRect.origin;
    CGSize screenSize = screenRect.size;

    // Create AXValues for position and size
    AXValueRef positionValue = AXValueCreate(kAXValueCGPointType, &topLeft);
    AXValueRef sizeValue = AXValueCreate(kAXValueCGSizeType, &screenSize);

    // Set window position and size
    err = AXUIElementSetAttributeValue(windowRef, kAXPositionAttribute, positionValue);
    if (err != kAXErrorSuccess) {
        std::cerr << "Failed to set window position." << std::endl;
    }

    err = AXUIElementSetAttributeValue(windowRef, kAXSizeAttribute, sizeValue);
    if (err != kAXErrorSuccess) {
        std::cerr << "Failed to set window size." << std::endl;
    }

    // Bring the window to the front using the raise action
    err = AXUIElementPerformAction(windowRef, kAXRaiseAction);
    if (err != kAXErrorSuccess) {
        std::cerr << "Failed to bring window to the front." << std::endl;
    }

    // Release resources
    CFRelease(positionValue);
    CFRelease(sizeValue);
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

