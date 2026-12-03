/*
 Modified MIT License
 
 Copyright 2024 OneSignal
 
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
#import <OneSignalCore/OneSignalCore.h>
#import <objc/runtime.h>

@interface OneSignalCoreObjCTests : XCTestCase

@end

@implementation OneSignalCoreObjCTests

- (void)setUp {
}

- (void)tearDown {
}

// See https://github.com/OneSignal/OneSignal-iOS-SDK/issues/1400
- (void)testOneSignalCoreHelper_trimURLSpacing_handlesNullishValues {
    NSString *nsNullResult = [OneSignalCoreHelper trimURLSpacing:[NSNull null]];
    XCTAssertNil(nsNullResult);
    
    NSString *nilResult = [OneSignalCoreHelper trimURLSpacing:nil];
    XCTAssertNil(nilResult);
    
    NSString *stringResult = [OneSignalCoreHelper trimURLSpacing:@"  test  "];
    XCTAssertEqualObjects(@"test", stringResult);
}

@end

@interface OSRecordingURLSession : NSObject
@property (nonatomic, readonly) NSMutableArray<NSURLRequest *> *startedRequests;
@end

@implementation OSRecordingURLSession

- (instancetype)init {
    if (self = [super init]) {
        _startedRequests = [NSMutableArray new];
    }
    return self;
}

- (NSURLSessionDataTask *)dataTaskWithRequest:(NSURLRequest *)request completionHandler:(void (^)(NSData *, NSURLResponse *, NSError *))completionHandler {
    [self.startedRequests addObject:request];
    return nil;
}

@end

@interface OneSignalClientPrivacyConsentTests : XCTestCase
@end

@implementation OneSignalClientPrivacyConsentTests {
    OneSignalClient *_client;
    OSRecordingURLSession *_session;
}

- (void)setUp {
    [super setUp];
    [self clearPrivacyConsent];
    _session = [OSRecordingURLSession new];
    _client = [OneSignalClient new];
    [_client setValue:_session forKey:@"sharedSession"];
    [_client setValue:_session forKey:@"noCacheSession"];
}

- (void)tearDown {
    [self clearPrivacyConsent];
    [super tearDown];
}

- (void)clearPrivacyConsent {
    [OneSignalUserDefaults.initShared removeValueForKey:OSUD_REQUIRES_USER_PRIVACY_CONSENT];
    [OneSignalUserDefaults.initShared removeValueForKey:GDPR_CONSENT_GRANTED];
    [OSPrivacyConsentController.stateProvider mirrorConsentRequired:nil];
    [OSPrivacyConsentController.stateProvider mirrorConsentGiven:nil];
}

- (OneSignalClientError *)failureOfGetRequest {
    __block OneSignalClientError *failure;
    OSRequestGetIosParams *request = [OSRequestGetIosParams withUserId:nil appId:@"test-app-id"];
    [_client executeRequest:request onSuccess:^(NSDictionary *result) {} onFailure:^(OneSignalClientError *error) {
        failure = error;
    }];
    return failure;
}

- (void)testGetIsRefusedWhilePrivacyConsentIsMissing {
    [OSPrivacyConsentController setRequiresPrivacyConsent:YES];

    OneSignalClientError *failure = [self failureOfGetRequest];

    XCTAssertEqual(_session.startedRequests.count, 0);
    XCTAssertNotNil(failure);
    XCTAssertEqual(failure.code, 0);
}

/// The delivery report from the notification service extension goes through this client.
- (void)testRequestIsRefusedForARequirementThatOnlyTheMirrorHolds {
    XCTAssertNotNil(OSPrivacyConsentController.stateProvider);
    [OSPrivacyConsentController.stateProvider mirrorConsentRequired:@YES];

    OneSignalClientError *failure = [self failureOfGetRequest];

    XCTAssertEqual(_session.startedRequests.count, 0);
    XCTAssertNotNil(failure);
}

- (void)testGetIsSentOncePrivacyConsentIsGiven {
    [OSPrivacyConsentController setRequiresPrivacyConsent:YES];
    [OSPrivacyConsentController consentGranted:YES];

    OneSignalClientError *failure = [self failureOfGetRequest];

    XCTAssertEqual(_session.startedRequests.count, 1);
    XCTAssertNil(failure);
}

@end

@interface OSFakePrivacyConsentStateProvider : NSObject <OSPrivacyConsentStateProvider>
@property (nonatomic, nullable) NSNumber *required;
@property (nonatomic, nullable) NSNumber *given;
@property (nonatomic) BOOL readable;
@end

@implementation OSFakePrivacyConsentStateProvider

- (NSNumber *)mirroredConsentRequired {
    return self.required;
}

- (NSNumber *)mirroredConsentGiven {
    return self.given;
}

- (void)mirrorConsentRequired:(NSNumber *)required {
    self.required = required;
}

- (void)mirrorConsentGiven:(NSNumber *)given {
    self.given = given;
}

- (BOOL)isStoredConsentReadable {
    return self.readable;
}

@end

static BOOL OSInfoPlistRequiresPrivacyConsent = NO;

@interface NSBundle (OSPrivacyConsentStateTests)
@end

@implementation NSBundle (OSPrivacyConsentStateTests)

- (id)osPrivacyConsentTests_objectForInfoDictionaryKey:(NSString *)key {
    if (OSInfoPlistRequiresPrivacyConsent && [key isEqualToString:ONESIGNAL_REQUIRE_PRIVACY_CONSENT])
        return @YES;
    return [self osPrivacyConsentTests_objectForInfoDictionaryKey:key];
}

@end

/*
 One test per row of the privacy consent decision table.
 An unreadable shared UserDefaults returns nothing for every key, so these tests model it as
 empty UserDefaults with a provider that reports the stored values as unreadable.
 */
