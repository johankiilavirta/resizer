// WindowCarousel.mm - non-activating strip of app cards; arrows to choose, Return to switch.
#import "WindowCarousel.h"
#import <QuartzCore/QuartzCore.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#include <algorithm>
#include <vector>
#include <crt_externs.h>

static const size_t kMaxWindows = 60;
static const NSInteger kMaxSlots = 7;        // cards visible at once (odd, so one sits in the middle)
static const CGFloat kSlotWidth = 262;
static const CGFloat kCardMaxWidth = 216;
static const CGFloat kCardMaxHeight = 144;
static const CGFloat kCaptureScale = 2;      // capture at 2x the size on the card, for Retina
static const uint64_t kPreviewRetention = 5 * NSEC_PER_SEC;
static const CGFloat kStackOffset = 13;      // how far each window behind peeks out
static const NSInteger kMaxStackBehind = 2;
static const CGFloat kUnselectedScale = 0.86;
static const CGFloat kLabelHeight = 22;
static const CGFloat kLabelGap = 10;
static const CGFloat kGroupHeight = kLabelHeight + kLabelGap + kCardMaxHeight + kStackOffset * kMaxStackBehind;
static const CGFloat kPadding = 16;
static const CGFloat kMinPanelWidth = 440;

struct CarouselWindow {
    Window window;  // window.number matches previews
    NSString *title;
    CGRect frame;   // Accessibility coordinates
    CGRect screen;  // visible area of the display it's on, same coordinates
    bool minimized;
    int mark = 0;   // 1, 2, ... in the order they were marked; 0 = not marked
};

struct CarouselApp {
    pid_t pid = 0;
    NSString *name;
    NSImage *icon;
    bool hidden = false;
    std::vector<CarouselWindow> windows;
    NSInteger selected = 0;   // window shown on top of the stack
    NSInteger offset = 0;     // slot relative to the middle, as last laid out
    NSView *view;
};

// ===============================
// Views
// ===============================
@interface CarouselGroupView : NSView
@property (nonatomic) NSInteger index;
@property (nonatomic, copy) void (^onClick)(NSInteger index);
@end

@implementation CarouselGroupView
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }

// Take clicks on the cards and labels too.
- (NSView *)hitTest:(NSPoint)point {
    return NSPointInRect([self convertPoint:point fromView:self.superview], self.bounds) ? self : nil;
}

- (void)mouseDown:(NSEvent *)event {
    if (self.onClick) self.onClick(self.index);
}
@end

static NSView *layerView(NSRect frame, NSColor *fill, NSColor *border, CGFloat borderWidth, CGFloat radius) {
    NSView *v = [[NSView alloc] initWithFrame:frame];
    v.wantsLayer = YES;
    v.layer.cornerRadius = radius;
    v.layer.backgroundColor = fill.CGColor;
    v.layer.borderColor = border.CGColor;
    v.layer.borderWidth = borderWidth;
    return v;
}

static NSTextField *label(NSString *text, NSFont *font, NSColor *color) {
    NSTextField *l = [NSTextField labelWithString:text ?: @""];
    l.font = font;
    l.textColor = color;
    l.usesSingleLineMode = YES;
    l.maximumNumberOfLines = 1;
    return l;
}

// A card is a little picture of the window's screen (its visible area, without
// menu bar and Dock), with the window drawn where it sits on it: two windows
// of one app side by side are then told apart by where they are.
static CGSize fittedCardSize(CGSize screen, CGFloat scale) {
    CGFloat aspect = (screen.width > 0 && screen.height > 0) ? screen.width / screen.height : 1.6;
    aspect = MAX(0.6, MIN(aspect, 3.0));
    CGFloat w = kCardMaxWidth, h = w / aspect;
    if (h > kCardMaxHeight) { h = kCardMaxHeight; w = h * aspect; }
    return CGSizeMake(round(w * scale), round(h * scale));
}

