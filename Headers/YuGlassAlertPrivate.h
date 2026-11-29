#pragma once

#import <UIKit/UIKit.h>

// Private UIKit class confirmed on iOS 15/16: hosts a presented UIAlertController.
// It is a plain UIView subclass, so we only need a class name for %hook.
@interface _UIAlertControllerView : UIView
@end

@interface UIView (YuGlassAlertPrivate)
- (NSString *)recursiveDescription;
@end
