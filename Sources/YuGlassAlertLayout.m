#import "YuGlassAlertLayout.h"

#import "YuGlassAlertConfig.h"
#import "YuGlassAlertLiquid.h"
#import "YuGlassAlertGlass.h"

#import <objc/runtime.h>
#import <QuartzCore/QuartzCore.h>

// iOS 26 button metrics (points).
static const CGFloat kYGLContentInset = 15.0;
static const CGFloat kYGLWideCardWidth = 328.0;
static const CGFloat kYGLExtraCardHeight = 112.0;

static const void *kYGLPillLayerKey = &kYGLPillLayerKey;
static const void *kYGLPillSavedFrameKey = &kYGLPillSavedFrameKey;
static const void *kYGLWideCardKey = &kYGLWideCardKey;
static const void *kYGLCardHeightConstraintKey = &kYGLCardHeightConstraintKey;
static const void *kYGLCardCenterConstraintKey = &kYGLCardCenterConstraintKey;
static const void *kYGLCardBaseHeightKey = &kYGLCardBaseHeightKey;
static const void *kYGLCardOriginalHeightConstantKey = &kYGLCardOriginalHeightConstantKey;
static const void *kYGLCardOwnHeightConstraintKey = &kYGLCardOwnHeightConstraintKey;
static const void *kYGLCardBaseCenterConstantKey = &kYGLCardBaseCenterConstantKey;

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
        if (!CGRectEqualToRect(CGRectIntegral(label.frame), CGRectIntegral(frame))) {
            label.frame = frame;
        }
        label.preferredMaxLayoutWidth = target;
    }
}

static BOOL YGLLayoutHasContent(UIView *view) {
    if ([view isKindOfClass:[UILabel class]] || [view isKindOfClass:[UIButton class]]) return YES;
    for (UIView *sub in view.subviews) {
        if (YGLLayoutHasContent(sub)) return YES;
    }
    return NO;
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
static void YGLStylePill(UIView *actionView, UIView *card, BOOL dark, CGFloat scale) {
    const CGSize size = actionView.bounds.size;
    if (size.width < 8.0 || size.height < 8.0) return;
    (void)card;
    (void)scale;

    CALayer *pill = objc_getAssociatedObject(actionView, &kYGLPillLayerKey);
    if (pill == nil) {
        pill = [CALayer layer];
        pill.zPosition = -10.0;
        objc_setAssociatedObject(actionView, &kYGLPillLayerKey, pill, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [actionView.layer insertSublayer:pill atIndex:0];
    }

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    pill.frame = actionView.layer.bounds;
    pill.cornerRadius = size.height * 0.5;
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
            label.attributedText = text;
        }
        label.textColor = [UIColor whiteColor];
    }
    [CATransaction commit];
}

// Give the alert extra vertical room while keeping its original top edge fixed.
// The height and center constraints are retained on the card and updated on
// every pass, so UIKit's presentation relayout cannot compress the action row.
static BOOL YGLConstraintIsHeightForCard(NSLayoutConstraint *constraint, UIView *card) {
    return (constraint.firstItem == card && constraint.firstAttribute == NSLayoutAttributeHeight) ||
           (constraint.secondItem == card && constraint.secondAttribute == NSLayoutAttributeHeight);
}

