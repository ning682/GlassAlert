#pragma once

#import <UIKit/UIKit.h>

// Port of winaviation/liquid-web (lg-component.js) to Core Animation.
// Applies a liquid-glass rim (angle-based specular highlight), a bezel
// thickness band and chromatic fringes to a system alert card.
FOUNDATION_EXPORT void YuGlassAlertDecorateView(UIView *view);

// The Metal glass draws its own rim; hide the Core Animation one while it is
// in charge (and bring it back if the renderer falls back).
FOUNDATION_EXPORT void YuGlassAlertSuppressDecoration(UIView *view);
FOUNDATION_EXPORT void YuGlassAlertResumeDecoration(UIView *view);

// The same angle-based specular rim, standalone (used for the pill buttons).
// Returns a premultiplied white image; the caller owns it.
FOUNDATION_EXPORT CGImageRef YuGlassAlertCreateSpecularRim(CGSize pxSize, CGFloat radiusPx, CGFloat gain);