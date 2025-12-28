#import <Foundation/Foundation.h>
#import <Cocoa/Cocoa.h>
#import <ApplicationServices/ApplicationServices.h>
#import <sys/socket.h>
#import <netinet/in.h>
#import <arpa/inet.h>
#import <unistd.h>

// Global variables to store the most recent window focus info
NSString *focusedWindowInfo = @"";
dispatch_queue_t focusQueue; // Serial queue for thread safety

// Structure to hold window details
typedef struct {
    pid_t pid;
    NSString *appName;
    NSString *windowTitle;
    CGWindowID windowID;
} WindowDetails;

// Global observer that will be updated when apps switch
AXObserverRef currentObserver = NULL;
pid_t currentObservedPID = 0;

// Helper function to get window details from CGWindowListCopyWindowInfo
WindowDetails getWindowDetailsForPID(pid_t pid) {
    WindowDetails details = {0};
    details.pid = pid;
    details.appName = @"Unknown";
    details.windowTitle = @"Untitled";
    details.windowID = 0;

    // Get the running application for the PID
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    if (app) {
        details.appName = app.localizedName ?: @"Unknown";
    }

    // Get window list to find the focused window
    CFArrayRef windowListRef = CGWindowListCopyWindowInfo(
        kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements,
        kCGNullWindowID
    );

    if (!windowListRef) {
        return details;
    }

    NSArray *windowList = (__bridge NSArray *)windowListRef;

    for (NSDictionary *windowInfo in windowList) {
        NSNumber *windowPID = windowInfo[(id)kCGWindowOwnerPID];
        NSNumber *layer = windowInfo[(id)kCGWindowLayer];

        // Look for the first window of this PID at layer 0 (normal window)
        if ([windowPID intValue] == pid && [layer intValue] == 0) {
            NSString *title = windowInfo[(id)kCGWindowName];
            NSNumber *winID = windowInfo[(id)kCGWindowNumber];

            if (title && title.length > 0) {
                details.windowTitle = title;
            }
            if (winID) {
                details.windowID = [winID unsignedIntValue];
            }
            break; // Take the first matching window
        }
    }

    CFRelease(windowListRef);
    return details;
}

// Helper function to update and log window info
void updateWindowInfo(pid_t pid) {
    @autoreleasepool {
        // Get detailed window information
        WindowDetails details = getWindowDetailsForPID(pid);

        // Create JSON-formatted response
        NSDictionary *windowData = @{
            @"appName": details.appName,
            @"windowTitle": details.windowTitle,
            @"pid": @(details.pid),
            @"windowID": @(details.windowID),
            @"timestamp": @([[NSDate date] timeIntervalSince1970])
        };

        NSError *error = nil;
        NSData *jsonData = [NSJSONSerialization dataWithJSONObject:windowData options:NSJSONWritingPrettyPrinted error:&error];

        NSString *jsonString = @"{}";
        if (jsonData && !error) {
            jsonString = [[NSString alloc] initWithData:jsonData encoding:NSUTF8StringEncoding];
        }

        // Update global state in a thread-safe way
        dispatch_async(focusQueue, ^{
            focusedWindowInfo = [jsonString copy];
        });

        NSLog(@"Window focus: %@ - %@ (PID: %d, Window ID: %u)",
              details.appName, details.windowTitle, details.pid, details.windowID);
    }
}

// Observer callback for accessibility notifications (window changes within an app)
void windowFocusChanged(AXObserverRef observer,
                       AXUIElementRef element,
                       CFStringRef notification,
                       void *refcon) {
    @autoreleasepool {
        // Get the PID of the element
        pid_t pid = 0;
        AXUIElementGetPid(element, &pid);

        if (pid == 0) {
            return;
        }

        NSLog(@"AX notification: Window changed in PID %d", pid);
        updateWindowInfo(pid);
    }
}

// Function to set up observer for a specific app
void setupObserverForApp(pid_t pid) {
    // Clean up old observer if it exists
    if (currentObserver != NULL) {
        CFRunLoopRemoveSource(CFRunLoopGetCurrent(),
                             AXObserverGetRunLoopSource(currentObserver),
                             kCFRunLoopDefaultMode);
        CFRelease(currentObserver);
        currentObserver = NULL;
    }

    currentObservedPID = pid;

    // Create observer for the new app
    AXObserverRef observer = NULL;
    AXError error = AXObserverCreate(pid, windowFocusChanged, &observer);

    if (error != kAXErrorSuccess) {
        NSLog(@"Could not create observer for PID %d (error: %d) - app may not support accessibility", pid, error);
        return;
    }

    // Create app element
    AXUIElementRef appElement = AXUIElementCreateApplication(pid);

    // Try to add notification for focused window changes
    error = AXObserverAddNotification(observer, appElement,
                                     kAXFocusedWindowChangedNotification, NULL);

    if (error != kAXErrorSuccess) {
        NSLog(@"Could not observe window changes for PID %d (error: %d)", pid, error);
        CFRelease(appElement);
        CFRelease(observer);
        return;
    }

    // Add observer to run loop
    CFRunLoopAddSource(CFRunLoopGetCurrent(),
                      AXObserverGetRunLoopSource(observer),
                      kCFRunLoopDefaultMode);

    currentObserver = observer;
    NSLog(@"✓ Now observing window changes for PID %d", pid);

    CFRelease(appElement);
}

