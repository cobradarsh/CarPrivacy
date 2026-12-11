// CarPrivacy — runs inside SpringBoard.
//
// Part 1: keeps notifications off the CarPlay screen, either for chosen apps
//         or for every app except chosen ones. Optionally also hides message
//         previews on the phone itself while it is in the car.
// Part 2: turns Location Services on when the phone joins your car
//         (CarPlay and/or chosen Bluetooth devices) and, depending on the
//         chosen mode, back off when you leave.
//
// Each car can have its own rules; a car without custom rules uses the defaults.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreLocation/CoreLocation.h>
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>
#import <substrate.h>
#import <dlfcn.h>
#import <os/lock.h>
#import "Headers/Private.h"
#import "Shared.h"

#define CPLog(fmt, ...) do { if (gDebug) NSLog(@"[CarPrivacy] " fmt, ##__VA_ARGS__); } while (0)

typedef NS_ENUM(NSInteger, CPLocationOffMode) {
    CPLocationOffModeRestore = 0, // turn off only if CarPrivacy was the one that turned it on
    CPLocationOffModeAlways  = 1, // always turn off when leaving the car
    CPLocationOffModeNever   = 2, // never turn off
};

typedef NS_ENUM(NSInteger, CPListMode) {
    CPListModeHideChosen     = 0, // hide the chosen apps
    CPListModeShowOnlyChosen = 1, // hide every app except the chosen ones
};

typedef NS_ENUM(NSInteger, CPPhonePreviews) {
    CPPhonePreviewsOff      = 0,
    CPPhonePreviewsSameApps = 1, // the apps that are hidden from the car screen
    CPPhonePreviewsAllApps  = 2,
};

// A notification's own "Show Previews: Never" value.
static const NSUInteger kCPPreviewNever = 2;

#pragma mark - Preferences

static BOOL gEnabled = YES;
static BOOL gTriggerCarPlay = YES;
static BOOL gTriggerBluetooth = YES;
static BOOL gSimulate = NO;
static BOOL gDebug = NO;
static CPLocationOffMode gOffMode = CPLocationOffModeRestore;
static double gDisconnectDelay = 20.0;
static NSSet<NSString *> *gCarAddresses;  // uppercase MAC addresses
static NSSet<NSString *> *gCarNames;      // lowercase device names

static id CPPref(NSString *key) {
    return CFBridgingRelease(CFPreferencesCopyAppValue((__bridge CFStringRef)key, kCPPrefsDomain));
}

static BOOL CPBool(NSString *key, BOOL fallback) {
    id value = CPPref(key);
    return [value respondsToSelector:@selector(boolValue)] ? [value boolValue] : fallback;
}

static NSInteger CPInteger(NSString *key, NSInteger fallback) {
    id value = CPPref(key);
    return [value respondsToSelector:@selector(integerValue)] ? [value integerValue] : fallback;
}

