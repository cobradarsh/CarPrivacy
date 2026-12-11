// Control Center switch for CarPrivacy's Notification Privacy.
// On: notifications are hidden as configured. Off: everything is shown.
// Needs CCSupport; add the switch under Settings > Control Center.

#import <UIKit/UIKit.h>
#import <ControlCenterUIKit/CCUIToggleModule.h>
#import "../Shared.h"

@interface CarPrivacyCCModule : CCUIToggleModule
@end

static void CPCCPrefsChanged(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef userInfo) {
    CarPrivacyCCModule *module = (__bridge CarPrivacyCCModule *)observer;
    dispatch_async(dispatch_get_main_queue(), ^{ [module refreshState]; });
}

@implementation CarPrivacyCCModule

- (instancetype)init {
    if ((self = [super init])) {
        // Keeps the switch in step with the one in Settings.
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), (__bridge void *)self, CPCCPrefsChanged,
                                        CFSTR(kCPPrefsChanged), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    }
    return self;
}

- (void)dealloc {
    CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetDarwinNotifyCenter(), (__bridge void *)self);
}

- (UIImage *)iconGlyph {
    UIImageSymbolConfiguration *configuration = [UIImageSymbolConfiguration configurationWithPointSize:24 weight:UIImageSymbolWeightMedium];
    return [UIImage systemImageNamed:@"car.fill" withConfiguration:configuration];
}

- (UIColor *)selectedColor {
    return UIColor.systemBlueColor;
}

- (BOOL)isSelected {
    id value = CPPrefsRead(@"suppressEnabled");
    return value ? [value boolValue] : YES;
}

- (void)setSelected:(BOOL)selected {
    CPPrefsWrite(@"suppressEnabled", @(selected));
    [super refreshState];
}

@end
