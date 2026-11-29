#pragma once

#import <UIKit/UIKit.h>

// Restyles the alert's action rows into the iOS 26 pill buttons: with exactly
// two actions they sit side by side at the bottom of the card. Safe to call on
// every layout pass; it is idempotent.
void YuGlassAlertApplyLayout(UIView *card);

// Puts the rows back the way UIKit laid them out.
void YuGlassAlertTeardownLayout(UIView *card);