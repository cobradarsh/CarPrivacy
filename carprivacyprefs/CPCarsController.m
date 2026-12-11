// Per-car rules.
// CPCarsController lists every known car; CPCarRulesController edits one car's
// own rules, stored under "car_<id>_<setting>" (see Shared.h).

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>
#import <dlfcn.h>
#import "../Shared.h"

@interface PSSpecifier (CarPrivacy)
- (void)setValues:(NSArray *)values titles:(NSArray *)titles shortTitles:(NSArray *)shortTitles;
@end

@interface BluetoothDevice : NSObject
- (NSString *)name;
- (NSString *)address;
@end

@interface BluetoothManager : NSObject
+ (instancetype)sharedInstance;
- (NSArray<BluetoothDevice *> *)pairedDevices;
@end

@interface CPCarRulesController : PSListController
@end

@interface CPCarsController : PSListController
@end

#pragma mark - List of cars

@implementation CPCarsController

- (instancetype)init {
    if ((self = [super init])) {
        dlopen("/System/Library/PrivateFrameworks/BluetoothManager.framework/BluetoothManager", RTLD_LAZY);
    }
    return self;
}

- (NSString *)title {
    return @"Per-Car Rules";
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadSpecifiers]; // refresh each car's Custom / Default label
}

// Every car CarPrivacy has seen connect, plus the chosen Bluetooth devices.
- (NSDictionary<NSString *, NSString *> *)knownCars {
    NSMutableDictionary *cars = [NSMutableDictionary dictionary];

    CFPreferencesAppSynchronize(kCPStateDomain);
    id seen = CFBridgingRelease(CFPreferencesCopyAppValue(CFSTR("seenCars"), kCPStateDomain));
    if ([seen isKindOfClass:NSDictionary.class]) {
        [(NSDictionary *)seen enumerateKeysAndObjectsUsingBlock:^(NSString *carID, NSDictionary *info, BOOL *stop) {
            if (![carID isKindOfClass:NSString.class] || ![info isKindOfClass:NSDictionary.class]) return;
            NSString *name = [info[@"name"] isKindOfClass:NSString.class] ? info[@"name"] : carID;
            NSString *kind = [info[@"kind"] isKindOfClass:NSString.class] ? info[@"kind"] : @"Car";
            cars[carID] = [NSString stringWithFormat:@"%@ (%@)", name, kind];
        }];
    }

    BluetoothManager *manager = [NSClassFromString(@"BluetoothManager") sharedInstance];
    NSArray *paired = [manager respondsToSelector:@selector(pairedDevices)] ? manager.pairedDevices : @[];
    id chosen = CPPrefsRead(@"carDevices");
    for (NSString *address in [chosen isKindOfClass:NSArray.class] ? chosen : @[]) {
        if (![address isKindOfClass:NSString.class]) continue;
        NSString *carID = CPBluetoothCarID(address);
        if (cars[carID]) continue;
        NSString *name = address;
        for (BluetoothDevice *device in paired) {
            if ([device.address caseInsensitiveCompare:address] == NSOrderedSame && device.name.length) name = device.name;
        }
        cars[carID] = [NSString stringWithFormat:@"%@ (Bluetooth)", name];
    }
    return cars;
}

- (NSArray *)specifiers {
    if (!_specifiers) {
        NSMutableArray *specifiers = [NSMutableArray array];
        NSDictionary *cars = [self knownCars];

        PSSpecifier *group = [PSSpecifier groupSpecifierWithName:cars.count ? @"Cars" : nil];
        [group setProperty:(cars.count
                            ? @"A car marked Default uses the main CarPrivacy settings. A car that uses both CarPlay and Bluetooth appears twice; its CarPlay entry applies while CarPlay is connected."
                            : @"No cars yet. A car appears here after it connects once, or when you pick it under Car Bluetooth Devices.")
                    forKey:@"footerText"];
        [specifiers addObject:group];

        NSArray *sortedIDs = [cars keysSortedByValueUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
        for (NSString *carID in sortedIDs) {
            PSSpecifier *row = [PSSpecifier preferenceSpecifierNamed:cars[carID]
                                                              target:self
                                                                 set:NULL
                                                                 get:@selector(summaryForCar:)
                                                              detail:CPCarRulesController.class
                                                                cell:PSLinkListCell
                                                                edit:nil];
            [row setProperty:carID forKey:@"carID"];
            [row setProperty:cars[carID] forKey:@"carName"];
            [specifiers addObject:row];
        }
        _specifiers = specifiers;
    }
    return _specifiers;
}

- (id)summaryForCar:(PSSpecifier *)specifier {
    BOOL custom = [CPPrefsRead(CPCarKey([specifier propertyForKey:@"carID"], @"custom")) boolValue];
    return custom ? @"Custom" : @"Default";
}

@end

#pragma mark - One car's rules

@implementation CPCarRulesController

- (NSString *)carID {
    return [self.specifier propertyForKey:@"carID"];
}

- (NSString *)title {
    return [self.specifier propertyForKey:@"carName"] ?: @"Car";
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadSpecifiers]; // the mode may have changed on the picker page
}

- (PSSpecifier *)switchNamed:(NSString *)name setting:(NSString *)setting fallback:(BOOL)fallback {
    PSSpecifier *specifier = [PSSpecifier preferenceSpecifierNamed:name
                                                            target:self
                                                               set:@selector(setValue:specifier:)
                                                               get:@selector(valueForSpecifier:)
                                                            detail:nil
                                                              cell:PSSwitchCell
                                                              edit:nil];
    [specifier setProperty:CPCarKey(self.carID, setting) forKey:@"key"];
    [specifier setProperty:@(fallback) forKey:@"default"];
    return specifier;
}