// Where the window goes on a card of this size, in the card's (bottom-left
// origin) coordinates. It may reach past the edges; the card clips it.
static NSRect windowRectOnCard(const CarouselWindow& w, NSSize card) {
    CGRect s = w.screen;
    if (s.size.width <= 0 || s.size.height <= 0 || w.frame.size.width <= 0 || w.frame.size.height <= 0)
        return NSMakeRect(0, 0, card.width, card.height);  // don't know where: the whole card
    CGFloat sx = card.width / s.size.width, sy = card.height / s.size.height;
    CGFloat width = MAX(round(w.frame.size.width * sx), 8), height = MAX(round(w.frame.size.height * sy), 6);
    CGFloat top = round((w.frame.origin.y - s.origin.y) * sy);
    return NSMakeRect(round((w.frame.origin.x - s.origin.x) * sx), card.height - top - height, width, height);
}

// The window as it sits on a card of this size: its capture, or a plain
// rectangle until there is one.
static NSView *windowView(const CarouselWindow& w, NSSize card, NSImage *preview) {
    NSView *v = layerView(windowRectOnCard(w, card), [NSColor colorWithWhite:0.36 alpha:1],
                          [NSColor colorWithWhite:1 alpha:0.28], 1, 3);
    v.layer.masksToBounds = YES;
    if (preview) {
        v.layer.contents = preview;
        v.layer.contentsGravity = kCAGravityResizeAspectFill;
    }
    return v;
}

// ===============================
// Carousel
// ===============================
@implementation WindowCarousel {
    NSPanel *_panel;
    std::vector<CarouselApp> _apps;
    Window _current;
    NSInteger _selectedApp;
    int _marks;  // how many windows are marked
    NSInteger _slots;
    CGFloat _panelWidth;
    NSMutableDictionary<NSNumber *, NSImage *> *_previews;
    NSUInteger _generation;  // bumped to drop captures still on their way
    NSUInteger _hides;       // previews are cleared if the panel stays closed after this hide
}

- (BOOL)isVisible {
    return _panel != nil && _panel.isVisible;
}

// Returns how many windows there are.
- (size_t)refresh {
    _apps.clear();
    _selectedApp = 0;
    _marks = 0;
    _current = frontmostWindow();

    std::vector<Window> windows = windowsFrontToBack(kMaxWindows);
    if (_current) {
        // The current window goes first, so its app is the one in the middle.
        auto it = std::find(windows.begin(), windows.end(), _current);
        if (it != windows.end()) std::rotate(windows.begin(), it, it + 1);  // keeps its number
        else windows.insert(windows.begin(), _current);
    }

    // Group by app, keeping front-to-back order for both apps and their windows.
    for (const Window& w : windows) {
        CarouselApp *app = nullptr;
        for (auto& a : _apps) {
            if (a.pid == w.pid) { app = &a; break; }
        }
        if (!app) {
            NSRunningApplication *running = runningApp(w.pid);
            CarouselApp a;
            a.pid = w.pid;
            a.name = running.localizedName ?: @"Unknown";
            a.icon = running.icon ?: [NSImage imageNamed:NSImageNameApplicationIcon];
            a.hidden = isAppHidden(w.pid);
            _apps.push_back(a);
            app = &_apps.back();
        }
        CarouselWindow cw;
        cw.window = w;
        WindowInfo info{CGRectZero, false, ""};
        getWindowInfo(w, info);
        cw.title = [NSString stringWithUTF8String:info.title.c_str()] ?: @"";
        cw.frame = info.frame;
        cw.screen = displayForWindowFrame(info.frame).visibleFrame;
        cw.minimized = info.minimized;
        app->windows.push_back(cw);
    }
    return windows.size();
}

- (void)show {
    if (self.isVisible) return;
    size_t count = [self refresh];
    if (count == 0 || (count == 1 && _current)) return;  // nothing to switch to
    ++_generation;
    [self prunePreviews];
    [self buildPanel];
    [self layoutAnimated:NO];
    [_panel orderFrontRegardless];
    if (self.onVisibilityChange) self.onVisibilityChange(YES);
    [self capturePreviews];
}

