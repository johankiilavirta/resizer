#import <Foundation/Foundation.h>
#import <Cocoa/Cocoa.h>
#import <sys/socket.h>
#import <netinet/in.h>
#import <arpa/inet.h>
#import <unistd.h>

// Global variable to store the most recent app focus info
NSString *focusedAppInfo = @"";
dispatch_queue_t focusQueue; // Serial queue for thread safety

@interface AppFocusObserver : NSObject
@end

@implementation AppFocusObserver

- (void)applicationDidActivate:(NSNotification *)notification {
    NSDictionary *userInfo = notification.userInfo;
    NSRunningApplication *app = userInfo[NSWorkspaceApplicationKey];

    NSString *newInfo;
    if (app) {
        NSString *appName = app.localizedName;
        pid_t processID = app.processIdentifier;
        newInfo = [NSString stringWithFormat:@"Currently focused application: %@ (PID: %d)", appName, processID];
    } else {
        newInfo = @"Failed to retrieve the focused application.";
    }

    // Update in a thread-safe way
    dispatch_async(focusQueue, ^{
        focusedAppInfo = [newInfo copy];
    });

    NSLog(@"%@", newInfo);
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

        // Access the focusedAppInfo safely
        __block NSString *safeFocusedAppInfo;
        dispatch_sync(focusQueue, ^{
            safeFocusedAppInfo = [focusedAppInfo copy];
        });

        if (safeFocusedAppInfo == nil) {
            NSLog(@"No valid focused app info to send.");
            close(clientSocket);
            continue;
        }

        NSData *responseData = [safeFocusedAppInfo dataUsingEncoding:NSUTF8StringEncoding];
        if (!responseData) {
            NSLog(@"Failed to convert focus info to NSData");
            close(clientSocket);
            continue;
        }

        ssize_t bytesSent = send(clientSocket, [responseData bytes], [responseData length], 0);
        if (bytesSent == -1) {
            perror("Error sending data to client");
        } else {
            NSLog(@"Sent focused app info to client: %@", safeFocusedAppInfo);
        }

        // Close the client connection
        close(clientSocket);
    }

    close(serverSocket);
}

int main(int argc, const char * argv[]) {
    @autoreleasepool {
        // Initialize the serial dispatch queue for thread safety
        focusQueue = dispatch_queue_create("com.focusapp.server.queue", DISPATCH_QUEUE_SERIAL);

        // Set up the app focus observer
        AppFocusObserver *focusObserver = [[AppFocusObserver alloc] init];
        NSWorkspace *workspace = [NSWorkspace sharedWorkspace];
        [[workspace notificationCenter] addObserver:focusObserver
                                             selector:@selector(applicationDidActivate:)
                                                 name:NSWorkspaceDidActivateApplicationNotification
                                               object:nil];

        // Run the server in a background thread so the event loop can continue
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            startServer();
        });

        // Run the main event loop for focus change detection
        CFRunLoopRun();
    }
    return 0;
}