@interface OSPrivacyConsentStateTests : XCTestCase
@end

@implementation OSPrivacyConsentStateTests {
    id<OSPrivacyConsentStateProvider> _installedProvider;
    OSFakePrivacyConsentStateProvider *_mirror;
}

+ (void)exchangeInfoPlistRead {
    Method original = class_getInstanceMethod(NSBundle.class, @selector(objectForInfoDictionaryKey:));
    Method replacement = class_getInstanceMethod(NSBundle.class, @selector(osPrivacyConsentTests_objectForInfoDictionaryKey:));
    method_exchangeImplementations(original, replacement);
}

- (void)setUp {
    [super setUp];
    [OSPrivacyConsentStateTests exchangeInfoPlistRead];
    OSInfoPlistRequiresPrivacyConsent = NO;
    [self clearStoredPrivacyConsent];
    _installedProvider = OSPrivacyConsentController.stateProvider;
    _mirror = [OSFakePrivacyConsentStateProvider new];
    _mirror.readable = YES;
    OSPrivacyConsentController.stateProvider = _mirror;
}

- (void)tearDown {
    // Leaves nothing waiting to be written to UserDefaults by a later copy.
    _mirror.readable = YES;
    [OSPrivacyConsentController copyStoredStateToMirror];
    OSPrivacyConsentController.stateProvider = _installedProvider;
    [self clearStoredPrivacyConsent];
    OSInfoPlistRequiresPrivacyConsent = NO;
    [OSPrivacyConsentStateTests exchangeInfoPlistRead];
    [super tearDown];
}

- (void)clearStoredPrivacyConsent {
    [OneSignalUserDefaults.initShared removeValueForKey:OSUD_REQUIRES_USER_PRIVACY_CONSENT];
    [OneSignalUserDefaults.initShared removeValueForKey:GDPR_CONSENT_GRANTED];
}

- (void)storeRequired:(BOOL)required {
    [OneSignalUserDefaults.initShared saveBoolForKey:OSUD_REQUIRES_USER_PRIVACY_CONSENT withValue:required];
}