static void YGLExpandCardDownward(UIView *card) {
    if (card.superview == nil) return;
    NSNumber *baseValue = objc_getAssociatedObject(card, &kYGLCardBaseHeightKey);
    CGFloat baseHeight = baseValue != nil ? baseValue.doubleValue : CGRectGetHeight(card.bounds);
    if (baseHeight < 120.0) return;
    if (baseValue == nil) {
        objc_setAssociatedObject(card, &kYGLCardBaseHeightKey, @(baseHeight), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    NSLayoutConstraint *height = objc_getAssociatedObject(card, &kYGLCardHeightConstraintKey);
    if (height == nil) {
        UIView *constraintOwner = card.superview;
        while (constraintOwner != nil && height == nil) {
            for (NSLayoutConstraint *constraint in constraintOwner.constraints) {
                if (YGLConstraintIsHeightForCard(constraint, card)) { height = constraint; break; }
            }
            constraintOwner = constraintOwner.superview;
        }
        if (height == nil) {
            height = [card.heightAnchor constraintEqualToConstant:baseHeight + kYGLExtraCardHeight];
            height.priority = 999.0;
            height.active = YES;
        }
        objc_setAssociatedObject(card, &kYGLCardHeightConstraintKey, height, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    height.constant = baseHeight + kYGLExtraCardHeight;

    NSLayoutConstraint *center = objc_getAssociatedObject(card, &kYGLCardCenterConstraintKey);
    if (center == nil) {
        UIView *constraintOwner = card.superview;
        while (constraintOwner != nil && center == nil) {
            for (NSLayoutConstraint *constraint in constraintOwner.constraints) {
                BOOL centerY = (constraint.firstItem == card && constraint.firstAttribute == NSLayoutAttributeCenterY) ||
                               (constraint.secondItem == card && constraint.secondAttribute == NSLayoutAttributeCenterY);
                if (centerY) { center = constraint; break; }
            }
            constraintOwner = constraintOwner.superview;
        }
        if (center != nil) objc_setAssociatedObject(card, &kYGLCardCenterConstraintKey, center, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (center != nil && objc_getAssociatedObject(card, &kYGLCardBaseCenterConstantKey) == nil) {
        NSNumber *baseCenter = objc_getAssociatedObject(card, &kYGLCardBaseCenterConstantKey);
        if (baseCenter == nil) {
            baseCenter = @(center.constant);
            objc_setAssociatedObject(card, &kYGLCardBaseCenterConstantKey, baseCenter, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        CGFloat direction = center.firstItem == card ? 1.0 : -1.0;
        center.constant = baseCenter.doubleValue + direction * kYGLExtraCardHeight * 0.5;
    }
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
    NSLayoutConstraint *height = objc_getAssociatedObject(card, &kYGLCardHeightConstraintKey);
    NSNumber *baseHeight = objc_getAssociatedObject(card, &kYGLCardBaseHeightKey);
    if (height != nil && baseHeight != nil) height.constant = baseHeight.doubleValue;
    NSLayoutConstraint *center = objc_getAssociatedObject(card, &kYGLCardCenterConstraintKey);
    NSNumber *baseCenter = objc_getAssociatedObject(card, &kYGLCardBaseCenterConstantKey);
    if (center != nil && baseCenter != nil) center.constant = baseCenter.doubleValue;
    objc_setAssociatedObject(card, &kYGLCardHeightConstraintKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(card, &kYGLCardCenterConstraintKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(card, &kYGLCardBaseHeightKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(card, &kYGLCardBaseCenterConstantKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    for (UIView *actionView in YGLCollectActionViews(card)) {
        YGLRestoreFrame(actionView);
        CALayer *pill = objc_getAssociatedObject(actionView, &kYGLPillLayerKey);
        [pill removeFromSuperlayer];
        objc_setAssociatedObject(actionView, &kYGLPillLayerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    YGLRestoreHairlines(card);
}

static const void *kYGLPendingLayoutKey = &kYGLPendingLayoutKey;

static void YGLApplyLayoutNow(UIView *card);

// Apply at once, then once more after the presentation animation has settled:
// the alert re-lays out while it animates in, and the last pass has to win.
void YuGlassAlertApplyLayout(UIView *card) {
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

static void YGLApplyLayoutNow(UIView *card) {
    if (card == nil || card.window == nil) return;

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
    if (actions.count == 0) return;

    BOOL dark = (card.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
    CGFloat scale = card.window.screen.scale > 0 ? card.window.screen.scale : 3.0;

    YGLExpandCardDownward(card);
    [card.superview setNeedsLayout];
    YGLHideHairlines(card);
    YGLWidenCard(card);
    YGLSpanContent(card);

    if (actions.count != 2) {
        // One row, or three and more: keep UIKit's stacking, just capsule each row.
        for (UIView *actionView in actions) {
            YGLStylePill(actionView, card, dark, scale);
        }
        return;
    }

    UIView *top = actions[0];
    UIView *bottom = actions[1];
    UIView *container = bottom.superview;
    if (container == nil || top.superview != container) {
        for (UIView *actionView in actions) YGLStylePill(actionView, card, dark, scale);
        return;
    }
    if (objc_getAssociatedObject(bottom, &kYGLPillSavedFrameKey) == nil) {
        const CGRect originalTop = top.frame;
        const CGRect originalBottom = bottom.frame;
        objc_setAssociatedObject(bottom, &kYGLPillSavedFrameKey, [NSValue valueWithCGRect:originalBottom],
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(top, &kYGLPillSavedFrameKey, [NSValue valueWithCGRect:originalTop],
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        (void)originalBottom;
        (void)originalTop;
    }

    // iOS 26 proportions, measured off the reference alert: the pills are 31.5%
    // of the card height, 8% off the bottom, 5% in from the sides.
    const CGFloat sideInset = MAX(size.width * 0.05, 14.0);
    const CGFloat pillGap = MAX(size.width * 0.032, 10.0);
    CGFloat pillHeight = MIN(MAX(size.height * 0.315, 44.0), 58.0);
    const CGFloat bottomInset = MAX(size.height * 0.08, 10.0);

    const CGFloat pillWidth = (size.width - 2.0 * sideInset - pillGap) * 0.5;
    if (pillWidth < 40.0) return;
    const CGFloat pillY = size.height - bottomInset - pillHeight;

    CGRect leftInCard = CGRectMake(sideInset, pillY, pillWidth, pillHeight);
    CGRect rightInCard = CGRectMake(sideInset + pillWidth + pillGap, pillY, pillWidth, pillHeight);

    CGRect left = [card convertRect:leftInCard toView:container];
    CGRect right = [card convertRect:rightInCard toView:container];

    // The actions container should only hold the two rows; anything else in it
    // is a separator or a decoration.
    for (UIView *sibling in container.subviews) {
        if (sibling == top || sibling == bottom) continue;
        if (![sibling ygl_isActionView] && YGLLayoutHasContent(sibling) == NO) sibling.hidden = YES;
    }

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    // Width/x via frame (unconstrained, sticks); y via a pure translation
    // transform so Auto Layout cannot pull the rows back to the bottom.
    top.transform = CGAffineTransformIdentity;
    CGRect topFrame = top.frame;
    CGRect topWanted = topFrame;
    topWanted.origin.x = left.origin.x;
    topWanted.size.width = left.size.width;
    if (!CGRectEqualToRect(topFrame, topWanted)) top.frame = topWanted;
    CGAffineTransform topShift = CGAffineTransformMakeTranslation(0, left.origin.y - topWanted.origin.y);
    if (!CGAffineTransformEqualToTransform(top.transform, topShift)) top.transform = topShift;

    bottom.transform = CGAffineTransformIdentity;
    CGRect bottomFrame = bottom.frame;
    CGRect bottomWanted = bottomFrame;
    bottomWanted.origin.x = right.origin.x;
    bottomWanted.size.width = right.size.width;
    if (!CGRectEqualToRect(bottomFrame, bottomWanted)) bottom.frame = bottomWanted;
    CGAffineTransform bottomShift = CGAffineTransformMakeTranslation(0, right.origin.y - bottomWanted.origin.y);
    if (!CGAffineTransformEqualToTransform(bottom.transform, bottomShift)) bottom.transform = bottomShift;
    [CATransaction commit];

    YGLStylePill(top, card, dark, scale);
    YGLStylePill(bottom, card, dark, scale);
}