// ---- Previews ----

- (void)prunePreviews {
    if (!_previews) _previews = [NSMutableDictionary dictionary];
    NSMutableSet *alive = [NSMutableSet set];
    for (const auto& a : _apps)
        for (const auto& w : a.windows) if (w.window.number) [alive addObject:@(w.window.number)];
    for (NSNumber *key in _previews.allKeys)
        if (![alive containsObject:key]) [_previews removeObjectForKey:key];
}

// The previews are taken by this same binary started as `WindowResizer
// --previews number:width:height ...` (see previewHelper below): ScreenCaptureKit
// loads a media stack (Core Audio threads, ~4 MB, wakeups) that would otherwise
// stay in this process for good. It writes the images when it's done and exits.
- (void)capturePreviews {
    if (!CGPreflightScreenCaptureAccess()) return;  // never prompts; the service asks once at startup
    NSMutableArray *args = [NSMutableArray arrayWithObject:@"--previews"];
    for (const auto& a : _apps) {
        for (const auto& w : a.windows) {
            NSSize size = windowRectOnCard(w, fittedCardSize(w.screen.size, 1)).size;
            if (w.window.number) [args addObject:[NSString stringWithFormat:@"%u:%.0f:%.0f", w.window.number,
                                                  size.width * kCaptureScale, size.height * kCaptureScale]];
        }
    }
    NSTask *task = [[NSTask alloc] init];
    task.executableURL = NSBundle.mainBundle.executableURL;
    task.arguments = args;
    task.standardOutput = [NSPipe pipe];
    NSUInteger generation = _generation;
    __weak WindowCarousel *weakSelf = self;
    if (![task launchAndReturnError:nil]) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        // Records: window number, length, PNG.
        NSData *data = [[task.standardOutput fileHandleForReading] readDataToEndOfFile];
        for (NSUInteger at = 0; at + 8 <= data.length;) {
            uint32_t header[2];
            [data getBytes:header range:NSMakeRange(at, 8)];
            if (at + 8 + header[1] > data.length) break;
            NSImage *image = [[NSImage alloc] initWithData:[data subdataWithRange:NSMakeRange(at + 8, header[1])]];
            NSNumber *number = @(header[0]);
            at += 8 + header[1];
            if (image) dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf storePreview:image forWindow:number generation:generation]; });
        }
    });
}

- (void)storePreview:(NSImage *)preview forWindow:(NSNumber *)number generation:(NSUInteger)generation {
    if (generation != _generation) return;
    _previews[number] = preview;
    if (!self.isVisible) return;
    // The front card or one peeking out behind it may show this window.
    for (size_t i = 0; i < _apps.size(); i++) {
        for (const auto& w : _apps[i].windows) {
            if (w.window.number == number.unsignedIntValue) { [self rebuildGroup:(NSInteger)i]; break; }
        }
    }
}

- (void)hide {
    if (!_panel) return;
    [_panel orderOut:nil];
    _panel = nil;
    if (self.onVisibilityChange) self.onVisibilityChange(NO);
    for (auto& a : _apps) a.view = nil;
    // Keep the previews a few seconds for a quick reopen, then let them go.
    NSUInteger hide = ++_hides;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kPreviewRetention), dispatch_get_main_queue(), ^{
        if (hide != self->_hides || self.isVisible) return;
        ++self->_generation;  // and drop captures still on their way
        [self->_previews removeAllObjects];
    });
}

- (BOOL)containsGlobalPoint:(CGPoint)point {
    if (!self.isVisible) return NO;
    // Global (top-left) -> Cocoa (bottom-left) coordinates, both anchored at the primary display.
    CGFloat primaryHeight = [NSScreen screens].firstObject.frame.size.height;
    return NSPointInRect(NSMakePoint(point.x, primaryHeight - point.y), _panel.frame);
}

