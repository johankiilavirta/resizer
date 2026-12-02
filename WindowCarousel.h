// WindowCarousel.h - the "hold the modifiers, arrow to a window, Return" switcher.
//
// One card per app, front-most app first. The selection always sits in the
// middle of the strip and starts on the current window; the strip wraps
// around, so Left reaches the least recently used app. An app with several
// windows shows them as a stack; Up/Down flips through the stack.
#import <Cocoa/Cocoa.h>
#include "WindowResizer.h"

@interface WindowCarousel : NSObject

@property (nonatomic, readonly, getter=isVisible) BOOL visible;
// Called with the chosen window (Return, or a click on a card).
@property (nonatomic, copy) void (^onPick)(const Window& window);
// Show live window previews (needs Screen Recording permission; without it,
// or for windows that can't be captured, cards show a sketch instead).
@property (nonatomic) BOOL previewsEnabled;

- (void)show;
- (void)hide;
// Point in global display coordinates (top-left origin, as CGEventGetLocation).
- (BOOL)containsGlobalPoint:(CGPoint)point;

- (void)moveApp:(NSInteger)delta;     // Left = -1, Right = +1 (wraps)
- (void)moveWindow:(NSInteger)delta;  // Up = -1, Down = +1, within the app (wraps)
- (void)confirm;                      // Return

@end
