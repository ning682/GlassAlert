#import "YuGlassAlertLiquid.h"
#import "YuGlassAlertConfig.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

// ---- Tunables (mirror lg-component.js) ----

// Specular rim thickness in points. lg-component.js uses 1.5px.
static const CGFloat kYGLSpecularThickness = 1.6;
// Light direction angle (radians). lg-component.js uses PI/3.
static CGFloat const kYGLLightAngle = M_PI / 3.0;
// Overall rim strength.
static const CGFloat kYGLSpecularGain = 0.95;
// Base visibility of the rim where it faces away from the light (0..1).
static const CGFloat kYGLAmbient = 0.25;
// Bezel (glass edge) band width in points.
static const CGFloat kYGLBezelWidth = 8.0;
// Corner radius cap, so straight edges remain on narrow cards.
static const CGFloat kYGLMaxRadius = 38.0;

static const void *kYGLContainerKey  = &kYGLContainerKey;
static const void *kYGLBezelKey      = &kYGLBezelKey;
static const void *kYGLSpecularKey   = &kYGLSpecularKey;
static const void *kYGLCoolFringeKey = &kYGLCoolFringeKey;
static const void *kYGLWarmFringeKey = &kYGLWarmFringeKey;
static const void *kYGLDecorationOffKey = &kYGLDecorationOffKey;

static void YGLFreeBitmap(void *info, const void *data, size_t size) {
    (void)info; (void)size;
    free((void *)data);
}

CGFloat YuGlassAlertCardRadius(CGSize size) {
    return MIN(kYGLMaxRadius, size.width * 0.13);
}

// ---- Specular rim bitmap (port of calculateSpecularHighlight) ----

static CGImageRef YGLCreateSpecularImage(CGSize pxSize, CGFloat radiusPx, CGFloat thicknessPx, CGFloat gain) {
    const size_t w = (size_t)llround(pxSize.width);
    const size_t h = (size_t)llround(pxSize.height);
    if (w < 2 || h < 2 || radiusPx < 1.0) return NULL;

    const size_t bytesPerRow = w * 4;
    uint8_t *buf = (uint8_t *)calloc(1, bytesPerRow * h);
    if (buf == NULL) return NULL;

    const double r = (double)radiusPx;
    const double t = (double)MAX(thicknessPx, 1.0);
    const double rSq   = r * r;
    const double rp1Sq = (r + 1.0) * (r + 1.0);
    const double rmSq  = MAX(0.0, (r - t) * (r - t));

    const double pw = (double)w, ph = (double)h;
    const double wbr = pw - 2.0 * r; // x span of the straight edges
    const double hbr = ph - 2.0 * r; // y span of the straight edges

    const double svx = cos((double)kYGLLightAngle);
    const double svy = sin((double)kYGLLightAngle);

    for (size_t yy = 0; yy < h; yy++) {
        for (size_t xx = 0; xx < w; xx++) {
            const double x1 = (double)xx, y1 = (double)yy;

            const BOOL left = x1 < r;
            const BOOL right = x1 >= pw - r;
            const BOOL top = y1 < r;
            const BOOL bottom = y1 >= ph - r;

            const double cx = left ? (x1 - r) : (right ? (x1 - r - wbr) : 0.0);
            const double cy = top ? (y1 - r) : (bottom ? (y1 - r - hbr) : 0.0);

            const double distSq = cx * cx + cy * cy;
            if (distSq > rp1Sq || distSq < rmSq) continue;

            const double distFromCenter = sqrt(distSq);
            const double distFromSide = r - distFromCenter;

            // Feather the outermost pixel for antialiasing (same as web).
            double opacity = 1.0;
            if (distSq >= rSq) {
                opacity = 1.0 - (distFromCenter - r);
            }

            const double c = distFromCenter > 0.0 ? cx / distFromCenter : 0.0;
            const double s = distFromCenter > 0.0 ? -cy / distFromCenter : 0.0;

            const double dotProduct = fabs(c * svx + s * svy);
            const double edgeRatio = MAX(0.0, MIN(1.0, distFromSide / t));
            const double sharpFalloff = sqrt(1.0 - (1.0 - edgeRatio) * (1.0 - edgeRatio));
            const double coefficient = dotProduct * sharpFalloff;
            // Ambient rim all around + two stronger lobes facing the light.
            // The web reference uses coefficient^2 alone (two thin lobes); the
            // ambient term keeps the whole edge visible like iOS liquid glass.
            const double intensity = kYGLAmbient + (1.0 - kYGLAmbient) * coefficient * coefficient;
            const double alpha = MIN(1.0, intensity * opacity * (double)gain);

            if (alpha <= 0.0) continue;

            const uint8_t a = (uint8_t)llround(alpha * 255.0);
            const size_t idx = (yy * bytesPerRow) + (xx * 4);
            buf[idx + 0] = a;  // premultiplied white rim
            buf[idx + 1] = a;
            buf[idx + 2] = a;
            buf[idx + 3] = a;
        }
    }

    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL, buf, bytesPerRow * h, YGLFreeBitmap);
    CGImageRef image = CGImageCreate(w, h, 8, 32, bytesPerRow, space,
        kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast,
        provider, NULL, false, kCGRenderingIntentDefault);
    CGDataProviderRelease(provider);
    CGColorSpaceRelease(space);
    return image;
}

