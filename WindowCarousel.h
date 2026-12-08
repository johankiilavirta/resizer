// WindowCarousel.h - the "hold the modifiers, arrow to a window, Return" switcher.
//
// One card per app, front-most app first. The selection always sits in the
// middle of the strip and starts on the current window; the strip wraps
// around, so Left reaches the least recently used app. An app with several
// windows shows them as a stack; Up/Down flips through the stack. Space marks
// windows (any number, several of one app too); Return then brings up all the
// marked ones instead of the selected one.
#import <Cocoa/Cocoa.h>
#include <vector>
#include "WindowResizer.h"

@interface WindowCarousel : NSObject

@property (nonatomic, readonly, getter=isVisible) BOOL visible;
// Called with the chosen windows (Return, or a click on a card): the marked
// ones in the order they were marked, else just the selected one.
@property (nonatomic, copy) void (^onPick)(const std::vector<Window>& windows);
// Called when the panel opens (YES) and closes (NO).
@property (nonatomic, copy) void (^onVisibilityChange)(BOOL visible);

- (void)show;
- (void)hide;
// Point in global display coordinates (top-left origin, as CGEventGetLocation).
- (BOOL)containsGlobalPoint:(CGPoint)point;

- (void)moveApp:(NSInteger)delta;     // Left = -1, Right = +1 (wraps)
- (void)moveWindow:(NSInteger)delta;  // Up = -1, Down = +1, within the app (wraps)
- (void)toggleMark;                   // Space: mark or unmark the selected window
- (void)confirm;                      // Return

@end
