#import "YuGlassAlertGlass.h"
#import "YuGlassAlertConfig.h"
#import "YuGlassAlertMetal.h"
#import "YuGlassAlertLiquid.h"
#import <QuartzCore/QuartzCore.h>
#import <CoreImage/CoreImage.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <math.h>

// Tunables
static const CGFloat kYGLBlurRadius      = 10.0;  // extra blur applied to the backdrop (pt)
static const CGFloat kYGLSaturation      = 1.65;
static const CGFloat kYGLBrightness      = 0.02;
static const CGFloat kYGLScrimAlpha      = 0.13;  // black veil for text legibility
static const CGFloat kYGLRefractionPts    = 4.0;  // max edge displacement (pt)
static const CGFloat kYGLRefractionBand  = 14.0;  // width of the refracting band (pt)
static const CGFloat kYGLGlassDelay      = 0.0;  // wait for the presentation to settle

static const void *kYGLBackdropContainerKey = &kYGLBackdropContainerKey;
static const void *kYGLBackdropImageKey     = &kYGLBackdropImageKey;
static const void *kYGLRefractionLayerKey   = &kYGLRefractionLayerKey;
static const void *kYGLScrimLayerKey        = &kYGLScrimLayerKey;
static const void *kYGLGlassStateKey        = &kYGLGlassStateKey;
static const void *kYGLGlassPendingKey      = &kYGLGlassPendingKey;
static const void *kYGLHiddenBackgroundKey  = &kYGLHiddenBackgroundKey;

static const void *kYGLBlurFallbackKey      = &kYGLBlurFallbackKey;
static const void *kYGLScreenCaptureKey     = &kYGLScreenCaptureKey;
static const void *kYGLMountedKey           = &kYGLMountedKey;

CGFloat YuGlassAlertCardRadius(CGSize size); // implemented in YuGlassAlertLiquid.m

#pragma mark - Finding the scene behind the card

#pragma mark - Snapshot

// The alert's own window holds nothing but the alert, so drawing it alone
// yields black; UIKitCore can hand out the composited screen instead.
typedef UIImage *(*YGLScreenImageFn)(void);

static UIImage *YGLScreenImage(void) {
    static YGLScreenImageFn fn;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        for (NSString *path in @[ @"/System/Library/PrivateFrameworks/UIKitCore.framework/UIKitCore",
                                  @"/System/Library/Frameworks/UIKit.framework/UIKit" ]) {
            void *handle = dlopen(path.UTF8String, RTLD_LAZY);
            if (handle == NULL) continue;
            fn = (YGLScreenImageFn)dlsym(handle, "_UICreateScreenUIImage");
            if (fn != NULL) break;
        }
    });
    if (fn == NULL) return nil;
    UIImage *image = nil;
    @try {
        image = fn();
    } @catch (NSException *exception) {
        image = nil;
    }
    return image;
}

// The home screen behind the alert is bright; anything this dark means we
// captured the card itself (or nothing).
static CGFloat YGLImageAverage(CGImageRef image) {
    if (image == NULL) return 0;
    uint8_t pixels[16 * 4] = {0};
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(pixels, 4, 4, 8, 16, space,
                                             kCGImageAlphaPremultipliedLast);
    CGFloat average = 0;
    if (ctx != NULL) {
        CGContextDrawImage(ctx, CGRectMake(0, 0, 4, 4), image);
        CGFloat sum = 0;
        for (int i = 0; i < 16; i++) sum += pixels[i * 4] + pixels[i * 4 + 1] + pixels[i * 4 + 2];
        average = sum / 48.0;
        CGContextRelease(ctx);
    }
    CGColorSpaceRelease(space);
    return average;
}

// A full screen grab at 1 px per point, taken before the card is drawn.
static UIImage *YGLScreenCapture(void) {
    UIImage *screen = YGLScreenImage();
    if (screen == nil || screen.CGImage == NULL) return nil;
    CGSize size = screen.size;
    if (size.width < 10 || size.height < 10) return nil;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1.0;
    format.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGContextDrawImage(ctx.CGContext, CGRectMake(0, 0, size.width, size.height), screen.CGImage);
    }];
}

