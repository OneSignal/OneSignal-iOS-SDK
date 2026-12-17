/**
 * Modified MIT License
 *
 * Copyright 2020 OneSignal
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * 1. The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * 2. All copies of substantial portions of the Software may only be used in connection
 * with services provided by OneSignal.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
 * THE SOFTWARE.
 */

#import <XCTest/XCTest.h>
#import <UserNotifications/UserNotifications.h>
#import <objc/runtime.h>
#import <OneSignalCore/OneSignalCore.h>
#import <OneSignalExtension/OneSignalExtension.h>
#import "OSMigrationController.h"

@interface OSUnresponsiveClient : NSObject <IOneSignalClient>
@end

@implementation OSUnresponsiveClient

- (void)executeRequest:(OneSignalRequest *)request onSuccess:(OSResultSuccessBlock)successBlock onFailure:(OSClientFailureBlock)failureBlock {
}

@end

@interface OSPrivacyConsentMigrationTests : XCTestCase
@end

@implementation OSPrivacyConsentMigrationTests {
    id<IOneSignalClient> _originalClient;
    NSUserDefaults *_extensionStandardUserDefaults;
    NSDictionary<NSString *, id> *_originalSharedValues;
    id _originalStandardGrant;
}

static NSString * const OSTestExtensionSuiteName = @"com.onesignal.tests.extension-standard-user-defaults";

+ (NSArray<NSString *> *)sharedKeysUnderTest {
    return @[GDPR_CONSENT_GRANTED,
             OSUD_REQUIRES_USER_PRIVACY_CONSENT,
             OSUD_LEGACY_CACHED_SDK_VERSION_FOR_MIGRATION,
             OSUD_CACHED_SDK_VERSION_FOR_CORE,
             OSUD_CACHED_SDK_VERSION_FOR_OUTCOMES,
             OSUD_CACHED_SDK_VERSION_FOR_IAM,
             OSUD_RECEIVE_RECEIPTS_ENABLED,
             OSUD_NSE_PROCESSED_NOTIFICATION_IDS];
}

- (void)setUp {
    [super setUp];

    _originalClient = OneSignalCoreImpl.sharedClient;
    [OneSignalCoreImpl setSharedClient:[OSUnresponsiveClient new]];

    OneSignalUserDefaults *sharedUserDefaults = OneSignalUserDefaults.initShared;
    NSMutableDictionary<NSString *, id> *originalValues = [NSMutableDictionary new];
    for (NSString *key in OSPrivacyConsentMigrationTests.sharedKeysUnderTest) {
        originalValues[key] = [sharedUserDefaults getSavedObjectForKey:key defaultValue:nil];
    }
    _originalSharedValues = originalValues;
    _originalStandardGrant = [OneSignalUserDefaults.initStandard getSavedObjectForKey:GDPR_CONSENT_GRANTED defaultValue:nil];
    [OneSignalUserDefaults.initStandard removeValueForKey:GDPR_CONSENT_GRANTED];

    _extensionStandardUserDefaults = [[NSUserDefaults alloc] initWithSuiteName:OSTestExtensionSuiteName];
    [_extensionStandardUserDefaults removePersistentDomainForName:OSTestExtensionSuiteName];

    [self emptyTheAppGroup];
}

- (void)tearDown {
    // The extension sends its confirmed delivery from a block on the main queue, which must run before the client is restored.
    XCTestExpectation *mainQueueDrained = [self expectationWithDescription:@"main queue drained"];
    dispatch_async(dispatch_get_main_queue(), ^{
        [mainQueueDrained fulfill];
    });
    [self waitForExpectations:@[mainQueueDrained] timeout:5];
    [OneSignalCoreImpl setSharedClient:_originalClient];

    [_extensionStandardUserDefaults removePersistentDomainForName:OSTestExtensionSuiteName];
    [self restoreValue:_originalStandardGrant forKey:GDPR_CONSENT_GRANTED in:OneSignalUserDefaults.initStandard];
    for (NSString *key in OSPrivacyConsentMigrationTests.sharedKeysUnderTest) {
        [self restoreValue:_originalSharedValues[key] forKey:key in:OneSignalUserDefaults.initShared];
    }

    [super tearDown];
}