- (void)storeGiven:(BOOL)given {
    [OneSignalUserDefaults.initShared saveBoolForKey:GDPR_CONSENT_GRANTED withValue:given];
}

- (NSNumber *)storedRequired {
    return [OneSignalUserDefaults.initShared getSavedObjectForKey:OSUD_REQUIRES_USER_PRIVACY_CONSENT defaultValue:nil];
}

- (NSNumber *)storedGiven {
    return [OneSignalUserDefaults.initShared getSavedObjectForKey:GDPR_CONSENT_GRANTED defaultValue:nil];
}

#pragma mark Readable storage

- (void)testNothingStoredAndReadableMeansNotRequired {
    XCTAssertFalse([OSPrivacyConsentController requiresUserPrivacyConsent]);
    XCTAssertEqual([OSPrivacyConsentController consentRequiredValue], OSPrivacyConsentValueNotSet);
    XCTAssertEqual([OSPrivacyConsentController consentGivenValue], OSPrivacyConsentValueNotSet);
}

- (void)testNothingStoredAndNoProviderMeansNotRequired {
    OSPrivacyConsentController.stateProvider = nil;

    XCTAssertFalse([OSPrivacyConsentController requiresUserPrivacyConsent]);
    XCTAssertEqual([OSPrivacyConsentController consentRequiredValue], OSPrivacyConsentValueNotSet);
}

- (void)testStoredRequirementWithNoAnswerIsMissing {
    [self storeRequired:YES];

    XCTAssertTrue([OSPrivacyConsentController requiresUserPrivacyConsent]);
    XCTAssertEqual([OSPrivacyConsentController consentGivenValue], OSPrivacyConsentValueNotSet);
}

- (void)testStoredRequirementWithStoredGrantIsNotMissing {
    [self storeRequired:YES];
    [self storeGiven:YES];

    XCTAssertFalse([OSPrivacyConsentController requiresUserPrivacyConsent]);
    XCTAssertEqual([OSPrivacyConsentController consentGivenValue], OSPrivacyConsentValueTrue);
}

- (void)testStoredRefusalIsMissingAndReadsAsFalse {
    [self storeRequired:YES];
    [self storeGiven:NO];

    XCTAssertTrue([OSPrivacyConsentController requiresUserPrivacyConsent]);
    XCTAssertEqual([OSPrivacyConsentController consentGivenValue], OSPrivacyConsentValueFalse);
}

- (void)testStoredRefusalWinsOverAGrantInTheMirror {
    [self storeRequired:YES];
    [self storeGiven:NO];
    _mirror.given = @YES;

    XCTAssertTrue([OSPrivacyConsentController requiresUserPrivacyConsent]);
}

- (void)testInfoPlistRequirementIsMissingUntilGiven {
    OSInfoPlistRequiresPrivacyConsent = YES;
    XCTAssertTrue([OSPrivacyConsentController requiresUserPrivacyConsent]);

    [self storeGiven:YES];
    XCTAssertFalse([OSPrivacyConsentController requiresUserPrivacyConsent]);
}

#pragma mark The extension, which cannot see the app's Info.plist

- (void)testRequirementOnlyInTheMirrorIsMissing {
    _mirror.required = @YES;

    XCTAssertTrue([OSPrivacyConsentController requiresUserPrivacyConsent]);
    XCTAssertEqual([OSPrivacyConsentController consentRequiredValue], OSPrivacyConsentValueTrue);
}

- (void)testRequirementInTheMirrorWinsOverAStoredFalse {
    [self storeRequired:NO];
    _mirror.required = @YES;

    XCTAssertTrue([OSPrivacyConsentController requiresUserPrivacyConsent]);
}

- (void)testRequirementOnlyInTheMirrorWithStoredGrantIsNotMissing {
    _mirror.required = @YES;
    [self storeGiven:YES];

    XCTAssertFalse([OSPrivacyConsentController requiresUserPrivacyConsent]);
}

