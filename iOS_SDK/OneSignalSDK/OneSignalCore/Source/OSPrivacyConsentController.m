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


#import <Foundation/Foundation.h>
#import "OSPrivacyConsentController.h"
#import "OneSignalUserDefaults.h"
#import "OneSignalCommonDefines.h"
#import "OneSignalLog.h"
#import "OSRemoteParamController.h"

@implementation OSPrivacyConsentController

static id<OSPrivacyConsentStateProvider> _stateProvider;

+ (void)migrate {
    [self migrateConsentGranted];
}

/// `GDPR_CONSENT_GRANTED` had previously been saved to the standard user defaults.
/// However, this value is also read from the NSE (for example, to send confirmed deliveries).
/// Migrate this value to the shared user defaults, if it exists and the shared user defaults has none.
///
/// The cached SDK version cannot gate this. The NSE saves it too, and cannot read the app's standard user defaults.
+ (void)migrateConsentGranted {
    // Keep this check first. Before first unlock a missing shared value can mean a failed read, and this check relies
    // on the standard value reading as missing then too.
    if (![OneSignalUserDefaults.initStandard keyExists:GDPR_CONSENT_GRANTED]) {
        return;
    }

    if ([OneSignalUserDefaults.initShared keyExists:GDPR_CONSENT_GRANTED]) {
        if (![OneSignalUserDefaults.initShared getSavedBoolForKey:GDPR_CONSENT_GRANTED defaultValue:true]) {
            [self removeStandardConsentGranted];
        }
        return;
    }

    long sdkVersion = [OneSignalUserDefaults.initShared getSavedIntegerForKey:OSUD_CACHED_SDK_VERSION_FOR_CORE defaultValue:0];
    [OneSignalLog onesignalLog:ONE_S_LL_DEBUG message:[NSString stringWithFormat:@"OSPrivacyConsentController migrating consent granted, cached SDK version: %ld", sdkVersion]];
    // The default value should never be used, however the getSavedBoolForKey method requires it
    BOOL granted = [OneSignalUserDefaults.initStandard getSavedBoolForKey:GDPR_CONSENT_GRANTED defaultValue:false];
    [OneSignalUserDefaults.initShared saveBoolForKey:GDPR_CONSENT_GRANTED withValue:granted];
}

/// Call when consent is withdrawn. `migrateConsentGranted` would otherwise bring the old grant back if the shared
/// user defaults is ever empty again, such as when an app adds its App Group in a later update.
+ (void)removeStandardConsentGranted {
    [OneSignalUserDefaults.initStandard removeValueForKey:GDPR_CONSENT_GRANTED];
}

+ (id<OSPrivacyConsentStateProvider>)stateProvider {
    @synchronized (self) {
        return _stateProvider;
    }
}

+ (void)setStateProvider:(id<OSPrivacyConsentStateProvider>)stateProvider {
    @synchronized (self) {
        _stateProvider = stateProvider;
    }
}

/// An extension has its own Info.plist, so the key is also read from the app that contains it.
+ (BOOL)infoPlistRequiresConsentForBundle:(NSBundle *)bundle {
    if ([[bundle objectForInfoDictionaryKey:ONESIGNAL_REQUIRE_PRIVACY_CONSENT] boolValue])
        return YES;

#if TARGET_OS_MACCATALYST
    // macOS returns a container for any group name, so the App Group check below cannot work here.
    return NO;
#else
    NSURL *url = bundle.bundleURL;
    if (![url.pathExtension isEqualToString:@"appex"])
        return NO;
    // Without an App Group the extension can never read a grant, so consent would always be missing.
    if (![NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:OneSignalUserDefaults.appGroupName])
        return NO;
    while (url.pathComponents.count > 1 && ![url.pathExtension isEqualToString:@"app"])
        url = url.URLByDeletingLastPathComponent;
    return [[[NSBundle bundleWithURL:url] objectForInfoDictionaryKey:ONESIGNAL_REQUIRE_PRIVACY_CONSENT] boolValue];
#endif
}

/// nil when shared UserDefaults holds no value, which is also what it returns before first unlock.
+ (NSNumber *)storedBoolForKey:(NSString *)key {
    OneSignalUserDefaults *sharedUserDefaults = OneSignalUserDefaults.initShared;
    if (![sharedUserDefaults keyExists:key])
        return nil;
    return @([sharedUserDefaults getSavedBoolForKey:key defaultValue:NO]);
}

+ (void)setRequiresPrivacyConsent:(BOOL)required {
    OSRemoteParamController *remoteParamController = [OSRemoteParamController sharedController];

    // Already set by remote params
    if ([remoteParamController hasPrivacyConsentKey])
        return;

    if ([self requiresUserPrivacyConsent] && !required) {
        [OneSignalLog onesignalLog:ONE_S_LL_WARN message:@"Cannot change setConsentRequired() from TRUE to FALSE"];
        return;
    }
    [self saveRequiresPrivacyConsent:required];
}

+ (void)saveRequiresPrivacyConsent:(BOOL)required {
    [OneSignalUserDefaults.initShared saveBoolForKey:OSUD_REQUIRES_USER_PRIVACY_CONSENT withValue:required];
    [self.stateProvider mirrorConsentRequired:required];
}

+ (BOOL)requiresUserPrivacyConsent {
    id<OSPrivacyConsentStateProvider> provider = self.stateProvider;
    // The copy is the fallback for UserDefaults, which returns nothing before first unlock.
    BOOL required = [self infoPlistRequiresConsentForBundle:NSBundle.mainBundle]
        || [OneSignalUserDefaults.initShared getSavedBoolForKey:OSUD_REQUIRES_USER_PRIVACY_CONSENT defaultValue:NO]
        || [provider mirroredConsentRequired];
    if (!required)
        return false;

    NSNumber *given = [self storedBoolForKey:GDPR_CONSENT_GRANTED] ?: [provider mirroredConsentGiven];
    return !given.boolValue;
}

+ (void)consentGranted:(BOOL)granted {
    [OneSignalUserDefaults.initShared saveBoolForKey:GDPR_CONSENT_GRANTED withValue:granted];
    if (!granted) {
        [self removeStandardConsentGranted];
    }
    [self.stateProvider mirrorConsentGiven:@(granted)];
}

+ (void)copyStoredStateToMirror {
    id<OSPrivacyConsentStateProvider> provider = self.stateProvider;
    if (!provider)
        return;

    // A key UserDefaults does not return is left alone, since before first unlock it returns none.
    NSNumber *required = [self storedBoolForKey:OSUD_REQUIRES_USER_PRIVACY_CONSENT];
    if (required)
        [provider mirrorConsentRequired:required.boolValue];
    NSNumber *given = [self storedBoolForKey:GDPR_CONSENT_GRANTED];
    if (given)
        [provider mirrorConsentGiven:given];
}

+ (BOOL)shouldLogMissingPrivacyConsentErrorWithMethodName:(NSString *)methodName {
    if ([self requiresUserPrivacyConsent]) {
        if (methodName) {
            [OneSignalLog onesignalLog:ONE_S_LL_WARN message:[NSString stringWithFormat:@"Your application has called %@ before the user granted privacy permission. Please call `consentGranted(bool)` in order to provide user privacy consent", methodName]];
        }
        return true;
    }
    
    return false;
}

@end