static UIImage *YGLScaleCardImage(CGImageRef source, CGRect pxRect, CGSize cardSize, CGFloat scale) {
    if (source == NULL) return nil;
    CGRect clipped = CGRectIntersection(pxRect, CGRectMake(0, 0, CGImageGetWidth(source), CGImageGetHeight(source)));
    if (CGRectIsEmpty(clipped)) return nil;
    CGImageRef crop = CGImageCreateWithImageInRect(source, CGRectIntegral(clipped));
    if (crop == NULL) return nil;

    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = scale;
    format.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:cardSize format:format];
    UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGContextDrawImage(ctx.CGContext, CGRectMake(0, 0, cardSize.width, cardSize.height), crop);
    }];
    CGImageRelease(crop);
    return image;
}

// Every window of the scene, painted back to front.
static UIImage *YGLDrawSceneWindows(UIWindow *window, CGRect cardRect, CGSize cardSize, CGFloat scale) {
    NSArray<UIWindow *> *windows = nil;
    if (@available(iOS 13.0, *)) {
        if (window.windowScene != nil) windows = window.windowScene.windows;
    }
    if (windows.count == 0) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        @try {
            windows = [UIApplication sharedApplication].windows;
        } @catch (NSException *exception) {
            windows = nil;
        }
#pragma clang diagnostic pop
    }
    if (windows.count == 0) return nil;

    windows = [windows sortedArrayUsingComparator:^NSComparisonResult(UIWindow *a, UIWindow *b) {
        if (a.windowLevel == b.windowLevel) return NSOrderedSame;
        return a.windowLevel < b.windowLevel ? NSOrderedAscending : NSOrderedDescending;
    }];

    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = scale;
    format.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:cardSize format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGContextRef cg = ctx.CGContext;
        for (UIWindow *candidate in windows) {
            if (candidate.hidden || candidate.alpha < 0.01) continue;
            CGContextSaveGState(cg);
            CGContextTranslateCTM(cg, candidate.frame.origin.x - cardRect.origin.x,
                                       candidate.frame.origin.y - cardRect.origin.y);
            @try {
                [candidate drawViewHierarchyInRect:candidate.bounds afterScreenUpdates:NO];
            } @catch (NSException *exception) {
            }
            CGContextRestoreGState(cg);
        }
    }];
}

static UIImage *YGLDrawOneWindow(UIWindow *window, CGRect cardRect, CGSize cardSize, CGFloat scale) {
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = scale;
    format.opaque = YES;
    __block UIImage *image = nil;
    @try {
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:cardSize format:format];
        image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
            CGContextTranslateCTM(ctx.CGContext, -cardRect.origin.x, -cardRect.origin.y);
            [window drawViewHierarchyInRect:window.bounds afterScreenUpdates:YES];
        }];
    } @catch (NSException *exception) {
        image = nil;
    }
    return image;
}

static UIImage *YGLSnapshotBehindCard(UIView *card, CGFloat snapshotScale) {
    UIWindow *window = card.window;
    if (window == nil) return nil;
    if (![NSThread isMainThread]) return nil;
    if (snapshotScale < 0.5) snapshotScale = 0.5;

    CGSize cardSize = card.bounds.size;
    if (cardSize.width < 10.0 || cardSize.height < 10.0) return nil;

    CGRect cardRect = [card convertRect:card.bounds toView:window];
    if (CGRectIsEmpty(cardRect)) return nil;

    UIImage *capture = objc_getAssociatedObject(card, &kYGLScreenCaptureKey);
    if (capture != nil && capture.CGImage != NULL) {
        UIImage *cropped = YGLScaleCardImage(capture.CGImage, cardRect, cardSize,
                                             MIN(snapshotScale, 1.0));
        if (cropped != nil) return cropped;
    }

    BOOL wasHidden = card.hidden;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    card.hidden = YES;
    [CATransaction commit];
    [CATransaction flush];

    UIImage *image = nil;

    // 1) The composited screen: the only source that includes the wallpaper.
    UIImage *screen = YGLScreenImage();
    if (screen != nil && screen.CGImage != NULL) {
        const CGFloat screenScale = screen.scale > 0 ? screen.scale : 1.0;
        CGRect px = CGRectMake(cardRect.origin.x * screenScale, cardRect.origin.y * screenScale,
                               cardRect.size.width * screenScale, cardRect.size.height * screenScale);
        image = YGLScaleCardImage(screen.CGImage, px, cardSize, snapshotScale);
    }

    // 2) Paint the scene's windows ourselves.
    if (image == nil) image = YGLDrawSceneWindows(window, cardRect, cardSize, snapshotScale);

    // 3) Last resort: the alert's own window.
    if (image == nil) image = YGLDrawOneWindow(window, cardRect, cardSize, snapshotScale);

    card.hidden = wasHidden;
    return image;
}

