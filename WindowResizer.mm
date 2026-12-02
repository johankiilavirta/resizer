// WindowResizer.mm - window geometry and app hide/unhide via the Accessibility API.
// All functions must be called on the main thread (they use NSScreen / NSRunningApplication).
#import <Cocoa/Cocoa.h>
#import <ApplicationServices/ApplicationServices.h>
#include <cmath>
#include <map>
#include <unistd.h>
#include <os/log.h>
#include "WindowResizer.h"

static os_log_t libLog() {
    static os_log_t log = os_log_create("com.windowresizer.app", "windows");
    return log;
}

// ===============================
// Small AX helpers
// ===============================
static bool copyString(AXUIElementRef el, CFStringRef attr, NSString **out) {
    CFTypeRef value = nullptr;
    if (AXUIElementCopyAttributeValue(el, attr, &value) != kAXErrorSuccess || !value) return false;
    if (CFGetTypeID(value) != CFStringGetTypeID()) { CFRelease(value); return false; }
    *out = (__bridge_transfer NSString *)value;
    return true;
}

static bool copyAXValue(AXUIElementRef el, CFStringRef attr, AXValueType type, void *out) {
    CFTypeRef value = nullptr;
    if (AXUIElementCopyAttributeValue(el, attr, &value) != kAXErrorSuccess || !value) return false;
    bool ok = CFGetTypeID(value) == AXValueGetTypeID() && AXValueGetValue((AXValueRef)value, type, out);
    CFRelease(value);
    return ok;
}

static bool setAXValue(AXUIElementRef el, CFStringRef attr, AXValueType type, const void *in) {
    AXValueRef value = AXValueCreate(type, in);
    if (!value) return false;
    AXError err = AXUIElementSetAttributeValue(el, attr, value);
    CFRelease(value);
    return err == kAXErrorSuccess;
}

void setAccessibilityTimeout(float seconds) {
    AXUIElementRef systemWide = AXUIElementCreateSystemWide();
    AXUIElementSetMessagingTimeout(systemWide, seconds);  // applies to all elements
    CFRelease(systemWide);
}

// ===============================
// Window lookup
// ===============================
Window windowFromElement(AXUIElementRef element) {
    Window w;
    if (!element) return w;

    NSString *role = nil;
    if (!copyString(element, kAXRoleAttribute, &role) || ![role isEqualToString:(__bridge NSString *)kAXWindowRole]) {
        return w;
    }
    // Skip popovers, palettes, sheets, menu bar panels etc.
    NSString *subrole = nil;
    copyString(element, kAXSubroleAttribute, &subrole);
    if (subrole && ![subrole isEqualToString:(__bridge NSString *)kAXStandardWindowSubrole] &&
        ![subrole isEqualToString:(__bridge NSString *)kAXDialogSubrole]) {
        return w;
    }

    pid_t pid = 0;
    if (AXUIElementGetPid(element, &pid) != kAXErrorSuccess || pid <= 0) return w;

    w.element = AXRef::retain(element);
    w.pid = pid;
    return w;
}

Window focusedWindowOfApp(pid_t pid) {
    if (pid <= 0) return Window();
    AXUIElementRef app = AXUIElementCreateApplication(pid);
    if (!app) return Window();

    CFTypeRef focused = nullptr;
    AXError err = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute, &focused);
    CFRelease(app);
    if (err != kAXErrorSuccess || !focused) return Window();

    Window w = windowFromElement((AXUIElementRef)focused);
    CFRelease(focused);
    return w;
}

bool isWindowAlive(const Window& w) {
    if (!w) return false;
    // Any attribute read fails with kAXErrorInvalidUIElement once the window is gone.
    NSString *role = nil;
    return copyString(w.element.get(), kAXRoleAttribute, &role);
}

// ===============================
// Coordinates
// ===============================
// Accessibility uses a top-left origin anchored at the PRIMARY display (screens[0]),
// Cocoa uses a bottom-left origin anchored at the same display.
static CGFloat primaryScreenHeight() {
    NSArray<NSScreen *> *screens = [NSScreen screens];
    return screens.count ? screens[0].frame.size.height : 0;
}

static NSRect axToCocoa(CGRect r) {
    return NSMakeRect(r.origin.x, primaryScreenHeight() - r.origin.y - r.size.height, r.size.width, r.size.height);
}

static CGRect cocoaToAx(NSRect r) {
    return CGRectMake(r.origin.x, primaryScreenHeight() - r.origin.y - r.size.height, r.size.width, r.size.height);
}