@interface AppFocusObserver : NSObject
@end

@implementation AppFocusObserver

- (void)applicationDidActivate:(NSNotification *)notification {
    NSDictionary *userInfo = notification.userInfo;
    NSRunningApplication *app = userInfo[NSWorkspaceApplicationKey];

    if (app) {
        pid_t pid = app.processIdentifier;
        NSLog(@"App activated: %@ (PID: %d)", app.localizedName, pid);

        // Update window info immediately
        updateWindowInfo(pid);

        // Set up observer for this app to catch window switches
        setupObserverForApp(pid);
    }
}

@end

// TCP Server function
void startServer() {
    // Set up server socket
    int serverSocket = socket(AF_INET, SOCK_STREAM, 0);
    if (serverSocket == -1) {
        perror("Error creating socket");
        return;
    }

    // Enable SO_REUSEADDR to avoid "Address already in use" errors
    int yes = 1;
    setsockopt(serverSocket, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));

    struct sockaddr_in serverAddr;
    memset(&serverAddr, 0, sizeof(serverAddr));
    serverAddr.sin_family = AF_INET;
    serverAddr.sin_addr.s_addr = INADDR_ANY;
    serverAddr.sin_port = htons(12345);  // Port 12345

    // Bind socket to the address
    if (bind(serverSocket, (struct sockaddr *)&serverAddr, sizeof(serverAddr)) == -1) {
        perror("Error binding socket");
        close(serverSocket);
        return;
    }

    // Listen for incoming connections
    if (listen(serverSocket, 1) == -1) {
        perror("Error listening on socket");
        close(serverSocket);
        return;
    }

    NSLog(@"Server is listening on port 12345...");

    while (1) {
        // Accept a client connection
        int clientSocket = accept(serverSocket, NULL, NULL);
        if (clientSocket == -1) {
            perror("Error accepting client connection");
            continue;
        }

        // Access the focusedWindowInfo safely
        __block NSString *safeWindowInfo;
        dispatch_sync(focusQueue, ^{
            safeWindowInfo = [focusedWindowInfo copy];
        });

        if (safeWindowInfo == nil || safeWindowInfo.length == 0) {
            safeWindowInfo = @"{\"error\": \"No window focus data available\"}";
        }

        NSData *responseData = [safeWindowInfo dataUsingEncoding:NSUTF8StringEncoding];
        if (!responseData) {
            NSLog(@"Failed to convert window info to NSData");
            close(clientSocket);
            continue;
        }

        ssize_t bytesSent = send(clientSocket, [responseData bytes], [responseData length], 0);
        if (bytesSent == -1) {
            perror("Error sending data to client");
        } else {
            NSLog(@"Sent window info to client (%zd bytes)", bytesSent);
        }

        // Close the client connection
        close(clientSocket);
    }

    close(serverSocket);
}

int main(int argc, const char * argv[]) {
    @autoreleasepool {
        NSLog(@"========================================================");
        NSLog(@"Window Resizer V6 - Event-Driven Window Focus Tracker");
        NSLog(@"========================================================");

        // Initialize the serial dispatch queue for thread safety
        focusQueue = dispatch_queue_create("com.focusapp.server.queue", DISPATCH_QUEUE_SERIAL);

        // Set up the app focus observer using NSWorkspace
        AppFocusObserver *focusObserver = [[AppFocusObserver alloc] init];
        NSWorkspace *workspace = [NSWorkspace sharedWorkspace];
        [[workspace notificationCenter] addObserver:focusObserver
                                             selector:@selector(applicationDidActivate:)
                                                 name:NSWorkspaceDidActivateApplicationNotification
                                               object:nil];

        NSLog(@"✓ NSWorkspace observer set up (app switching)");

        // Get initial focused window
        NSRunningApplication *frontApp = [workspace frontmostApplication];
        if (frontApp) {
            pid_t pid = frontApp.processIdentifier;
            NSLog(@"Initial app: %@ (PID: %d)", frontApp.localizedName, pid);
            updateWindowInfo(pid);
            setupObserverForApp(pid);
        }

        // Run the server in a background thread so the event loop can continue
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            startServer();
        });

        NSLog(@"✓ TCP server starting on port 12345");
        NSLog(@"========================================================");
        NSLog(@"Ready! Waiting for focus changes and client connections...\n");

        // Run the main event loop for focus change detection
        // Using CFRunLoopRun() like V4 (stable approach)
        CFRunLoopRun();

        // Cleanup (won't be reached in normal operation)
        if (currentObserver != NULL) {
            CFRelease(currentObserver);
        }
    }
    return 0;
}
