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
    [OSPrivacyConsentController.stateProvider mirrorConsentRequired:NO];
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
    [OSPrivacyConsentController.stateProvider mirrorConsentRequired:YES];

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

@interface OneSignalClient (RetryAfterTests)
- (void)handleJSONNSURLResponse:(NSURLResponse *)response data:(NSData *)data error:(NSError *)error isAsync:(BOOL)async withRequest:(OneSignalRequest *)request onSuccess:(OSResultSuccessBlock)successBlock onFailure:(OSClientFailureBlock)failureBlock;
@end

@interface OSRetryAfterRequest : OneSignalRequest
@property (nonatomic) BOOL honorsRetryAfter;
@end

@implementation OSRetryAfterRequest

- (BOOL)senderHonorsRetryAfter {
    return self.honorsRetryAfter;
}

- (BOOL)missingAppId {
    return NO;
}

@end

@interface OneSignalClientRetryAfterTests : XCTestCase
@end

@implementation OneSignalClientRetryAfterTests {
    OneSignalClient *_client;
    OSRecordingURLSession *_session;
}

- (void)setUp {
    [super setUp];
    _session = [OSRecordingURLSession new];
    _client = [OneSignalClient new];
    [_client setValue:_session forKey:@"sharedSession"];
    [_client setValue:_session forKey:@"noCacheSession"];
}

/// Handled as synchronous, so a client retry starts immediately.
- (OneSignalClientError *)failureOfRequestThatHonorsRetryAfter:(BOOL)honorsRetryAfter headers:(NSDictionary *)headers {
    OSRetryAfterRequest *request = [OSRetryAfterRequest new];
    request.honorsRetryAfter = honorsRetryAfter;
    request.method = POST;
    request.path = @"apps/test-app-id/sessions";
    NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:request.urlRequest.URL statusCode:503 HTTPVersion:nil headerFields:headers];
    __block OneSignalClientError *failure;
    [_client handleJSONNSURLResponse:response data:nil error:nil isAsync:NO withRequest:request onSuccess:^(NSDictionary *result) {
        XCTFail(@"A 503 succeeded");
    } onFailure:^(OneSignalClientError *error) {
        failure = error;
    }];
    return failure;
}

- (void)testRetryAfterIsLeftToASenderThatHonorsIt {
    OneSignalClientError *failure = [self failureOfRequestThatHonorsRetryAfter:YES headers:@{@"retry-after": @"60"}];

    XCTAssertEqual(_session.startedRequests.count, 0);
    XCTAssertEqual(failure.code, 503);
    XCTAssertEqual(failure.responseHeaders.count, 1);
}

- (void)testClientRetriesWithoutRetryAfter {
    OneSignalClientError *failure = [self failureOfRequestThatHonorsRetryAfter:YES headers:@{}];

    XCTAssertEqual(_session.startedRequests.count, 1);
    XCTAssertNil(failure);
}

- (void)testClientRetriesForASenderThatDoesNotHonorRetryAfter {
    OneSignalClientError *failure = [self failureOfRequestThatHonorsRetryAfter:NO headers:@{@"Retry-After": @"60"}];

    XCTAssertEqual(_session.startedRequests.count, 1);
    XCTAssertNil(failure);
}

@end

@interface OSFakePrivacyConsentStateProvider : NSObject <OSPrivacyConsentStateProvider>
@property (nonatomic) BOOL required;
@property (nonatomic, nullable) NSNumber *given;
@end

@implementation OSFakePrivacyConsentStateProvider

- (BOOL)mirroredConsentRequired {
    return self.required;
}

- (NSNumber *)mirroredConsentGiven {
    return self.given;
}

- (void)mirrorConsentRequired:(BOOL)required {
    self.required = required;
}

