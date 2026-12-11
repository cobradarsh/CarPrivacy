// Private iOS interfaces used by CarPrivacy.
// Everything here is looked up at runtime (NSClassFromString / respondsToSelector)
// so a missing class or method on a given iOS build is a no-op, not a crash.
// Names were checked against the iOS 16.5 (20F66) shared cache and SDK stubs.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreLocation/CoreLocation.h>

#pragma mark - UserNotificationsKit (notification routing inside SpringBoard)

@interface NCNotificationOptions : NSObject <NSCopying, NSMutableCopying>
@property (nonatomic, readonly) NSUInteger contentPreviewSetting;
@property (nonatomic, readonly) BOOL shouldAnnounceForCarPlay;   // Siri reads it aloud in the car
@end

@interface NCMutableNotificationOptions : NCNotificationOptions
- (void)setContentPreviewSetting:(NSUInteger)setting;
- (void)setShouldAnnounceForCarPlay:(BOOL)announce;
@end

@interface NCNotificationRequest : NSObject <NSCopying, NSMutableCopying>
@property (nonatomic, copy, readonly) NSString *sectionIdentifier;   // app bundle ID
@property (nonatomic, copy, readonly) NSSet *requestDestinations;    // e.g. BulletinDestinationBanner, BulletinDestinationCar
@property (nonatomic, readonly) NCNotificationOptions *options;
@end

@interface NCMutableNotificationRequest : NCNotificationRequest
- (void)setRequestDestinations:(NSSet *)destinations;
- (void)setOptions:(NCNotificationOptions *)options;
@end

@protocol CPNotificationDestination <NSObject>
@optional
- (NSString *)identifier;
@end

@interface NCNotificationDispatcher : NSObject
- (void)postNotificationWithRequest:(NCNotificationRequest *)request;
- (void)modifyNotificationWithRequest:(NCNotificationRequest *)request;
- (void)addDestination:(id<CPNotificationDestination>)destination;
- (void)registerDestination:(id<CPNotificationDestination>)destination;
@end

#pragma mark - SpringBoard

// Owns the CarPlay destination (SBNotificationCarPlayDestination on iOS 16).
@interface SBNCNotificationDispatcher : NSObject
- (id)carDestination;
@end

@interface SpringBoard : UIApplication
- (SBNCNotificationDispatcher *)notificationDispatcher;
@end

#pragma mark - CoreLocation (private)

@interface CLLocationManager (CarPrivacyPrivate)
+ (void)setLocationServicesEnabled:(BOOL)enabled;
@end

#pragma mark - BluetoothManager.framework

@interface BluetoothDevice : NSObject
- (NSString *)name;
- (NSString *)address;
@end

@interface BluetoothManager : NSObject
+ (instancetype)sharedInstance;
- (BOOL)available;
- (NSArray<BluetoothDevice *> *)connectedDevices;
- (NSArray<BluetoothDevice *> *)pairedDevices;
@end

#pragma mark - CarKit.framework

@interface CARSession : NSObject
- (id)MFiCertificateSerialNumber;   // identifies the car's CarPlay hardware
- (id)configuration;                // CARSessionConfiguration: vehicleName, name, ...
@end

@protocol CARSessionObserving <NSObject>
@optional
- (void)sessionDidConnect:(id)session;
- (void)sessionDidDisconnect:(id)session;
@end

@interface CARSessionStatus : NSObject
@property (nonatomic, readonly) id currentSession;
- (void)addSessionObserver:(id<CARSessionObserving>)observer;
- (void)removeSessionObserver:(id<CARSessionObserving>)observer;
@end