// ---- Navigation ----

- (void)moveApp:(NSInteger)delta {
    if (!self.isVisible || _apps.size() < 2) return;
    NSInteger n = (NSInteger)_apps.size();
    NSInteger old = _selectedApp;
    _selectedApp = ((_selectedApp + delta) % n + n) % n;
    [self rebuildGroup:old];
    [self rebuildGroup:_selectedApp];
    [self layoutAnimated:YES];
}

- (void)moveWindow:(NSInteger)delta {
    if (!self.isVisible || _apps.empty()) return;
    CarouselApp& app = _apps[_selectedApp];
    NSInteger n = (NSInteger)app.windows.size();
    if (n < 2) return;
    app.selected = ((app.selected + delta) % n + n) % n;
    [self rebuildGroup:_selectedApp];
}

- (void)toggleMark {
    if (!self.isVisible || _apps.empty()) return;
    CarouselApp& app = _apps[_selectedApp];
    CarouselWindow& w = app.windows[app.selected];
    if (w.mark) {
        // Close the gap, so the marks stay 1 ... n.
        for (auto& a : _apps)
            for (auto& other : a.windows) if (other.mark > w.mark) other.mark--;
        w.mark = 0;
        _marks--;
    } else {
        w.mark = ++_marks;
    }
    [self rebuildGroup:_selectedApp];
}

- (void)confirm {
    if (!self.isVisible || _apps.empty()) return;
    std::vector<Window> windows(_marks);
    for (const auto& a : _apps)
        for (const auto& w : a.windows) if (w.mark) windows[w.mark - 1] = w.window;
    if (windows.empty()) {
        const CarouselApp& app = _apps[_selectedApp];
        windows.push_back(app.windows[app.selected].window);
    }
    [self hide];
    if (windows.size() == 1 && windows[0] == _current) return;  // already in front
    if (self.onPick) self.onPick(windows);
}

// ---- Panel and layout ----

- (void)buildPanel {
    // Size the strip to the screen with the mouse.
    NSPoint mouse = [NSEvent mouseLocation];
    NSScreen *screen = [NSScreen mainScreen];
    for (NSScreen *s in [NSScreen screens]) {
        if (NSPointInRect(mouse, s.frame)) { screen = s; break; }
    }
    NSRect visible = screen.visibleFrame;

    NSInteger n = (NSInteger)_apps.size();
    NSInteger fit = (NSInteger)floor((visible.size.width * 0.94 - kPadding * 2) / kSlotWidth);
    if (fit % 2 == 0) fit--;
    fit = MAX(1, MIN(fit, kMaxSlots));
    _slots = MIN(fit, n % 2 ? n : n + 1);

    _panelWidth = MAX(kMinPanelWidth, _slots * kSlotWidth + kPadding * 2);
    CGFloat height = kPadding + kGroupHeight + kPadding;

    NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, _panelWidth, height)
                                                styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    panel.level = NSStatusWindowLevel;
    panel.opaque = NO;
    panel.backgroundColor = NSColor.clearColor;
    panel.hasShadow = YES;
    panel.hidesOnDeactivate = NO;
    panel.becomesKeyOnlyIfNeeded = YES;
    panel.releasedWhenClosed = NO;
    panel.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                               NSWindowCollectionBehaviorFullScreenAuxiliary |
                               NSWindowCollectionBehaviorTransient |
                               NSWindowCollectionBehaviorIgnoresCycle;

    // Plain solid panel, no blur.
    NSView *background = layerView(NSMakeRect(0, 0, _panelWidth, height), [NSColor colorWithWhite:0.11 alpha:0.97],
                                   [NSColor colorWithWhite:1 alpha:0.08], 1, 14);
    background.layer.masksToBounds = YES;
    panel.contentView = background;

    __weak WindowCarousel *weakSelf = self;
    for (size_t i = 0; i < _apps.size(); i++) {
        CarouselGroupView *group = [[CarouselGroupView alloc]
            initWithFrame:NSMakeRect(0, kPadding, kSlotWidth, kGroupHeight)];
        group.index = (NSInteger)i;
        group.wantsLayer = YES;
        group.hidden = YES;
        group.onClick = ^(NSInteger index) {
            WindowCarousel *carousel = weakSelf;
            if (!carousel) return;
            carousel->_selectedApp = index;
            [carousel confirm];
        };
        [background addSubview:group];
        _apps[i].view = group;
        [self rebuildGroup:(NSInteger)i];
    }

    [panel setFrameOrigin:NSMakePoint(NSMidX(visible) - _panelWidth / 2,
                                      NSMidY(visible) - height / 2 + visible.size.height * 0.1)];
    _panel = panel;
}

