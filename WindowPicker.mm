// WindowPicker.mm - non-activating overlay listing windows, numbered 1-9.
#import "WindowPicker.h"
#include <vector>

static const NSInteger kMaxNumbered = 9;
static const CGFloat kWidth = 480;
static const CGFloat kRowHeight = 40;
static const CGFloat kPadding = 8;
static const CGFloat kFooterHeight = 26;

struct PickerEntry {
    Window window;
    NSString *appName;
    NSString *title;
    NSImage *icon;
};

static PickerEntry makeEntry(const Window& w) {
    PickerEntry e;
    e.window = w;
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:w.pid];
    e.appName = app.localizedName ?: @"Unknown";
    e.icon = app.icon;
    e.title = [NSString stringWithUTF8String:windowTitle(w).c_str()] ?: @"";
    return e;
}

// ===============================
// Row view (clickable)
// ===============================
@interface PickerRowView : NSView
@property (nonatomic) NSInteger number;  // 0 = the current window (not selectable)
@property (nonatomic, copy) void (^onClick)(NSInteger number);
@end

@implementation PickerRowView
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }

// Take clicks on the labels and icon too.
- (NSView *)hitTest:(NSPoint)point {
    return NSPointInRect([self convertPoint:point fromView:self.superview], self.bounds) ? self : nil;
}

- (void)mouseDown:(NSEvent *)event {
    if (self.number > 0 && self.onClick) self.onClick(self.number);
}
@end

// ===============================
// Picker
// ===============================
@implementation WindowPicker {
    NSPanel *_panel;
    bool _hasCurrent;
    PickerEntry _current;
    std::vector<PickerEntry> _entries;  // _entries[0] is number 1
}

- (BOOL)isVisible {
    return _panel != nil && _panel.isVisible;
}

- (void)refresh {
    _entries.clear();
    Window current = frontmostWindow();
    _hasCurrent = (bool)current;
    if (_hasCurrent) _current = makeEntry(current);

    for (const Window& w : windowsFrontToBack(kMaxNumbered + 1)) {
        if (_hasCurrent && w == current) continue;
        if ((NSInteger)_entries.size() >= kMaxNumbered) break;
        _entries.push_back(makeEntry(w));
    }
}

- (Window)windowForNumber:(NSInteger)number {
    if (!self.isVisible) [self refresh];
    if (number < 1 || number > (NSInteger)_entries.size()) return Window();
    return _entries[number - 1].window;
}

- (void)show {
    if (self.isVisible) return;
    [self refresh];
    if (_entries.empty()) return;  // nothing to switch to
    [self buildPanel];
    [_panel orderFrontRegardless];
}

- (void)hide {
    [_panel orderOut:nil];
    _panel = nil;
}

- (BOOL)containsGlobalPoint:(CGPoint)point {
    if (!self.isVisible) return NO;
    // Global (top-left) -> Cocoa (bottom-left) coordinates, both anchored at the primary display.
    CGFloat primaryHeight = [NSScreen screens].firstObject.frame.size.height;
    return NSPointInRect(NSMakePoint(point.x, primaryHeight - point.y), _panel.frame);
}