CGImageRef YuGlassAlertCreateSpecularRim(CGSize pxSize, CGFloat radiusPx, CGFloat gain) {
    return YGLCreateSpecularImage(pxSize, radiusPx, kYGLSpecularThickness, gain);
}

// ---- Bezel ring path (even-odd fill) ----

static UIBezierPath *YGLRingPath(CGRect rect, CGFloat radius, CGFloat inset) {
    UIBezierPath *outer = [UIBezierPath bezierPathWithRoundedRect:rect cornerRadius:radius];
    CGRect innerRect = CGRectInset(rect, inset, inset);
    UIBezierPath *inner = [UIBezierPath bezierPathWithRoundedRect:innerRect
                                                     cornerRadius:MAX(0.0, radius - inset)];
    [outer appendPath:inner];
    outer.usesEvenOddFillRule = YES;
    return outer;
}

// ---- Bitmap cache, keyed by size + scale + radius ----

static NSCache *YGLSpectacularCache(void) {
    static NSCache *cache;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        cache = [[NSCache alloc] init];
        cache.countLimit = 4;
    });
    return cache;
}

static CGImageRef YGLCachedSpecular(CGSize size, CGFloat radius, CGFloat scale) {
    NSCache *cache = YGLSpectacularCache();
    NSString *key = [NSString stringWithFormat:@"%.0fx%.0f@%.0f_r%.1f",
                     size.width, size.height, scale, radius];
    CGImageRef cached = (__bridge CGImageRef)[cache objectForKey:key];
    if (cached != NULL) return cached;

    CGImageRef fresh = YGLCreateSpecularImage(CGSizeMake(size.width * scale, size.height * scale),
                                              radius * scale,
                                              kYGLSpecularThickness * scale,
                                              kYGLSpecularGain);
    if (fresh != NULL) {
        [cache setObject:(__bridge id)fresh forKey:key];
    }
    return fresh;
}

// ---- Public decoration ----

