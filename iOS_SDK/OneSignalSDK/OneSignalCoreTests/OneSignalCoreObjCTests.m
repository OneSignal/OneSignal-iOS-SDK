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

/// Stands in for the client's URL sessions and records the requests the client starts on them.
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
}

/// The error the client failed a GET with before returning, or nil when it started the request.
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

- (void)testGetIsSentOncePrivacyConsentIsGiven {
    [OSPrivacyConsentController setRequiresPrivacyConsent:YES];
    [OSPrivacyConsentController consentGranted:YES];

    OneSignalClientError *failure = [self failureOfGetRequest];

    XCTAssertEqual(_session.startedRequests.count, 1);
    XCTAssertNil(failure);
}

@end
