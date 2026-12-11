// Names shared by the tweak (SpringBoard), the Settings pane and the
// Control Center switch.

#import <Foundation/Foundation.h>

#define kCPPrefsDomain    CFSTR("com.adarsh.carprivacy")
#define kCPStateDomain    CFSTR("com.adarsh.carprivacy.state")
#define kCPPrefsChanged   "com.adarsh.carprivacy/prefsChanged"
#define kCPStatusRequest  "com.adarsh.carprivacy/statusRequest"

// Cars are identified by a short ID: "bt-<address>" for a Bluetooth device,
// "cp-<serial or name>" for a CarPlay unit, "carplay" when CarPlay gives no
// identity. Per-car settings live under "car_<id>_<setting>".

static inline NSString *CPSanitizedID(NSString *raw) {
    NSMutableString *out = [NSMutableString string];
    NSString *lower = raw.lowercaseString;
    for (NSUInteger i = 0; i < lower.length; i++) {
        unichar c = [lower characterAtIndex:i];
        if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) [out appendFormat:@"%C", c];
    }
    return out;
}

static inline NSString *CPBluetoothCarID(NSString *address) {
    return [@"bt-" stringByAppendingString:CPSanitizedID(address)];
}

static inline NSString *CPCarKey(NSString *carID, NSString *setting) {
    return [NSString stringWithFormat:@"car_%@_%@", carID, setting];
}

// Settings-side helpers (the tweak reads through its own typed accessors).

#import <notify.h>

static inline id CPPrefsRead(NSString *key) {
    return CFBridgingRelease(CFPreferencesCopyAppValue((__bridge CFStringRef)key, kCPPrefsDomain));
}

static inline void CPPrefsWrite(NSString *key, id value) {
    CFPreferencesSetAppValue((__bridge CFStringRef)key, (__bridge CFPropertyListRef)value, kCPPrefsDomain);
    CFPreferencesAppSynchronize(kCPPrefsDomain);
    notify_post(kCPPrefsChanged);
}