- (void)restoreValue:(id)value forKey:(NSString *)key in:(OneSignalUserDefaults *)userDefaults {
    if (value) {
        [userDefaults saveObjectForKey:key withValue:value];
    } else {
        [userDefaults removeValueForKey:key];
    }
}

/*
 SDK versions before 5.2.10 kept the grant in the app's standard UserDefaults and one version for every module.
 */
- (void)grantConsentOnSDKBelow50210 {
    [OneSignalUserDefaults.initStandard saveBoolForKey:GDPR_CONSENT_GRANTED withValue:YES];
    [OneSignalUserDefaults.initShared saveIntegerForKey:OSUD_LEGACY_CACHED_SDK_VERSION_FOR_MIGRATION withValue:50205];
}

/*
 The App Group starts empty when an app adds it in a later update.
 */
- (void)emptyTheAppGroup {
    for (NSString *key in OSPrivacyConsentMigrationTests.sharedKeysUnderTest) {
        [OneSignalUserDefaults.initShared removeValueForKey:key];
    }
    [OneSignalUserDefaults.initShared saveBoolForKey:OSUD_REQUIRES_USER_PRIVACY_CONSENT withValue:YES];
}

- (void)launchApp {
    [[OSMigrationController new] migrate];
}

/*
 The extension is a separate process that shares the App Group suite with the app but has its own standard UserDefaults.
 Here both run in one process, so a separate suite stands in for standard UserDefaults while the extension code runs.
 */
- (void)receiveNotificationInExtension {
    UNMutableNotificationContent *content = [UNMutableNotificationContent new];
    content.body = @"body";
    content.userInfo = @{
        @"aps": @{@"alert": @"body", @"mutable-content": @1},
        @"custom": @{@"i": NSUUID.UUID.UUIDString}
    };
    UNNotificationRequest *request = [UNNotificationRequest requestWithIdentifier:NSUUID.UUID.UUIDString content:content trigger:nil];

    NSUserDefaults *extensionStandardUserDefaults = _extensionStandardUserDefaults;
    Method getStandardUserDefault = class_getInstanceMethod(OneSignalUserDefaults.class, NSSelectorFromString(@"getStandardUserDefault"));
    XCTAssertTrue(getStandardUserDefault != NULL);
    IMP extensionImplementation = imp_implementationWithBlock(^NSUserDefaults *(OneSignalUserDefaults *userDefaults) {
        return extensionStandardUserDefaults;
    });
    IMP appImplementation = method_setImplementation(getStandardUserDefault, extensionImplementation);
    @try {
        [OneSignalNotificationServiceExtensionHandler didReceiveNotificationExtensionRequest:request withMutableNotificationContent:nil];
    } @finally {
        method_setImplementation(getStandardUserDefault, appImplementation);
        imp_removeBlock(extensionImplementation);
    }
}

- (long)sharedVersionForKey:(NSString *)key {
    return [OneSignalUserDefaults.initShared getSavedIntegerForKey:key defaultValue:0];
}

- (void)testGrantIsKeptWhenTheExtensionRunsBeforeTheApp {
    [self grantConsentOnSDKBelow50210];

    [self receiveNotificationInExtension];
    XCTAssertFalse([OneSignalUserDefaults.initShared keyExists:GDPR_CONSENT_GRANTED], @"The extension must not see the app's standard UserDefaults");
    [self launchApp];

    XCTAssertTrue([OneSignalUserDefaults.initShared getSavedBoolForKey:GDPR_CONSENT_GRANTED defaultValue:NO]);
    XCTAssertFalse([OSPrivacyConsentController requiresUserPrivacyConsent]);
}

- (void)testGrantIsKeptWhenTheAppRunsFirst {
    [self grantConsentOnSDKBelow50210];

    [self launchApp];

    XCTAssertTrue([OneSignalUserDefaults.initShared getSavedBoolForKey:GDPR_CONSENT_GRANTED defaultValue:NO]);
    XCTAssertFalse([OSPrivacyConsentController requiresUserPrivacyConsent]);
    // An app that goes back to an SDK below 5.2.10 still reads the grant from here.
    XCTAssertTrue([OneSignalUserDefaults.initStandard getSavedBoolForKey:GDPR_CONSENT_GRANTED defaultValue:NO]);
}

