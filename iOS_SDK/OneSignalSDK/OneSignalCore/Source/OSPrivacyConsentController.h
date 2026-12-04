/**
Modified MIT License

Copyright 2021 OneSignal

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


NS_ASSUME_NONNULL_BEGIN

/// A copy of the consent values that stays readable while shared UserDefaults is not, as on a
/// device that has not been unlocked since boot. OneSignalCore cannot see the storage that holds
/// the copy, so the app and the notification service extension each install a provider.
@protocol OSPrivacyConsentStateProvider <NSObject>
/// YES when the copy holds a requirement from the app's code, remote params or the app's Info.plist.
- (BOOL)mirroredConsentRequired;
/// nil when the copy holds no grant.
- (nullable NSNumber *)mirroredConsentGiven;
- (void)mirrorConsentRequired:(BOOL)required NS_SWIFT_NAME(mirrorConsentRequired(_:));
/// Kept apart from the requirement set in code, so removing the Info.plist key takes effect.
- (void)mirrorInfoPlistConsentRequired:(BOOL)required NS_SWIFT_NAME(mirrorInfoPlistConsentRequired(_:));
/// nil removes the grant.
- (void)mirrorConsentGiven:(nullable NSNumber *)given NS_SWIFT_NAME(mirrorConsentGiven(_:));
@end

@interface OSPrivacyConsentController : NSObject
@property (class, nonatomic, strong, nullable) id<OSPrivacyConsentStateProvider> stateProvider;

+ (void)migrate;
+ (BOOL)requiresUserPrivacyConsent;
+ (void)consentGranted:(BOOL)granted;
+ (BOOL)shouldLogMissingPrivacyConsentErrorWithMethodName:(nullable NSString *)methodName;
+ (void)setRequiresPrivacyConsent:(BOOL)required;
/// Stores the requirement without the checks `setRequiresPrivacyConsent:` makes.
+ (void)saveRequiresPrivacyConsent:(BOOL)required;
/// Copies the Info.plist requirement and the stored values that UserDefaults returns. Call it from
/// the app only, because the extension has its own Info.plist.
+ (void)copyStoredStateToMirror;
@end

NS_ASSUME_NONNULL_END
