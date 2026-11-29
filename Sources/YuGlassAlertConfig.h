#pragma once

#import <Foundation/Foundation.h>

@interface YuGlassAlertConfig : NSObject
+ (instancetype)yu_glassalert_shared;
- (BOOL)yu_glassalert_isEnabled;
- (id)yu_glassalert_valueForKey:(NSString *)key defaultValue:(id)defaultValue;
- (void)yu_glassalert_reload;
@end