static NSSet<NSString *> *CPNormalizedSet(NSArray *items, BOOL uppercase) {
    NSMutableSet *set = [NSMutableSet set];
    for (id item in items) {
        if (![item isKindOfClass:NSString.class]) continue;
        NSString *s = [item stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (s.length) [set addObject:uppercase ? s.uppercaseString : s.lowercaseString];
    }
    return set;
}

static NSSet<NSString *> *CPStringSet(NSString *key) {
    id value = CPPref(key);
    NSMutableSet *set = [NSMutableSet set];
    if ([value isKindOfClass:NSArray.class]) {
        for (id item in value) if ([item isKindOfClass:NSString.class]) [set addObject:item];
    }
    return set;
}

static void CPReloadPrefs(void) {
    CFPreferencesAppSynchronize(kCPPrefsDomain);

    gEnabled          = CPBool(@"enabled", YES);
    gTriggerCarPlay   = CPBool(@"triggerCarPlay", YES);
    gTriggerBluetooth = CPBool(@"triggerBluetooth", YES);
    gSimulate         = CPBool(@"simulateInCar", NO);
    gDebug            = CPBool(@"debugLogging", NO);
    gOffMode          = (CPLocationOffMode)CPInteger(@"locationOffMode", CPLocationOffModeRestore);

    id delay = CPPref(@"disconnectDelay");
    gDisconnectDelay = [delay respondsToSelector:@selector(doubleValue)] ? MAX(0.0, [delay doubleValue]) : 20.0;

    id addresses = CPPref(@"carDevices");
    gCarAddresses = CPNormalizedSet([addresses isKindOfClass:NSArray.class] ? addresses : @[], YES);

    id names = CPPref(@"carDeviceNames");
    gCarNames = CPNormalizedSet([names isKindOfClass:NSString.class] ? [names componentsSeparatedByString:@","] : @[], NO);
}

#pragma mark - Car state

static BOOL gCarPlaySession;   // from CarKit callbacks
static BOOL gCarPlayActive;    // CarKit session or CarPlay audio route
static BOOL gBluetoothActive;  // a chosen car Bluetooth device is connected
static BOOL gInCar;
static NSString *gCarPlayCarID, *gCarPlayCarName;
static NSString *gBluetoothCarID, *gBluetoothCarName;

// The car whose rules apply right now. CarPlay wins over Bluetooth.
static NSString *CPActiveCarID(void) {
    if (gCarPlayActive) return gCarPlayCarID ?: @"carplay";
    if (gBluetoothActive) return gBluetoothCarID;
    return nil;
}

static NSString *CPActiveCarName(void) {
    if (gCarPlayActive) return gCarPlayCarName ?: @"CarPlay";
    if (gBluetoothActive) return gBluetoothCarName;
    return nil;
}

#pragma mark - Rules

// An immutable snapshot of the rules in force. Built on the main thread and
// read from SpringBoard's notification queues.
@interface CPRules : NSObject
@property (nonatomic) BOOL privacyOn;
@property (nonatomic) BOOL inCar;
@property (nonatomic) BOOL custom;                // from the car's own rules
@property (nonatomic) CPListMode listMode;
@property (nonatomic, copy) NSSet<NSString *> *apps;
@property (nonatomic) CPPhonePreviews phonePreviews;
@property (nonatomic) BOOL locationEnabled;
- (BOOL)hidesApp:(NSString *)bundleID;
@end

@implementation CPRules
- (BOOL)hidesApp:(NSString *)bundleID {
    BOOL chosen = [self.apps containsObject:bundleID];
    return self.listMode == CPListModeShowOnlyChosen ? !chosen : chosen;
}
@end

static CPRules *gRules;
static os_unfair_lock gRulesLock = OS_UNFAIR_LOCK_INIT;

static CPRules *CPCurrentRules(void) {
    os_unfair_lock_lock(&gRulesLock);
    CPRules *rules = gRules;
    os_unfair_lock_unlock(&gRulesLock);
    return rules;
}

static void CPRebuildRules(void) {
    NSString *carID = CPActiveCarID();
    BOOL custom = carID && CPBool(CPCarKey(carID, @"custom"), NO);
    NSString *(^key)(NSString *) = ^NSString *(NSString *setting) {
        return custom ? CPCarKey(carID, setting) : setting;
    };

    CPRules *rules = [CPRules new];
    rules.privacyOn = gEnabled && CPBool(@"suppressEnabled", YES);
    rules.inCar = gInCar;
    rules.custom = custom;
    rules.listMode = (CPListMode)CPInteger(key(@"listMode"), CPListModeHideChosen);
    rules.apps = CPStringSet(key(rules.listMode == CPListModeShowOnlyChosen ? @"allowedApps" : @"blockedApps"));
    rules.phonePreviews = (CPPhonePreviews)CPInteger(key(@"phonePreviews"), CPPhonePreviewsOff);
    rules.locationEnabled = gEnabled && CPBool(key(@"locationEnabled"), YES);

    os_unfair_lock_lock(&gRulesLock);
    gRules = rules;
    os_unfair_lock_unlock(&gRulesLock);
}

#pragma mark - Status (shown in Settings > CarPrivacy > Show Status)

static NSMutableSet<NSString *> *gHookedClasses;           // class names, for de-duplication
static NSMutableArray<NSString *> *gHookedDestinations;    // "Class (methods)", main thread only
static NSString *gLastSuppressed;
static NSString *gLastPreviewHidden;
static NSString *gLastRequest;
static NSString *gLastLocationAction = @"none yet";

static void CPWriteStatus(void) {
    CPRules *rules = CPCurrentRules();
    NSString *rulesSummary = [NSString stringWithFormat:@"%@, %@ %lu app(s), phone previews: %@, location: %@",
        rules.custom ? @"this car's own rules" : @"default rules",
        rules.listMode == CPListModeShowOnlyChosen ? @"show only" : @"hide",
        (unsigned long)rules.apps.count,
        rules.phonePreviews == CPPhonePreviewsAllApps ? @"hide all" : rules.phonePreviews == CPPhonePreviewsSameApps ? @"hide same apps" : @"off",
        rules.locationEnabled ? @"auto" : @"off"];

    NSDictionary *status = @{
        @"carPlayActive":      @(gCarPlayActive),
        @"bluetoothActive":    @(gBluetoothActive),
        @"simulated":          @(gSimulate),
        @"inCar":              @(gInCar),
        @"privacyOn":          @(rules.privacyOn),
        @"activeCar":          CPActiveCarName() ?: @"",
        @"rules":              rulesSummary,
        @"hookedDestinations": [gHookedDestinations copy] ?: @[],
        @"lastSuppressed":     gLastSuppressed ?: @"",
        @"lastPreviewHidden":  gLastPreviewHidden ?: @"",
        @"lastRequest":        gLastRequest ?: @"",
        @"lastLocationAction": gLastLocationAction ?: @"",
        @"updated":            NSDate.date,
    };
    CFPreferencesSetAppValue(CFSTR("status"), (__bridge CFDictionaryRef)status, kCPStateDomain);
    CFPreferencesAppSynchronize(kCPStateDomain);
}

static void CPWriteStatusOnMain(void) {
    dispatch_async(dispatch_get_main_queue(), ^{ CPWriteStatus(); });
}

// Remembers every car seen, so Settings can offer per-car rules for it.
static void CPNoteSeenCar(NSString *carID, NSString *name, NSString *kind) {
    static NSMutableSet *noted;
    if (!noted) noted = [NSMutableSet set];
    if (!carID.length) return;
    NSString *token = [NSString stringWithFormat:@"%@|%@", carID, name];
    if ([noted containsObject:token]) return;
    [noted addObject:token];

    id existing = CFBridgingRelease(CFPreferencesCopyAppValue(CFSTR("seenCars"), kCPStateDomain));
    NSMutableDictionary *cars = [existing isKindOfClass:NSDictionary.class] ? [existing mutableCopy] : [NSMutableDictionary dictionary];
    cars[carID] = @{ @"name": name ?: carID, @"kind": kind, @"lastSeen": NSDate.date };
    CFPreferencesSetAppValue(CFSTR("seenCars"), (__bridge CFDictionaryRef)cars, kCPStateDomain);
    CFPreferencesAppSynchronize(kCPStateDomain);
}

#pragma mark - Part 1: hiding notifications from CarPlay

static NSString *CPBundleID(id request) {
    if (![request respondsToSelector:@selector(sectionIdentifier)]) return nil;
    NSString *bundleID = ((NCNotificationRequest *)request).sectionIdentifier;
    return [bundleID isKindOfClass:NSString.class] && bundleID.length ? bundleID : nil;
}

static BOOL CPShouldHideFromCar(id request) {
    CPRules *rules = CPCurrentRules();
    if (!rules.privacyOn) return NO;
    NSString *bundleID = CPBundleID(request);
    return bundleID && [rules hidesApp:bundleID];
}

static void CPNoteSuppressed(id request, NSString *where) {
    NSString *bundleID = CPBundleID(request);
    CPLog(@"Hid %@ from CarPlay (%@)", bundleID, where);
    dispatch_async(dispatch_get_main_queue(), ^{
        gLastSuppressed = [NSString stringWithFormat:@"%@ via %@", bundleID, where];
        CPWriteStatus();
    });
}

// Matches "CarPlay", "BulletinDestinationCar", ... but not "Card".
static BOOL CPLooksCarRelated(id value) {
    static NSRegularExpression *regex;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        regex = [NSRegularExpression regularExpressionWithPattern:@"Car(?![a-z])" options:0 error:nil];
    });
    if (![value isKindOfClass:NSString.class]) return NO;
    NSString *s = value;
    return [regex firstMatchInString:s options:0 range:NSMakeRange(0, s.length)] != nil;
}