// The selected card always sits in the middle. Others are placed by their
// distance from it around the ring, so the strip wraps at both ends.
- (void)layoutAnimated:(BOOL)animated {
    NSInteger n = (NSInteger)_apps.size();
    NSInteger half = (_slots - 1) / 2;
    CGFloat y = kPadding;

    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
        context.duration = 0.16;
        context.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
        for (NSInteger i = 0; i < n; i++) {
            CarouselApp& app = self->_apps[i];
            NSInteger d = ((i - self->_selectedApp) % n + n) % n;
            if (d > n / 2) d -= n;

            NSView *v = app.view;
            bool inView = labs(d) <= half;
            NSPoint origin = NSMakePoint(round(self->_panelWidth / 2 + d * kSlotWidth - kSlotWidth / 2), y);
            CGFloat alpha = d == 0 ? 1.0 : (labs(d) == half && n > self->_slots ? 0.35 : 0.8);
            // Cards that wrap around or come into view jump instead of sliding across.
            bool jump = !animated || v.hidden || labs(d - app.offset) > 1;
            app.offset = d;

            if (!inView) {
                v.hidden = YES;
            } else if (jump) {
                [v setFrameOrigin:origin];
                v.alphaValue = alpha;
                v.hidden = NO;
            } else {
                v.animator.frameOrigin = origin;
                v.animator.alphaValue = alpha;
            }
        }
    }];
}