#pragma mark - Lens texture for CIGlassDistortion

static void YGLReleaseBuffer(void *info, const void *data, size_t size) {
    (void)info; (void)size;
    free((void *)data);
}

// Grayscale height map: 0 in the middle, ramping to 1 across the refracting band
// at the edge (same rounded-rect corner geometry as the rim renderer).
static CGImageRef YGLCreateLensTexture(CGSize pxSize, CGFloat radiusPx, CGFloat bandPx) {
    const size_t w = (size_t)llround(pxSize.width);
    const size_t h = (size_t)llround(pxSize.height);
    if (w < 2 || h < 2) return NULL;

    const size_t bpr = w * 4;
    uint8_t *buf = (uint8_t *)calloc(1, bpr * h);
    if (buf == NULL) return NULL;

    const double r = (double)radiusPx;
    const double band = MAX((double)bandPx, 1.0);
    const double pw = (double)w, ph = (double)h;
    const double wbr = pw - 2.0 * r, hbr = ph - 2.0 * r;

    for (size_t yy = 0; yy < h; yy++) {
        for (size_t xx = 0; xx < w; xx++) {
            const double x1 = (double)xx, y1 = (double)yy;
            const double cx = x1 < r ? (x1 - r) : (x1 >= pw - r ? (x1 - r - wbr) : 0.0);
            const double cy = y1 < r ? (y1 - r) : (y1 >= ph - r ? (y1 - r - hbr) : 0.0);
            const double d = sqrt(cx * cx + cy * cy);
            const double fromSide = r - d; // positive inside the card
            if (fromSide < 0.0 || fromSide > band) continue;
            double t = fromSide / band;
            if (t < 0.0) t = 0.0;
            if (t > 1.0) t = 1.0;
            const uint8_t v = (uint8_t)llround(t * 255.0);
            const size_t idx = (yy * bpr) + (xx * 4);
            buf[idx + 0] = v;
            buf[idx + 1] = v;
            buf[idx + 2] = v;
            buf[idx + 3] = 255;
        }
    }

    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL, buf, bpr * h, YGLReleaseBuffer);
    CGImageRef image = CGImageCreate(w, h, 8, 32, bpr, space,
        kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast,
        provider, NULL, false, kCGRenderingIntentDefault);
    CGDataProviderRelease(provider);
    CGColorSpaceRelease(space);
    return image; // caller releases
}

#pragma mark - CoreImage pipeline

static CIContext *YGLSharedCIContext(void) {
    static CIContext *context;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        // Software renderer: predictable on SpringBoard, no GPU session needed.
        context = [CIContext contextWithOptions:@{ kCIContextUseSoftwareRenderer : @YES }];
    });
    return context;
}