// Layer A: hook the CarPlay notification destination itself
// (SBNotificationCarPlayDestination on iOS 16). Hooks are installed per class
// with blocks so several candidate classes can be handled by the same code.

static BOOL CPHookBoolMethod(Class cls, SEL sel) {
    if (!class_getInstanceMethod(cls, sel)) return NO;
    __block BOOL (*orig)(id, SEL, id) = NULL;
    IMP replacement = imp_implementationWithBlock(^BOOL(id self_, id request) {
        if (CPShouldHideFromCar(request)) {
            CPNoteSuppressed(request, NSStringFromSelector(sel));
            return NO;
        }
        return orig ? orig(self_, sel, request) : YES;
    });
    MSHookMessageEx(cls, sel, replacement, (IMP *)&orig);
    return YES;
}

static BOOL CPHookVoidMethod1(Class cls, SEL sel) {
    if (!class_getInstanceMethod(cls, sel)) return NO;
    __block void (*orig)(id, SEL, id) = NULL;
    IMP replacement = imp_implementationWithBlock(^(id self_, id request) {
        if (CPShouldHideFromCar(request)) {
            CPNoteSuppressed(request, NSStringFromSelector(sel));
            return;
        }
        if (orig) orig(self_, sel, request);
    });
    MSHookMessageEx(cls, sel, replacement, (IMP *)&orig);
    return YES;
}

