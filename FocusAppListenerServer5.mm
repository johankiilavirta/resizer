#import <Foundation/Foundation.h>
#import <Cocoa/Cocoa.h>
#import <ApplicationServices/ApplicationServices.h>
#import <sys/socket.h>
#import <netinet/in.h>
#import <arpa/inet.h>
#import <unistd.h>
#import <Carbon/Carbon.h>

// Global variables
NSString *focusedAppInfo = @"";
NSString *focusedWindowInfo = @"";
dispatch_queue_t focusQueue;
NSString *lastWindowIdentifier = @"";

NSArray *getWindowList() {
    NSArray *windowList = (__bridge_transfer NSArray *)CGWindowListCopyWindowInfo(
        kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements,
        kCGNullWindowID
    );
    
    NSMutableArray *windowDetails = [NSMutableArray array];
    
    for (NSDictionary *windowInfo in windowList) {
        NSNumber *windowID = windowInfo[(id)kCGWindowNumber];
        NSNumber *pid = windowInfo[(id)kCGWindowOwnerPID];
        NSString *windowTitle = windowInfo[(id)kCGWindowName];
        NSNumber *layer = windowInfo[(id)kCGWindowLayer];
        
        if ([layer intValue] == 0) {
            NSString *uniqueIdentifier = [NSString stringWithFormat:@"%@-%@", pid, windowID];
            
            NSDictionary *windowDetail = @{
                @"windowID": windowID,
                @"pid": pid,
                @"windowTitle": windowTitle ?: @"Untitled",
                @"uniqueIdentifier": uniqueIdentifier
            };
            
            [windowDetails addObject:windowDetail];
        }
    }
    
    return windowDetails;
}

@interface AppFocusObserver : NSObject
@property (nonatomic, strong) NSTimer *pollTimer;
@end

@implementation AppFocusObserver

- (void)applicationDidActivate:(NSNotification *)notification {
    [self checkCurrentFocus];
}

- (void)checkCurrentFocus {
    NSRunningApplication *frontApp = [[NSWorkspace sharedWorkspace] frontmostApplication];
    if (!frontApp) return;
    
    NSArray *windows = getWindowList();
    
    for (NSDictionary *windowInfo in windows) {
        NSNumber *pid = windowInfo[@"pid"];
        if ([pid intValue] == frontApp.processIdentifier) {
            NSString *windowTitle = windowInfo[@"windowTitle"];
            NSNumber *windowID = windowInfo[@"windowID"];
            NSString *uniqueIdentifier = windowInfo[@"uniqueIdentifier"];
            
            if (![uniqueIdentifier isEqualToString:lastWindowIdentifier]) {
                lastWindowIdentifier = uniqueIdentifier;
                
                NSString *focusedWindow = [NSString stringWithFormat:@"Focused window: %@ (PID: %d, Window ID: %@)", 
                                         windowTitle,
                                         frontApp.processIdentifier,
                                         windowID];
                
                NSLog(@"%@", focusedWindow);
                
                dispatch_async(focusQueue, ^{
                    focusedAppInfo = [NSString stringWithFormat:@"App: %@", frontApp.localizedName];
                    focusedWindowInfo = focusedWindow;
                });
            }
            break;
        }
    }
}

- (void)startWindowMonitoring {
    self.pollTimer = [NSTimer scheduledTimerWithTimeInterval:0.1
                                                     target:self
                                                   selector:@selector(checkCurrentFocus)
                                                   userInfo:nil
                                                    repeats:YES];
    
    [[NSRunLoop currentRunLoop] addTimer:self.pollTimer forMode:NSRunLoopCommonModes];
}

@end

void startServer() {
    int serverSocket = socket(AF_INET, SOCK_STREAM, 0);
    if (serverSocket == -1) {
        perror("Error creating socket");
        return;
    }

    struct sockaddr_in serverAddr;
    memset(&serverAddr, 0, sizeof(serverAddr));
    serverAddr.sin_family = AF_INET;
    serverAddr.sin_addr.s_addr = INADDR_ANY;
    serverAddr.sin_port = htons(12345);

    int yes = 1;
    setsockopt(serverSocket, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));

    if (bind(serverSocket, (struct sockaddr *)&serverAddr, sizeof(serverAddr)) == -1) {
        perror("Error binding socket");
        close(serverSocket);
        return;
    }

    if (listen(serverSocket, 1) == -1) {
        perror("Error listening on socket");
        close(serverSocket);
        return;
    }

    while (1) {
        int clientSocket = accept(serverSocket, NULL, NULL);
        if (clientSocket == -1) {
            continue;
        }

        __block NSString *safeFocusedAppInfo;
        __block NSString *safeFocusedWindowInfo;
        dispatch_sync(focusQueue, ^{
            safeFocusedAppInfo = [focusedAppInfo copy];
            safeFocusedWindowInfo = [focusedWindowInfo copy];
        });

        NSArray *windowDetails = getWindowList();
        
        NSMutableDictionary *response = [NSMutableDictionary dictionary];
        response[@"focusedAppInfo"] = safeFocusedAppInfo;
        response[@"focusedWindowInfo"] = safeFocusedWindowInfo;
        response[@"windows"] = windowDetails;
        
        NSData *responseData = [NSJSONSerialization dataWithJSONObject:response options:0 error:nil];
        
        if (responseData) {
            send(clientSocket, [responseData bytes], [responseData length], 0);
        }

        close(clientSocket);
    }
}

int main(int argc, const char * argv[]) {
    @autoreleasepool {
        focusQueue = dispatch_queue_create("com.focusapp.server.queue", DISPATCH_QUEUE_SERIAL);

        AppFocusObserver *focusObserver = [[AppFocusObserver alloc] init];
        
        NSWorkspace *workspace = [NSWorkspace sharedWorkspace];
        [[workspace notificationCenter] addObserver:focusObserver
                                         selector:@selector(applicationDidActivate:)
                                             name:NSWorkspaceDidActivateApplicationNotification
                                           object:nil];
        
        [focusObserver startWindowMonitoring];
        
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            startServer();
        });

        [[NSRunLoop currentRunLoop] run];
    }
    return 0;
}
