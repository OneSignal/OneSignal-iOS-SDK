/*
 Modified MIT License

 Copyright 2026 OneSignal

 Permission is hereby granted, free of charge, to any person obtaining a copy
 of this software and associated documentation files (the "Software"), to deal
 in the Software without restriction, including without limitation the rights
 to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 copies of the Software, and to permit persons to whom the Software is
 furnished to do so, subject to the following conditions:

 1. The above copyright notice and this permission notice shall be included in
 all copies or substantial portions of the Software.

 2. All copies of substantial portions of the Software may only be used in connection
 with services provided by OneSignal.

 THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
 THE SOFTWARE.
 */

#import <XCTest/XCTest.h>
#import <UserNotifications/UserNotifications.h>
#import <OneSignalExtension/OneSignalAttachmentHandler.h>
#import "NSURLSessionOverrider.h"

@interface OneSignalAttachmentHandlerTests : XCTestCase
@end

@implementation OneSignalAttachmentHandlerTests

- (void)testCreateActionForButtonWithSystemIcon {
    UNNotificationAction *action = [OneSignalAttachmentHandler createActionForButton:@{
        @"id": @"id1",
        @"text": @"text1",
        @"systemIcon": @"hand.thumbsup"
    }];

    XCTAssertEqualObjects(action.identifier, @"id1");
    XCTAssertEqualObjects(action.title, @"text1");
    XCTAssertEqual(action.options, UNNotificationActionOptionForeground);
    XCTAssertNotNil(action.icon);
}

- (void)testCreateActionForButtonWithTemplateIcon {
    UNNotificationAction *action = [OneSignalAttachmentHandler createActionForButton:@{
        @"id": @"id1",
        @"text": @"text1",
        @"templateIcon": @"myImage/thumbsup"
    }];

    XCTAssertEqualObjects(action.identifier, @"id1");
    XCTAssertNotNil(action.icon);
}

- (void)testCreateActionForButtonWithoutIcon {
    UNNotificationAction *action = [OneSignalAttachmentHandler createActionForButton:@{
        @"id": @"id1",
        @"text": @"text1"
    }];

    XCTAssertEqualObjects(action.identifier, @"id1");
    XCTAssertEqualObjects(action.title, @"text1");
    XCTAssertEqual(action.options, UNNotificationActionOptionForeground);
    XCTAssertNil(action.icon);
}

@end

@interface OneSignalAttachmentPrivacyConsentTests : XCTestCase
@end

@implementation OneSignalAttachmentPrivacyConsentTests

static NSString * const OSTestRemoteMediaURL = @"https://media.example/image.jpg";

- (void)setUp {
    [super setUp];
    [self clearPrivacyConsent];
    [NSURLSessionOverrider resetDownloadedItemURLs];
}

- (void)tearDown {
    [self clearPrivacyConsent];
    [self removeDownloadedMedia];
    [super tearDown];
}

- (void)clearPrivacyConsent {
    [OneSignalUserDefaults.initShared removeValueForKey:OSUD_REQUIRES_USER_PRIVACY_CONSENT];
    [OneSignalUserDefaults.initShared removeValueForKey:GDPR_CONSENT_GRANTED];
    [OSPrivacyConsentController.stateProvider mirrorConsentRequired:nil];
    [OSPrivacyConsentController.stateProvider mirrorConsentGiven:nil];
}

- (void)removeDownloadedMedia {
    NSString *cachesPath = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    NSArray<NSString *> *names = [OneSignalUserDefaults.initStandard getSavedObjectForKey:OSUD_TEMP_CACHED_NOTIFICATION_MEDIA defaultValue:nil];
    for (NSString *name in names) {
        [NSFileManager.defaultManager removeItemAtPath:[cachesPath stringByAppendingPathComponent:name] error:nil];
    }
    [OneSignalUserDefaults.initStandard removeValueForKey:OSUD_TEMP_CACHED_NOTIFICATION_MEDIA];
}

- (void)addAttachmentsOfANotificationWithRemoteMedia {
    OSNotification *notification = [OSNotification parseWithApns:@{
        @"aps": @{@"alert": @"body", @"mutable-content": @1},
        @"custom": @{@"i": NSUUID.UUID.UUIDString},
        @"att": @{@"id": OSTestRemoteMediaURL}
    }];
    [OneSignalAttachmentHandler addAttachments:notification toNotificationContent:[UNMutableNotificationContent new]];
}

- (void)testRemoteMediaIsNotDownloadedWhilePrivacyConsentIsMissing {
    [OSPrivacyConsentController setRequiresPrivacyConsent:YES];

    [self addAttachmentsOfANotificationWithRemoteMedia];

    XCTAssertEqualObjects(NSURLSessionOverrider.downloadedItemURLs, @[]);
}

- (void)testRemoteMediaIsNotDownloadedForARequirementThatOnlyTheMirrorHolds {
    [OSPrivacyConsentController.stateProvider mirrorConsentRequired:@YES];

    [self addAttachmentsOfANotificationWithRemoteMedia];

    XCTAssertEqualObjects(NSURLSessionOverrider.downloadedItemURLs, @[]);
}

- (void)testRemoteMediaIsDownloadedOncePrivacyConsentIsGiven {
    [OSPrivacyConsentController setRequiresPrivacyConsent:YES];
    [OSPrivacyConsentController consentGranted:YES];

    [self addAttachmentsOfANotificationWithRemoteMedia];

    XCTAssertEqualObjects(NSURLSessionOverrider.downloadedItemURLs, @[[NSURL URLWithString:OSTestRemoteMediaURL]]);
}

@end
