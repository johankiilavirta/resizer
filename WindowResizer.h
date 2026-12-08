#ifndef WINDOW_RESIZER_H
#define WINDOW_RESIZER_H

#include <ApplicationServices/ApplicationServices.h>
#include <string>
#include <utility>
#include <vector>

// Owning, copyable reference to an AXUIElement. Two refs are equal when they
// point at the same UI element (CFEqual), which is how windows are identified.
// Window titles are never used: they change constantly and reading them for
// other apps needs Screen Recording permission.
class AXRef {
public:
    AXRef() : ref_(nullptr) {}
    // Takes ownership of an already-retained ref (e.g. from a Copy call).
    static AXRef adopt(AXUIElementRef r) { AXRef a; a.ref_ = r; return a; }
    // Retains a borrowed ref.
    static AXRef retain(AXUIElementRef r) { if (r) CFRetain(r); return adopt(r); }

    AXRef(const AXRef& o) : ref_(o.ref_) { if (ref_) CFRetain(ref_); }
    AXRef(AXRef&& o) noexcept : ref_(o.ref_) { o.ref_ = nullptr; }
    AXRef& operator=(AXRef o) { std::swap(ref_, o.ref_); return *this; }
    ~AXRef() { if (ref_) CFRelease(ref_); }

    AXUIElementRef get() const { return ref_; }
    explicit operator bool() const { return ref_ != nullptr; }
    bool operator==(const AXRef& o) const {
        return ref_ == o.ref_ || (ref_ && o.ref_ && CFEqual(ref_, o.ref_));
    }
    bool operator!=(const AXRef& o) const { return !(*this == o); }

private:
    AXUIElementRef ref_;
};

struct Window {
    AXRef element;
    pid_t pid = 0;
    CGWindowID number = 0;  // filled in by the window lists, so windowNumber needn't ask again

    explicit operator bool() const { return (bool)element && pid > 0; }
    bool operator==(const Window& o) const { return element == o.element; }
    bool operator!=(const Window& o) const { return !(*this == o); }
};

// Saved state for undo / restore-after-hide.
struct WindowState {
    Window window;
    CGRect frame;      // Accessibility coordinates (origin top-left of the primary display)
    bool appHidden;
    bool minimized;
};

// f(0) ... f(n - 1), one per thread. Accessibility calls to different apps
// don't wait for each other, so per-app work takes as long as the slowest app.
template <class F> void inParallel(size_t n, F f) {
    dispatch_apply(n, DISPATCH_APPLY_AUTO, ^(size_t i) { @autoreleasepool { f(i); } });
}

enum class Placement { Left, Right, Top, Bottom, Full };

#ifdef __OBJC__
@class NSRunningApplication;
// The app with this pid, from NSWorkspace's list. Its objects are kept up to
// date for us, so reading isHidden or activationPolicy is free; a fresh object
// (runningApplicationWithProcessIdentifier) asks Launch Services, ~75 us each.
// Main thread.
NSRunningApplication *runningApp(pid_t pid);
#endif

// Focused standard window of an app; empty Window if it has none.
Window focusedWindowOfApp(pid_t pid);
// Wrap an element if it is a standard window; empty Window otherwise.
Window windowFromElement(AXUIElementRef element);

bool isWindowAlive(const Window& w);
// Frame, minimized and title, read in one round trip to the app.
struct WindowInfo {
    CGRect frame;
    bool minimized;
    std::string title;
};
bool getWindowInfo(const Window& w, WindowInfo& out);
bool getWindowFrame(const Window& w, CGRect& out);
bool setWindowFrame(const Window& w, CGRect frame);
void raiseWindow(const Window& w);
bool minimizeWindow(const Window& w);  // true if it is minimized now
// Make the window's app frontmost and the window its main (focused) window.
// Un-hiding an app does NOT do this by itself.
void focusWindow(const Window& w);

// Move a window to a half (left/right/top/bottom) or the whole visible area of the screen it is on.
bool placeWindow(const Window& w, Placement p);
// True if the window is (about) where placeWindow would put it.
bool windowIsPlaced(const Window& w, Placement p);
// True if the window covers (almost) the whole visible area of its screen.
bool windowFillsScreen(const Window& w);

bool getWindowState(const Window& w, WindowState& out);
// Put windows back as saved: their app hidden or not, minimized or not, and
// their frame; different apps' windows are placed at the same time. Doesn't
// raise or focus them. Returns how many it restored.
size_t restoreWindowStates(const std::vector<WindowState>& states);

bool isAppHidden(pid_t pid);
bool hideApp(pid_t pid);
bool unhideApp(pid_t pid);

// ---- Displays ----
// A display: an ID that survives restarts and reconnects, and its visible area
// (without menu bar and Dock) in Accessibility coordinates.
struct DisplayInfo {
    std::string uuid;
    CGRect visibleFrame;
};
// Connected displays; the first one is the main display (with the menu bar).
std::vector<DisplayInfo> displays();
// The display a window is on (holding its center, else overlapping it most).
DisplayInfo displayForWindowFrame(CGRect axFrame);

// ---- Window picker support ----
// Focused window of the frontmost app (empty if it's one of our own apps).
Window frontmostWindow();
bool isWindowMinimized(const Window& w);
// CGWindowID of the window (0 if unknown), to match it with screen captures.
CGWindowID windowNumber(const Window& w);
// Unhide / unminimize if needed, then focus it. Size and position are kept.
bool bringToFront(const Window& w);
// Wait (at most ~250 ms) until it's the top window on screen; false if it isn't.
bool waitUntilOnTop(const Window& w);
// Standard windows of regular apps: on-screen ones front to back, then
// minimized windows and windows of hidden apps. At most `limit`.
std::vector<Window> windowsFrontToBack(size_t limit);
// An app's standard windows, in the app's own order (front to back).
std::vector<Window> windowsOfApp(pid_t pid);
// Only the on-screen ones (current Space), front to back. At most `limit`.
std::vector<Window> onScreenWindowsFrontToBack(size_t limit);
// CGWindowIDs of all normal on-screen windows, front to back. Cheap: no
// Accessibility calls.
std::vector<CGWindowID> onScreenWindowIDs();

#endif