static BOOL CPHookVoidMethod2(Class cls, SEL sel) {
    if (!class_getInstanceMethod(cls, sel)) return NO;
    __block void (*orig)(id, SEL, id, id) = NULL;
    IMP replacement = imp_implementationWithBlock(^(id self_, id request, id other) {
        if (CPShouldHideFromCar(request)) {
            CPNoteSuppressed(request, NSStringFromSelector(sel));
            return;
        }
        if (orig) orig(self_, sel, request, other);
    });
    MSHookMessageEx(cls, sel, replacement, (IMP *)&orig);
    return YES;
}

static void CPHookCarDestinationClass(Class cls) {
    if (!cls) return;
    NSString *name = NSStringFromClass(cls);
    @synchronized (gHookedClasses) {
        if ([gHookedClasses containsObject:name]) return;
        [gHookedClasses addObject:name];
    }

    NSMutableArray *methods = [NSMutableArray array];
    if (CPHookBoolMethod(cls, @selector(canReceiveNotificationRequest:))) [methods addObject:@"canReceive"];
    if (CPHookVoidMethod1(cls, @selector(postNotificationRequest:))) [methods addObject:@"post"];
    if (CPHookVoidMethod2(cls, @selector(postNotificationRequest:forCoalescedNotification:))) [methods addObject:@"post:coalesced"];
    if (CPHookVoidMethod1(cls, @selector(modifyNotificationRequest:))) [methods addObject:@"modify"];
    if (CPHookVoidMethod2(cls, @selector(modifyNotificationRequest:forCoalescedNotification:))) [methods addObject:@"modify:coalesced"];

    NSString *summary = [NSString stringWithFormat:@"%@ (%@)", name, methods.count ? [methods componentsJoinedByString:@", "] : @"no methods found"];
    CPLog(@"Hooked CarPlay notification destination %@", summary);
    dispatch_async(dispatch_get_main_queue(), ^{
        [gHookedDestinations addObject:summary];
        CPWriteStatus();
    });
}

static BOOL CPIsCarDestination(id<CPNotificationDestination> destination) {
    if (CPLooksCarRelated(NSStringFromClass([destination class]))) return YES;
    if ([destination respondsToSelector:@selector(identifier)]) {
        return CPLooksCarRelated([destination identifier]);
    }
    return NO;
}

// Layer B: edit the request before SpringBoard routes it. Dropping the CarPlay
// destination leaves the banner / lock screen / Notification Center copies
// alone; forcing "previews: never" hides the text on the phone as well, and
// clearing the CarPlay announce flag keeps Siri from reading it aloud.

static NSSet *CPDestinationsWithoutCar(NCNotificationRequest *request) {
    if (![request respondsToSelector:@selector(requestDestinations)]) return nil;
    NSSet *destinations = request.requestDestinations;
    NSMutableSet *kept = [NSMutableSet setWithCapacity:destinations.count];
    for (id destination in destinations) {
        if (!CPLooksCarRelated(destination)) [kept addObject:destination];
    }
    return kept.count == destinations.count ? nil : kept;
}

static BOOL CPAnnouncesInCar(NCNotificationRequest *request) {
    if (![request respondsToSelector:@selector(options)]) return NO;
    NCNotificationOptions *options = request.options;
    return [options respondsToSelector:@selector(shouldAnnounceForCarPlay)] && options.shouldAnnounceForCarPlay;
}