- (void)buildPanel {
    NSInteger rows = (NSInteger)_entries.size() + (_hasCurrent ? 1 : 0);
    CGFloat height = kPadding * 2 + rows * kRowHeight + kFooterHeight;

    NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, kWidth, height)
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

    NSVisualEffectView *background = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, kWidth, height)];
    background.material = NSVisualEffectMaterialHUDWindow;
    background.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    background.state = NSVisualEffectStateActive;
    background.wantsLayer = YES;
    background.layer.cornerRadius = 12;
    background.layer.masksToBounds = YES;
    panel.contentView = background;

    NSTextField *hint = [NSTextField labelWithString:@"1–9 to switch   ·   Esc or ⌃⌥ to close"];
    hint.font = [NSFont systemFontOfSize:11];
    hint.textColor = NSColor.tertiaryLabelColor;
    hint.alignment = NSTextAlignmentCenter;
    hint.frame = NSMakeRect(kPadding, kPadding, kWidth - kPadding * 2, 16);
    [background addSubview:hint];

    CGFloat y = height - kPadding - kRowHeight;
    NSRect rowFrame = NSMakeRect(kPadding, y, kWidth - kPadding * 2, kRowHeight);
    if (_hasCurrent) {
        [background addSubview:[self rowForEntry:_current number:0 frame:rowFrame]];
        rowFrame.origin.y -= kRowHeight;
    }
    for (size_t i = 0; i < _entries.size(); i++) {
        [background addSubview:[self rowForEntry:_entries[i] number:(NSInteger)i + 1 frame:rowFrame]];
        rowFrame.origin.y -= kRowHeight;
    }

    // Centered on the screen with the mouse, slightly above the middle.
    NSPoint mouse = [NSEvent mouseLocation];
    NSScreen *screen = [NSScreen mainScreen];
    for (NSScreen *s in [NSScreen screens]) {
        if (NSPointInRect(mouse, s.frame)) { screen = s; break; }
    }
    NSRect visible = screen.visibleFrame;
    [panel setFrameOrigin:NSMakePoint(NSMidX(visible) - kWidth / 2,
                                      NSMidY(visible) - height / 2 + visible.size.height * 0.1)];
    _panel = panel;
}

- (NSView *)rowForEntry:(const PickerEntry&)entry number:(NSInteger)number frame:(NSRect)frame {
    PickerRowView *row = [[PickerRowView alloc] initWithFrame:frame];
    row.number = number;
    __weak WindowPicker *weakSelf = self;
    row.onClick = ^(NSInteger n) {
        WindowPicker *picker = weakSelf;
        if (!picker) return;
        Window w = [picker windowForNumber:n];
        [picker hide];
        if (w && picker.onPick) picker.onPick(w);
    };

    CGFloat h = frame.size.height;

    NSTextField *badge = [NSTextField labelWithString:number > 0 ? [NSString stringWithFormat:@"%ld", (long)number] : @"•"];
    badge.font = [NSFont monospacedDigitSystemFontOfSize:15 weight:NSFontWeightSemibold];
    badge.alignment = NSTextAlignmentCenter;
    badge.textColor = number > 0 ? NSColor.labelColor : NSColor.tertiaryLabelColor;
    badge.frame = NSMakeRect(2, (h - 20) / 2, 26, 20);
    [row addSubview:badge];

    NSImage *icon = entry.icon ?: [NSImage imageNamed:NSImageNameApplicationIcon];
    NSImageView *iconView = [NSImageView imageViewWithImage:icon];
    iconView.imageScaling = NSImageScaleProportionallyUpOrDown;
    iconView.frame = NSMakeRect(34, (h - 26) / 2, 26, 26);
    [row addSubview:iconView];

    NSMutableAttributedString *text = [[NSMutableAttributedString alloc]
        initWithString:entry.appName
            attributes:@{NSFontAttributeName: [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold],
                         NSForegroundColorAttributeName: NSColor.labelColor}];
    NSDictionary *secondary = @{NSFontAttributeName: [NSFont systemFontOfSize:13],
                                NSForegroundColorAttributeName: NSColor.secondaryLabelColor};
    if (entry.title.length && ![entry.title isEqualToString:entry.appName]) {
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:[@"   " stringByAppendingString:entry.title]
                                                                     attributes:secondary]];
    }
    if (number == 0) {
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:@"   current" attributes:secondary]];
    }

    NSTextField *label = [NSTextField labelWithAttributedString:text];
    label.lineBreakMode = NSLineBreakByTruncatingTail;
    label.usesSingleLineMode = YES;
    label.maximumNumberOfLines = 1;
    label.frame = NSMakeRect(70, (h - 18) / 2, frame.size.width - 78, 18);
    [row addSubview:label];

    if (number == 0) row.alphaValue = 0.55;
    return row;
}

@end