#pragma mark Unreadable storage

- (void)testUnreadableWithEmptyMirrorIsUnknownAndMissing {
    _mirror.readable = NO;

    XCTAssertTrue([OSPrivacyConsentController requiresUserPrivacyConsent]);
    XCTAssertEqual([OSPrivacyConsentController consentRequiredValue], OSPrivacyConsentValueUnknown);
    XCTAssertEqual([OSPrivacyConsentController consentGivenValue], OSPrivacyConsentValueUnknown);
}

- (void)testUnreadableWithMirrorNotRequiredIsNotMissing {
    _mirror.readable = NO;
    _mirror.required = @NO;

    XCTAssertFalse([OSPrivacyConsentController requiresUserPrivacyConsent]);
    XCTAssertEqual([OSPrivacyConsentController consentRequiredValue], OSPrivacyConsentValueFalse);
}

- (void)testUnreadableWithMirrorRequiredAndNoAnswerIsMissing {
    _mirror.readable = NO;
    _mirror.required = @YES;

    XCTAssertTrue([OSPrivacyConsentController requiresUserPrivacyConsent]);
    XCTAssertEqual([OSPrivacyConsentController consentGivenValue], OSPrivacyConsentValueUnknown);
}

- (void)testUnreadableWithMirrorRequiredAndGivenIsNotMissing {
    _mirror.readable = NO;
    _mirror.required = @YES;
    _mirror.given = @YES;

    XCTAssertFalse([OSPrivacyConsentController requiresUserPrivacyConsent]);
}

- (void)testUnreadableWithMirrorRequiredAndRefusedIsMissing {
    _mirror.readable = NO;
    _mirror.required = @YES;
    _mirror.given = @NO;

    XCTAssertTrue([OSPrivacyConsentController requiresUserPrivacyConsent]);
    XCTAssertEqual([OSPrivacyConsentController consentGivenValue], OSPrivacyConsentValueFalse);
}

- (void)testUnreadableInfoPlistRequirementUsesTheMirroredGrant {
    OSInfoPlistRequiresPrivacyConsent = YES;
    _mirror.readable = NO;
    XCTAssertTrue([OSPrivacyConsentController requiresUserPrivacyConsent]);

    _mirror.given = @YES;
    XCTAssertFalse([OSPrivacyConsentController requiresUserPrivacyConsent]);
}

- (void)testAGrantMadeWhileNothingIsReadableIsNotMissing {
    _mirror.readable = NO;

    [OSPrivacyConsentController consentGranted:YES];
    [self clearStoredPrivacyConsent];

    XCTAssertFalse([OSPrivacyConsentController requiresUserPrivacyConsent]);
}

#pragma mark Writes

- (void)testEveryWriteReachesTheMirror {
    [OSPrivacyConsentController setRequiresPrivacyConsent:YES];
    XCTAssertEqualObjects(_mirror.required, @YES);
    XCTAssertNil(_mirror.given);

    [OSPrivacyConsentController consentGranted:NO];
    XCTAssertEqualObjects(_mirror.given, @NO);

    [OSPrivacyConsentController consentGranted:YES];
    XCTAssertEqualObjects(_mirror.given, @YES);

    [OSPrivacyConsentController setRequiresPrivacyConsent:NO];
    XCTAssertEqualObjects(_mirror.required, @NO);
    XCTAssertEqualObjects([self storedRequired], @NO);
}

- (void)testMirroredRequirementKeepsTheInfoPlistRequirementWhenCodeSaysNo {
    OSInfoPlistRequiresPrivacyConsent = YES;
    [self storeGiven:YES];

    [OSPrivacyConsentController setRequiresPrivacyConsent:NO];

    XCTAssertEqualObjects(_mirror.required, @YES);
    XCTAssertEqualObjects([self storedRequired], @NO);
}

