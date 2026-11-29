#import "YuGlassAlertConfig.h"
#import "YuGlassAlertPreferences.h"

@interface YuGlassAlertConfig ()
@property (atomic, copy) NSDictionary *snapshot;
@property (nonatomic, strong) dispatch_queue_t reloadQueue;
@end

static void yu_glassalert_preferencesDidChange(CFNotificationCenterRef center, void *observer,
                                          CFStringRef name, const void *object, CFDictionaryRef info) {
    (void)center; (void)name; (void)object; (void)info;
    YuGlassAlertConfig *config = (__bridge YuGlassAlertConfig *)observer;
    dispatch_async(config.reloadQueue, ^{
        [config yu_glassalert_reload];
    });
}

@implementation YuGlassAlertConfig

+ (instancetype)yu_glassalert_shared {
    static YuGlassAlertConfig *instance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[self alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _reloadQueue = dispatch_queue_create("com.yu.glassalert.preferences", DISPATCH_QUEUE_SERIAL);
        [self yu_glassalert_reload];
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
            (__bridge const void *)self, yu_glassalert_preferencesDidChange,
            (__bridge CFStringRef)YuGlassAlertPreferencesChanged, NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately);
        // Close the window between the first read and observer registration.
        dispatch_async(_reloadQueue, ^{ [self yu_glassalert_reload]; });
    }
    return self;
}

- (void)yu_glassalert_reload {
    self.snapshot = yu_glassalert_readPreferences();
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:YuGlassAlertPreferencesChanged object:self];
    });
}

- (id)yu_glassalert_valueForKey:(NSString *)key defaultValue:(id)defaultValue {
    return self.snapshot[key] ?: defaultValue;
}

- (BOOL)yu_glassalert_isEnabled {
    id value = [self yu_glassalert_valueForKey:@"enabled" defaultValue:@(YES)];
    return [value isKindOfClass:[NSNumber class]] ? [value boolValue] : YES;
}

- (void)dealloc {
    CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                            (__bridge const void *)self);
}

@end
