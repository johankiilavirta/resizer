#pragma once

#import <Cocoa/Cocoa.h>
#include <vector>
#include "WindowResizer.h"

@interface WindowCarousel : NSObject

@property (nonatomic, readonly, getter=isVisible) BOOL visible;
@property (nonatomic, copy) void (^onPick)(const std::vector<Window>& windows);
@property (nonatomic, copy) void (^onVisibilityChange)(BOOL visible);

- (void)show;
- (void)hide;
- (BOOL)containsGlobalPoint:(CGPoint)point;

- (void)moveApp:(NSInteger)delta;
- (void)moveWindow:(NSInteger)delta;
- (void)toggleMark;
- (void)confirm;

@end
