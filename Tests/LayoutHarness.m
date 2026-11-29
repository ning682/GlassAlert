#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "YuGlassAlertConfig.h"
#import "../Sources/YuGlassAlertLayout.m"

static BOOL buttonsEnabled = YES;
@implementation YuGlassAlertConfig
+ (instancetype)yu_glassalert_shared { static id config; if (!config) config = [self new]; return config; }
- (BOOL)yu_glassalert_isEnabled { return YES; }
- (id)yu_glassalert_valueForKey:(NSString *)key defaultValue:(id)value {
    return [key isEqualToString:@"iOS26Buttons"] ? @(buttonsEnabled) : value;
}
- (void)yu_glassalert_reload {}
@end

static NSUInteger checks;
static void Check(BOOL passed, NSString *message) {
    checks++;
    if (!passed) {
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
        exit(1);
    }
}
static BOOL Near(CGFloat a, CGFloat b) { return fabs(a - b) < 0.6; }
static BOOL BelongsTo(UIView *hit, UIView *action) {
    return hit == action || [hit isDescendantOfView:action];
}
@interface FixtureActionView : UIControl
@property(nonatomic, strong) UIAlertAction *action;
@end
@implementation FixtureActionView
- (id)valueForKey:(NSString *)key {
    return [key isEqualToString:@"_action"] ? self.action : [super valueForKey:key];
}
@end
@interface ReentrantCard : UIView
@property(nonatomic) NSUInteger passes;
@end
@implementation ReentrantCard
- (void)layoutSubviews {
    [super layoutSubviews];
    self.passes++;
    if (self.passes == 3) fprintf(stderr, "STACK %s\n", [NSThread.callStackSymbols.description UTF8String]);
    if (self.passes == 2 || self.passes == 10 || self.passes == 490) {
        fprintf(stderr, "PASS %lu card=%s bounds=%s\n", (unsigned long)self.passes, NSStringFromCGRect(self.frame).UTF8String, NSStringFromCGRect(self.bounds).UTF8String);
        for (UIView *v in self.subviews) fprintf(stderr, " CHILD %s frame=%s bounds=%s\n", NSStringFromClass(v.class).UTF8String, NSStringFromCGRect(v.frame).UTF8String, NSStringFromCGRect(v.bounds).UTF8String);
    }
    Check(self.passes < 500, @"layout does not recurse indefinitely");
    YuGlassAlertApplyLayout(self);
}
@end

static void VerifyGeometry(UIView *card, NSString *name, BOOL hitTests) {
    NSArray<UIView *> *actions = YGLCollectActionViews(card);
    Check(actions.count == 3, [name stringByAppendingString:@": native three action discovery"]);
    CGFloat contentBottom = 0;
    YGLTitleTopInset(card, actions, &contentBottom);
    CGFloat previousBottom = contentBottom + 2;
    for (NSUInteger i = 0; i < actions.count; i++) {
        UIView *action = actions[i];
        CGRect rect = [action convertRect:action.bounds toView:card];
        Check(Near(rect.origin.x, 20) && Near(rect.size.width, card.bounds.size.width - 40),
              [NSString stringWithFormat:@"%@: horizontal inset row=%lu rect=%@ card=%@", name, (unsigned long)i, NSStringFromCGRect(rect), NSStringFromCGRect(card.bounds)]);
        Check(Near(rect.size.height, 50), [name stringByAppendingString:@": pill height"]);
        Check(Near(rect.origin.y - previousBottom, 10), [name stringByAppendingString:@": content/row spacing"]);
        previousBottom = CGRectGetMaxY(rect);
        CALayer *pill = objc_getAssociatedObject(action, &kYGLPillLayerKey);
        Check(pill && CGRectEqualToRect(pill.frame, action.bounds), @"pill and hit row coincide");
        Check(Near(pill.cornerRadius, 25), @"pill radius");
        if (hitTests) {
            for (NSNumber *fraction in @[@0.05, @0.5, @0.95]) {
                CGPoint p = CGPointMake(CGRectGetMinX(rect) + rect.size.width * fraction.doubleValue,
                                        CGRectGetMidY(rect));
                UIView *hit = [card hitTest:p withEvent:nil];
                Check(BelongsTo(hit, action), [NSString stringWithFormat:@"%@: hit row %lu at %@ (got %@)",
                    name, (unsigned long)i, fraction, NSStringFromClass(hit.class)]);
            }
        }
    }
    Check(Near(card.bounds.size.height - previousBottom, 15.5), @"bottom padding");
}

