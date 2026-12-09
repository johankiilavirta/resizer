#import "WindowCarousel.h"
#import "WindowResizerService.h"
#import <QuartzCore/QuartzCore.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#include <algorithm>
#include <vector>

static constexpr size_t kMaxWindows = 60;
static constexpr NSInteger kMaxSlots = 7;
static constexpr CGFloat kSlotWidth = 262;
static constexpr CGFloat kCardMaxWidth = 216;
static constexpr CGFloat kCardMaxHeight = 144;
static constexpr CGFloat kCaptureScale = 2;
static constexpr uint64_t kPreviewRetentionNs = 5 * NSEC_PER_SEC;
static constexpr CGFloat kStackOffset = 13;
static constexpr NSInteger kMaxStackBehind = 2;
static constexpr CGFloat kUnselectedScale = 0.86;
static constexpr CGFloat kLabelHeight = 22;
static constexpr CGFloat kLabelGap = 10;
static constexpr CGFloat kGroupHeight = kLabelHeight + kLabelGap + kCardMaxHeight + kStackOffset * kMaxStackBehind;
static constexpr CGFloat kPadding = 16;
static constexpr CGFloat kMinPanelWidth = 440;

struct CarouselWindow {
    Window window;
    NSString *title;
    CGRect frame;
    CGRect screen;
    bool minimized = false;
    int mark = 0;
};

struct CarouselApp {
    pid_t pid = 0;
    NSString *name;
    NSImage *icon;
    bool hidden = false;
    std::vector<CarouselWindow> windows;
    NSInteger selected = 0;
    NSInteger offset = 0;
    NSView *view;
};

@interface CarouselGroupView : NSView
@property (nonatomic) NSInteger index;
@property (nonatomic, copy) void (^onClick)(NSInteger index);
@end

@implementation CarouselGroupView
- (BOOL)acceptsFirstMouse:(NSEvent *)event {
    (void)event;
    return YES;
}

- (NSView *)hitTest:(NSPoint)point {
    return NSPointInRect([self convertPoint:point fromView:self.superview], self.bounds) ? self : nil;
}

- (void)mouseDown:(NSEvent *)event {
    (void)event;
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

static CGSize fittedCardSize(CGSize screen, CGFloat scale) {
    CGFloat aspect = (screen.width > 0 && screen.height > 0) ? screen.width / screen.height : 1.6;
    aspect = MAX(0.6, MIN(aspect, 3.0));
    CGFloat w = kCardMaxWidth;
    CGFloat h = w / aspect;
    if (h > kCardMaxHeight) {
        h = kCardMaxHeight;
        w = h * aspect;
    }
    return CGSizeMake(round(w * scale), round(h * scale));
}

static NSRect windowRectOnCard(const CarouselWindow& w, NSSize card) {
    CGRect s = w.screen;
    if (s.size.width <= 0 || s.size.height <= 0 || w.frame.size.width <= 0 || w.frame.size.height <= 0) {
        return NSMakeRect(0, 0, card.width, card.height);
    }
    CGFloat sx = card.width / s.size.width;
    CGFloat sy = card.height / s.size.height;
    CGFloat width = MAX(round(w.frame.size.width * sx), 8);
    CGFloat height = MAX(round(w.frame.size.height * sy), 6);
    CGFloat top = round((w.frame.origin.y - s.origin.y) * sy);
    return NSMakeRect(round((w.frame.origin.x - s.origin.x) * sx), card.height - top - height, width, height);
}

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

@implementation WindowCarousel {
    NSPanel *_panel;
    std::vector<CarouselApp> _apps;
    Window _current;
    NSInteger _selectedApp;
    int _marks;
    NSInteger _slots;
    CGFloat _panelWidth;
    NSMutableDictionary<NSNumber *, NSImage *> *_previews;
    NSUInteger _generation;
    NSUInteger _hides;
}

- (BOOL)isVisible {
    return _panel != nil && _panel.isVisible;
}

- (size_t)refresh {
    _apps.clear();
    _selectedApp = 0;
    _marks = 0;
    _current = frontmostWindow();

    std::vector<Window> windows = windowsFrontToBack(kMaxWindows);
    if (_current) {
        auto it = std::find(windows.begin(), windows.end(), _current);
        if (it != windows.end()) {
            std::rotate(windows.begin(), it, it + 1);
        } else {
            windows.insert(windows.begin(), _current);
        }
    }

    for (const Window& w : windows) {
        CarouselApp *app = nullptr;
        for (auto& a : _apps) {
            if (a.pid == w.pid) {
                app = &a;
                break;
            }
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

        WindowInfo info{CGRectZero, false, ""};
        getWindowInfo(w, info);

        CarouselWindow cw;
        cw.window = w;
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
    if (count == 0 || (count == 1 && _current)) return;
    ++_generation;
    [self prunePreviews];
    [self buildPanel];
    if (!_panel) return;
    [self layoutAnimated:NO];
    [_panel orderFrontRegardless];
    if (self.onVisibilityChange) self.onVisibilityChange(YES);
    [self capturePreviews];
}

- (void)prunePreviews {
    if (!_previews) _previews = [NSMutableDictionary dictionary];
    NSMutableSet *alive = [NSMutableSet set];
    for (const auto& a : _apps) {
        for (const auto& w : a.windows) {
            if (w.window.number) [alive addObject:@(w.window.number)];
        }
    }
    for (NSNumber *key in _previews.allKeys) {
        if (![alive containsObject:key]) [_previews removeObjectForKey:key];
    }
}

// Run ScreenCaptureKit in a short-lived child process so its media/CoreAudio threads
// and memory do not remain resident in the background app.
- (void)capturePreviews {
    if (!CGPreflightScreenCaptureAccess()) return;
    NSMutableArray *args = [NSMutableArray arrayWithObject:@"--previews"];
    for (const auto& a : _apps) {
        for (const auto& w : a.windows) {
            if (!w.window.number) continue;
            NSSize size = windowRectOnCard(w, fittedCardSize(w.screen.size, 1)).size;
            [args addObject:[NSString stringWithFormat:@"%u:%.0f:%.0f",
                             w.window.number, size.width * kCaptureScale, size.height * kCaptureScale]];
        }
    }

    if (args.count <= 1) return;

    NSTask *task = [[NSTask alloc] init];
    task.executableURL = NSBundle.mainBundle.executableURL;
    task.arguments = args;
    task.standardOutput = [NSPipe pipe];
    NSUInteger generation = _generation;
    __weak WindowCarousel *weakSelf = self;
    if (![task launchAndReturnError:nil]) return;

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSData *data = [[task.standardOutput fileHandleForReading] readDataToEndOfFile];
        [task waitUntilExit];
        for (NSUInteger at = 0; at + 8 <= data.length;) {
            uint32_t header[2];
            [data getBytes:header range:NSMakeRange(at, 8)];
            if (at + 8 + header[1] > data.length) break;
            NSImage *image = [[NSImage alloc] initWithData:[data subdataWithRange:NSMakeRange(at + 8, header[1])]];
            NSNumber *number = @(header[0]);
            at += 8 + header[1];
            if (image) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [weakSelf storePreview:image forWindow:number generation:generation];
                });
            }
        }
    });
}

