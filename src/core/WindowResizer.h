#ifndef WINDOW_RESIZER_H
#define WINDOW_RESIZER_H

#include <ApplicationServices/ApplicationServices.h>
#include <dispatch/dispatch.h>
#include <string>
#include <utility>
#include <vector>

class AXRef {
public:
    AXRef() : ref_(nullptr) {}
    static AXRef adopt(AXUIElementRef r) { AXRef a; a.ref_ = r; return a; }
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
    CGWindowID number = 0;

    explicit operator bool() const { return (bool)element && pid > 0; }
    bool operator==(const Window& o) const { return element == o.element; }
    bool operator!=(const Window& o) const { return !(*this == o); }
};

struct WindowState {
    Window window;
    CGRect frame;
    bool appHidden;
    bool minimized;
};

struct WindowInfo {
    CGRect frame;
    bool minimized;
    std::string title;
};

struct DisplayInfo {
    std::string uuid;
    CGRect visibleFrame;
};

enum class Placement { Left, Right, Top, Bottom, Full };

template <class F> void inParallel(size_t n, F f) {
    dispatch_apply(n, DISPATCH_APPLY_AUTO, ^(size_t i) { @autoreleasepool { f(i); } });
}

CGRect flipY(CGRect r, CGFloat primaryScreenHeight);
CGRect placementFrame(CGRect visible, Placement p);
bool isFramePlaced(CGRect frame, CGRect visible, Placement p);
bool doesFrameFillScreen(CGRect frame, CGRect visible);

#ifdef __OBJC__
@class NSRunningApplication;
NSRunningApplication *runningApp(pid_t pid);
#endif

Window focusedWindowOfApp(pid_t pid);
Window windowFromElement(AXUIElementRef element);
Window frontmostWindow();

bool isWindowAlive(const Window& w);
bool getWindowInfo(const Window& w, WindowInfo& out);
bool getWindowFrame(const Window& w, CGRect& out);
bool setWindowFrame(const Window& w, CGRect frame);
void raiseWindow(const Window& w);
bool isWindowMinimized(const Window& w);
bool minimizeWindow(const Window& w);
void focusWindow(const Window& w);

bool placeWindow(const Window& w, Placement p);
bool windowIsPlaced(const Window& w, Placement p);
bool windowFillsScreen(const Window& w);

bool getWindowState(const Window& w, WindowState& out);
size_t restoreWindowStates(const std::vector<WindowState>& states);

bool isAppHidden(pid_t pid);
bool hideApp(pid_t pid);
bool unhideApp(pid_t pid);

std::vector<DisplayInfo> displays();
DisplayInfo displayForWindowFrame(CGRect axFrame);

CGWindowID windowNumber(const Window& w);
bool bringToFront(const Window& w);
bool waitUntilOnTop(const Window& w);
std::vector<Window> windowsFrontToBack(size_t limit);
std::vector<Window> windowsOfApp(pid_t pid);
std::vector<Window> onScreenWindowsFrontToBack(size_t limit);
std::vector<CGWindowID> onScreenWindowIDs();

#endif
