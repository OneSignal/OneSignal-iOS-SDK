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

/// One stored privacy consent value, as far as it can be read right now.
typedef NS_ENUM(NSInteger, OSPrivacyConsentValue) {
    /// The value could not be read, so it may be either answer.
    OSPrivacyConsentValueUnknown = 0,
    /// Storage was readable and holds no value.
    OSPrivacyConsentValueNotSet,
    OSPrivacyConsentValueFalse,
    OSPrivacyConsentValueTrue,
};

/// A copy of the consent values that stays readable while shared UserDefaults is not, as on a
/// device that has not been unlocked since boot. OneSignalCore cannot see the storage that holds
/// the copy, so the app and the notification service extension each install a provider.
@protocol OSPrivacyConsentStateProvider <NSObject>
/// nil when the copy holds no value.
- (nullable NSNumber *)mirroredConsentRequired;
/// nil when the copy holds no value.
- (nullable NSNumber *)mirroredConsentGiven;
/// nil removes the value.
- (void)mirrorConsentRequired:(nullable NSNumber *)required NS_SWIFT_NAME(mirrorConsentRequired(_:));
/// nil removes the value.
- (void)mirrorConsentGiven:(nullable NSNumber *)given NS_SWIFT_NAME(mirrorConsentGiven(_:));
/// NO while the shared UserDefaults file exists and cannot be read.
- (BOOL)isStoredConsentReadable;
@end

@interface OSPrivacyConsentController : NSObject
@property (class, nonatomic, strong, nullable) id<OSPrivacyConsentStateProvider> stateProvider;

+ (void)migrate;
/// YES while the SDK must not send anything: consent is required and not given, or the stored
/// values cannot be read and the copy has no answer.
+ (BOOL)requiresUserPrivacyConsent;
/// Whether consent is required, from the Info.plist key, shared UserDefaults or the copy.
+ (OSPrivacyConsentValue)consentRequiredValue;
/// What the app last passed to `setConsentGiven`. `OSPrivacyConsentValueFalse` means the app said no.
+ (OSPrivacyConsentValue)consentGivenValue;
+ (void)consentGranted:(BOOL)granted;
+ (BOOL)shouldLogMissingPrivacyConsentErrorWithMethodName:(nullable NSString *)methodName;
+ (void)setRequiresPrivacyConsent:(BOOL)required;
/// Stores the requirement without the checks `setRequiresPrivacyConsent:` makes.
+ (void)saveRequiresPrivacyConsent:(BOOL)required;

/// NO while shared UserDefaults cannot be read. YES when no provider is installed.
+ (BOOL)isStoredStateReadable;
/// Writes the stored requirement and grant to the copy, with a requirement from the Info.plist
/// key included. Call it from the app only, and only once shared UserDefaults is readable. The
/// extension has its own Info.plist and would record the wrong requirement.
+ (void)copyStoredStateToMirror;
@end

NS_ASSUME_NONNULL_END