// Applies the wanted edits to the request's options; reports which ones took.
static void CPEditOptions(NCMutableNotificationRequest *request, BOOL hidePreview, BOOL muteAnnounce,
                          BOOL *previewHidden, BOOL *announceMuted) {
    if (![request respondsToSelector:@selector(options)] || ![request respondsToSelector:@selector(setOptions:)]) return;
    NCNotificationOptions *options = request.options;
    if (![options respondsToSelector:@selector(mutableCopyWithZone:)]) return;
    NCMutableNotificationOptions *edited = [options mutableCopy];

    if (hidePreview && [edited respondsToSelector:@selector(setContentPreviewSetting:)]) {
        [edited setContentPreviewSetting:kCPPreviewNever];
        *previewHidden = YES;
    }
    if (muteAnnounce && [edited respondsToSelector:@selector(setShouldAnnounceForCarPlay:)]) {
        [edited setShouldAnnounceForCarPlay:NO];
        *announceMuted = YES;
    }
    if (*previewHidden || *announceMuted) [request setOptions:edited];
}

// Remembers how the latest notification was routed, for the status screen.
static void CPRecordRequest(NCNotificationRequest *request, NSString *bundleID) {
    NSString *destinations = @"?", *previews = @"?";
    if ([request respondsToSelector:@selector(requestDestinations)]) {
        destinations = [[request.requestDestinations.allObjects valueForKey:@"description"] componentsJoinedByString:@", "];
    }
    if ([request respondsToSelector:@selector(options)] && [request.options respondsToSelector:@selector(contentPreviewSetting)]) {
        previews = [NSString stringWithFormat:@"%lu", (unsigned long)request.options.contentPreviewSetting];
    }
    NSString *summary = [NSString stringWithFormat:@"%@ -> [%@], preview setting %@, announce in car: %@",
                         bundleID, destinations, previews, CPAnnouncesInCar(request) ? @"yes" : @"no"];
    dispatch_async(dispatch_get_main_queue(), ^{
        static CFAbsoluteTime lastWrite;
        gLastRequest = summary;
        if (CFAbsoluteTimeGetCurrent() - lastWrite < 10.0) return;
        lastWrite = CFAbsoluteTimeGetCurrent();
        CPWriteStatus();
    });
}

static NCNotificationRequest *CPProcessRequest(NCNotificationRequest *request) {
    NSString *bundleID = CPBundleID(request);
    if (!bundleID) return request;
    CPRecordRequest(request, bundleID);

    CPRules *rules = CPCurrentRules();
    if (!rules.privacyOn) return request;

    BOOL hidden = [rules hidesApp:bundleID];
    BOOL hidePreview = rules.inCar && (rules.phonePreviews == CPPhonePreviewsAllApps ||
                                       (rules.phonePreviews == CPPhonePreviewsSameApps && hidden));
    BOOL muteAnnounce = hidden && CPAnnouncesInCar(request);
    NSSet *kept = hidden ? CPDestinationsWithoutCar(request) : nil;
    if (!kept && !hidePreview && !muteAnnounce) return request;
    if (![request respondsToSelector:@selector(mutableCopyWithZone:)]) return request;

    NCMutableNotificationRequest *copy = [request mutableCopy];
    BOOL previewHidden = NO, announceMuted = NO;
    CPEditOptions(copy, hidePreview, muteAnnounce, &previewHidden, &announceMuted);

    if (kept && [copy respondsToSelector:@selector(setRequestDestinations:)]) {
        [copy setRequestDestinations:kept];
        CPNoteSuppressed(request, announceMuted ? @"request destinations + announce off" : @"request destinations");
    } else if (announceMuted) {
        CPNoteSuppressed(request, @"announce off");
    }
    if (previewHidden) {
        CPLog(@"Hid the preview of %@ on the phone", bundleID);
        dispatch_async(dispatch_get_main_queue(), ^{
            gLastPreviewHidden = bundleID;
            CPWriteStatus();
        });
    }
    return copy ?: request;
}

%hook NCNotificationDispatcher

- (void)addDestination:(id<CPNotificationDestination>)destination {
    if (CPIsCarDestination(destination)) CPHookCarDestinationClass([destination class]);
    %orig;
}