static void YGLRemoveDecoration(UIView *view) {
    CALayer *container = objc_getAssociatedObject(view, &kYGLContainerKey);
    [container removeFromSuperlayer];
    objc_setAssociatedObject(view, &kYGLContainerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(view, &kYGLBezelKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(view, &kYGLSpecularKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(view, &kYGLCoolFringeKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(view, &kYGLWarmFringeKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

void YuGlassAlertSuppressDecoration(UIView *view) {
    if (view == nil) return;
    objc_setAssociatedObject(view, &kYGLDecorationOffKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    YGLRemoveDecoration(view);
}

void YuGlassAlertResumeDecoration(UIView *view) {
    if (view == nil) return;
    objc_setAssociatedObject(view, &kYGLDecorationOffKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

void YuGlassAlertDecorateView(UIView *view) {
    if (view == nil || view.window == nil) return;
    if (objc_getAssociatedObject(view, &kYGLDecorationOffKey) != nil) return;

    CGSize size = view.bounds.size;
    if (size.width < 60.0 || size.height < 40.0) return;

    CALayer *host = view.layer;

    if (![[YuGlassAlertConfig yu_glassalert_shared] yu_glassalert_isEnabled]) {
        CALayer *container = objc_getAssociatedObject(view, &kYGLContainerKey);
        [container removeFromSuperlayer];
        objc_setAssociatedObject(view, &kYGLContainerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }

    const CGFloat radius = YuGlassAlertCardRadius(size);
    const CGFloat scale = MAX(1.0, view.window.screen.scale);

    host.cornerRadius = radius;
    if (@available(iOS 13.0, *)) {
        host.cornerCurve = kCACornerCurveContinuous;
    }

    // One clipped container holds every decorative layer, so nothing spills
    // outside the rounded card or interferes with the alert's own layout.
    CALayer *container = objc_getAssociatedObject(view, &kYGLContainerKey);
    if (container == nil) {
        container = [CALayer layer];
        container.masksToBounds = YES;
        container.zPosition = 1000.0;
        objc_setAssociatedObject(view, &kYGLContainerKey, container, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [host addSublayer:container];
    }

    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    container.frame = host.bounds;
    container.cornerRadius = radius;
    if (@available(iOS 13.0, *)) {
        container.cornerCurve = kCACornerCurveContinuous;
    }

    const CGFloat bezel = MIN(kYGLBezelWidth, size.width * 0.05);

    // 1) Bezel band: glass thickness shading (bright top-left, dark bottom-right).
    CAGradientLayer *bezelLayer = objc_getAssociatedObject(view, &kYGLBezelKey);
    if (bezelLayer == nil) {
        bezelLayer = [CAGradientLayer layer];
        bezelLayer.colors = @[
            (id)[UIColor colorWithWhite:1.0 alpha:0.16].CGColor,
            (id)[UIColor colorWithWhite:1.0 alpha:0.02].CGColor,
            (id)[UIColor colorWithWhite:0.0 alpha:0.10].CGColor
        ];
        bezelLayer.locations = @[ @0.0, @0.55, @1.0 ];
        bezelLayer.startPoint = CGPointMake(0.15, 0.0);
        bezelLayer.endPoint   = CGPointMake(0.85, 1.0);
        CAShapeLayer *mask = [CAShapeLayer layer];
        mask.fillRule = kCAFillRuleEvenOdd;
        bezelLayer.mask = mask;
        objc_setAssociatedObject(view, &kYGLBezelKey, bezelLayer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [container addSublayer:bezelLayer];
    }
    bezelLayer.frame = container.bounds;
    CAShapeLayer *bezelMask = (CAShapeLayer *)bezelLayer.mask;
    bezelMask.frame = container.bounds;
    bezelMask.path = YGLRingPath(container.bounds, radius, bezel).CGPath;

    // 2) Specular rim, angle dependent, rasterised once per size.
    CALayer *specLayer = objc_getAssociatedObject(view, &kYGLSpecularKey);
    if (specLayer == nil) {
        specLayer = [CALayer layer];
        objc_setAssociatedObject(view, &kYGLSpecularKey, specLayer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [container addSublayer:specLayer];
    }
    CGImageRef spec = YGLCachedSpecular(size, radius, scale);
    specLayer.frame = container.bounds;
    specLayer.contents = (__bridge id)spec;
    specLayer.contentsScale = scale;

    // 3) Chromatic fringes: cool rim just inside the edge, warm rim at the edge.
    CAShapeLayer *cool = objc_getAssociatedObject(view, &kYGLCoolFringeKey);
    if (cool == nil) {
        cool = [CAShapeLayer layer];
        cool.fillColor = [UIColor clearColor].CGColor;
        cool.strokeColor = [UIColor colorWithRed:0.45 green:0.75 blue:1.0 alpha:0.10].CGColor;
        cool.lineWidth = 0.7;
        objc_setAssociatedObject(view, &kYGLCoolFringeKey, cool, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [container addSublayer:cool];
    }
    cool.frame = container.bounds;
    cool.path = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(container.bounds, 1.6, 1.6)
                                           cornerRadius:MAX(0.0, radius - 1.6)].CGPath;

    CAShapeLayer *warm = objc_getAssociatedObject(view, &kYGLWarmFringeKey);
    if (warm == nil) {
        warm = [CAShapeLayer layer];
        warm.fillColor = [UIColor clearColor].CGColor;
        warm.strokeColor = [UIColor colorWithRed:1.0 green:0.55 blue:0.5 alpha:0.08].CGColor;
        warm.lineWidth = 0.6;
        objc_setAssociatedObject(view, &kYGLWarmFringeKey, warm, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [container addSublayer:warm];
    }
    warm.frame = container.bounds;
    warm.path = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(container.bounds, 0.5, 0.5)
                                           cornerRadius:MAX(0.0, radius - 0.5)].CGPath;

    [CATransaction commit];
}