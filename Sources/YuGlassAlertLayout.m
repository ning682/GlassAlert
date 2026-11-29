#import "YuGlassAlertLayout.h"

#import "YuGlassAlertConfig.h"
#import "YuGlassAlertLiquid.h"
#import "YuGlassAlertGlass.h"

#import <objc/runtime.h>
#import <QuartzCore/QuartzCore.h>

// iOS 26 button metrics (points).
static const CGFloat kYGLContentInset = 15.0;
static const CGFloat kYGLWideCardWidth = 328.0;

static const void *kYGLPillLayerKey = &kYGLPillLayerKey;
static const void *kYGLPillSavedFrameKey = &kYGLPillSavedFrameKey;
static const void *kYGLWideCardKey = &kYGLWideCardKey;
static const void *kYGLThreeStateKey = &kYGLThreeStateKey;
static const void *kYGLLayoutBusyKey = &kYGLLayoutBusyKey;
static const void *kYGLPendingLayoutKey = &kYGLPendingLayoutKey;

// Retain only descendants while the card owns this snapshot; never retain the
// card itself (that would create an associated-object cycle).
@interface YGLThreeState : NSObject
@property(nonatomic) CGRect cardBounds;
@property(nonatomic, strong) NSLayoutConstraint *heightConstraint;
@property(nonatomic, strong) NSMutableArray<UIView *> *views;
@property(nonatomic, strong) NSMutableArray<NSValue *> *frames;
@property(nonatomic, strong) NSMutableArray<NSValue *> *bounds;
@end
@implementation YGLThreeState
@end

static void YGLSaveThreeView(YGLThreeState *state, UIView *view) {
    if ([state.views containsObject:view]) return;
    [state.views addObject:view];
    [state.frames addObject:[NSValue valueWithCGRect:view.frame]];
    [state.bounds addObject:[NSValue valueWithCGRect:view.bounds]];
}

static void YGLRestoreThreeActions(UIView *card) {
    YGLThreeState *state = objc_getAssociatedObject(card, &kYGLThreeStateKey);
    if (state == nil) return;
    state.heightConstraint.active = NO;
    card.bounds = state.cardBounds;
    // Parents were saved before children; restore their coordinate spaces first.
    for (NSUInteger i = 0; i < state.views.count; i++) {
        UIView *view = state.views[i];
        view.frame = state.frames[i].CGRectValue;
        view.bounds = state.bounds[i].CGRectValue;
    }
    objc_setAssociatedObject(card, &kYGLThreeStateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static const void *kYGLHiddenHairlinesKey = &kYGLHiddenHairlinesKey;

@implementation UIView (YuGlassAlertLayoutAccess)

- (BOOL)ygl_isActionView {
    return [NSStringFromClass([self class]) containsString:@"ActionView"];
}

@end

static BOOL YGLiOS26ButtonsEnabled(void) {
    id value = [[YuGlassAlertConfig yu_glassalert_shared] yu_glassalert_valueForKey:@"iOS26Buttons"
                                                                     defaultValue:@(YES)];
    return [value isKindOfClass:[NSNumber class]] ? [value boolValue] : YES;
}

// The leaf action views, top to bottom.
static NSArray<UIView *> *YGLCollectActionViews(UIView *card) {
    NSMutableArray<UIView *> *found = [NSMutableArray array];
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:card];
    NSUInteger guard = 0;
    while (queue.count > 0 && guard++ < 800) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        for (UIView *sub in view.subviews) {
            if ([sub ygl_isActionView]) {
                [found addObject:sub];
            } else {
                [queue addObject:sub];
            }
        }
    }
    [found sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
        CGRect ra = [a convertRect:a.bounds toView:card];
        CGRect rb = [b convertRect:b.bounds toView:card];
        if (fabs(CGRectGetMinY(ra) - CGRectGetMinY(rb)) < 1.0) {
            return CGRectGetMinX(ra) < CGRectGetMinX(rb) ? NSOrderedAscending : NSOrderedDescending;
        }
        return CGRectGetMinY(ra) < CGRectGetMinY(rb) ? NSOrderedAscending : NSOrderedDescending;
    }];
    return found;
}