static BOOL YGLRenderGlass(CGImageRef snapshot, CGSize pxSize, CGFloat radiusPx,
                           CGFloat pxScale, CGImageRef *outBody, CGImageRef *outRefraction) {
    *outBody = NULL;
    *outRefraction = NULL;

    CIImage *source = [CIImage imageWithCGImage:snapshot];
    CGRect extent = CGRectMake(0, 0, pxSize.width, pxSize.height);

    CIImage *clamped = [source imageByClampingToExtent];

    CIFilter *blur = [CIFilter filterWithName:@"CIGaussianBlur"];
    [blur setValue:clamped forKey:kCIInputImageKey];
    [blur setValue:@(kYGLBlurRadius * pxScale) forKey:kCIInputRadiusKey];
    CIImage *blurred = blur.outputImage;
    if (blurred == nil) return NO;

    CIFilter *controls = [CIFilter filterWithName:@"CIColorControls"];
    [controls setValue:blurred forKey:kCIInputImageKey];
    [controls setValue:@(kYGLSaturation) forKey:kCIInputSaturationKey];
    [controls setValue:@(kYGLBrightness) forKey:kCIInputBrightnessKey];
    CIImage *bodyFull = controls.outputImage;
    if (bodyFull == nil) return NO;

    CIContext *context = YGLSharedCIContext();
    CIImage *body = [bodyFull imageByCroppingToRect:extent];
    *outBody = [context createCGImage:body fromRect:extent];

    // Refraction band: distort the blurred backdrop with the lens texture.
    CGImageRef texture = YGLCreateLensTexture(pxSize, radiusPx, kYGLRefractionBand * pxScale);
    if (texture != NULL) {
        CIImage *textureImage = [CIImage imageWithCGImage:texture];
        CIFilter *glass = [CIFilter filterWithName:@"CIGlassDistortion"];
        if (glass != nil) {
            [glass setValue:bodyFull forKey:kCIInputImageKey];
            [glass setValue:textureImage forKey:@"inputTexture"];
            [glass setValue:[CIVector vectorWithX:extent.size.width * 0.5
                                                Y:extent.size.height * 0.5] forKey:@"inputCenter"];
            [glass setValue:@(kYGLRefractionPts * pxScale) forKey:@"inputScale"];
            CIImage *distorted = glass.outputImage;
            if (distorted != nil) {
                CIImage *cropped = [distorted imageByCroppingToRect:extent];
                *outRefraction = [context createCGImage:cropped fromRect:extent];
            }
        }
        CGImageRelease(texture);
    }
    return (*outBody != NULL);
}

#pragma mark - Official background neutralising

static BOOL YGLViewHasContent(UIView *view) {
    // Text or buttons: the alert must keep showing these.
    if ([view isKindOfClass:[UILabel class]] || [view isKindOfClass:[UIButton class]] ||
        [view isKindOfClass:[UITextView class]] || [view isKindOfClass:[UITextField class]]) {
        return YES;
    }
    NSString *name = NSStringFromClass([view class]);
    if ([name containsString:@"ActionView"] || [name containsString:@"Label"]) return YES;
    for (UIView *sub in view.subviews) {
        if (YGLViewHasContent(sub)) return YES;
    }
    return NO;
}

static BOOL YGLViewIsMaterial(UIView *view) {
    if ([view isKindOfClass:[UIVisualEffectView class]]) return YES;
    NSString *name = NSStringFromClass([view class]);
    for (NSString *key in @[ @"Background", @"Glass", @"Blur", @"Material",
                             @"Backdrop", @"Vibrant", @"Dimming", @"Effect" ]) {
        if ([name containsString:key]) return YES;
    }
    return NO;
}

static BOOL YGLViewCoversCard(UIView *view, UIView *card) {
    if (view == card) return NO;
    CGRect rect = [view convertRect:view.bounds toView:card];
    return CGRectGetWidth(rect) >= CGRectGetWidth(card.bounds) - 3.0 &&
           CGRectGetHeight(rect) >= CGRectGetHeight(card.bounds) - 3.0;
}