- (PSSpecifier *)choiceNamed:(NSString *)name setting:(NSString *)setting titles:(NSArray *)titles shortTitles:(NSArray *)shortTitles {
    PSSpecifier *specifier = [PSSpecifier preferenceSpecifierNamed:name
                                                            target:self
                                                               set:@selector(setValue:specifier:)
                                                               get:@selector(valueForSpecifier:)
                                                            detail:NSClassFromString(@"PSListItemsController")
                                                              cell:PSLinkListCell
                                                              edit:nil];
    NSMutableArray *values = [NSMutableArray array];
    for (NSUInteger i = 0; i < titles.count; i++) [values addObject:@(i)];
    [specifier setValues:values titles:titles shortTitles:shortTitles];
    [specifier setProperty:CPCarKey(self.carID, setting) forKey:@"key"];
    [specifier setProperty:@0 forKey:@"default"];
    return specifier;
}

- (PSSpecifier *)appListNamed:(NSString *)name setting:(NSString *)setting {
    PSSpecifier *specifier = [PSSpecifier preferenceSpecifierNamed:name
                                                            target:self
                                                               set:NULL
                                                               get:NULL
                                                            detail:NSClassFromString(@"ATLApplicationListMultiSelectionController")
                                                              cell:PSLinkCell
                                                              edit:nil];
    [specifier setProperty:@"com.adarsh.carprivacy" forKey:@"defaults"];
    [specifier setProperty:CPCarKey(self.carID, setting) forKey:@"key"];
    [specifier setProperty:@[] forKey:@"defaultValue"];
    [specifier setProperty:@kCPPrefsChanged forKey:@"PostNotification"];
    [specifier setProperty:@[@{ @"sectionType": @"Visible" }] forKey:@"sections"];
    [specifier setProperty:@YES forKey:@"useSearchBar"];
    [specifier setProperty:@YES forKey:@"showIdentifiersAsSubtitle"];
    [specifier setProperty:@YES forKey:@"includeIdentifiersInSearch"];
    return specifier;
}

- (NSArray *)specifiers {
    if (!_specifiers) {
        NSMutableArray *specifiers = [NSMutableArray array];
        BOOL custom = [CPPrefsRead(CPCarKey(self.carID, @"custom")) boolValue];

        PSSpecifier *group = [PSSpecifier emptyGroupSpecifier];
        [group setProperty:@"When off, this car uses the main CarPrivacy settings." forKey:@"footerText"];
        [specifiers addObject:group];
        [specifiers addObject:[self switchNamed:@"Custom Rules for This Car" setting:@"custom" fallback:NO]];

        if (custom) {
            BOOL showOnly = [CPPrefsRead(CPCarKey(self.carID, @"listMode")) integerValue] == 1;

            [specifiers addObject:[PSSpecifier groupSpecifierWithName:@"Notification Privacy"]];
            [specifiers addObject:[self choiceNamed:@"Car Screen" setting:@"listMode"
                                             titles:@[@"Hide Chosen Apps", @"Show Only Chosen Apps"]
                                        shortTitles:@[@"Hide Chosen", @"Show Only"]]];
            [specifiers addObject:showOnly ? [self appListNamed:@"Apps to Show" setting:@"allowedApps"]
                                           : [self appListNamed:@"Apps to Hide" setting:@"blockedApps"]];
            [specifiers addObject:[self choiceNamed:@"Hide Previews on iPhone" setting:@"phonePreviews"
                                             titles:@[@"Off", @"Same Apps as Car Screen", @"All Apps"]
                                        shortTitles:@[@"Off", @"Same Apps", @"All Apps"]]];

            [specifiers addObject:[PSSpecifier groupSpecifierWithName:@"Location Services"]];
            [specifiers addObject:[self switchNamed:@"Auto Location Services" setting:@"locationEnabled" fallback:YES]];

            PSSpecifier *copyGroup = [PSSpecifier emptyGroupSpecifier];
            [copyGroup setProperty:@"Replaces this car's rules with a copy of the main settings, as a starting point." forKey:@"footerText"];
            [specifiers addObject:copyGroup];
            PSSpecifier *copyButton = [PSSpecifier preferenceSpecifierNamed:@"Copy From Main Settings"
                                                                     target:self set:NULL get:NULL detail:nil cell:PSButtonCell edit:nil];
            copyButton.buttonAction = @selector(copyFromMainSettings);
            [specifiers addObject:copyButton];
        }
        _specifiers = specifiers;
    }
    return _specifiers;
}

- (id)valueForSpecifier:(PSSpecifier *)specifier {
    return CPPrefsRead([specifier propertyForKey:@"key"]) ?: [specifier propertyForKey:@"default"];
}

- (void)setValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    CPPrefsWrite(key, value);
    if ([key isEqualToString:CPCarKey(self.carID, @"custom")]) [self reloadSpecifiers];
}

- (void)copyFromMainSettings {
    for (NSString *setting in @[@"listMode", @"blockedApps", @"allowedApps", @"phonePreviews", @"locationEnabled"]) {
        CPPrefsWrite(CPCarKey(self.carID, setting), CPPrefsRead(setting));
    }
    [self reloadSpecifiers];
}

@end