// Separator hairlines between the rows: any thin line across the card.
static void YGLHideHairlines(UIView *card) {
    NSMutableArray<UIView *> *hidden =
        [objc_getAssociatedObject(card, &kYGLHiddenHairlinesKey) mutableCopy] ?: [NSMutableArray array];
    const CGFloat cardWidth = CGRectGetWidth(card.bounds);
    if (cardWidth < 40.0) return;

    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:card];
    NSUInteger guard = 0;
    while (queue.count > 0 && guard++ < 800) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        for (UIView *sub in view.subviews) {
            const CGFloat h = CGRectGetHeight(sub.bounds);
            const CGFloat w = CGRectGetWidth(sub.bounds);
            NSString *name = NSStringFromClass([sub class]);
            const BOOL named = [name containsString:@"Separator"] || [name containsString:@"Hairline"];
            if (!sub.hidden && (named || (h > 0.0 && h <= 4.0 && w >= cardWidth * 0.1))) {
                sub.hidden = YES;
                [hidden addObject:sub];
                continue;
            }
            [queue addObject:sub];
        }
    }
    // Some separators are bare layers, not views.
    NSMutableArray<UIView *> *layerQueue = [NSMutableArray arrayWithObject:card];
    NSUInteger layerGuard = 0;
    while (layerQueue.count > 0 && layerGuard++ < 800) {
        UIView *view = layerQueue.firstObject;
        [layerQueue removeObjectAtIndex:0];
        for (CALayer *sublayer in view.layer.sublayers) {
            const CGFloat lh = CGRectGetHeight(sublayer.bounds);
            const CGFloat lw = CGRectGetWidth(sublayer.bounds);
            if (lh > 0.0 && lh <= 4.0 && lw >= cardWidth * 0.1) sublayer.hidden = YES;
        }
        for (UIView *sub in view.subviews) [layerQueue addObject:sub];
    }

    objc_setAssociatedObject(card, &kYGLHiddenHairlinesKey, hidden, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void YGLRestoreHairlines(UIView *card) {
    NSArray<UIView *> *hidden = objc_getAssociatedObject(card, &kYGLHiddenHairlinesKey);
    for (UIView *view in hidden) view.hidden = NO;
    objc_setAssociatedObject(card, &kYGLHiddenHairlinesKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// UIKit sized the labels for the old, narrower card (and they sit in a padded
// container), so give them the full width by hand: width, height and position.
static void YGLSpanContent(UIView *card) {
    const CGFloat cardWidth = CGRectGetWidth(card.bounds);
    if (cardWidth < 100.0) return;
    const CGFloat target = cardWidth - 2.0 * kYGLContentInset;
    if (target < 80.0) return;

    NSMutableArray<UILabel *> *labels = [NSMutableArray array];
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:card];
    NSUInteger guard = 0;
    while (queue.count > 0 && guard++ < 800) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        for (UIView *sub in view.subviews) {
            if ([sub ygl_isActionView]) continue;
            if ([sub isKindOfClass:[UILabel class]]) {
                [labels addObject:(UILabel *)sub];
            } else {
                [queue addObject:sub];
            }
        }
    }

    for (UILabel *label in labels) {
        UIView *parent = label.superview;
        if (parent == nil || label.hidden) continue;

        for (UIView *ancestor = parent; ancestor != nil && ancestor != card; ancestor = ancestor.superview) {
            ancestor.clipsToBounds = NO;
        }

        const CGRect currentInCard = [label convertRect:label.bounds toView:card];
        CGSize fit = [label sizeThatFits:CGSizeMake(target, 10000.0)];
        if (fit.width > target) fit.width = target;
        if (fit.height < 8.0) fit.height = currentInCard.size.height;

        CGRect wanted = CGRectMake(kYGLContentInset, currentInCard.origin.y, target, fit.height);
        CGRect frame = [card convertRect:wanted toView:parent];
        CGRect previous = label.frame;
        if (fabs(previous.origin.x - frame.origin.x) > 0.1 ||
            fabs(previous.origin.y - frame.origin.y) > 0.1 ||
            fabs(previous.size.width - frame.size.width) > 0.1 ||
            fabs(previous.size.height - frame.size.height) > 0.1) {
            label.frame = frame;
        }
        if (fabs(label.preferredMaxLayoutWidth - target) > 0.01)
            label.preferredMaxLayoutWidth = target;
    }
}

static UILabel *YGLFindLabel(UIView *view) {
    if ([view isKindOfClass:[UILabel class]]) return (UILabel *)view;
    for (UIView *sub in view.subviews) {
        UILabel *found = YGLFindLabel(sub);
        if (found != nil) return found;
    }
    return nil;
}

// 2 = destructive, 1 = cancel, 0 = default, -1 = unknown.
static NSInteger YGLActionStyle(UIView *actionView) {
    @try {
        id action = [actionView valueForKey:@"_action"];
        if (action != nil && [action respondsToSelector:NSSelectorFromString(@"style")]) {
            return [[action valueForKey:@"style"] integerValue];
        }
    } @catch (NSException *exception) {
    }
    return -1;
}

// Cancel: light blue. Destructive: red. Both with white labels, no white rim.
static void YGLStylePill(UIView *actionView, UIView *card, BOOL dark, CGFloat scale,
                         CGFloat horizontalInset, CGFloat verticalInset) {
    const CGSize size = actionView.bounds.size;
    if (size.width < 8.0 || size.height < 8.0) return;
    (void)card;
    (void)dark;
    (void)scale;
    horizontalInset = MIN(horizontalInset, MAX(0.0, (size.width - 80.0) * 0.5));
    verticalInset = MIN(verticalInset, MAX(0.0, (size.height - 32.0) * 0.5));

    CALayer *pill = objc_getAssociatedObject(actionView, &kYGLPillLayerKey);
    if (pill == nil) {
        pill = [CALayer layer];
        pill.zPosition = -10.0;
        objc_setAssociatedObject(actionView, &kYGLPillLayerKey, pill, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [actionView.layer insertSublayer:pill atIndex:0];
    }

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    pill.frame = CGRectInset(actionView.layer.bounds, horizontalInset, verticalInset);
    pill.cornerRadius = CGRectGetHeight(pill.bounds) * 0.5;
    pill.masksToBounds = YES;
    if (@available(iOS 13.0, *)) {
        pill.cornerCurve = kCACornerCurveContinuous;
    }
    pill.borderWidth = 0.0;

    NSInteger style = YGLActionStyle(actionView);
    UILabel *label = YGLFindLabel(actionView);
    BOOL destructive = (style == 2);
    if (style < 0 && label != nil && label.textColor != nil) {
        CGFloat r = 0, g = 0, b = 0, a = 0;
        if ([label.textColor getRed:&r green:&g blue:&b alpha:&a] && r > 0.5 && g < 0.45 && b < 0.45) {
            destructive = YES;
        }
    }
    UIColor *fill = destructive
        ? [UIColor colorWithRed:0.93 green:0.30 blue:0.27 alpha:1.0]
        : [UIColor colorWithRed:0.36 green:0.61 blue:0.96 alpha:1.0];
    pill.backgroundColor = fill.CGColor;

    if (label != nil) {
        if (label.attributedText.length > 0) {
            NSMutableAttributedString *text = [label.attributedText mutableCopy];
            [text addAttribute:NSForegroundColorAttributeName value:[UIColor whiteColor]
                         range:NSMakeRange(0, text.length)];
            if (![label.attributedText isEqualToAttributedString:text]) label.attributedText = text;
        }
        if (![label.textColor isEqual:[UIColor whiteColor]]) label.textColor = [UIColor whiteColor];
    }
    [CATransaction commit];
}

static void YGLRestoreFrame(UIView *actionView) {
    NSValue *saved = objc_getAssociatedObject(actionView, &kYGLPillSavedFrameKey);
    if (saved != nil) {
        actionView.frame = [saved CGRectValue];
        objc_setAssociatedObject(actionView, &kYGLPillSavedFrameKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

// The iOS 26 alert is wider than the iOS 16 one; nudge whatever width
// constraint already exists, once.
static void YGLWidenCard(UIView *card) {
    if (objc_getAssociatedObject(card, &kYGLWideCardKey) != nil) return;
    objc_setAssociatedObject(card, &kYGLWideCardKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    if (CGRectGetWidth(card.bounds) >= kYGLWideCardWidth - 1.0) return;

    NSMutableArray<NSLayoutConstraint *> *pool = [NSMutableArray array];
    if (card.constraints.count > 0) [pool addObjectsFromArray:card.constraints];
    if (card.superview.constraints.count > 0) [pool addObjectsFromArray:card.superview.constraints];

    BOOL changed = NO;
    for (NSLayoutConstraint *constraint in pool) {
        BOOL width = (constraint.firstItem == card && constraint.firstAttribute == NSLayoutAttributeWidth) ||
                     (constraint.secondItem == card && constraint.secondAttribute == NSLayoutAttributeWidth);
        if (!width) continue;
        if (constraint.constant > 180.0 && constraint.constant < kYGLWideCardWidth + 40.0) {
            constraint.constant = kYGLWideCardWidth;
            changed = YES;
        }
    }
    if (!changed) {
        NSLayoutConstraint *widthConstraint =
            [card.widthAnchor constraintEqualToConstant:kYGLWideCardWidth];
        widthConstraint.priority = 999.0;
        widthConstraint.active = YES;
    }
}

void YuGlassAlertTeardownLayout(UIView *card) {
    if (card == nil) return;
    NSInteger generation = [objc_getAssociatedObject(card, &kYGLPendingLayoutKey) integerValue] + 1;
    objc_setAssociatedObject(card, &kYGLPendingLayoutKey, @(generation), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    YGLRestoreThreeActions(card);
    for (UIView *actionView in YGLCollectActionViews(card)) {
        actionView.transform = CGAffineTransformIdentity;
        YGLRestoreFrame(actionView);
        CALayer *pill = objc_getAssociatedObject(actionView, &kYGLPillLayerKey);
        [pill removeFromSuperlayer];
        objc_setAssociatedObject(actionView, &kYGLPillLayerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    YGLRestoreHairlines(card);
}

static void YGLApplyLayoutNow(UIView *card);

// Apply at once, then once more after the presentation animation has settled:
// the alert re-lays out while it animates in, and the last pass has to win.
void YuGlassAlertApplyLayout(UIView *card) {
    if (card == nil || [objc_getAssociatedObject(card, &kYGLLayoutBusyKey) boolValue]) return;
    YGLApplyLayoutNow(card);

    const NSInteger generation = [objc_getAssociatedObject(card, &kYGLPendingLayoutKey) integerValue] + 1;
    objc_setAssociatedObject(card, &kYGLPendingLayoutKey, @(generation), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UIView *weakCard = card;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.08 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        UIView *settled = weakCard;
        if (settled == nil) return;
        if ([objc_getAssociatedObject(settled, &kYGLPendingLayoutKey) integerValue] != generation) return;
        YGLApplyLayoutNow(settled);
    });
}

static CGFloat YGLTitleTopInset(UIView *card, NSArray<UIView *> *actions, CGFloat *contentBottom) {
    CGFloat firstY = CGFLOAT_MAX;
    CGFloat lastY = 0.0;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:card];
    NSUInteger guard = 0;
    while (queue.count > 0 && guard++ < 800) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if ([actions containsObject:view] || view.hidden) continue;
        if ([view isKindOfClass:[UILabel class]]) {
            CGRect rect = [view convertRect:view.bounds toView:card];
            if (rect.size.height > 0 && CGRectGetMinY(rect) >= 0 && CGRectGetMaxY(rect) <= CGRectGetHeight(card.bounds)) {
                firstY = MIN(firstY, CGRectGetMinY(rect));
                lastY = MAX(lastY, CGRectGetMaxY(rect));
            }
        }
        [queue addObjectsFromArray:view.subviews];
    }
    if (contentBottom != NULL) *contentBottom = lastY;
    return firstY == CGFLOAT_MAX ? 20.0 : MIN(MAX(firstY, 16.0), 30.0);
}

// Three-action geometry is derived from the measured content, never from a
// previous card height. Keep the native hierarchy and action objects intact.
static void YGLExpandActionAncestors(UIView *action, UIView *card, CGRect target,
                                     YGLThreeState *state) {
    // Outside-in: child geometry must be measured in its final parent space.
    NSMutableArray<UIView *> *parents = [NSMutableArray array];
    for (UIView *parent = action.superview; parent != nil && parent != card; parent = parent.superview)
        [parents insertObject:parent atIndex:0];
    for (UIView *parent in parents) {
        // UIKit owns geometry for constraint-managed alert containers. Writing
        // their frame/bounds fights the next constraint pass and can keep
        // layoutIfNeeded alive indefinitely. Let Auto Layout size those; only
        // expand legacy autoresizing containers that have no constraint owner.
        if (!parent.translatesAutoresizingMaskIntoConstraints) {
            parent.clipsToBounds = NO;
            continue;
        }
        CGRect local = [card convertRect:target toView:parent];
        CGRect expanded = CGRectUnion(parent.bounds, local);
        if (CGRectEqualToRect(expanded, parent.bounds)) continue;
        YGLSaveThreeView(state, parent);
        // Preserve the mapping of existing content when expanding left/up.
        CGPoint oldOrigin = parent.bounds.origin;
        CGRect frame = parent.frame;
        frame.origin.x += expanded.origin.x - oldOrigin.x;
        frame.origin.y += expanded.origin.y - oldOrigin.y;
        frame.size = expanded.size;
        BOOL autoresizes = parent.autoresizesSubviews;
        parent.autoresizesSubviews = NO;
        parent.frame = frame;
        parent.bounds = expanded;
        parent.autoresizesSubviews = autoresizes;
    }
}

static void YGLLayoutThreeActions(UIView *card, NSArray<UIView *> *actions, CGFloat contentBottom,
                                  BOOL dark, CGFloat scale) {
    const CGFloat firstTop = contentBottom + 12.0;
    const CGFloat height = firstTop + 3.0 * 50.0 + 2.0 * 10.0 + 15.5;
    YGLThreeState *state = objc_getAssociatedObject(card, &kYGLThreeStateKey);
    if (state == nil) {
        state = [YGLThreeState new];
        state.cardBounds = card.bounds;
        state.views = [NSMutableArray array];
        state.frames = [NSMutableArray array];
        state.bounds = [NSMutableArray array];
        state.heightConstraint = [card.heightAnchor constraintEqualToConstant:height];
        state.heightConstraint.priority = 999.0;
        state.heightConstraint.identifier = @"YuGlassAlert.threeActionHeight";
        objc_setAssociatedObject(card, &kYGLThreeStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        state.heightConstraint.active = YES;
    }
    if (fabs(state.heightConstraint.constant - height) > 0.01)
        state.heightConstraint.constant = height;
    CGRect bounds = card.bounds;
    bounds.size.height = height;
    if (!CGRectEqualToRect(card.bounds, bounds)) card.bounds = bounds;
    // Finish all shared container resizing before assigning any row frame:
    // resizing a later row's ancestor can otherwise move earlier siblings.
    CGRect envelope = CGRectMake(20.0, firstTop, CGRectGetWidth(card.bounds) - 40.0, 170.0);
    for (UIView *action in actions) YGLExpandActionAncestors(action, card, envelope, state);
    for (NSUInteger index = 0; index < actions.count; index++) {
        UIView *action = actions[index];
        if (!CGAffineTransformIsIdentity(action.transform)) action.transform = CGAffineTransformIdentity;
        CGRect target = CGRectMake(20.0, firstTop + index * 60.0,
                                   CGRectGetWidth(card.bounds) - 40.0, 50.0);
        YGLSaveThreeView(state, action);
        CGRect frame = [card convertRect:target toView:action.superview];
        CGRect oldFrame = action.frame;
        if (fabs(oldFrame.origin.x - frame.origin.x) > 0.1 || fabs(oldFrame.origin.y - frame.origin.y) > 0.1 ||
            fabs(oldFrame.size.width - frame.size.width) > 0.1 || fabs(oldFrame.size.height - frame.size.height) > 0.1) {
            action.frame = frame;
            [action setNeedsLayout];
            // Let UIKit perform private action layout in its normal pass. Calling
            // layoutIfNeeded here can synchronously re-enter the alert card's
            // layoutSubviews while its hierarchy is being resized.
            // Private action layout may reassign its frame.
            if (!CGRectEqualToRect(action.frame, frame)) action.frame = frame;
        }
        YGLStylePill(action, card, dark, scale, 0.0, 0.0);
    }
}

static void YGLApplyLayoutNow(UIView *card) {
    if (card == nil || card.window == nil ||
        [objc_getAssociatedObject(card, &kYGLLayoutBusyKey) boolValue]) return;
    objc_setAssociatedObject(card, &kYGLLayoutBusyKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    @try {

    if (!YGLiOS26ButtonsEnabled()) {
        YuGlassAlertTeardownLayout(card);
        return;
    }

    const CGSize size = card.bounds.size;
    if (size.width < 60.0 || size.height < 60.0) return;

    // Action sheets are full width; leave them alone.
    CGFloat screenWidth = CGRectGetWidth(card.window.bounds);
    if (screenWidth > 0 && size.width > screenWidth * 0.9) return;

    NSArray<UIView *> *actions = YGLCollectActionViews(card);
    if (actions.count != 3) YGLRestoreThreeActions(card);
    if (actions.count == 0) return;

    BOOL dark = (card.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
    CGFloat scale = card.window.screen.scale > 0 ? card.window.screen.scale : 3.0;

    YGLHideHairlines(card);
    YGLWidenCard(card);
    YGLSpanContent(card);

    // Keep UIKit's action frames and hit targets. Create visible gaps by
    // insetting only the colored pill layer inside each native action row.
    CGFloat contentBottom = 0.0;
    CGFloat topInset = YGLTitleTopInset(card, actions, &contentBottom);
    if (actions.count == 3) {
        YGLLayoutThreeActions(card, actions, contentBottom, dark, scale);
        return;
    }
    for (UIView *actionView in actions) actionView.transform = CGAffineTransformIdentity;

    CGFloat shift = 0.0;
    CGFloat verticalInset = actions.count >= 3 ? 7.0 : 3.0;
    if (actions.count >= 2) {
        UIView *first = actions.firstObject;
        UIView *last = actions.lastObject;
        CGFloat firstTop = CGRectGetMinY([first convertRect:first.bounds toView:card]);
        CGFloat lastBottom = CGRectGetMaxY([last convertRect:last.bounds toView:card]);
        CGFloat neededUp = lastBottom + topInset + verticalInset - size.height;
        CGFloat allowedDown = firstTop - contentBottom - 10.0;
        shift = -MAX(0.0, MIN(neededUp, MAX(0.0, allowedDown)));
    }

    CGFloat horizontalInset = actions.count >= 3 ? 4.0 : 8.0;
    for (UIView *actionView in actions) {
        actionView.transform = CGAffineTransformMakeTranslation(0.0, shift);
        YGLStylePill(actionView, card, dark, scale, horizontalInset, verticalInset);
    }

    } @finally {
        objc_setAssociatedObject(card, &kYGLLayoutBusyKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}