// Nothing about the system panel is predictable across iOS builds, so stop
// guessing which view paints it: lift the glass above every layer of the card,
// lift the text and buttons above the glass, and wipe whatever paint is left
// underneath (background colours, Core Animation backdrop filters).
static void YGLMountGlassAbovePanel(UIView *card, CALayer *container) {
    if (container == nil) return;
    if (objc_getAssociatedObject(card, &kYGLMountedKey) != nil) return;
    objc_setAssociatedObject(card, &kYGLMountedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    container.zPosition = 400.0;
    if (card.layer.backgroundFilters.count > 0) card.layer.backgroundFilters = nil;

    NSMutableArray<UIView *> *hidden = [NSMutableArray array];
    NSMutableDictionary *savedColours = [NSMutableDictionary dictionary];
    NSMutableDictionary *savedEffects = [NSMutableDictionary dictionary];

    for (NSString *key in @[ @"_backgroundView", @"_dimmingView", @"_effectView",
                             @"_visualEffectView", @"_backdropView", @"backdropView" ]) {
        id value = nil;
        @try {
            value = [card valueForKey:key];
        } @catch (NSException *exception) {
            value = nil;
        }
        if ([value isKindOfClass:[UIView class]] && ![hidden containsObject:value] &&
            !YGLViewHasContent((UIView *)value)) {
            [hidden addObject:(UIView *)value];
        }
    }

    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:card];
    NSUInteger guard = 0;
    while (queue.count > 0 && guard++ < 2000) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        UIView *fallbackView = objc_getAssociatedObject(card, &kYGLBlurFallbackKey);
        for (UIView *sub in view.subviews) {
            if (sub == fallbackView) continue;
            // A blur the alert carries itself (even around the content) goes first.
            if ([sub isKindOfClass:[UIVisualEffectView class]]) {
                UIVisualEffectView *effectView = (UIVisualEffectView *)sub;
                if (effectView.effect != nil) {
                    savedEffects[[NSValue valueWithNonretainedObject:sub]] = effectView.effect;
                    effectView.effect = nil;
                }
            }

            const BOOL hasContent = YGLViewHasContent(sub);
            const BOOL covers = YGLViewCoversCard(sub, card);

            if (!hasContent && (YGLViewIsMaterial(sub) || covers)) {
                if (![hidden containsObject:sub]) [hidden addObject:sub];
                continue;
            }

            // Anything that paints over the glass loses its paint, but keeps
            // its children: that is where the titles and buttons live.
            CGColorRef colour = sub.layer.backgroundColor;
            if (colour != NULL && CGColorGetAlpha(colour) > 0.05) {
                savedColours[[NSValue valueWithNonretainedObject:sub]] =
                    [UIColor colorWithCGColor:colour];
                sub.layer.backgroundColor = [UIColor clearColor].CGColor;
            }
            if (sub.layer.backgroundFilters.count > 0) sub.layer.backgroundFilters = nil;

            [queue addObject:sub];
        }
    }

    for (UIView *view in hidden) view.hidden = YES;

    // The card's own direct children carry the content; put every one of them
    // above the glass (hit testing still goes by subview order).
    for (UIView *sub in card.subviews) {
        if (sub.hidden) continue;
        // Content goes above the glass; the panel stays underneath it.
        sub.layer.zPosition = YGLViewHasContent(sub) ? 500.0 : 100.0;
    }
    // Our own surfaces: the glass sits under the content, the readout above it.
    UIView *fallback = objc_getAssociatedObject(card, &kYGLBlurFallbackKey);
    if (fallback != nil) fallback.layer.zPosition = 400.0;

    NSDictionary *state = @{ @"hidden": hidden, @"colours": savedColours, @"effects": savedEffects };
    objc_setAssociatedObject(card, &kYGLHiddenBackgroundKey, state,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

#pragma mark - Sanity guard

#pragma mark - Diagnostics and last-resort glass

static void YGLReportStage(UIView *card, NSString *stage) {
    if (stage.length == 0) return;
    NSLog(@"[GlassAlert] %@", stage);
    (void)card;
}

// If both renderers fail, at least show the system's own frosted material.
static void YGLInstallBlurFallback(UIView *card) {
    if (card == nil) return;
    if (CGRectGetWidth(card.bounds) < 40.0 || CGRectGetHeight(card.bounds) < 30.0) return;
    UIVisualEffectView *blur = objc_getAssociatedObject(card, &kYGLBlurFallbackKey);
    if (blur == nil) {
        blur = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial]];
        blur.userInteractionEnabled = NO;
        blur.layer.masksToBounds = YES;
        objc_setAssociatedObject(card, &kYGLBlurFallbackKey, blur, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [card insertSubview:blur atIndex:0];
    }
    blur.hidden = NO;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    blur.frame = card.bounds;
    blur.layer.cornerRadius = YuGlassAlertCardRadius(card.bounds.size);
    if (@available(iOS 13.0, *)) {
        blur.layer.cornerCurve = kCACornerCurveContinuous;
    }
    [CATransaction commit];
    YGLMountGlassAbovePanel(card, blur.layer);
}