// The screen holding the window's center, else the one it overlaps most.
static NSScreen *screenForWindowFrame(CGRect axFrame) {
    NSRect frame = axToCocoa(axFrame);
    NSPoint center = NSMakePoint(NSMidX(frame), NSMidY(frame));
    NSScreen *best = nil;
    CGFloat bestArea = 0;
    for (NSScreen *screen in [NSScreen screens]) {
        if (NSPointInRect(center, screen.frame)) return screen;
        NSRect overlap = NSIntersectionRect(frame, screen.frame);
        CGFloat area = overlap.size.width * overlap.size.height;
        if (area > bestArea) { bestArea = area; best = screen; }
    }
    return best ?: [NSScreen mainScreen];
}

// ===============================
// Geometry
// ===============================
bool getWindowFrame(const Window& w, CGRect& out) {
    if (!w) return false;
    CGPoint pos;
    CGSize size;
    if (!copyAXValue(w.element.get(), kAXPositionAttribute, (AXValueType)kAXValueCGPointType, &pos)) return false;
    if (!copyAXValue(w.element.get(), kAXSizeAttribute, (AXValueType)kAXValueCGSizeType, &size)) return false;
    out = CGRectMake(pos.x, pos.y, size.width, size.height);
    return true;
}

bool setWindowFrame(const Window& w, CGRect frame) {
    if (!w) return false;
    AXUIElementRef win = w.element.get();

    // Bring back minimized windows first.
    CFTypeRef minimized = nullptr;
    if (AXUIElementCopyAttributeValue(win, kAXMinimizedAttribute, &minimized) == kAXErrorSuccess && minimized) {
        if (CFEqual(minimized, kCFBooleanTrue)) {
            AXUIElementSetAttributeValue(win, kAXMinimizedAttribute, kCFBooleanFalse);
        }
        CFRelease(minimized);
    }

    // Chrome/Electron/etc. animate and ignore frame changes while
    // AXEnhancedUserInterface is on; switch it off for the duration.
    AXUIElementRef app = AXUIElementCreateApplication(w.pid);
    CFStringRef enhancedAttr = CFSTR("AXEnhancedUserInterface");
    bool hadEnhanced = false;
    CFTypeRef enhanced = nullptr;
    if (app && AXUIElementCopyAttributeValue(app, enhancedAttr, &enhanced) == kAXErrorSuccess && enhanced) {
        hadEnhanced = CFEqual(enhanced, kCFBooleanTrue);
        CFRelease(enhanced);
    }
    if (hadEnhanced) AXUIElementSetAttributeValue(app, enhancedAttr, kCFBooleanFalse);

    // Size, then position, then size again: macOS clamps windows so they stay on
    // screen, so whichever is set first can be adjusted by the system. Doing size
    // twice makes the result independent of the starting frame (and of moving
    // between displays of different sizes).
    CGSize size = frame.size;
    CGPoint pos = frame.origin;
    setAXValue(win, kAXSizeAttribute, (AXValueType)kAXValueCGSizeType, &size);
    bool posOK = setAXValue(win, kAXPositionAttribute, (AXValueType)kAXValueCGPointType, &pos);
    bool sizeOK = setAXValue(win, kAXSizeAttribute, (AXValueType)kAXValueCGSizeType, &size);

    if (hadEnhanced) AXUIElementSetAttributeValue(app, enhancedAttr, kCFBooleanTrue);
    if (app) CFRelease(app);

    if (!posOK || !sizeOK) {
        NSRunningApplication *a = [NSRunningApplication runningApplicationWithProcessIdentifier:w.pid];
        os_log(libLog(), "Failed to set frame for a %{public}@ window (position ok: %d, size ok: %d)",
               a.localizedName, posOK, sizeOK);
    }
    return posOK && sizeOK;
}

void raiseWindow(const Window& w) {
    if (w) AXUIElementPerformAction(w.element.get(), kAXRaiseAction);
}

void focusWindow(const Window& w) {
    if (!w) return;
    AXUIElementRef app = AXUIElementCreateApplication(w.pid);
    if (app) {
        AXUIElementSetAttributeValue(app, kAXFrontmostAttribute, kCFBooleanTrue);
        CFRelease(app);
    }
    AXUIElementSetAttributeValue(w.element.get(), kAXMainAttribute, kCFBooleanTrue);
    AXUIElementPerformAction(w.element.get(), kAXRaiseAction);
}

bool placeWindow(const Window& w, Placement p) {
    CGRect current;
    if (!getWindowFrame(w, current)) return false;

    NSRect visible = screenForWindowFrame(current).visibleFrame;  // excludes menu bar and Dock
    CGFloat leftWidth = std::floor(visible.size.width / 2.0);
    NSRect target = visible;
    switch (p) {
        case Placement::Left:
            target.size.width = leftWidth;
            break;
        case Placement::Right:
            target.origin.x += leftWidth;
            target.size.width = visible.size.width - leftWidth;
            break;
        case Placement::Full:
            break;
    }

    bool ok = setWindowFrame(w, cocoaToAx(target));
    raiseWindow(w);
    return ok;
}