static void RunFixture(UIWindow *window) {
    ReentrantCard *card = [[ReentrantCard alloc] initWithFrame:CGRectMake(30, 70, 328, 280)];
    [window.rootViewController.view addSubview:card];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [card.widthAnchor constraintEqualToConstant:328],
        ({ NSLayoutConstraint *h = [card.heightAnchor constraintEqualToConstant:280]; h.priority = 750; h; }),
        [card.centerXAnchor constraintEqualToAnchor:window.rootViewController.view.centerXAnchor],
        [card.topAnchor constraintEqualToAnchor:window.rootViewController.view.topAnchor constant:70]
    ]];
    UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(15, 20, 298, 40)];
    label.numberOfLines = 0;
    label.text = @"A message whose final line determines the first action's position.";
    [card addSubview:label];
    UIView *outer = [[UIView alloc] initWithFrame:CGRectMake(0, 100, 328, 180)];
    UIView *inner = [[UIView alloc] initWithFrame:CGRectMake(10, 0, 308, 160)];
    outer.clipsToBounds = YES;
    inner.clipsToBounds = YES;
    [card addSubview:outer]; [outer addSubview:inner];
    NSMutableArray *actions = [NSMutableArray array];
    for (NSUInteger i = 0; i < 3; i++) {
        FixtureActionView *action = [[FixtureActionView alloc] initWithFrame:CGRectMake(0, i * 44, 308, 44)];
        action.action = [UIAlertAction actionWithTitle:@"Action" style:(i == 0 ? UIAlertActionStyleDestructive : UIAlertActionStyleDefault) handler:nil];
        [inner addSubview:action]; [actions addObject:action];
    }
    // Allow normal UIKit layout first, then explicitly check post-layout geometry.
    [window layoutIfNeeded];
    YuGlassAlertApplyLayout(card);
    VerifyGeometry(card, @"nested clipped fixture", YES);
    CGRect stable = card.bounds;
    for (NSUInteger i = 0; i < 30; i++) {
        // Mimic UIKit resetting ancestor/action geometry on its next native pass.
        outer.frame = CGRectMake(0, 100, 328, 180); outer.bounds = CGRectMake(0, 0, 328, 180);
        inner.frame = CGRectMake(10, 0, 308, 160); inner.bounds = CGRectMake(0, 0, 308, 160);
        for (NSUInteger j = 0; j < 3; j++) ((UIView *)actions[j]).frame = CGRectMake(0, j * 44, 308, 44);
        [card setNeedsLayout]; [window layoutIfNeeded];
        YuGlassAlertApplyLayout(card);
        VerifyGeometry(card, @"native reset", YES);
        Check(CGRectEqualToRect(stable, card.bounds), @"height does not accumulate");
    }
    YGLThreeState *snapshot = objc_getAssociatedObject(card, &kYGLThreeStateKey);
    CGRect original = snapshot.cardBounds;
    NSArray *savedViews = [snapshot.views copy];
    NSArray *savedFrames = [snapshot.frames copy];
    NSArray *savedBounds = [snapshot.bounds copy];
    buttonsEnabled = NO;
    YuGlassAlertApplyLayout(card);
    Check(CGRectEqualToRect(card.bounds, original), @"disable restores card bounds");
    for (NSUInteger i = 0; i < savedViews.count; i++) {
        UIView *view = savedViews[i];
        Check(CGRectEqualToRect(view.frame, [savedFrames[i] CGRectValue]) &&
              CGRectEqualToRect(view.bounds, [savedBounds[i] CGRectValue]), @"disable restores ancestor/action geometry");
    }
    Check(!snapshot.heightConstraint.active, @"disable removes own height constraint");
    buttonsEnabled = YES;
    YuGlassAlertApplyLayout(card);
    VerifyGeometry(card, @"reenable", YES);
    [(UIView *)actions.lastObject removeFromSuperview];
    YuGlassAlertApplyLayout(card);
    Check(objc_getAssociatedObject(card, &kYGLThreeStateKey) == nil, @"three to two clears state");
    [card removeFromSuperview];
}

static UIView *FindCard(UIView *view) {
    if ([NSStringFromClass(view.class) isEqualToString:@"_UIAlertControllerView"]) return view;
    for (UIView *child in view.subviews) { UIView *found = FindCard(child); if (found) return found; }
    return nil;
}
@interface HarnessDelegate : UIResponder <UIApplicationDelegate>
@property(nonatomic, strong) UIWindow *window;
@property(nonatomic, strong) UIAlertController *alert;
@end
@implementation HarnessDelegate
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options {
    (void)application; (void)options;
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.window.rootViewController = [UIViewController new];
    [self.window makeKeyAndVisible];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        RunFixture(self.window);
        self.alert = [UIAlertController alertControllerWithTitle:@"Remove App?" message:@"The app stays in your library when removed from the home screen." preferredStyle:UIAlertControllerStyleAlert];
        for (NSUInteger i = 0; i < 3; i++)
            [self.alert addAction:[UIAlertAction actionWithTitle:@[@"Delete App", @"Remove from Home Screen", @"Cancel"][i]
                style:(i == 0 ? UIAlertActionStyleDestructive : (i == 2 ? UIAlertActionStyleCancel : UIAlertActionStyleDefault)) handler:nil]];
        [self.window.rootViewController presentViewController:self.alert animated:NO completion:^{
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                UIView *card = FindCard(self.alert.view);
                Check(card != nil, @"real UIAlertController card discovery");
                YuGlassAlertApplyLayout(card);
                [self.window layoutIfNeeded];
                YuGlassAlertApplyLayout(card);
                VerifyGeometry(card, @"real UIAlertController", YES);
                for (NSUInteger i = 0; i < 10; i++) {
                    [card setNeedsLayout]; [self.window layoutIfNeeded]; YuGlassAlertApplyLayout(card);
                    VerifyGeometry(card, @"real UIKit relayout", YES);
                }
                // Two-action styling stays on native frames and original insets.
                YuGlassAlertTeardownLayout(card);
                Check(objc_getAssociatedObject(card, &kYGLThreeStateKey) == nil, @"real teardown");
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    Check(objc_getAssociatedObject(card, &kYGLThreeStateKey) == nil, @"teardown cancels pending pass");
                    NSDictionary *report = @{@"status": @"passed", @"checks": @(checks), @"runtime": UIDevice.currentDevice.systemVersion,
                        @"coverage": @[@"real UIAlertController", @"nested clipped ancestors", @"AutoLayout resets", @"hit testing", @"idempotence", @"disable/reenable", @"3 to 2", @"pending teardown"]};
                    NSData *json = [NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil];
                    [json writeToFile:[NSHomeDirectory() stringByAppendingPathComponent:@"Documents/layout-report.json"] atomically:YES];
                    puts([[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding].UTF8String);
                    exit(0);
                });
            });
        }];
    });
    return YES;
}
@end
int main(int argc, char **argv) {
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(HarnessDelegate.class)); }
}