- (void)mirrorConsentGiven:(NSNumber *)given {
    self.given = given;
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

static BOOL OSAppGroupIsAvailable = NO;

@interface NSFileManager (OSPrivacyConsentStateTests)
@end

@implementation NSFileManager (OSPrivacyConsentStateTests)

/// The test host has no App Group, so the container is always missing without this.
- (NSURL *)osPrivacyConsentTests_containerURLForSecurityApplicationGroupIdentifier:(NSString *)identifier {
    return OSAppGroupIsAvailable ? self.temporaryDirectory : nil;
}

@end

@interface OSPrivacyConsentController (OSPrivacyConsentStateTests)
+ (BOOL)infoPlistRequiresConsentForBundle:(NSBundle *)bundle;
@end

/*
 Before first unlock shared UserDefaults returns nothing for every key, so these tests model a
 locked device, and the extension, with empty UserDefaults and values held only by the copy.
 */
@interface OSPrivacyConsentStateTests : XCTestCase
@end

@implementation OSPrivacyConsentStateTests {
    id<OSPrivacyConsentStateProvider> _installedProvider;
    OSFakePrivacyConsentStateProvider *_mirror;
    NSURL *_bundlesURL;
}

+ (void)exchangeBundleAndContainerReads {
    Method original = class_getInstanceMethod(NSBundle.class, @selector(objectForInfoDictionaryKey:));
    Method replacement = class_getInstanceMethod(NSBundle.class, @selector(osPrivacyConsentTests_objectForInfoDictionaryKey:));
    method_exchangeImplementations(original, replacement);
    original = class_getInstanceMethod(NSFileManager.class, @selector(containerURLForSecurityApplicationGroupIdentifier:));
    replacement = class_getInstanceMethod(NSFileManager.class, @selector(osPrivacyConsentTests_containerURLForSecurityApplicationGroupIdentifier:));
    method_exchangeImplementations(original, replacement);
}

- (void)setUp {
    [super setUp];
    [OSPrivacyConsentStateTests exchangeBundleAndContainerReads];
    OSInfoPlistRequiresPrivacyConsent = NO;
    OSAppGroupIsAvailable = YES;
    [self clearStoredPrivacyConsent];
    _installedProvider = OSPrivacyConsentController.stateProvider;
    _mirror = [OSFakePrivacyConsentStateProvider new];
    OSPrivacyConsentController.stateProvider = _mirror;
    _bundlesURL = [NSFileManager.defaultManager.temporaryDirectory URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
}

- (void)tearDown {
    OSPrivacyConsentController.stateProvider = _installedProvider;
    [self clearStoredPrivacyConsent];
    OSInfoPlistRequiresPrivacyConsent = NO;
    [OSPrivacyConsentStateTests exchangeBundleAndContainerReads];
    [NSFileManager.defaultManager removeItemAtURL:_bundlesURL error:nil];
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

#pragma mark UserDefaults

- (void)testNothingStoredMeansNotRequired {
    XCTAssertFalse([OSPrivacyConsentController requiresUserPrivacyConsent]);
}

- (void)testNothingStoredAndNoProviderMeansNotRequired {
    OSPrivacyConsentController.stateProvider = nil;

    XCTAssertFalse([OSPrivacyConsentController requiresUserPrivacyConsent]);
}

- (void)testStoredRequirementWithNoAnswerIsMissing {
    [self storeRequired:YES];

    XCTAssertTrue([OSPrivacyConsentController requiresUserPrivacyConsent]);
}

- (void)testStoredRequirementWithStoredGrantIsNotMissing {
    [self storeRequired:YES];
    [self storeGiven:YES];

    XCTAssertFalse([OSPrivacyConsentController requiresUserPrivacyConsent]);
}

- (void)testStoredRefusalIsMissing {
    [self storeRequired:YES];
    [self storeGiven:NO];

    XCTAssertTrue([OSPrivacyConsentController requiresUserPrivacyConsent]);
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

#pragma mark The app's Info.plist, read from an extension

/// Writes a bundle with an Info.plist at `path`, relative to a new temporary folder.
- (NSBundle *)bundleAtPath:(NSString *)path infoPath:(NSString *)infoPath requiresConsent:(BOOL)requiresConsent {
    NSURL *infoURL = [_bundlesURL URLByAppendingPathComponent:infoPath];
    NSMutableDictionary *info = [@{@"CFBundleIdentifier": path.lastPathComponent} mutableCopy];
    if (requiresConsent)
        info[ONESIGNAL_REQUIRE_PRIVACY_CONSENT] = @YES;
    [NSFileManager.defaultManager createDirectoryAtURL:infoURL.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    XCTAssertTrue([info writeToURL:infoURL atomically:YES]);
    return [NSBundle bundleWithURL:[_bundlesURL URLByAppendingPathComponent:path]];
}

- (void)testExtensionReadsTheRequirementOfTheAppThatContainsIt {
    [self bundleAtPath:@"App.app" infoPath:@"App.app/Info.plist" requiresConsent:YES];
    NSBundle *extension = [self bundleAtPath:@"App.app/PlugIns/NSE.appex" infoPath:@"App.app/PlugIns/NSE.appex/Info.plist" requiresConsent:NO];

    XCTAssertTrue([OSPrivacyConsentController infoPlistRequiresConsentForBundle:extension]);
}

/// Without an App Group the extension can never see a grant, so the app's requirement would hold back media for everyone.
- (void)testExtensionWithoutAnAppGroupIgnoresTheRequirementOfTheApp {
    OSAppGroupIsAvailable = NO;
    [self bundleAtPath:@"App.app" infoPath:@"App.app/Info.plist" requiresConsent:YES];
    NSBundle *extension = [self bundleAtPath:@"App.app/PlugIns/NSE.appex" infoPath:@"App.app/PlugIns/NSE.appex/Info.plist" requiresConsent:NO];

    XCTAssertFalse([OSPrivacyConsentController infoPlistRequiresConsentForBundle:extension]);
}

- (void)testExtensionReadsItsOwnRequirement {
    [self bundleAtPath:@"App.app" infoPath:@"App.app/Info.plist" requiresConsent:NO];
    NSBundle *extension = [self bundleAtPath:@"App.app/PlugIns/NSE.appex" infoPath:@"App.app/PlugIns/NSE.appex/Info.plist" requiresConsent:YES];

    XCTAssertTrue([OSPrivacyConsentController infoPlistRequiresConsentForBundle:extension]);
}

- (void)testExtensionOfAnAppWithoutTheKeyDoesNotRequireConsent {
    [self bundleAtPath:@"App.app" infoPath:@"App.app/Info.plist" requiresConsent:NO];
    NSBundle *extension = [self bundleAtPath:@"App.app/PlugIns/NSE.appex" infoPath:@"App.app/PlugIns/NSE.appex/Info.plist" requiresConsent:NO];

    XCTAssertFalse([OSPrivacyConsentController infoPlistRequiresConsentForBundle:extension]);
}

/// An App Clip sits inside the app but is an app of its own.
- (void)testExtensionOfAnAppClipReadsTheAppClip {
    [self bundleAtPath:@"App.app" infoPath:@"App.app/Info.plist" requiresConsent:YES];
    [self bundleAtPath:@"App.app/AppClips/Clip.app" infoPath:@"App.app/AppClips/Clip.app/Info.plist" requiresConsent:NO];
    NSBundle *extension = [self bundleAtPath:@"App.app/AppClips/Clip.app/PlugIns/NSE.appex" infoPath:@"App.app/AppClips/Clip.app/PlugIns/NSE.appex/Info.plist" requiresConsent:NO];

    XCTAssertFalse([OSPrivacyConsentController infoPlistRequiresConsentForBundle:extension]);
}

- (void)testExtensionOutsideAnAppDoesNotRequireConsent {
    NSBundle *extension = [self bundleAtPath:@"NSE.appex" infoPath:@"NSE.appex/Info.plist" requiresConsent:NO];

    XCTAssertFalse([OSPrivacyConsentController infoPlistRequiresConsentForBundle:extension]);
}

#pragma mark Values only the copy holds

- (void)testRequirementOnlyInTheMirrorIsMissing {
    _mirror.required = YES;

    XCTAssertTrue([OSPrivacyConsentController requiresUserPrivacyConsent]);
}

- (void)testRequirementInTheMirrorWinsOverAStoredFalse {
    [self storeRequired:NO];
    _mirror.required = YES;

    XCTAssertTrue([OSPrivacyConsentController requiresUserPrivacyConsent]);
}

- (void)testRequirementOnlyInTheMirrorWithStoredGrantIsNotMissing {
    _mirror.required = YES;
    [self storeGiven:YES];

    XCTAssertFalse([OSPrivacyConsentController requiresUserPrivacyConsent]);
}

- (void)testMirroredGrantLiftsAMirroredRequirement {
    _mirror.required = YES;
    _mirror.given = @YES;

    XCTAssertFalse([OSPrivacyConsentController requiresUserPrivacyConsent]);
}

- (void)testMirroredRefusalIsMissing {
    _mirror.required = YES;
    _mirror.given = @NO;

    XCTAssertTrue([OSPrivacyConsentController requiresUserPrivacyConsent]);
}

- (void)testMirroredGrantLiftsAnInfoPlistRequirement {
    OSInfoPlistRequiresPrivacyConsent = YES;
    _mirror.given = @YES;

    XCTAssertFalse([OSPrivacyConsentController requiresUserPrivacyConsent]);
}

#pragma mark Writes

- (void)testEveryWriteReachesTheMirror {
    [OSPrivacyConsentController setRequiresPrivacyConsent:YES];
    XCTAssertTrue(_mirror.required);
    XCTAssertNil(_mirror.given);

    [OSPrivacyConsentController consentGranted:NO];
    XCTAssertEqualObjects(_mirror.given, @NO);

    [OSPrivacyConsentController consentGranted:YES];
    XCTAssertEqualObjects(_mirror.given, @YES);

    [OSPrivacyConsentController setRequiresPrivacyConsent:NO];
    XCTAssertFalse(_mirror.required);
    XCTAssertEqualObjects([self storedRequired], @NO);
}

- (void)testRemoteRequirementReachesTheMirror {
    [[OSRemoteParamController sharedController] savePrivacyConsentRequired:YES];

    XCTAssertTrue(_mirror.required);
    XCTAssertEqualObjects([self storedRequired], @YES);
}

- (void)testDroppingTheRequirementIsRefusedWhileConsentIsMissing {
    [OSPrivacyConsentController setRequiresPrivacyConsent:YES];

    [OSPrivacyConsentController setRequiresPrivacyConsent:NO];

    XCTAssertTrue(_mirror.required);
    XCTAssertEqualObjects([self storedRequired], @YES);
}

- (void)testARequirementUserDefaultsDoesNotKeepReadsBackFromTheMirror {
    [OSPrivacyConsentController setRequiresPrivacyConsent:YES];
    [self clearStoredPrivacyConsent];

    XCTAssertTrue([OSPrivacyConsentController requiresUserPrivacyConsent]);
}

- (void)testAGrantUserDefaultsDoesNotKeepReadsBackFromTheMirror {
    [OSPrivacyConsentController setRequiresPrivacyConsent:YES];
    [OSPrivacyConsentController consentGranted:YES];
    [self clearStoredPrivacyConsent];

    XCTAssertFalse([OSPrivacyConsentController requiresUserPrivacyConsent]);
}

#pragma mark Copying to the mirror

- (void)testCopyBackfillsAnInstallThatOnlyHasUserDefaults {
    [self storeRequired:YES];
    [self storeGiven:YES];

    [OSPrivacyConsentController copyStoredStateToMirror];

    XCTAssertTrue(_mirror.required);
    XCTAssertEqualObjects(_mirror.given, @YES);
}

- (void)testCopyRecordsAStoredRefusal {
    [self storeRequired:YES];
    [self storeGiven:NO];

    [OSPrivacyConsentController copyStoredStateToMirror];

    XCTAssertEqualObjects(_mirror.given, @NO);
}

- (void)testCopyRecordsNothingForAnAppThatNeverUsesConsent {
    [OSPrivacyConsentController copyStoredStateToMirror];

    XCTAssertFalse(_mirror.required);
    XCTAssertNil(_mirror.given);
}

/// Copied, the requirement would outlive the key when an update removes it from the Info.plist.
- (void)testCopyLeavesOutTheInfoPlistRequirement {
    OSInfoPlistRequiresPrivacyConsent = YES;

    [OSPrivacyConsentController copyStoredStateToMirror];

    XCTAssertFalse(_mirror.required);
    XCTAssertNil([self storedRequired]);
}

- (void)testCopyDropsARequirementUserDefaultsTurnedOff {
    [self storeRequired:NO];
    _mirror.required = YES;

    [OSPrivacyConsentController copyStoredStateToMirror];

    XCTAssertFalse(_mirror.required);
}

/// A copy made before first unlock finds nothing in UserDefaults and must not erase what the mirror holds.
- (void)testCopyKeepsMirroredValuesUserDefaultsDoesNotReturn {
    _mirror.required = YES;
    _mirror.given = @NO;

    [OSPrivacyConsentController copyStoredStateToMirror];

    XCTAssertTrue(_mirror.required);
    XCTAssertEqualObjects(_mirror.given, @NO);
    XCTAssertTrue([OSPrivacyConsentController requiresUserPrivacyConsent]);
}

@end