bool windowFillsScreen(const Window& w) {
    CGRect frame;
    if (!getWindowFrame(w, frame)) return false;
    NSRect visible = screenForWindowFrame(frame).visibleFrame;
    return frame.size.width >= visible.size.width * 0.95 &&
           frame.size.height >= visible.size.height * 0.95;
}

// ===============================
// Hide / restore
// ===============================
bool isAppHidden(pid_t pid) {
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    return app && app.isHidden;
}

bool hideApp(pid_t pid) {
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    if (!app) return false;
    if ([app hide]) return true;

    // Some apps (seen with Ghostty) refuse -hide; ask through Accessibility instead.
    AXUIElementRef axApp = AXUIElementCreateApplication(pid);
    AXError err = axApp ? AXUIElementSetAttributeValue(axApp, kAXHiddenAttribute, kCFBooleanTrue) : kAXErrorFailure;
    if (axApp) CFRelease(axApp);
    if (err == kAXErrorSuccess) return true;

    os_log(libLog(), "Failed to hide %{public}@ (AX error %d)", app.localizedName, (int)err);
    return false;
}

bool unhideApp(pid_t pid) {
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    if (!app) return false;
    if (!app.isHidden || [app unhide]) return true;

    AXUIElementRef axApp = AXUIElementCreateApplication(pid);
    AXError err = axApp ? AXUIElementSetAttributeValue(axApp, kAXHiddenAttribute, kCFBooleanFalse) : kAXErrorFailure;
    if (axApp) CFRelease(axApp);
    return err == kAXErrorSuccess;
}

bool getWindowState(const Window& w, WindowState& out) {
    CGRect frame;
    if (!getWindowFrame(w, frame)) return false;  // never invent a frame
    out.window = w;
    out.frame = frame;
    out.appHidden = isAppHidden(w.pid);
    out.minimized = isWindowMinimized(w);
    return true;
}

static bool framesMatch(CGRect a, CGRect b) {
    return std::fabs(a.origin.x - b.origin.x) < 1 && std::fabs(a.origin.y - b.origin.y) < 1 &&
           std::fabs(a.size.width - b.size.width) < 1 && std::fabs(a.size.height - b.size.height) < 1;
}

bool restoreWindowState(const WindowState& s) {
    if (!isWindowAlive(s.window)) return false;

    if (s.appHidden) {
        return hideApp(s.window.pid);
    }
    unhideApp(s.window.pid);

    if (s.minimized) {
        return isWindowMinimized(s.window) ||
               AXUIElementSetAttributeValue(s.window.element.get(), kAXMinimizedAttribute, kCFBooleanTrue) ==
                   kAXErrorSuccess;
    }

    // Leave windows that are already in place alone (e.g. undoing a window
    // switch only changes which window is in front).
    CGRect now;
    if (!isWindowMinimized(s.window) && getWindowFrame(s.window, now) && framesMatch(now, s.frame)) return true;
    return setWindowFrame(s.window, s.frame);  // also un-minimizes
}

// ===============================
// Window picker support
// ===============================
// Private but long-stable HIServices call (used by Rectangle, AltTab, yabai)
// that maps an AX window to its CGWindowID, so AX windows can be put in the
// on-screen stacking order.
extern "C" AXError _AXUIElementGetWindow(AXUIElementRef element, CGWindowID *identifier);

static bool isOwnProcess(pid_t pid) {
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    return pid == getpid() || [app.bundleIdentifier hasPrefix:@"com.windowresizer."];
}

Window frontmostWindow() {
    NSRunningApplication *front = [[NSWorkspace sharedWorkspace] frontmostApplication];
    if (!front || isOwnProcess(front.processIdentifier)) return Window();
    return focusedWindowOfApp(front.processIdentifier);
}

std::string windowTitle(const Window& w) {
    NSString *title = nil;
    if (!w || !copyString(w.element.get(), kAXTitleAttribute, &title)) return "";
    return title.UTF8String ?: "";
}

CGWindowID windowNumber(const Window& w) {
    CGWindowID id = 0;
    if (!w || _AXUIElementGetWindow(w.element.get(), &id) != kAXErrorSuccess) return 0;
    return id;
}

bool isWindowMinimized(const Window& w) {
    if (!w) return false;
    CFTypeRef minimized = nullptr;
    if (AXUIElementCopyAttributeValue(w.element.get(), kAXMinimizedAttribute, &minimized) != kAXErrorSuccess || !minimized) {
        return false;
    }
    bool result = CFEqual(minimized, kCFBooleanTrue);
    CFRelease(minimized);
    return result;
}