- (void)testGrantLostByAnEarlierUpdateIsRestoredOnLaunch {
    [OneSignalUserDefaults.initStandard saveBoolForKey:GDPR_CONSENT_GRANTED withValue:YES];
    [OneSignalUserDefaults.initShared saveIntegerForKey:OSUD_CACHED_SDK_VERSION_FOR_CORE withValue:50500];
    XCTAssertTrue([OSPrivacyConsentController requiresUserPrivacyConsent]);

    [self launchApp];

    XCTAssertTrue([OneSignalUserDefaults.initShared getSavedBoolForKey:GDPR_CONSENT_GRANTED defaultValue:NO]);
    XCTAssertFalse([OSPrivacyConsentController requiresUserPrivacyConsent]);
}

- (void)testOldGrantDoesNotOverwriteAWithdrawal {
    for (NSNumber *cachedVersion in @[@50205, @50500]) {
        [OneSignalUserDefaults.initStandard saveBoolForKey:GDPR_CONSENT_GRANTED withValue:YES];
        [OneSignalUserDefaults.initShared saveBoolForKey:GDPR_CONSENT_GRANTED withValue:NO];
        [OneSignalUserDefaults.initShared saveIntegerForKey:OSUD_CACHED_SDK_VERSION_FOR_CORE withValue:cachedVersion.integerValue];

        [self launchApp];

        XCTAssertFalse([OneSignalUserDefaults.initShared getSavedBoolForKey:GDPR_CONSENT_GRANTED defaultValue:YES], @"cached version %@", cachedVersion);
        XCTAssertTrue([OSPrivacyConsentController requiresUserPrivacyConsent], @"cached version %@", cachedVersion);
        XCTAssertFalse([OneSignalUserDefaults.initStandard keyExists:GDPR_CONSENT_GRANTED], @"cached version %@", cachedVersion);
    }
}

- (void)testOldRefusalDoesNotOverwriteANewerGrant {
    [OneSignalUserDefaults.initStandard saveBoolForKey:GDPR_CONSENT_GRANTED withValue:NO];
    [OneSignalUserDefaults.initShared saveBoolForKey:GDPR_CONSENT_GRANTED withValue:YES];
    [OneSignalUserDefaults.initShared saveIntegerForKey:OSUD_CACHED_SDK_VERSION_FOR_CORE withValue:50500];

    [self launchApp];

    XCTAssertTrue([OneSignalUserDefaults.initShared getSavedBoolForKey:GDPR_CONSENT_GRANTED defaultValue:NO]);
    XCTAssertFalse([OSPrivacyConsentController requiresUserPrivacyConsent]);
}

- (void)testWithdrawnConsentDoesNotReturnWhenTheAppGroupStartsEmpty {
    [self grantConsentOnSDKBelow50210];
    [self launchApp];

    [OSPrivacyConsentController consentGranted:NO];
    [self emptyTheAppGroup];
    [self launchApp];

    XCTAssertTrue([OSPrivacyConsentController requiresUserPrivacyConsent]);
}

- (void)testConsentWithdrawnOnAnEarlierVersionDoesNotReturnWhenTheAppGroupStartsEmpty {
    [OneSignalUserDefaults.initStandard saveBoolForKey:GDPR_CONSENT_GRANTED withValue:YES];
    [OneSignalUserDefaults.initShared saveBoolForKey:GDPR_CONSENT_GRANTED withValue:NO];
    [OneSignalUserDefaults.initShared saveIntegerForKey:OSUD_CACHED_SDK_VERSION_FOR_CORE withValue:50500];
    [self launchApp];

    [self emptyTheAppGroup];
    [self launchApp];

    XCTAssertTrue([OSPrivacyConsentController requiresUserPrivacyConsent]);
}

- (void)testConsentStaysMissingWhenItWasNeverGranted {
    [OneSignalUserDefaults.initShared saveIntegerForKey:OSUD_LEGACY_CACHED_SDK_VERSION_FOR_MIGRATION withValue:50205];

    [self receiveNotificationInExtension];
    [self launchApp];

    XCTAssertFalse([OneSignalUserDefaults.initShared keyExists:GDPR_CONSENT_GRANTED]);
    XCTAssertTrue([OSPrivacyConsentController requiresUserPrivacyConsent]);
}