static void YGLHideBlurFallback(UIView *card) {
    UIView *blur = objc_getAssociatedObject(card, &kYGLBlurFallbackKey);
    if (blur != nil) blur.hidden = YES;
}

#pragma mark - Public

void YuGlassAlertTeardownGlass(UIView *view) {
    if (view == nil) return;
    CALayer *container = objc_getAssociatedObject(view, &kYGLBackdropContainerKey);
    [container removeFromSuperlayer];
    objc_setAssociatedObject(view, &kYGLBackdropContainerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(view, &kYGLBackdropImageKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(view, &kYGLRefractionLayerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(view, &kYGLScrimLayerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(view, &kYGLGlassStateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(view, &kYGLGlassPendingKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    id hidden = objc_getAssociatedObject(view, &kYGLHiddenBackgroundKey);
    if ([hidden isKindOfClass:[NSDictionary class]]) {
        NSDictionary *state = (NSDictionary *)hidden;
        for (UIView *candidate in state[@"hidden"]) candidate.hidden = NO;
        [(NSDictionary *)state[@"colours"] enumerateKeysAndObjectsUsingBlock:^(NSValue *key, UIColor *colour, BOOL *stop) {
            (void)stop;
            UIView *candidate = (UIView *)[key nonretainedObjectValue];
            candidate.layer.backgroundColor = colour.CGColor;
        }];
        [(NSDictionary *)state[@"effects"] enumerateKeysAndObjectsUsingBlock:^(NSValue *key, UIVisualEffect *effect, BOOL *stop) {
            (void)stop;
            UIView *candidate = (UIView *)[key nonretainedObjectValue];
            if ([candidate isKindOfClass:[UIVisualEffectView class]]) ((UIVisualEffectView *)candidate).effect = effect;
        }];
    } else if ([hidden isKindOfClass:[NSArray class]]) {
        for (UIView *candidate in (NSArray *)hidden) candidate.hidden = NO;
    } else if ([hidden isKindOfClass:[UIView class]]) {
        ((UIView *)hidden).hidden = NO;
    }
    objc_setAssociatedObject(view, &kYGLHiddenBackgroundKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

UIImage *YuGlassAlertBackdropCapture(UIView *card) {
    return objc_getAssociatedObject(card, &kYGLScreenCaptureKey);
}

void YuGlassAlertApplyGlassBackdrop(UIView *view) {
    if (view == nil || view.window == nil) return;

    CGSize size = view.bounds.size;
    if (size.width < 60.0 || size.height < 40.0) return;

    if (![[YuGlassAlertConfig yu_glassalert_shared] yu_glassalert_isEnabled]) {
        YuGlassAlertTeardownGlass(view);
        return;
    }

    CGFloat scale = view.window.screen.scale;
    if (scale < 1.0) scale = 3.0;

    if (objc_getAssociatedObject(view, &kYGLScreenCaptureKey) == nil) {
        UIImage *capture = YGLScreenCapture();
        if (capture != nil) {
            objc_setAssociatedObject(view, &kYGLScreenCaptureKey, capture,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }

    // Hide the system panel on the very first frame and keep a live blur under
    // the text while the Metal glass renders, so the native look never flashes.
    if (objc_getAssociatedObject(view, &kYGLBackdropContainerKey) == nil) {
        YGLInstallBlurFallback(view);
    }

    NSString *wanted = [NSString stringWithFormat:@"%.0fx%.0f@%.0f", size.width, size.height, scale];
    NSString *current = objc_getAssociatedObject(view, &kYGLGlassStateKey);
    if ([current isEqualToString:wanted]) return;
    if (objc_getAssociatedObject(view, &kYGLGlassPendingKey) != nil) return;
    objc_setAssociatedObject(view, &kYGLGlassPendingKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    __weak UIView *weakView = view;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kYGLGlassDelay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        UIView *card = weakView;
        if (card == nil) return;
        objc_setAssociatedObject(card, &kYGLGlassPendingKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (card.window == nil) return;
        if (![[YuGlassAlertConfig yu_glassalert_shared] yu_glassalert_isEnabled]) return;

        CGSize cardSize = card.bounds.size;
        CGFloat cardScale = card.window.screen.scale;
        if (cardScale < 1.0) cardScale = 3.0;
        NSString *key = [NSString stringWithFormat:@"%.0fx%.0f@%.0f",
                         cardSize.width, cardSize.height, cardScale];
        if ([objc_getAssociatedObject(card, &kYGLGlassStateKey) isEqualToString:key]) return;

        // Metal keeps 0.25 px per point of backdrop (Glassify's backdropScale), so
        // the blur pyramid matches the calibration; Core Image needs a sharper one.
        const int metalState = YuGlassAlertMetalState();
        const CGFloat snapshotScale = metalState > 0 ? MAX(1.0, cardScale * 0.25)
                                     : (metalState < 0 ? 2.0 : 1.5);
        UIImage *snapshot = YGLSnapshotBehindCard(card, snapshotScale);
        const CGFloat snapshotAverage = YGLImageAverage(snapshot.CGImage);
        if (snapshot == nil || snapshotAverage < 8.0) {
            YGLReportStage(card, [NSString stringWithFormat:@"snapshot=dark avg=%.0f", snapshotAverage]);
            YGLInstallBlurFallback(card);
            objc_setAssociatedObject(card, &kYGLGlassStateKey, key, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return;
        }
        CGImageRetain(snapshot.CGImage);

        const CGFloat radius = YuGlassAlertCardRadius(cardSize);
        CGSize pxSize = CGSizeMake(cardSize.width * snapshotScale, cardSize.height * snapshotScale);
        const BOOL isDark = (card.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);

        // Rendering is GPU/CPU heavy; keep it off the main thread.
        __block BOOL usedMetal = NO;
        CGImageRef snapshotRef = snapshot.CGImage;
        __weak UIView *weakCard = card;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            CGImageRef body = NULL, refraction = NULL;
            if (metalState >= 0) {
                body = YuGlassAlertMetalRenderGlass(snapshotRef, cardSize, radius, cardScale, isDark);
                usedMetal = (body != NULL);
            }
            if (usedMetal == NO) {
                YGLRenderGlass(snapshotRef, pxSize, radius * snapshotScale, snapshotScale,
                               &body, &refraction);
            }
            CGImageRelease(snapshotRef);

            if (body == NULL) {
                if (refraction != NULL) CGImageRelease(refraction);
                dispatch_async(dispatch_get_main_queue(), ^{
                    UIView *c = weakCard;
                    if (c == nil) return;
                    YGLReportStage(c, [NSString stringWithFormat:@"render=fail (metal=%d)", metalState]);
                    YGLInstallBlurFallback(c);
                    objc_setAssociatedObject(c, &kYGLGlassStateKey, key, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                });
                return;
            }

            dispatch_async(dispatch_get_main_queue(), ^{
                UIView *c = weakCard;
                if (c == nil) { CGImageRelease(body); if (refraction) CGImageRelease(refraction); return; }
                if (![[YuGlassAlertConfig yu_glassalert_shared] yu_glassalert_isEnabled]) {
                    CGImageRelease(body); if (refraction) CGImageRelease(refraction); return;
                }

                CALayer *container = objc_getAssociatedObject(c, &kYGLBackdropContainerKey);
                if (container == nil) {
                    container = [CALayer layer];
                    container.masksToBounds = YES;
                    container.zPosition = 400.0;
                    objc_setAssociatedObject(c, &kYGLBackdropContainerKey, container,
                                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    [c.layer insertSublayer:container atIndex:0];
                    YGLMountGlassAbovePanel(c, container);
                }

                [CATransaction begin];
                [CATransaction setDisableActions:YES];
                container.frame = c.layer.bounds;
                container.cornerRadius = radius;
                if (@available(iOS 13.0, *)) {
                    container.cornerCurve = kCACornerCurveContinuous;
                }

                CALayer *imageLayer = objc_getAssociatedObject(c, &kYGLBackdropImageKey);
                if (imageLayer == nil) {
                    imageLayer = [CALayer layer];
                    objc_setAssociatedObject(c, &kYGLBackdropImageKey, imageLayer,
                                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    [container addSublayer:imageLayer];
                }
                imageLayer.frame = container.bounds;
                imageLayer.contents = (__bridge id)body;
                imageLayer.contentsScale = usedMetal ? cardScale : snapshotScale;
                CGImageRelease(body);

                if (usedMetal) {
                    // The shader already drew refraction, rim and face tint; the
                    // Core Animation rim would only fight it.
                    YuGlassAlertSuppressDecoration(c);
                    CALayer *staleRefraction = objc_getAssociatedObject(c, &kYGLRefractionLayerKey);
                    staleRefraction.contents = nil;
                    CALayer *staleScrim = objc_getAssociatedObject(c, &kYGLScrimLayerKey);
                    staleScrim.backgroundColor = [UIColor clearColor].CGColor;
                    if (refraction != NULL) CGImageRelease(refraction);
                }
                if (usedMetal == NO) {
                YuGlassAlertResumeDecoration(c);
                CALayer *refractionLayer = objc_getAssociatedObject(c, &kYGLRefractionLayerKey);
                if (refractionLayer == nil) {
                    refractionLayer = [CALayer layer];
                    objc_setAssociatedObject(c, &kYGLRefractionLayerKey, refractionLayer,
                                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    CAShapeLayer *mask = [CAShapeLayer layer];
                    mask.fillRule = kCAFillRuleEvenOdd;
                    refractionLayer.mask = mask;
                    [container addSublayer:refractionLayer];
                }
                refractionLayer.frame = container.bounds;
                if (refraction != NULL) {
                    refractionLayer.contents = (__bridge id)refraction;
                    refractionLayer.contentsScale = snapshotScale;
                    CGImageRelease(refraction);
                }
                CAShapeLayer *ringMask = (CAShapeLayer *)refractionLayer.mask;
                ringMask.frame = container.bounds;
                CGFloat band = MIN(kYGLRefractionBand, cardSize.width * 0.08);
                UIBezierPath *outer = [UIBezierPath bezierPathWithRoundedRect:container.bounds
                                                                 cornerRadius:radius];
                UIBezierPath *inner = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(container.bounds, band, band)
                                                                 cornerRadius:MAX(0.0, radius - band)];
                [outer appendPath:inner];
                outer.usesEvenOddFillRule = YES;
                ringMask.path = outer.CGPath;

                BOOL dark = (c.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
                UIColor *veil = dark ? [UIColor colorWithWhite:0.0 alpha:kYGLScrimAlpha]
                                     : [UIColor colorWithWhite:1.0 alpha:kYGLScrimAlpha * 1.6];
                CALayer *scrim = objc_getAssociatedObject(c, &kYGLScrimLayerKey);
                if (scrim == nil) {
                    scrim = [CALayer layer];
                    objc_setAssociatedObject(c, &kYGLScrimLayerKey, scrim,
                                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    [container addSublayer:scrim];
                }
                scrim.backgroundColor = veil.CGColor;
                scrim.frame = container.bounds;
                }

                [CATransaction commit];

                YGLReportStage(c, [NSString stringWithFormat:@"ok %@ %.0fx%.0f avg=%.0f",
                                   usedMetal ? @"metal" : @"ci", cardSize.width, cardSize.height,
                                   snapshotAverage]);
                YGLHideBlurFallback(c);

                objc_setAssociatedObject(c, &kYGLGlassStateKey, key,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            });
        });

    });
}