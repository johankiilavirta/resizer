// WindowPicker.h - the "hold the modifiers, press 1-9" window switcher panel.
#import <Cocoa/Cocoa.h>
#include "WindowResizer.h"

@interface WindowPicker : NSObject

@property (nonatomic, readonly, getter=isVisible) BOOL visible;
// Called when a row is clicked.
@property (nonatomic, copy) void (^onPick)(const Window& window);

- (void)show;
- (void)hide;
// Point in global display coordinates (top-left origin, as CGEventGetLocation).
- (BOOL)containsGlobalPoint:(CGPoint)point;
// The window shown as number 1-9. Uses the list on screen if the panel is
// visible, otherwise builds it fresh (quick press without waiting for the panel).
- (Window)windowForNumber:(NSInteger)number;

@end
