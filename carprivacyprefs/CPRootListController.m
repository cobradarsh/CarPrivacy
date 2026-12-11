#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreLocation/CoreLocation.h>
#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>
#import <dlfcn.h>
#import "../Shared.h"

#if __has_include(<roothide.h>)
#import <roothide.h>
#else
#define jbroot(path) (path)
#endif

@interface CPRootListController : PSListController
@end

@implementation CPRootListController

+ (void)initialize {
    if (self != CPRootListController.class) return;
    // AltList provides the app picker; load it before Root.plist names its controller.
    dlopen(jbroot("/Library/Frameworks/AltList.framework/AltList"), RTLD_NOW);
}

- (NSArray *)specifiers {
    if (!_specifiers) {
        NSMutableArray *specifiers = [[self loadSpecifiersFromPlistName:@"Root" target:self] mutableCopy];

        // Only the app list that matches the chosen mode is shown.
        BOOL showOnly = [CPPrefsRead(@"listMode") integerValue] == 1;
        NSString *unused = showOnly ? @"blockedApps" : @"allowedApps";
        for (PSSpecifier *specifier in [specifiers copy]) {
            if ([specifier.identifier isEqualToString:unused]) [specifiers removeObject:specifier];
        }
        _specifiers = specifiers;
    }
    return _specifiers;
}

// Coming back from a sub-page: the mode (and so the visible app list) may have
// changed, and the Control Center switch may have flipped Notification Privacy.
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadSpecifiers];
}

- (void)showStatus {
    notify_post(kCPStatusRequest);

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        CFPreferencesAppSynchronize(kCPStateDomain);
        NSDictionary *status = CFBridgingRelease(CFPreferencesCopyAppValue(CFSTR("status"), kCPStateDomain));

        NSString *message;
        if (![status isKindOfClass:NSDictionary.class]) {
            message = @"No status from SpringBoard yet. Make sure CarPrivacy is installed and tweak injection is on, then respring.";
        } else {
            NSArray *hooked = status[@"hookedDestinations"];
            NSString *(^yesNo)(NSString *) = ^NSString *(NSString *key) { return [status[key] boolValue] ? @"Yes" : @"No"; };
            NSString *(^text)(NSString *) = ^NSString *(NSString *key) { return [status[key] length] ? status[key] : @"-"; };
            message = [NSString stringWithFormat:
                @"In car: %@%@\nCarPlay connected: %@\nCar Bluetooth connected: %@\nCar: %@\n"
                @"Notification Privacy: %@\nRules: %@\n\n"
                @"Location Services on: %@\nLast location action:\n%@\n\n"
                @"CarPlay screen hook:\n%@\n\nLast hidden from car screen:\n%@\n\n"
                @"Last preview hidden on iPhone:\n%@\n\nLast notification (debug):\n%@\n\nUpdated: %@",
                yesNo(@"inCar"), [status[@"simulated"] boolValue] ? @" (simulated)" : @"",
                yesNo(@"carPlayActive"), yesNo(@"bluetoothActive"), text(@"activeCar"),
                yesNo(@"privacyOn"), text(@"rules"),
                [CLLocationManager locationServicesEnabled] ? @"Yes" : @"No",
                text(@"lastLocationAction"),
                hooked.count ? [hooked componentsJoinedByString:@", "] : @"not attached (car-screen hiding will not work)",
                text(@"lastSuppressed"), text(@"lastPreviewHidden"), text(@"lastRequest"),
                status[@"updated"] ?: @"-"];
        }

        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"CarPrivacy Status"
                                                                       message:message
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"Copy" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            UIPasteboard.generalPasteboard.string = message;
        }]];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
    });
}

@end
