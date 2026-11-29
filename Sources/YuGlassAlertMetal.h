#pragma once

#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

// YES once a Metal device compiled the card shader successfully.
BOOL YuGlassAlertMetalAvailable(void);

// Starts compiling the shader off the main thread, once.
void YuGlassAlertMetalWarmUp(void);

// 1 = ready, 0 = still warming up, -1 = unavailable.
int YuGlassAlertMetalState(void);

// Renders `snapshot` (the opaque backdrop behind the card) as a liquid-glass
// card. Returns NULL on any failure; the caller owns the result.
CGImageRef YuGlassAlertMetalRenderGlass(CGImageRef snapshot,
                                        CGSize ptSize,
                                        CGFloat radius,
                                        CGFloat outputScale,
                                        BOOL dark);