- (void)registerDestination:(id<CPNotificationDestination>)destination {
    if (CPIsCarDestination(destination)) CPHookCarDestinationClass([destination class]);
    %orig;
}

- (void)postNotificationWithRequest:(NCNotificationRequest *)request {
    %orig(CPProcessRequest(request));
}

- (void)modifyNotificationWithRequest:(NCNotificationRequest *)request {
    %orig(CPProcessRequest(request));
}

%end

#pragma mark - Part 2: Location Services

static NSUInteger gDisconnectGeneration;
static BOOL gLocationManaged;   // this drive's connect step has run

static dispatch_queue_t CPLocationQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("com.adarsh.carprivacy.location", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

// Persisted so a respring mid-drive doesn't forget who turned location on.
static BOOL CPWeEnabledLocation(void) {
    CFPreferencesAppSynchronize(kCPStateDomain);
    return CFPreferencesGetAppBooleanValue(CFSTR("weEnabledLocation"), kCPStateDomain, NULL);
}

static void CPSetWeEnabledLocation(BOOL value) {
    CFPreferencesSetAppValue(CFSTR("weEnabledLocation"), value ? kCFBooleanTrue : kCFBooleanFalse, kCPStateDomain);
    CFPreferencesAppSynchronize(kCPStateDomain);
}

static void CPNoteLocationAction(NSString *action) {
    CPLog(@"%@", action);
    dispatch_async(dispatch_get_main_queue(), ^{
        gLastLocationAction = action;
        CPWriteStatus();
    });
}

// Runs once per drive: on connect, or later if the setting is switched on mid-drive.
static void CPEnsureLocationForDrive(void) {
    if (gLocationManaged || !CPCurrentRules().locationEnabled) return;
    gLocationManaged = YES;

    dispatch_async(CPLocationQueue(), ^{
        if ([CLLocationManager locationServicesEnabled]) {
            CPNoteLocationAction(@"Car connected, Location Services already on: left as is");
            return;
        }
        [CLLocationManager setLocationServicesEnabled:YES];
        CPSetWeEnabledLocation(YES);
        CPNoteLocationAction(@"Car connected: turned Location Services on");
    });
}

static void CPApplyLocationOffPolicy(void) {
    CPLocationOffMode mode = gOffMode;
    BOOL managed = gLocationManaged;
    gLocationManaged = NO;

    dispatch_async(CPLocationQueue(), ^{
        BOOL weEnabled = CPWeEnabledLocation();
        CPSetWeEnabledLocation(NO);
        if (!managed && !weEnabled) return;

        if (![CLLocationManager locationServicesEnabled]) {
            CPNoteLocationAction(@"Car disconnected, Location Services already off");
            return;
        }

        BOOL turnOff = (mode == CPLocationOffModeAlways) || (mode == CPLocationOffModeRestore && weEnabled);
        if (turnOff) {
            [CLLocationManager setLocationServicesEnabled:NO];
            CPNoteLocationAction(@"Car disconnected: turned Location Services off");
        } else {
            CPNoteLocationAction(@"Car disconnected: left Location Services on (it was on before the drive, or mode is Leave On)");
        }
    });
}

static void CPCarDidConnect(void) {
    gDisconnectGeneration++; // cancels a pending "turn off" from a brief drop-out
    CPEnsureLocationForDrive();
}

static void CPCarDidDisconnect(void) {
    NSUInteger generation = ++gDisconnectGeneration;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(gDisconnectDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (generation != gDisconnectGeneration || gInCar) return;
        CPApplyLocationOffPolicy();
    });
}

#pragma mark - Car detection

static void CPUpdateCarState(void) {
    BOOL inCar = gEnabled && (gSimulate || (gTriggerCarPlay && gCarPlayActive) || (gTriggerBluetooth && gBluetoothActive));
    BOOL changed = inCar != gInCar;
    gInCar = inCar;
    CPRebuildRules();

    if (changed) {
        CPLog(@"Car %@ (CarPlay: %d, Bluetooth: %d, simulated: %d, car: %@)", inCar ? @"connected" : @"disconnected",
              gCarPlayActive, gBluetoothActive, gSimulate, CPActiveCarName() ?: @"-");
        if (inCar) CPCarDidConnect();
        else CPCarDidDisconnect();
    } else if (inCar) {
        CPEnsureLocationForDrive();
    }
    CPWriteStatus();
}