- (void)storePreview:(NSImage *)preview forWindow:(NSNumber *)number generation:(NSUInteger)generation {
    if (generation != _generation) return;
    _previews[number] = preview;
    if (!self.isVisible) return;
    for (size_t i = 0; i < _apps.size(); i++) {
        for (const auto& w : _apps[i].windows) {
            if (w.window.number == number.unsignedIntValue) {
                [self rebuildGroup:(NSInteger)i];
                break;
            }
        }
    }
}

- (void)hide {
    if (!_panel) return;
    [_panel orderOut:nil];
    _panel = nil;
    if (self.onVisibilityChange) self.onVisibilityChange(NO);
    for (auto& a : _apps) a.view = nil;

    NSUInteger hide = ++_hides;
    __weak WindowCarousel *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kPreviewRetentionNs), dispatch_get_main_queue(), ^{
        WindowCarousel *strongSelf = weakSelf;
        if (!strongSelf || hide != strongSelf->_hides || strongSelf.isVisible) return;
        ++strongSelf->_generation;
        [strongSelf->_previews removeAllObjects];
    });
}

- (BOOL)containsGlobalPoint:(CGPoint)point {
    if (!self.isVisible) return NO;
    CGFloat primaryHeight = [NSScreen screens].firstObject.frame.size.height;
    return NSPointInRect(NSMakePoint(point.x, primaryHeight - point.y), _panel.frame);
}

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
        for (auto& a : _apps) {
            for (auto& other : a.windows) {
                if (other.mark > w.mark) other.mark--;
            }
        }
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
    for (const auto& a : _apps) {
        for (const auto& w : a.windows) {
            if (w.mark) windows[w.mark - 1] = w.window;
        }
    }
    if (windows.empty()) {
        const CarouselApp& app = _apps[_selectedApp];
        windows.push_back(app.windows[app.selected].window);
    }
    [self hide];
    if (windows.size() == 1 && windows[0] == _current) return;
    if (self.onPick) self.onPick(windows);
}