- (void)testOutcomesAndInAppMessagesKeepTheirOwnVersions {
    [self grantConsentOnSDKBelow50210];
    long currentVersion = ONESIGNAL_VERSION.intValue;

    [self receiveNotificationInExtension];

    XCTAssertFalse([OneSignalUserDefaults.initShared keyExists:OSUD_LEGACY_CACHED_SDK_VERSION_FOR_MIGRATION]);
    XCTAssertEqual([self sharedVersionForKey:OSUD_CACHED_SDK_VERSION_FOR_OUTCOMES], currentVersion);
    XCTAssertEqual([self sharedVersionForKey:OSUD_CACHED_SDK_VERSION_FOR_IAM], 50205);

    [self launchApp];

    XCTAssertEqual([self sharedVersionForKey:OSUD_CACHED_SDK_VERSION_FOR_OUTCOMES], currentVersion);
    XCTAssertEqual([self sharedVersionForKey:OSUD_CACHED_SDK_VERSION_FOR_IAM], currentVersion);
}

@end

// TODO: Commented out 🧪
//#import "OSMigrationController.h"
//#import "OSInfluenceDataRepository.h"
//#import "OSOutcomeEventsCache.h"
//#import "OSIndirectInfluence.h"
//#import "OSIndirectNotification.h"
//#import "OSCachedUniqueOutcome.h"
//#import "OSUniqueOutcomeNotification.h"
//#import "OneSignalHelper.h"
//#import "UnitTestCommonMethods.h"
//#import "OneSignalUserDefaults.h"
//#import "OneSignalCommonDefines.h"
//#import "OSInAppMessagingDefines.h"
//#import "OneSignalUserDefaults.h"
//#import "OSInAppMessageInternal.h"
//#import "OSInAppMessagingHelpers.h"
//#import "CommonAsserts.h"
//
//@interface MigrationTests : XCTestCase
//@end
//
//@implementation MigrationTests {
//    OSMigrationController *migrationController;
//    OSInfluenceDataRepository *dataRepository;
//    OSOutcomeEventsCache *outcomesCache;
//}
//
//- (void)setUp {
//    [super setUp];
//    [UnitTestCommonMethods beforeEachTest:self];
//    migrationController = [OSMigrationController new];
//    dataRepository = [OSInfluenceDataRepository new];
//    outcomesCache = [OSOutcomeEventsCache new];
//}
//
//- (void)testNoIndirectInfluenceDataAvailableToMigrate {
//    NSArray *lastNotificationReceived = [dataRepository lastNotificationsReceivedData];
//    NSInteger sdkVersion = [OneSignalUserDefaults.initShared getSavedIntegerForKey:OSUD_CACHED_SDK_VERSION defaultValue:0];
//    XCTAssertNil(lastNotificationReceived);
//    XCTAssertEqual(0, sdkVersion);
//    [migrationController migrate];
//
//    NSArray *lastNotificationReceivedAfterMigration = [dataRepository lastNotificationsReceivedData];
//    XCTAssertNil(lastNotificationReceivedAfterMigration);
//
//    NSInteger sdkVersionAfterMigration = [OneSignalUserDefaults.initShared getSavedIntegerForKey:OSUD_CACHED_SDK_VERSION defaultValue:0];
//    XCTAssertEqual([[OneSignal sdkVersionRaw] intValue], sdkVersionAfterMigration);
//}
//
//- (void)testIndirectNotificationToIndirectInfluenceMigration {
//    NSString *notificationId = @"1234-5678-1234-5678-1234";
//    double timestamp = 10;
//    OSIndirectNotification *indirectNotification = [[OSIndirectNotification alloc] initWithParamsNotificationId:notificationId timestamp:timestamp];
//    NSMutableArray *indirectNotifications = [NSMutableArray new];
//    [indirectNotifications addObject:indirectNotification];
//
//    [NSKeyedArchiver setClassName:@"OSIndirectNotification" forClass:[OSIndirectNotification class]];
//    [dataRepository saveNotifications:indirectNotifications];
//    [NSKeyedUnarchiver setClass:[OSIndirectNotification class] forClassName:@"OSIndirectNotification"];
//    NSArray<OSIndirectNotification *> *lastNotificationReceived = [dataRepository lastNotificationsReceivedData];
//    OSIndirectNotification *lastIndirectNotificationReceived = [lastNotificationReceived objectAtIndex:0];
//    NSInteger sdkVersion = [OneSignalUserDefaults.initShared getSavedIntegerForKey:OSUD_CACHED_SDK_VERSION defaultValue:0];
//    XCTAssertTrue([lastIndirectNotificationReceived.notificationId isEqualToString:notificationId]);
//    XCTAssertEqual(1, [lastNotificationReceived count]);
//    XCTAssertEqual(0, sdkVersion);
//
//    [migrationController migrate];
//
//    NSArray<OSIndirectInfluence *> *lastNotificationReceivedAfterMigration = [dataRepository lastNotificationsReceivedData];
//    XCTAssertEqual(1, [lastNotificationReceivedAfterMigration count]);
//
//    OSIndirectInfluence *indirectInfluence = [lastNotificationReceivedAfterMigration objectAtIndex:0];
//    XCTAssertTrue([indirectInfluence.influenceId isEqualToString:notificationId]);
//    XCTAssertTrue([indirectInfluence.channelIdTag isEqualToString:@"notification_id"]);
//    XCTAssertEqual(timestamp, indirectInfluence.timestamp);
//
//    NSInteger sdkVersionAfterMigration = [OneSignalUserDefaults.initShared getSavedIntegerForKey:OSUD_CACHED_SDK_VERSION defaultValue:0];
//    XCTAssertEqual([[OneSignal sdkVersionRaw] intValue], sdkVersionAfterMigration);
//}
//
//- (void)testIndirectInfluenceToIndirectInfluenceMigration {
//    NSString *notificationId = @"1234-5678-1234-5678-1234";
//    NSString *channelId = @"notification_id";
//    double timestamp = 10;
//    OSIndirectInfluence *indirectInfluence = [[OSIndirectInfluence alloc] initWithParamsInfluenceId:notificationId forChannel:channelId timestamp:timestamp];
//    NSMutableArray *indirectNotifications = [NSMutableArray new];
//    [indirectNotifications addObject:indirectInfluence];
//
//    [dataRepository saveNotifications:indirectNotifications];
//    NSArray *lastNotificationReceived = [dataRepository lastNotificationsReceivedData];
//    NSInteger sdkVersion = [OneSignalUserDefaults.initShared getSavedIntegerForKey:OSUD_CACHED_SDK_VERSION defaultValue:0];
//    XCTAssertEqual(1, [lastNotificationReceived count]);
//    XCTAssertEqual(0, sdkVersion);
//
//    [migrationController migrate];
//
//    NSArray<OSIndirectInfluence *> *lastNotificationReceivedAfterMigration = [dataRepository lastNotificationsReceivedData];
//    XCTAssertEqual(1, [lastNotificationReceivedAfterMigration count]);
//
//    OSIndirectInfluence *indirectInfluenceAfterMigration = [lastNotificationReceivedAfterMigration objectAtIndex:0];
//    XCTAssertTrue([indirectInfluenceAfterMigration.influenceId isEqualToString:notificationId]);
//    XCTAssertTrue([indirectInfluenceAfterMigration.channelIdTag isEqualToString:channelId]);
//    XCTAssertEqual(timestamp, indirectInfluenceAfterMigration.timestamp);
//
//    NSInteger sdkVersionAfterMigration = [OneSignalUserDefaults.initShared getSavedIntegerForKey:OSUD_CACHED_SDK_VERSION defaultValue:0];
//    XCTAssertEqual([[OneSignal sdkVersionRaw] intValue], sdkVersionAfterMigration);
//}
//
//- (void)testIndirectNotificationToIndirectInfluenceMigration_NotificationServiceExtensionHandler {
//    NSString *notificationId = @"1234-5678-1234-5678-1234";
//    double timestamp = 10;
//    OSIndirectNotification *indirectNotification = [[OSIndirectNotification alloc] initWithParamsNotificationId:notificationId timestamp:timestamp];
//    NSMutableArray *indirectNotifications = [NSMutableArray new];
//    [indirectNotifications addObject:indirectNotification];
//
//    [NSKeyedArchiver setClassName:@"OSIndirectNotification" forClass:[OSIndirectNotification class]];
//    [dataRepository saveNotifications:indirectNotifications];
//    [NSKeyedUnarchiver setClass:[OSIndirectNotification class] forClassName:@"OSIndirectNotification"];
//    NSArray<OSIndirectNotification *> *lastNotificationReceived = [dataRepository lastNotificationsReceivedData];
//    OSIndirectNotification *lastIndirectNotificationReceived = [lastNotificationReceived objectAtIndex:0];
//    NSInteger sdkVersion = [OneSignalUserDefaults.initShared getSavedIntegerForKey:OSUD_CACHED_SDK_VERSION defaultValue:0];
//    XCTAssertTrue([lastIndirectNotificationReceived.notificationId isEqualToString:notificationId]);
//    XCTAssertEqual(1, [lastNotificationReceived count]);
//    XCTAssertEqual(0, sdkVersion);
//
//    // Receive notification
//    [UnitTestCommonMethods receiveNotification:@"test_notification_1" wasOpened:NO];
//
//    NSArray<OSIndirectInfluence *> *lastNotificationReceivedAfterMigration = [dataRepository lastNotificationsReceivedData];
//    XCTAssertEqual(2, [lastNotificationReceivedAfterMigration count]);
//
//    OSIndirectInfluence *indirectInfluenceMigrated = [lastNotificationReceivedAfterMigration objectAtIndex:0];
//    XCTAssertTrue([indirectInfluenceMigrated.influenceId isEqualToString:notificationId]);
//    XCTAssertTrue([indirectInfluenceMigrated.channelIdTag isEqualToString:@"notification_id"]);
//    XCTAssertEqual(timestamp, indirectInfluenceMigrated.timestamp);
//
//    OSIndirectInfluence *indirectInfluenceReceived = [lastNotificationReceivedAfterMigration objectAtIndex:1];
//    XCTAssertTrue([indirectInfluenceReceived.influenceId isEqualToString:@"test_notification_1"]);
//    XCTAssertTrue([indirectInfluenceReceived.channelIdTag isEqualToString:@"notification_id"]);
//
//    NSInteger sdkVersionAfterMigration = [OneSignalUserDefaults.initShared getSavedIntegerForKey:OSUD_CACHED_SDK_VERSION defaultValue:0];
//    XCTAssertEqual([[OneSignal sdkVersionRaw] intValue], sdkVersionAfterMigration);
//}
//
//- (void)testNoAttributedUniqueOutcomeDataAvailableToMigrate {
//    NSArray *uniqueOutcomes = [outcomesCache getAttributedUniqueOutcomeEventSent];
//    NSInteger sdkVersion = [OneSignalUserDefaults.initShared getSavedIntegerForKey:OSUD_CACHED_SDK_VERSION defaultValue:0];
//    XCTAssertNil(uniqueOutcomes);
//    XCTAssertEqual(0, sdkVersion);
//    [migrationController migrate];
//
//    NSArray *uniqueOutcomesAfterMigration = [outcomesCache getAttributedUniqueOutcomeEventSent];
//    XCTAssertNil(uniqueOutcomesAfterMigration);
//
//    NSInteger sdkVersionAfterMigration = [OneSignalUserDefaults.initShared getSavedIntegerForKey:OSUD_CACHED_SDK_VERSION defaultValue:0];
//    XCTAssertEqual([[OneSignal sdkVersionRaw] intValue], sdkVersionAfterMigration);
//}
//
//- (void)testUniqueOutcomeNotificationToCacheUniqueOutcomeMigration {
//    NSString *notificationId = @"1234-5678-1234-5678-1234";
//    NSString *outcome = @"test";
//    NSNumber *timestamp = @(10);
//    OSUniqueOutcomeNotification *uniqueOutcome = [[OSUniqueOutcomeNotification alloc] initWithParamsNotificationId:outcome notificationId:notificationId timestamp:timestamp];
//    NSMutableArray *uniqueOutcomes = [NSMutableArray new];
//    [uniqueOutcomes addObject:uniqueOutcome];
//
//    [outcomesCache saveAttributedUniqueOutcomeEventNotificationIds:uniqueOutcomes];
//
//    NSArray *lastUniqueOutcomeSaved = [outcomesCache getAttributedUniqueOutcomeEventSent];
//    NSInteger sdkVersion = [OneSignalUserDefaults.initShared getSavedIntegerForKey:OSUD_CACHED_SDK_VERSION defaultValue:0];
//    XCTAssertEqual(1, [lastUniqueOutcomeSaved count]);
//    XCTAssertEqual(0, sdkVersion);
//
//    [migrationController migrate];
//
//    NSArray *lastUniqueOutcomeAfterMigration = [outcomesCache getAttributedUniqueOutcomeEventSent];
//    XCTAssertEqual(1, [lastUniqueOutcomeAfterMigration count]);
//
//    OSCachedUniqueOutcome *cachedUniqueOutcome = [lastUniqueOutcomeAfterMigration objectAtIndex:0];
//    XCTAssertTrue([cachedUniqueOutcome.uniqueId isEqualToString:notificationId]);
//    XCTAssertEqual(cachedUniqueOutcome.channel, NOTIFICATION);
//    XCTAssertEqual([timestamp intValue], [cachedUniqueOutcome.timestamp intValue]);
//
//    NSInteger sdkVersionAfterMigration = [OneSignalUserDefaults.initShared getSavedIntegerForKey:OSUD_CACHED_SDK_VERSION defaultValue:0];
//    XCTAssertEqual([[OneSignal sdkVersionRaw] intValue], sdkVersionAfterMigration);
//}
//
//- (void)testCachedUniqueOutcomeToCachedUniqueOutcomeMigration {
//    NSString *notificationId = @"1234-5678-1234-5678-1234";
//    NSString *outcome = @"test";
//    NSNumber *timestamp = @(10);
//    OSCachedUniqueOutcome *cachedUniqueOutcome = [[OSCachedUniqueOutcome alloc] initWithParamsName:outcome uniqueId:notificationId timestamp:timestamp channel:NOTIFICATION];
//    NSMutableArray *cacheUniqueOutcomes = [NSMutableArray new];
//    [cacheUniqueOutcomes addObject:cachedUniqueOutcome];
//
//    [outcomesCache saveAttributedUniqueOutcomeEventNotificationIds:cacheUniqueOutcomes];
//    NSArray *lastCachedUniqueOutcomes = [outcomesCache getAttributedUniqueOutcomeEventSent];
//    NSInteger sdkVersion = [OneSignalUserDefaults.initShared getSavedIntegerForKey:OSUD_CACHED_SDK_VERSION defaultValue:0];
//    XCTAssertEqual(1, [lastCachedUniqueOutcomes count]);
//    XCTAssertEqual(0, sdkVersion);
//
//    [migrationController migrate];
//
//    NSArray<OSCachedUniqueOutcome *> *lastCachedUniqueOutcomesAfterMigration = [outcomesCache getAttributedUniqueOutcomeEventSent];
//    XCTAssertEqual(1, [lastCachedUniqueOutcomesAfterMigration count]);
//
//    OSCachedUniqueOutcome *cachedUniqueOutcomeAfterMigration = [lastCachedUniqueOutcomesAfterMigration objectAtIndex:0];
//    XCTAssertTrue([cachedUniqueOutcomeAfterMigration.name isEqualToString:outcome]);
//    XCTAssertTrue([cachedUniqueOutcomeAfterMigration.uniqueId isEqualToString:notificationId]);
//    XCTAssertEqual(NOTIFICATION, cachedUniqueOutcomeAfterMigration.channel);
//    XCTAssertEqual([timestamp intValue], [cachedUniqueOutcomeAfterMigration.timestamp intValue]);
//
//    NSInteger sdkVersionAfterMigration = [OneSignalUserDefaults.initShared getSavedIntegerForKey:OSUD_CACHED_SDK_VERSION defaultValue:0];
//    XCTAssertEqual([[OneSignal sdkVersionRaw] intValue], sdkVersionAfterMigration);
//}
//
//- (void)testIAMCachedEmptyDictionaryToCachedCodeableMigration {
//    NSDictionary<NSString *, OSInAppMessageInternal *>*emptyDict = [NSMutableDictionary new];
//    [OneSignalUserDefaults.initStandard saveDictionaryForKey:OS_IAM_REDISPLAY_DICTIONARY withValue:emptyDict];
//
//    [migrationController migrate];
//}
//
//- (void)testIAMCachedDictionaryToCachedCodeableMigration {
//    NSMutableDictionary <NSString *, OSInAppMessageInternal *> *emptyDict = [NSMutableDictionary new];
//
//    [OneSignalUserDefaults.initStandard saveDictionaryForKey:OS_IAM_REDISPLAY_DICTIONARY withValue:emptyDict];
//
//    [migrationController migrate];
//
//    NSDictionary<NSString *, OSInAppMessageInternal *>*retrievedDict = [OneSignalUserDefaults.initStandard
//                                                                getSavedCodeableDataForKey:OS_IAM_REDISPLAY_DICTIONARY defaultValue:nil];
//    XCTAssertEqualObjects(nil, retrievedDict);
//}
//
//- (void)testIAMCachedCodeableMigration {
//    let limit = 5;
//    let delay = 60;
//    let message = [OSInAppMessageTestHelper testMessageWithRedisplayLimit:limit delay:@(delay)];
//    message.isDisplayedInSession = true;
//    NSMutableDictionary <NSString *, OSInAppMessageInternal *> *redisplayedInAppMessages = [NSMutableDictionary new];
//    [redisplayedInAppMessages setObject:message forKey:message.messageId];
//
//    [OneSignalUserDefaults.initStandard saveCodeableDataForKey:OS_IAM_REDISPLAY_DICTIONARY withValue:redisplayedInAppMessages];
//
//    [migrationController migrate];
//
//    NSDictionary<NSString *, OSInAppMessageInternal *>*retrievedDict = [OneSignalUserDefaults.initStandard
//                                                                getSavedCodeableDataForKey:OS_IAM_REDISPLAY_DICTIONARY defaultValue:nil];
//    XCTAssertEqualObjects(redisplayedInAppMessages, retrievedDict);
//}
//
//- (void)testIAMNilCacheToNilMigration {
//
//    [OneSignalUserDefaults.initStandard saveDictionaryForKey:OS_IAM_REDISPLAY_DICTIONARY withValue:nil];
//
//    [migrationController migrate];
//
//    NSDictionary<NSString *, OSInAppMessageInternal *>*retrievedDict = [OneSignalUserDefaults.initStandard
//                                                                getSavedCodeableDataForKey:OS_IAM_REDISPLAY_DICTIONARY defaultValue:nil];
//    XCTAssertNil(retrievedDict);
//}
//
//- (void)testIAMMessagesToInternalMigration {
//    let limit = 5;
//    let delay = 60;
//    let message = [OSInAppMessageTestHelper testMessageWithRedisplayLimit:limit delay:@(delay)];
//    message.isDisplayedInSession = true;
//
//    // Cached Messages
//    NSArray<OSInAppMessageInternal *> *messages = [[NSArray alloc] initWithObjects:message, nil];
//
//    [NSKeyedArchiver setClassName:@"OSInAppMessage" forClass:[OSInAppMessageInternal class]];
//
//    [OneSignalUserDefaults.initStandard saveCodeableDataForKey:OS_IAM_MESSAGES_ARRAY withValue:messages];
//
//    [migrationController migrate];
//
//    NSArray<OSInAppMessageInternal *>*retrievedArray = [OneSignalUserDefaults.initStandard
//                                                                getSavedCodeableDataForKey:OS_IAM_MESSAGES_ARRAY defaultValue:nil];
//    XCTAssertEqualObjects(messages, retrievedArray);
//}
//
//- (void)testIAMRedisplayToInternalMigration {
//    let limit = 5;
//    let delay = 60;
//    let message = [OSInAppMessageTestHelper testMessageWithRedisplayLimit:limit delay:@(delay)];
//    message.isDisplayedInSession = true;
//    // Cached Redisplay Messages
//    NSMutableDictionary <NSString *, OSInAppMessageInternal *> *redisplayedInAppMessages = [NSMutableDictionary new];
//    [redisplayedInAppMessages setObject:message forKey:message.messageId];
//
//    [NSKeyedArchiver setClassName:@"OSInAppMessage" forClass:[OSInAppMessageInternal class]];
//
//    [OneSignalUserDefaults.initStandard saveCodeableDataForKey:OS_IAM_REDISPLAY_DICTIONARY withValue:redisplayedInAppMessages];
//
//    [migrationController migrate];
//
//    NSDictionary<NSString *, OSInAppMessageInternal *>*retrievedDict = [OneSignalUserDefaults.initStandard
//                                                                getSavedCodeableDataForKey:OS_IAM_REDISPLAY_DICTIONARY defaultValue:nil];
//    XCTAssertEqualObjects(redisplayedInAppMessages, retrievedDict);
//}
//
//
//@end