- (void)rebuildGroup:(NSInteger)index {
    CarouselApp& app = _apps[index];
    NSView *group = app.view;
    if (!group) return;
    for (NSView *sub in [group.subviews copy]) [sub removeFromSuperview];

    bool selected = index == _selectedApp;
    const CarouselWindow& front = app.windows[app.selected];
    CGSize size = fittedCardSize(front.screen.size, selected ? 1.0 : kUnselectedScale);
    NSInteger behind = MIN((NSInteger)app.windows.size() - 1, kMaxStackBehind);

    // Stack: the next windows (in Down order) peek out up and to the left of
    // the front one, each showing its own preview, dimmer the further back.
    CGFloat frontX = round((kSlotWidth - size.width - behind * kStackOffset) / 2 + behind * kStackOffset);
    CGFloat frontY = kLabelHeight + kLabelGap;
    NSInteger count = (NSInteger)app.windows.size();
    for (NSInteger k = behind; k >= 1; k--) {
        const CarouselWindow& w = app.windows[(app.selected + k) % count];
        NSRect r = NSMakeRect(frontX - k * kStackOffset, frontY + k * kStackOffset, size.width, size.height);
        NSView *back = layerView(r, [NSColor colorWithWhite:0.20 - 0.03 * k alpha:1],
                                 w.mark ? NSColor.systemYellowColor : [NSColor colorWithWhite:1 alpha:0.45 - 0.1 * k],
                                 w.mark ? 2 : 1, 8);
        back.layer.masksToBounds = YES;
        [back addSubview:windowView(w, back.bounds.size, _previews[@(w.window.number)])];
        [back addSubview:layerView(back.bounds, [NSColor colorWithWhite:0 alpha:0.25 + 0.15 * k], NSColor.clearColor, 0, 0)];
        [group addSubview:back];
    }

    // Shadow under the front card so it lifts off the stack.
    if (behind > 0) {
        NSView *shadow = layerView(NSMakeRect(frontX, frontY, size.width, size.height), NSColor.blackColor, NSColor.clearColor, 0, 8);
        shadow.layer.shadowColor = NSColor.blackColor.CGColor;
        shadow.layer.shadowOpacity = 0.7;
        shadow.layer.shadowRadius = 6;
        shadow.layer.shadowOffset = CGSizeMake(-2, 2);
        [group addSubview:shadow];
    }

    // Marked: a yellow border, in place of the selection's.
    NSColor *border = front.mark ? NSColor.systemYellowColor
                    : selected ? NSColor.controlAccentColor : [NSColor colorWithWhite:1 alpha:0.18];
    NSView *card = layerView(NSMakeRect(frontX, frontY, size.width, size.height),
                             [NSColor colorWithWhite:selected ? 0.19 : 0.15 alpha:1],
                             border, front.mark ? 3 : selected ? 2.5 : 1, 8);
    [group addSubview:card];
    [self fillCard:card preview:_previews[@(front.window.number)] app:app window:front selected:selected];

    // Window title under the card (app name if the window has none).
    NSTextField *title = label(front.title.length ? front.title : app.name,
                               [NSFont systemFontOfSize:12.5 weight:selected ? NSFontWeightSemibold : NSFontWeightRegular],
                               selected ? NSColor.labelColor : NSColor.secondaryLabelColor);
    title.alignment = NSTextAlignmentCenter;
    title.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [title sizeToFit];
    CGFloat titleHeight = title.frame.size.height;
    title.frame = NSMakeRect(8, round((kLabelHeight - titleHeight) / 2), kSlotWidth - 16, titleHeight);
    [group addSubview:title];
}

static NSString *cardStatus(const CarouselApp& app, const CarouselWindow& w) {
    NSString *status = nil;
    if (app.hidden) status = @"Hidden";
    else if (w.minimized) status = @"Minimized";
    if (app.windows.size() > 1) {
        NSString *count = [NSString stringWithFormat:@"%ld of %lu", (long)app.selected + 1, (unsigned long)app.windows.size()];
        status = status ? [NSString stringWithFormat:@"%@ · %@", status, count] : count;
    }
    return status;
}

// The window on its screen: its capture, or without one a plain rectangle with
// the app name in it. The app icon top left and the status pill top right.
- (void)fillCard:(NSView *)card preview:(NSImage *)preview app:(const CarouselApp&)app
          window:(const CarouselWindow&)w selected:(bool)selected {
    CGFloat width = card.frame.size.width, height = card.frame.size.height;
    bool stale = app.hidden || w.minimized;
    card.layer.masksToBounds = YES;  // the window may reach past the screen's edges
    NSView *window = windowView(w, card.frame.size, preview);
    [card addSubview:window];
    if (!preview) {
        NSTextField *name = label(app.name, [NSFont systemFontOfSize:12 weight:NSFontWeightMedium],
                                  stale ? NSColor.tertiaryLabelColor : NSColor.secondaryLabelColor);
        name.alignment = NSTextAlignmentCenter;
        name.lineBreakMode = NSLineBreakByTruncatingTail;
        [name sizeToFit];
        NSRect shown = NSIntersectionRect(window.frame, card.bounds);  // centred on the part on screen
        CGFloat h = name.frame.size.height;
        name.frame = NSMakeRect(NSMinX(shown) + 4, round(NSMidY(shown) - h / 2), MAX(NSWidth(shown) - 8, 0), h);
        [card addSubview:name];
    } else if (stale) {
        // An older capture: dim it a little.
        [window addSubview:layerView(window.bounds, [NSColor colorWithWhite:0 alpha:0.3], NSColor.clearColor, 0, 0)];
    }

    CGFloat iconSize = selected ? 26 : 22;
    NSImageView *icon = [NSImageView imageViewWithImage:app.icon];
    icon.imageScaling = NSImageScaleProportionallyUpOrDown;
    icon.frame = NSMakeRect(5, height - iconSize - 5, iconSize, iconSize);
    NSShadow *shadow = [[NSShadow alloc] init];  // so it reads on any window content
    shadow.shadowColor = [NSColor colorWithWhite:0 alpha:0.6];
    shadow.shadowBlurRadius = 3;
    shadow.shadowOffset = NSMakeSize(0, -1);
    icon.shadow = shadow;
    [card addSubview:icon];

    if (NSString *status = cardStatus(app, w)) {
        NSTextField *s = label(status, [NSFont systemFontOfSize:9.5 weight:NSFontWeightSemibold], NSColor.whiteColor);
        [s sizeToFit];
        CGFloat pillWidth = s.frame.size.width + 12;
        NSView *pill = layerView(NSMakeRect(width - pillWidth - 6, height - 21, pillWidth, 15),
                                 [NSColor colorWithWhite:0 alpha:0.62], NSColor.clearColor, 0, 7.5);
        s.frame = NSMakeRect(6, 1, s.frame.size.width, 13);
        [pill addSubview:s];
        [card addSubview:pill];
    }
}

