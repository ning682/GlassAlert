#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#import "YuGlassAlertConfig.h"
#import "YuGlassAlertLiquid.h"
#import "YuGlassAlertGlass.h"
#import "YuGlassAlertLayout.h"
#import "YuGlassAlertMetal.h"

// Runtime swizzling of the private alert card view (no Logos dependency).
// The decoration itself lives in Sources/YuGlassAlertLiquid.m.

typedef void (*YGLVoidMethod)(id, SEL);

static YGLVoidMethod gOrigLayoutSubviews = NULL;
static YGLVoidMethod gOrigDidMoveToWindow = NULL;

static void YGLReplacementLayoutSubviews(id self, SEL _cmd) {
    if (gOrigLayoutSubviews) gOrigLayoutSubviews(self, _cmd);
    YuGlassAlertDecorateView((UIView *)self);
    YuGlassAlertApplyGlassBackdrop((UIView *)self);
    YuGlassAlertApplyLayout((UIView *)self);
}

static void YGLReplacementDidMoveToWindow(id self, SEL _cmd) {
    if (gOrigDidMoveToWindow) gOrigDidMoveToWindow(self, _cmd);
    YuGlassAlertDecorateView((UIView *)self);
    YuGlassAlertApplyGlassBackdrop((UIView *)self);
    YuGlassAlertApplyLayout((UIView *)self);
}

// Adds an override on this class only when it does not implement the method
// itself, so a shared superclass implementation is never patched globally.
static void YGLSwizzle(Class cls, SEL sel, IMP replacement, YGLVoidMethod *storeOriginal) {
    Method method = class_getInstanceMethod(cls, sel);
    if (method == NULL) return;
    IMP current = method_getImplementation(method);
    *storeOriginal = (YGLVoidMethod)current;
    if (class_addMethod(cls, sel, replacement, method_getTypeEncoding(method))) {
        return;
    }
    method_setImplementation(method, replacement);
}

__attribute__((constructor)) static void YuGlassAlertInit(void) {
    @autoreleasepool {
        [YuGlassAlertConfig yu_glassalert_shared];
        // Compile the glass shader before the first alert needs it.
        YuGlassAlertMetalWarmUp();

        Class alertViewClass = objc_getClass("_UIAlertControllerView");
        if (alertViewClass == Nil) return;

        YGLSwizzle(alertViewClass, @selector(layoutSubviews),
                   (IMP)YGLReplacementLayoutSubviews, &gOrigLayoutSubviews);
        YGLSwizzle(alertViewClass, @selector(didMoveToWindow),
                   (IMP)YGLReplacementDidMoveToWindow, &gOrigDidMoveToWindow);
    }
}