static BOOL CPAudioRouteIsCarPlay(void) {
    for (AVAudioSessionPortDescription *port in AVAudioSession.sharedInstance.currentRoute.outputs) {
        if ([port.portType isEqualToString:AVAudioSessionPortCarAudio]) return YES;
    }
    return NO;
}

static NSString *CPHexString(NSData *data) {
    NSMutableString *hex = [NSMutableString stringWithCapacity:data.length * 2];
    const unsigned char *bytes = data.bytes;
    for (NSUInteger i = 0; i < data.length; i++) [hex appendFormat:@"%02x", bytes[i]];
    return hex;
}

// Works out which car a CarPlay session belongs to: its MFi certificate serial
// if it has one, otherwise its name.
static void CPIdentifyCarPlaySession(id session) {
    NSString *carID = nil, *name = nil;
    @try {
        id serial = [session respondsToSelector:@selector(MFiCertificateSerialNumber)] ? [session MFiCertificateSerialNumber] : nil;
        if ([serial isKindOfClass:NSData.class] && [serial length]) serial = CPHexString(serial);
        if ([serial isKindOfClass:NSString.class] && CPSanitizedID(serial).length) {
            carID = [@"cp-" stringByAppendingString:CPSanitizedID(serial)];
        }

        id configuration = [session respondsToSelector:@selector(configuration)] ? [session configuration] : nil;
        for (NSString *key in @[@"vehicleName", @"name", @"vehicleModelName", @"modelName", @"manufacturerName"]) {
            if (![configuration respondsToSelector:NSSelectorFromString(key)]) continue;
            id value = [configuration valueForKey:key];
            if ([value isKindOfClass:NSString.class] && [value length]) { name = value; break; }
        }
    } @catch (__unused NSException *e) {}

    if (!carID && CPSanitizedID(name).length) carID = [@"cp-" stringByAppendingString:CPSanitizedID(name)];
    gCarPlayCarID = carID;
    gCarPlayCarName = name;
}

static void CPRefreshCarPlay(void) {
    gCarPlayActive = gCarPlaySession || CPAudioRouteIsCarPlay();
    if (gCarPlayActive) CPNoteSeenCar(CPActiveCarID(), CPActiveCarName(), @"CarPlay");
    CPUpdateCarState();
}

static BOOL CPIsCarBluetoothDevice(BluetoothDevice *device) {
    NSString *address = [device respondsToSelector:@selector(address)] ? device.address.uppercaseString : nil;
    NSString *name = [device respondsToSelector:@selector(name)] ? device.name.lowercaseString : nil;
    return (address && [gCarAddresses containsObject:address]) || (name && [gCarNames containsObject:name]);
}

static BOOL gDetectionStarted;

// `leaving` is the device from a disconnect notification; it can still be listed
// as connected for a moment, so it is skipped explicitly.
static void CPRefreshBluetooth(BluetoothDevice *leaving) {
    if (!gDetectionStarted) return;
    BluetoothManager *manager = [NSClassFromString(@"BluetoothManager") sharedInstance];
    NSString *leavingAddress = [leaving respondsToSelector:@selector(address)] ? leaving.address : nil;

    BluetoothDevice *matched = nil;
    for (BluetoothDevice *device in manager.connectedDevices) {
        if (leavingAddress && [device.address isEqualToString:leavingAddress]) continue;
        if (CPIsCarBluetoothDevice(device)) { matched = device; break; }
    }
    gBluetoothActive = matched != nil;
    gBluetoothCarName = matched ? (matched.name ?: matched.address) : nil;
    gBluetoothCarID = matched.address.length ? CPBluetoothCarID(matched.address) : nil;
    if (gBluetoothCarID) CPNoteSeenCar(gBluetoothCarID, gBluetoothCarName, @"Bluetooth");
    CPUpdateCarState();
}

@interface CPCarPlayObserver : NSObject <CARSessionObserving>
@end

@implementation CPCarPlayObserver
- (void)sessionDidConnect:(id)session {
    dispatch_async(dispatch_get_main_queue(), ^{
        gCarPlaySession = YES;
        CPIdentifyCarPlaySession(session);
        CPRefreshCarPlay();
    });
}
- (void)sessionDidDisconnect:(id)session {
    dispatch_async(dispatch_get_main_queue(), ^{
        gCarPlaySession = NO;
        gCarPlayCarID = gCarPlayCarName = nil;
        CPRefreshCarPlay();
    });
}
@end