- (void)testRemoteRequirementReachesTheMirror {
    [[OSRemoteParamController sharedController] savePrivacyConsentRequired:YES];

    XCTAssertEqualObjects(_mirror.required, @YES);
    XCTAssertEqualObjects([self storedRequired], @YES);
}

- (void)testDroppingTheRequirementIsRefusedWhileConsentIsMissing {
    [OSPrivacyConsentController setRequiresPrivacyConsent:YES];

    [OSPrivacyConsentController setRequiresPrivacyConsent:NO];

    XCTAssertEqualObjects(_mirror.required, @YES);
    XCTAssertEqualObjects([self storedRequired], @YES);
}

- (void)testDroppingTheRequirementIsIgnoredWhileItCannotBeRead {
    _mirror.readable = NO;

    [OSPrivacyConsentController setRequiresPrivacyConsent:NO];

    XCTAssertNil(_mirror.required);
    XCTAssertNil([self storedRequired]);
    XCTAssertEqual([OSPrivacyConsentController consentRequiredValue], OSPrivacyConsentValueUnknown);
}

- (void)testARequirementSetWhileUnreadableReadsBackFromTheMirror {
    _mirror.readable = NO;

    [OSPrivacyConsentController setRequiresPrivacyConsent:YES];
    // A write to an unreadable UserDefaults may not be kept.
    [self clearStoredPrivacyConsent];

    XCTAssertTrue([OSPrivacyConsentController requiresUserPrivacyConsent]);
    XCTAssertEqual([OSPrivacyConsentController consentRequiredValue], OSPrivacyConsentValueTrue);
}

#pragma mark Copying stored values to the mirror

- (void)testCopyBackfillsAnInstallThatOnlyHasUserDefaults {
    [self storeRequired:YES];
    [self storeGiven:YES];

    [OSPrivacyConsentController copyStoredStateToMirror];

    XCTAssertEqualObjects(_mirror.required, @YES);
    XCTAssertEqualObjects(_mirror.given, @YES);
}

- (void)testCopyRecordsNotRequiredForAnAppThatNeverUsesConsent {
    [OSPrivacyConsentController copyStoredStateToMirror];

    XCTAssertEqualObjects(_mirror.required, @NO);
    XCTAssertNil(_mirror.given);
}

- (void)testCopyRecordsARequirementFromTheInfoPlist {
    OSInfoPlistRequiresPrivacyConsent = YES;

    [OSPrivacyConsentController copyStoredStateToMirror];

    XCTAssertEqualObjects(_mirror.required, @YES);
    XCTAssertNil([self storedRequired]);
}

- (void)testCopyRecordsAStoredRefusal {
    [self storeRequired:YES];
    [self storeGiven:NO];

    [OSPrivacyConsentController copyStoredStateToMirror];

    XCTAssertEqualObjects(_mirror.given, @NO);
}

- (void)testCopyRemovesAMirroredGrantThatUserDefaultsDoesNotHold {
    [self storeRequired:YES];
    _mirror.given = @YES;

    [OSPrivacyConsentController copyStoredStateToMirror];

    XCTAssertNil(_mirror.given);
    XCTAssertTrue([OSPrivacyConsentController requiresUserPrivacyConsent]);
}

- (void)testCopyRestoresValuesSetWhileUserDefaultsWasUnreadable {
    _mirror.readable = NO;
    [OSPrivacyConsentController setRequiresPrivacyConsent:YES];
    [OSPrivacyConsentController consentGranted:NO];
    [self clearStoredPrivacyConsent];

    _mirror.readable = YES;
    [OSPrivacyConsentController copyStoredStateToMirror];

    XCTAssertEqualObjects([self storedRequired], @YES);
    XCTAssertEqualObjects([self storedGiven], @NO);
    XCTAssertEqualObjects(_mirror.required, @YES);
    XCTAssertEqualObjects(_mirror.given, @NO);
}

@end