- (void)buildPanel {
    NSPoint mouse = [NSEvent mouseLocation];
    NSScreen *screen = [NSScreen mainScreen];
    for (NSScreen *s in [NSScreen screens]) {
        if (NSPointInRect(mouse, s.frame)) {
            screen = s;
            break;
        }
    }
    if (!screen) return;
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

    if (behind > 0) {
        NSView *shadow = layerView(NSMakeRect(frontX, frontY, size.width, size.height), NSColor.blackColor, NSColor.clearColor, 0, 8);
        shadow.layer.shadowColor = NSColor.blackColor.CGColor;
        shadow.layer.shadowOpacity = 0.7;
        shadow.layer.shadowRadius = 6;
        shadow.layer.shadowOffset = CGSizeMake(-2, 2);
        [group addSubview:shadow];
    }

    NSColor *border = front.mark ? NSColor.systemYellowColor
                    : selected ? NSColor.controlAccentColor : [NSColor colorWithWhite:1 alpha:0.18];
    NSView *card = layerView(NSMakeRect(frontX, frontY, size.width, size.height),
                             [NSColor colorWithWhite:selected ? 0.19 : 0.15 alpha:1],
                             border, front.mark ? 3 : selected ? 2.5 : 1, 8);
    [group addSubview:card];
    [self fillCard:card preview:_previews[@(front.window.number)] app:app window:front selected:selected];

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
    if (app.hidden) {
        status = @"Hidden";
    } else if (w.minimized) {
        status = @"Minimized";
    }
    if (app.windows.size() > 1) {
        NSString *count = [NSString stringWithFormat:@"%ld of %lu", (long)app.selected + 1, (unsigned long)app.windows.size()];
        status = status ? [NSString stringWithFormat:@"%@ · %@", status, count] : count;
    }
    return status;
}

- (void)fillCard:(NSView *)card preview:(NSImage *)preview app:(const CarouselApp&)app
          window:(const CarouselWindow&)w selected:(bool)selected {
    CGFloat width = card.frame.size.width;
    CGFloat height = card.frame.size.height;
    bool stale = app.hidden || w.minimized;
    card.layer.masksToBounds = YES;

    NSView *window = windowView(w, card.frame.size, preview);
    [card addSubview:window];

    if (!preview) {
        NSTextField *name = label(app.name, [NSFont systemFontOfSize:12 weight:NSFontWeightMedium],
                                  stale ? NSColor.tertiaryLabelColor : NSColor.secondaryLabelColor);
        name.alignment = NSTextAlignmentCenter;
        name.lineBreakMode = NSLineBreakByTruncatingTail;
        [name sizeToFit];
        NSRect shown = NSIntersectionRect(window.frame, card.bounds);
        CGFloat h = name.frame.size.height;
        name.frame = NSMakeRect(NSMinX(shown) + 4, round(NSMidY(shown) - h / 2), MAX(NSWidth(shown) - 8, 0), h);
        [card addSubview:name];
    } else if (stale) {
        [window addSubview:layerView(window.bounds, [NSColor colorWithWhite:0 alpha:0.3], NSColor.clearColor, 0, 0)];
    }

    CGFloat iconSize = selected ? 26 : 22;
    NSImageView *icon = [NSImageView imageViewWithImage:app.icon];
    icon.imageScaling = NSImageScaleProportionallyUpOrDown;
    icon.frame = NSMakeRect(5, height - iconSize - 5, iconSize, iconSize);
    NSShadow *shadow = [[NSShadow alloc] init];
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

static NSData *encodePNG(CGImageRef image) {
    if (!image) return nil;
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:image];
    return [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
}

void WindowResizerRunPreviewHelper(int argc, const char *const *argv) {
    @autoreleasepool {
        if (@available(macOS 14.0, *)) {
            // Establish a window server connection; SCContentFilter aborts with CGS_REQUIRE_INIT without it.
            [NSApplication sharedApplication];

            NSMutableDictionary<NSNumber *, NSValue *> *wanted = [NSMutableDictionary dictionary];
            for (int i = 2; i < argc; i++) {
                unsigned number = 0;
                double width = 0;
                double height = 0;
                if (sscanf(argv[i], "%u:%lf:%lf", &number, &width, &height) == 3 && width >= 1 && height >= 1) {
                    wanted[@(number)] = @(NSMakeSize(width, height));
                }
            }

            if (wanted.count > 0) {
                dispatch_group_t group = dispatch_group_create();
                dispatch_group_enter(group);
                [SCShareableContent getShareableContentExcludingDesktopWindows:YES
                                                           onScreenWindowsOnly:NO
                                                             completionHandler:^(SCShareableContent *content, NSError *error) {
                    (void)error;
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
                        SCContentFilter *filter = [[SCContentFilter alloc] initWithDesktopIndependentWindow:window];
                        [SCScreenshotManager captureImageWithFilter:filter
                                                      configuration:config
                                                  completionHandler:^(CGImageRef image, NSError *captureError) {
                            (void)captureError;
                            NSData *png = encodePNG(image);
                            if (png) {
                                @synchronized(group) {
                                    uint32_t header[2] = {window.windowID, (uint32_t)png.length};
                                    fwrite(header, sizeof header, 1, stdout);
                                    fwrite(png.bytes, 1, png.length, stdout);
                                }
                            }
                            dispatch_group_leave(group);
                        }];
                    }
                    dispatch_group_leave(group);
                }];
                dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
            }
        }
        fflush(stdout);
    }
}