static CARSessionStatus *gSessionStatus;
static CPCarPlayObserver *gCarPlayObserver;

static void CPStartDetection(void) {
    if (gDetectionStarted) return;
    gDetectionStarted = YES;

    dlopen("/System/Library/PrivateFrameworks/CarKit.framework/CarKit", RTLD_LAZY);
    dlopen("/System/Library/PrivateFrameworks/BluetoothManager.framework/BluetoothManager", RTLD_LAZY);

    // SpringBoard's own CarPlay notification destination, whatever its class is.
    SpringBoard *springBoard = (SpringBoard *)UIApplication.sharedApplication;
    if ([springBoard respondsToSelector:@selector(notificationDispatcher)]) {
        SBNCNotificationDispatcher *dispatcher = [springBoard notificationDispatcher];
        if ([dispatcher respondsToSelector:@selector(carDestination)]) {
            CPHookCarDestinationClass([[dispatcher carDestination] class]);
        }
    }

    // CarPlay (wired and wireless)
    Class statusClass = NSClassFromString(@"CARSessionStatus");
    if (statusClass) {
        gSessionStatus = [statusClass new];
        gCarPlayObserver = [CPCarPlayObserver new];
        if ([gSessionStatus respondsToSelector:@selector(addSessionObserver:)]) {
            [gSessionStatus addSessionObserver:gCarPlayObserver];
        }
        if ([gSessionStatus respondsToSelector:@selector(currentSession)]) {
            id session = gSessionStatus.currentSession;
            gCarPlaySession = session != nil;
            if (session) CPIdentifyCarPlaySession(session);
        }
    } else {
        CPLog(@"CARSessionStatus not found; falling back to the CarPlay audio route only");
    }

    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    NSOperationQueue *main = NSOperationQueue.mainQueue;

    [center addObserverForName:AVAudioSessionRouteChangeNotification object:nil queue:main usingBlock:^(NSNotification *note) {
        CPRefreshCarPlay();
    }];

    // Bluetooth
    for (NSString *name in @[@"BluetoothDeviceConnectSuccessNotification", @"BluetoothAvailabilityChangedNotification"]) {
        [center addObserverForName:name object:nil queue:main usingBlock:^(NSNotification *note) {
            CPRefreshBluetooth(nil);
        }];
    }
    [center addObserverForName:@"BluetoothDeviceDisconnectSuccessNotification" object:nil queue:main usingBlock:^(NSNotification *note) {
        CPRefreshBluetooth(note.object);
    }];
    [NSClassFromString(@"BluetoothManager") sharedInstance]; // makes BluetoothManager start posting

    CPRefreshCarPlay();
    CPRefreshBluetooth(nil);

    // If SpringBoard restarted after you left the car, finish the pending "turn off".
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (!gInCar && CPWeEnabledLocation()) CPApplyLocationOffPolicy();
    });
}

%hook SpringBoard
- (void)applicationDidFinishLaunching:(id)application {
    %orig;
    CPStartDetection();
}
%end

#pragma mark - Setup

static void CPPrefsChanged(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef userInfo) {
    dispatch_async(dispatch_get_main_queue(), ^{
        CPReloadPrefs();
        if (gDetectionStarted) CPRefreshBluetooth(nil); // re-matches the device list, then updates the car state
        else CPUpdateCarState();
    });
}

static void CPStatusRequested(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef userInfo) {
    CPWriteStatusOnMain();
}

%ctor {
    gHookedClasses = [NSMutableSet set];
    gHookedDestinations = [NSMutableArray array];
    CPReloadPrefs();
    CPRebuildRules();

    CFNotificationCenterRef darwin = CFNotificationCenterGetDarwinNotifyCenter();
    CFNotificationCenterAddObserver(darwin, NULL, CPPrefsChanged, CFSTR(kCPPrefsChanged), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(darwin, NULL, CPStatusRequested, CFSTR(kCPStatusRequest), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);

    // Known names of the CarPlay destination; anything else is caught at launch
    // through SpringBoard's dispatcher or when a destination registers.
    for (NSString *name in @[@"SBNotificationCarPlayDestination", @"SBNotificationCarDestination"]) {
        CPHookCarDestinationClass(NSClassFromString(name));
    }

    %init;
}