@end

// ===============================
// Preview helper process
// ===============================
// Runs before main when this binary is started with --previews (by
// capturePreviews), so the app itself never starts in that process.
__attribute__((constructor)) static void previewHelper() {
    if (*_NSGetArgc() < 2 || strcmp((*_NSGetArgv())[1], "--previews") != 0) return;
    if (@available(macOS 14.0, *)) {
        // Connects to the window server, which main would have done: without it
        // SCContentFilter aborts (CGS_REQUIRE_INIT).
        [NSApplication sharedApplication];
        NSMutableDictionary<NSNumber *, NSValue *> *wanted = [NSMutableDictionary dictionary];
        for (int i = 2; i < *_NSGetArgc(); i++) {
            unsigned number = 0;
            double width = 0, height = 0;
            if (sscanf((*_NSGetArgv())[i], "%u:%lf:%lf", &number, &width, &height) == 3) wanted[@(number)] = @(NSMakeSize(width, height));
        }
        dispatch_group_t group = dispatch_group_create();
        if (wanted.count) dispatch_group_enter(group);
        if (wanted.count) [SCShareableContent getShareableContentExcludingDesktopWindows:YES onScreenWindowsOnly:NO
                                                     completionHandler:^(SCShareableContent *content, NSError *) {
            for (SCWindow *window in content.windows) {
                NSValue *size = wanted[@(window.windowID)];
                if (!size) continue;
                SCStreamConfiguration *config = [[SCStreamConfiguration alloc] init];
                config.width = (size_t)size.sizeValue.width;
                config.height = (size_t)size.sizeValue.height;
                config.showsCursor = NO;
                config.scalesToFit = YES;
                config.preservesAspectRatio = YES;
                config.ignoreShadowsSingleWindow = YES;
                dispatch_group_enter(group);
                [SCScreenshotManager captureImageWithFilter:[[SCContentFilter alloc] initWithDesktopIndependentWindow:window]
                                              configuration:config completionHandler:^(CGImageRef image, NSError *) {
                    // e.g. minimized: no picture; the app keeps the last one, if any
                    NSData *png = image ? [[[NSBitmapImageRep alloc] initWithCGImage:image] representationUsingType:NSBitmapImageFileTypePNG properties:@{}] : nil;
                    if (png) @synchronized(group) {
                        uint32_t header[2] = {window.windowID, (uint32_t)png.length};
                        fwrite(header, sizeof header, 1, stdout);
                        fwrite(png.bytes, 1, png.length, stdout);
                    }
                    dispatch_group_leave(group);
                }];
            }
            dispatch_group_leave(group);
        }];
        dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
    }
    fflush(stdout);
    exit(0);
}