bool bringToFront(const Window& w) {
    if (!isWindowAlive(w)) return false;
    unhideApp(w.pid);

    CFTypeRef minimized = nullptr;
    if (AXUIElementCopyAttributeValue(w.element.get(), kAXMinimizedAttribute, &minimized) == kAXErrorSuccess && minimized) {
        if (CFEqual(minimized, kCFBooleanTrue)) {
            AXUIElementSetAttributeValue(w.element.get(), kAXMinimizedAttribute, kCFBooleanFalse);
        }
        CFRelease(minimized);
    }

    focusWindow(w);
    return true;
}

static std::vector<Window> standardWindowsOfApp(pid_t pid) {
    std::vector<Window> result;
    AXUIElementRef app = AXUIElementCreateApplication(pid);
    if (!app) return result;
    CFTypeRef windows = nullptr;
    if (AXUIElementCopyAttributeValue(app, kAXWindowsAttribute, &windows) == kAXErrorSuccess && windows) {
        if (CFGetTypeID(windows) == CFArrayGetTypeID()) {
            CFArrayRef array = (CFArrayRef)windows;
            for (CFIndex i = 0; i < CFArrayGetCount(array); i++) {
                Window w = windowFromElement((AXUIElementRef)CFArrayGetValueAtIndex(array, i));
                if (w) result.push_back(w);
            }
        }
        CFRelease(windows);
    }
    CFRelease(app);
    return result;
}

static bool contains(const std::vector<Window>& list, const Window& w) {
    for (const auto& x : list) {
        if (x == w) return true;
    }
    return false;
}

static bool isRegularApp(pid_t pid) {
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    return app && app.activationPolicy == NSApplicationActivationPolicyRegular && !isOwnProcess(pid);
}

// Normal (layer 0) on-screen windows, front to back, as {owner pid, CGWindowID}.
static std::vector<std::pair<pid_t, CGWindowID>> onScreenWindowList() {
    std::vector<std::pair<pid_t, CGWindowID>> result;
    CFArrayRef list = CGWindowListCopyWindowInfo(
        kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID);
    if (!list) return result;
    for (NSDictionary *info in (__bridge NSArray *)list) {
        if ([info[(id)kCGWindowLayer] intValue] != 0) continue;
        result.push_back({[info[(id)kCGWindowOwnerPID] intValue], [info[(id)kCGWindowNumber] unsignedIntValue]});
    }
    CFRelease(list);
    return result;
}

std::vector<CGWindowID> onScreenWindowIDs() {
    std::vector<CGWindowID> ids;
    for (const auto& entry : onScreenWindowList()) ids.push_back(entry.second);
    return ids;
}

// On-screen windows in stacking order (front first), filling byApp with each
// app's standard windows on the way.
static std::vector<Window> onScreenWindows(size_t limit, std::map<pid_t, std::vector<Window>>& byApp) {
    std::vector<Window> result;
    for (const auto& [pid, windowID] : onScreenWindowList()) {
        if (result.size() >= limit) break;
        if (!isRegularApp(pid)) continue;

        auto it = byApp.find(pid);
        if (it == byApp.end()) it = byApp.emplace(pid, standardWindowsOfApp(pid)).first;
        for (const auto& w : it->second) {
            CGWindowID id = 0;
            if (_AXUIElementGetWindow(w.element.get(), &id) == kAXErrorSuccess && id == windowID) {
                if (!contains(result, w)) result.push_back(w);
                break;
            }
        }
    }
    return result;
}

std::vector<Window> onScreenWindowsFrontToBack(size_t limit) {
    std::map<pid_t, std::vector<Window>> byApp;
    return onScreenWindows(limit, byApp);
}

std::vector<Window> windowsFrontToBack(size_t limit) {
    std::map<pid_t, std::vector<Window>> byApp;

    // 1. On-screen windows in stacking order (front first).
    std::vector<Window> result = onScreenWindows(limit, byApp);

    // 2. Windows that aren't on screen: minimized ones and those of hidden apps.
    for (NSRunningApplication *app in [[NSWorkspace sharedWorkspace] runningApplications]) {
        if (result.size() >= limit) break;
        pid_t pid = app.processIdentifier;
        if (!isRegularApp(pid)) continue;
        auto it = byApp.find(pid);
        if (it == byApp.end()) it = byApp.emplace(pid, standardWindowsOfApp(pid)).first;
        for (const auto& w : it->second) {
            if (result.size() >= limit) break;
            if (!contains(result, w)) result.push_back(w);
        }
    }
    return result;
}
