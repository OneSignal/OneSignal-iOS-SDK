/**
 * Modified MIT License
 *
 * Copyright 2017 OneSignal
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

#import <stdatomic.h>
#import <TargetConditionals.h>
#import "OneSignalFramework.h"
#import <OneSignalOSCore/OneSignalOSCore-Swift.h>
#import "OneSignalInternal.h"
#import "OSRemoteLoggingController.h"
#import "OneSignalTracker.h"
#import "OneSignalTrackIAP.h"
#import "OneSignalJailbreakDetection.h"
#import "OneSignalMobileProvision.h"
#import "OneSignalHelper.h"

// #import "UNUserNotificationCenter+OneSignal.h" // TODO: This is in Notifications
#import "OneSignalSelectorHelpers.h"
#import "UIApplicationDelegate+OneSignal.h"
#import "OSNotification+Internal.h"
#import "OSMigrationController.h"
#import "OSBackgroundTaskHandlerImpl.h"
#import "OSFocusCallParams.h"

#import <OneSignalNotifications/OneSignalNotifications.h>
#import <OneSignalLocation/OneSignalLocationManager.h>
#import <OneSignalInAppMessages/OneSignalInAppMessages.h>

// TODO: ^ if no longer support ios 9 + 10 after user model, need to address all stuffs

#import <OneSignalOutcomes/OneSignalOutcomes.h>
#import "OneSignalExtension/OneSignalExtension.h"

#import "OSObservable.h"
#import "OSPendingCallbacks.h"

#import <stdlib.h>
#import <stdio.h>
#import <sys/types.h>
#import <sys/utsname.h>
#import <sys/sysctl.h>
#import <objc/runtime.h>
#import <UIKit/UIKit.h>

 //#import <OneSignalUser/OneSignalUser-Swift.h>
// #import <OneSignalUser/OneSignalUser.h>

#import <UserNotifications/UserNotifications.h>

#import "DelayedConsentInitializationParameters.h"
#import "OneSignalDialogController.h"

#import "OneSignalLifecycleObserver.h"

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wundeclared-selector"

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

@interface OneSignal (SessionStatusDelegate)
@end

@implementation OneSignal

// Has attempted to register for push notifications with Apple since app was installed.
static BOOL registeredWithApple = NO;

// Indicates if initialization of the SDK has been delayed until the user gives privacy consent
static BOOL delayedInitializationForPrivacyConsent = false;

// If initialization is delayed, this object holds params such as the app ID so that the init()
// method can be called the moment the user provides privacy consent.
DelayedConsentInitializationParameters *_delayedInitParameters;
+ (DelayedConsentInitializationParameters *)delayedInitParameters {
    return _delayedInitParameters;
}

static NSDictionary* launchOptions;
static NSDictionary* appSettings;
// Ensure we only initlize the SDK once even if the public method is called more
// Called after successfully calling setAppId and setLaunchOptions
static BOOL initDone = false;

//// Set when the app is launched
//static NSDate *sessionLaunchTime;

/*
 Indicates if the iOS params request has started
 Set to true when the method is called and set false if the request's failure callback is triggered
 */
static BOOL _didCallDownloadParameters = false;
+ (BOOL)didCallDownloadParameters {
    return _didCallDownloadParameters;
}

/*
 Indicates if the iOS params request is complete
 Set to true when the request's success callback is triggered
 */
static BOOL _downloadedParameters = false;
+ (BOOL)downloadedParameters {
    return _downloadedParameters;
}

/*
 Remote params carry `jwt_required`, and the operation repo holds every queued operation until it knows
 that value. A first launch has no cached answer to fall back on, so a params request that fails and is
 never retried costs the app every tag, session count and event for the rest of the session. Retry with
 a backoff, then leave it to the next session.
 */
static int _downloadParametersAttempts = 0;
static const int MAX_DOWNLOAD_PARAMETERS_ATTEMPTS = 5;
static const NSTimeInterval DOWNLOAD_PARAMETERS_RETRY_BASE_SECONDS = 5.0;

static OneSignalReceiveReceiptsController* _receiveReceiptsController;
+ (OneSignalReceiveReceiptsController*)receiveReceiptsController {
    if (!_receiveReceiptsController)
        _receiveReceiptsController = [OneSignalReceiveReceiptsController new];
    
    return _receiveReceiptsController;
}

//TODO: This is related to unit tests and will change with um tests
+ (void)clearStatics {
    [OSRemoteLoggingController reset];
    [OSFeatureFlagsRefreshService reset];
    [OSDeviceGestureDetector reset];
    [OSSessionService reset];
    [OneSignalTracker reset];
    [OSFeatureManager reset];
    [OneSignalIdentifiers setCurrentAppId:nil];
    launchOptions = false;
    appSettings = nil;
    initDone = false;
    delayedInitializationForPrivacyConsent = false;
    _delayedInitParameters = nil;
    
    [OSNotificationsManager clearStatics];
    registeredWithApple = false;
        
    _downloadedParameters = false;
    _didCallDownloadParameters = false;
    _downloadParametersAttempts = 0;

//    sessionLaunchTime = [NSDate date];

    [OSOutcomes clearStatics];
    
    [OSSessionManager resetSharedSessionManager];
}

#pragma mark Namespaces

+ (id<OSUser>)User {
    return [OneSignalUserManagerImpl.sharedInstance User];
}

+ (void)login:(NSString * _Nonnull)externalId {
    // return if no app_id / the user has not granted privacy permissions
    if ([OneSignalConfig shouldAwaitAppIdAndLogMissingPrivacyConsentForMethod:@"login"]) {
        return;
    }
    [OneSignalUserManagerImpl.sharedInstance loginWithExternalId:externalId token:nil];
    // refine Swift name for Obj-C? But doesn't matter as much since this isn't public API
}

+ (void)login:(NSString * _Nonnull)externalId withToken:(NSString * _Nullable)token {
    // TODO: Need to await download iOS params
    // return if no app_id / the user has not granted privacy permissions
    if ([OneSignalConfig shouldAwaitAppIdAndLogMissingPrivacyConsentForMethod:@"login"]) {
        return;
    }
    [OneSignalUserManagerImpl.sharedInstance loginWithExternalId:externalId token:token];
}

+ (void)addUserJwtInvalidatedListener:(id<OSUserJwtInvalidatedListener> _Nonnull)listener {
    [OneSignalUserManagerImpl.sharedInstance addUserJwtInvalidatedListener:listener];
}

+ (void)removeUserJwtInvalidatedListener:(id<OSUserJwtInvalidatedListener> _Nonnull)listener {
    [OneSignalUserManagerImpl.sharedInstance removeUserJwtInvalidatedListener:listener];
}

+ (void)updateUserJwt:(NSString * _Nonnull)externalId withToken:(NSString * _Nonnull)token {
    [OneSignalUserManagerImpl.sharedInstance updateUserJwtWithExternalId:externalId token:token];
}

+ (void)logout {
    [OneSignalUserManagerImpl.sharedInstance logout];
}

#pragma mark: Namespaces

+ (Class<OSNotifications>)Notifications {
    return [OSNotificationsManager Notifications];
}

+ (Class<OSSession>)Session {
    return [OSOutcomes Session];
}

+ (Class<OSInAppMessages>)InAppMessages {
    let oneSignalInAppMessages = NSClassFromString(ONE_SIGNAL_IN_APP_MESSAGES_CLASS_NAME);
    if (oneSignalInAppMessages != nil && [oneSignalInAppMessages respondsToSelector:@selector(InAppMessages)]) {
        return [oneSignalInAppMessages performSelector:@selector(InAppMessages)];
    } else {
        [OneSignalLog onesignalLog:ONE_S_LL_WARN message:@"OneSignalInAppMessages not found. In order to use OneSignal's In App Messaging features the OneSignalInAppMessages module must be added."];
        return [OSStubInAppMessages InAppMessages];
    }
}

+ (Class<OSLiveActivities>)LiveActivities {
#if TARGET_OS_MACCATALYST
    return [OSStubLiveActivities liveActivities];
#else
    let oneSignalLiveActivities = NSClassFromString(ONE_SIGNAL_LIVE_ACTIVITIES_CLASS_NAME);
    if (oneSignalLiveActivities != nil && [oneSignalLiveActivities respondsToSelector:@selector(liveActivities)]) {
        return [oneSignalLiveActivities performSelector:@selector(liveActivities)];
    } else {
        [OneSignalLog onesignalLog:ONE_S_LL_WARN message:@"oneSignalLiveActivities not found. In order to use OneSignal's LiveActivities features the OneSignalLiveActivities module must be added."];
        return [OSStubLiveActivities liveActivities];
    }
#endif
}

+ (Class<OSLocation>)Location {
    let oneSignalLocationManager = NSClassFromString(ONE_SIGNAL_LOCATION_CLASS_NAME);
    if (oneSignalLocationManager != nil && [oneSignalLocationManager respondsToSelector:@selector(Location)]) {
        return [oneSignalLocationManager performSelector:@selector(Location)];
    } else {
        return [OSStubLocation Location];
    }
}

+ (Class<OSDebug>)Debug {
    return [OneSignalLog Debug];
}

#pragma mark Initialization

/*
 This should be set from all OneSignal entry points.
 Note: wrappers may call this method with a null appId.
 */
+ (void)initialize:(nonnull NSString*)newAppId withLaunchOptions:(nullable NSDictionary*)launchOptions {
    // "" is rejected. nil still means the app id has not been provided.
    if (newAppId != nil && [OSInputGuard isMissing:newAppId api:@"initialize: appId"]) {
        return;
    }
    [OSRemoteLoggingController configureFromCacheForAppId:newAppId ?: OneSignalIdentifiers.storedAppId];
    [self setAppId:newAppId];
    [self setLaunchOptions:launchOptions];
    [self init];
}

/*
 1/2 steps in OneSignal init, relying on setLaunchOptions (usage order does not matter)
 Sets the app id OneSignal should use in the application
 */
// TODO: For release, note this change in migration guide:
// No longer reading appID from plist @"OneSignal_APPID" and @"GameThrive_APPID"
+ (void)setAppId:(nullable NSString*)newAppId {
    [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:[NSString stringWithFormat:@"setAppId called with appId: %@!", newAppId]];

    // "" is rejected. nil still falls back to the cached app id.
    if (newAppId != nil && [OSInputGuard isMissing:newAppId api:@"initialize: appId"]) {
        return;
    }

    if (!newAppId) {
        NSString* cachedAppId = OneSignalIdentifiers.storedAppId;
        if (cachedAppId) {
            [OneSignalLog onesignalLog:ONE_S_LL_INFO message:[NSString stringWithFormat:@"Initializing OneSignal with cached appId: '%@'.", cachedAppId]];
            [OneSignalIdentifiers setCurrentAppId:cachedAppId];
        } else {
            [OneSignalLog onesignalLog:ONE_S_LL_INFO message:@"Waiting for setAppId(appId) with a valid appId to complete OneSignal init!"];
            return;
        }
    } else if (OneSignalIdentifiers.currentAppId && ![newAppId isEqualToString:OneSignalIdentifiers.currentAppId])  {
        // Pre-check on app id to make sure init of SDK is performed properly
        //     Usually when the app id is changed during runtime so that SDK is reinitialized properly
        initDone = false;
        [OneSignalIdentifiers setCurrentAppId:newAppId];
    } else {
        [OneSignalIdentifiers setCurrentAppId:newAppId];
    }

    [self handleAppIdChange:OneSignalIdentifiers.currentAppId];
}

+ (BOOL)isValidAppId:(NSString*)appId {
    if (!appId || ![[NSUUID alloc] initWithUUIDString:appId]) {
        if (!OneSignalWrapper.sdkType) {
            // Fatal log if not a wrapper SDK, wrappers will call init with null App Id
            [OneSignalLog onesignalLog:ONE_S_LL_FATAL message:[NSString stringWithFormat:@"OneSignal AppId: %@ - AppId is null or format is invalid, stopping initialization.\nExample usage: 'b2f7f966-d8cc-11e4-bed1-df8f05be55ba'\n", appId]];
        }
        return false;
    }
    return true;
}

/*
 1/2 steps in OneSignal init, relying on setAppId (usage order does not matter)
 Sets the iOS sepcific app settings
 Method must be called to successfully init OneSignal
 */
+ (void)setLaunchOptions:(nullable NSDictionary*)newLaunchOptions {
    [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:[NSString stringWithFormat:@"setLaunchOptions() called with launchOptions: %@!", launchOptions.description]];

    // Don't continue if the newLaunchOptions are nil
    if (!newLaunchOptions) {
        return;
    }

    launchOptions = newLaunchOptions;
    
    // Cold start from tap on a remote notification
    //  NOTE: launchOptions may be nil if tapping on a notification's action button.
    NSDictionary* userInfo = [launchOptions objectForKey:UIApplicationLaunchOptionsRemoteNotificationKey];
    if (userInfo)
        [OSNotificationsManager setColdStartFromTapOnNotification:YES];
}

+ (void)setProvidesNotificationSettingsView:(BOOL)providesView {
    if (providesView) {
        [OSNotificationsManager setProvidesNotificationSettingsView: providesView];
    }
}

#pragma mark Initialization

+ (BOOL)shouldStartNewSession {
    // return if the user has not granted privacy permissions
    if ([OSPrivacyConsentController shouldLogMissingPrivacyConsentErrorWithMethodName:nil])
        return false;
    
    // TODO: There used to be many additional checks here but for now, let's omit. Consider adding them or variants later.
    
    // The SDK hasn't finished initializing yet, init() will start the new session
    if (!initDone) {
        [OneSignalLog onesignalLog:ONE_S_LL_DEBUG message:[NSString stringWithFormat:@"shouldStartNewSession:initDone: %d", initDone]];
        return false;
    }
    
    return [OSSessionStartGate.shared shouldStartNewSession];
}

+ (void)startNewSession:(BOOL)fromInit {
    // If not called from init, need to check if we should start a new session
    if (!fromInit && ![self shouldStartNewSession]) {
        return;
    }
    
    [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:@"OneSignal.startNewSession"];
    
    // Run on the main queue as it is possible for this to be called from multiple queues.
    // Also some of the code in the method is not thread safe such as _outcomeEventsController.
    [OneSignalHelper dispatch_async_on_main_queue:^{
        [self startNewSessionInternal:!fromInit];
    }];
}

/// Starts the session init deferred during a prewarm, without the 30 second gate: the init start
/// it replaces never ran.
+ (void)startDeferredSession {
    [OneSignalHelper dispatch_async_on_main_queue:^{
        [self startNewSessionInternal:YES];
    }];
}

+ (void)startNewSessionInternal:(BOOL)deduplicate {
    [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:@"OneSignal.startNewSessionInternal"];

    // return if the user has not granted consent, or device-protected storage isn't readable yet
    if ([OneSignalConfig shouldAwaitAppIdAndLogMissingPrivacyConsentForMethod:nil])
        return;

    if (![OSSessionStartGate.shared beginSessionStartWithDeduplicate:deduplicate])
        return;

    // A new session is a fresh chance at params after the launch attempt exhausted its retries
    if (!_downloadedParameters && !_didCallDownloadParameters && OneSignalIdentifiers.currentAppId) {
        _downloadParametersAttempts = 0;
        [self downloadIOSParamsWithAppId:OneSignalIdentifiers.currentAppId];
    }

    [OSOutcomes.sharedController clearOutcomes];

    [[OSSessionManager sharedSessionManager] restartSessionIfNeeded];
    
    [OneSignalTrackFirebaseAnalytics trackInfluenceOpenEvent];
    
    // Clear last location after attaching data to user state or not
    let oneSignalLocation = NSClassFromString(ONE_SIGNAL_LOCATION_CLASS_NAME);
    if (oneSignalLocation != nil && [oneSignalLocation respondsToSelector:@selector(clearLastLocation)]) {
        [oneSignalLocation performSelector:@selector(clearLastLocation)];
    }
    
    [OSNotificationsManager sendNotificationTypesUpdateToDelegate];

    // TODO: Figure out if Create User also sets session_count automatically on backend
    [OneSignalUserManagerImpl.sharedInstance startNewSession];
    
    // This is almost always going to be nil the first time.
    // The OSMessagingController is an OSPushSubscriptionObserver so that we pull IAMs once we have the sub id
    NSString *subscriptionId = OneSignalUserManagerImpl.sharedInstance.pushSubscriptionId;
    if (subscriptionId) {
        let oneSignalInAppMessages = NSClassFromString(ONE_SIGNAL_IN_APP_MESSAGES_CLASS_NAME);
        if (oneSignalInAppMessages != nil && [oneSignalInAppMessages respondsToSelector:@selector(getInAppMessagesFromServer:)]) {
            [oneSignalInAppMessages performSelector:@selector(getInAppMessagesFromServer:) withObject:subscriptionId];
        }
    }
    
    // The below means there are NO IAMs until on_session returns
    // because they can be ended, paused, or deleted from the server, or your segment has changed and you're no longer eligible
    
    // ^ Do the "on_session" call, send session_count++
    // on success:
    //    [OneSignalLocation sendLocation];
    //    [self executePendingLiveActivityUpdates];
    //    [self receivedInAppMessageJson:results[@"push"][@"in_app_messages"]];  // go to controller
}

+ (void)startInAppMessages {
    let oneSignalInAppMessages = NSClassFromString(ONE_SIGNAL_IN_APP_MESSAGES_CLASS_NAME);
    if (oneSignalInAppMessages != nil && [oneSignalInAppMessages respondsToSelector:@selector(start)]) {
        [oneSignalInAppMessages performSelector:@selector(start)];
    } else {
        [OneSignalLog onesignalLog:ONE_S_LL_DEBUG message:@"OneSignalInAppMessages not found. In-App Messages will be unavailable. Add the OneSignalInAppMessages module if you intend to use them."];
    }
}

+ (void)startOutcomes {
    [OSOutcomes start];
    [OSOutcomes.sharedController cleanUniqueOutcomeNotifications]; // TODO: should this actually be in new session instead of init
}

+ (void)startLocation {
    let oneSignalLocation = NSClassFromString(ONE_SIGNAL_LOCATION_CLASS_NAME);
    if (oneSignalLocation != nil && [oneSignalLocation respondsToSelector:@selector(start)]) {
        [oneSignalLocation performSelector:@selector(start)];
    }
}

+ (void)startTrackFirebaseAnalytics {
    if ([OneSignalTrackFirebaseAnalytics libraryExists]) {
        [OneSignalTrackFirebaseAnalytics init];
    }
}

+ (void)startTrackIAP {
    if ([OneSignalTrackIAP canTrack])
        [OneSignalTrackIAP sharedInstance]; // start observing purchases
}

+ (void)startLifecycleObserver {
    [OneSignalLifecycleObserver registerLifecycleObserver];
}

+ (void)startUserManager {
    [OneSignalUserManagerImpl.sharedInstance start];
    [OSNotificationsManager sendPushTokenToDelegate];
}

+ (void)startLiveActivitiesManager {
#if TARGET_OS_MACCATALYST
    return;
#else
    let oneSignalLiveActivities = NSClassFromString(ONE_SIGNAL_LIVE_ACTIVITIES_CLASS_NAME);
    if (oneSignalLiveActivities != nil && [oneSignalLiveActivities respondsToSelector:@selector(start)]) {
        [oneSignalLiveActivities performSelector:@selector(start)];
    } else {
        [OneSignalLog onesignalLog:ONE_S_LL_INFO message:@"OneSignalLiveActivities module not found, Live Activities will not start. Add the module to use OneSignal's LiveActivities features."];
    }
#endif
}

+ (void)delayInitializationForPrivacyConsent {
    [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:@"Delayed initialization of the OneSignal SDK until the user provides privacy consent using the setPrivacyConsent() method"];
    delayedInitializationForPrivacyConsent = true;
    _delayedInitParameters = [[DelayedConsentInitializationParameters alloc] initWithLaunchOptions:launchOptions withAppId:OneSignalIdentifiers.currentAppId];
    // Init was not successful, set appId back to nil
    [OneSignalIdentifiers setCurrentAppId:nil];
}

/// Current foreground state for components that cannot read `UIApplication` themselves
/// (OneSignalOSCore is extension-safe). Answers NO when it cannot know: `applicationState`
/// is main-thread only, and `sharedApplication` is nil before `UIApplicationMain`
/// (e.g. a SwiftUI `App.init()`), where a prewarmed background launch is the safe guess.
static BOOL IsAppInForeground(void) {
    if (![NSThread isMainThread]) {
        return NO;
    }
    UIApplication *sharedApp = UIApplication.sharedApplication;
    if (!sharedApp) {
        return NO;
    }
    return sharedApp.applicationState != UIApplicationStateBackground;
}

/// Starts feature-flag polling seeded with the host's foreground state.
///
/// `+init` can run off the main queue, where the state is unreadable. Starting anyway
/// registers the lifecycle observers; the hop back to main then supplies the real value.
/// Without that second pass, an off-main init while the app is already active would see
/// NO and wait for the next foreground transition — which may never come this session.
/// The re-seed only reports YES so it cannot clobber a focus event that landed first.
static void StartFeatureFlagsRefresh(void) {
    if ([NSThread isMainThread]) {
        [OSFeatureFlagsRefreshService startWithIsInForeground:IsAppInForeground()];
        return;
    }
    [OSFeatureFlagsRefreshService startWithIsInForeground:NO];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (IsAppInForeground()) {
            [OSFeatureFlagsRefreshService startWithIsInForeground:YES];
        }
    });
}

/// Computes the initial value for `gProtectedDataAvailable` (see the case table in
/// `+setupProtectedDataObserverOnce`).
static BOOL ComputeInitialStorageReadable(void) {
    NSDictionary *pushModels = [OneSignalUserDefaults.initShared getSavedCodeableDataForKey:OS_PUSH_SUBSCRIPTION_MODEL_STORE_KEY defaultValue:@{}];
    BOOL hasPriorSession = [OSResilientStorage stringForKey:OSResilientStorage.keyHasPriorSession] != nil;
    if (pushModels.count > 0) { // UD is readable
        return YES;
    }
    if (hasPriorSession) { // returning user during prewarm; defer
        return NO;
    }
    if (![NSThread isMainThread]) {
        return YES; // off-main: can't safely read UIApplication
    }
    UIApplication *sharedApp = UIApplication.sharedApplication;
    if (sharedApp) {
        return sharedApp.isProtectedDataAvailable;
    }
    // sharedApplication is nil: we are running before UIApplicationMain, e.g. a SwiftUI
    // App.init().
    // A user-initiated launch implies the device is unlocked, so storage is readable.
    // Only a prewarm-created process can reach this point while storage may still be
    // locked; iOS marks those processes with the ActivePrewarm environment variable,
    // which is cleared after launch completes, but pre-UIApplicationMain is always
    // before that, so the read is reliable here.
    BOOL isPrewarm = [NSProcessInfo.processInfo.environment[@"ActivePrewarm"] isEqualToString:@"1"];
    [OneSignalLog onesignalLog:ONE_S_LL_DEBUG message:[NSString stringWithFormat:@"OneSignal initialized before UIApplicationMain (ActivePrewarm=%d); %@", isPrewarm, isPrewarm ? @"deferring storage reads until launch completes" : @"treating storage as readable"]];
    return !isPrewarm;
}

/// One-time setup of the protected-data readiness check that matters during iOS app
/// prewarm, when reads from shared App Group UserDefaults silently return nil
///
/// The cached flag is a one-way latch (NO → YES, never reverses). It is:
///   * Seeded by `ComputeInitialStorageReadable` (case table below).
///   * Flipped to YES on `UIApplicationProtectedDataDidBecomeAvailable`, or on
///     `didFinishLaunching`/`didBecomeActive` when `isProtectedDataAvailable` verifies YES.
///   * Read via `OneSignalConfig.isProtectedDataAvailableProvider`
///
/// Seed case table:
///   1. pushModels populated                  → YES (UD is readable)
///   2. `keyHasPriorSession` set, no UD       → NO  (returning user during prewarm; defer)
///   3. neither + off-main thread             → YES (can't safely read UIApplication)
///   4. neither + sharedApplication exists    → `UIApplication.isProtectedDataAvailable`
///   5. neither + sharedApplication nil       → NO only when `ActivePrewarm=1` (pre-UIApplicationMain:
///      a user-initiated launch implies unlocked storage; only prewarm can mean locked storage)
///
/// `keyHasPriorSession` is the only reliable "SDK previously ran here" sentinel, and case 4's
/// `isProtectedDataAvailable` tiebreaker also protects SDK upgraders who never wrote `keyHasPriorSession`.
///
/// `gObserverShouldRecover` is set when init defers (storage isn't yet readable) and cleared when
/// recovery runs once. Recovery triggers, whichever verifies first:
///   * `UIApplicationProtectedDataDidBecomeAvailable` posts on unlock, including the
///     first unlock after boot (the locked-prewarm case). Does NOT post if storage was
///     never locked, so it cannot be the only trigger.
///   * `didFinishLaunching` / `didBecomeActive` with a live `isProtectedDataAvailable` == YES
///     re-check covers deferrals where storage was readable all along (e.g. a prewarm-created
///     process the user later foregrounds, when the unlock notification never fires).
+ (void)setupProtectedDataObserverOnce {
    static _Atomic(BOOL) gProtectedDataAvailable = NO;
    static _Atomic(BOOL) gObserverShouldRecover = NO;
    static dispatch_once_t protectedDataOnce;
    dispatch_once(&protectedDataOnce, ^{
        // Marks storage readable, then re-drives the SDK components that init skipped
        // (at most once). If `gObserverShouldRecover == YES`, atomically swap to NO and
        // proceed; otherwise bail (already consumed, or init never deferred).
        void (^recoverIfDeferred)(void) = ^{
            atomic_store(&gProtectedDataAvailable, YES);
            // Copies what a locked +init could not read, so the extension has it before the next launch.
            [OSPrivacyConsentController copyStoredStateToMirror];
            BOOL shouldRecover = atomic_exchange(&gObserverShouldRecover, NO);
            // An init held for privacy consent starts every component itself once it runs.
            if ([OneSignal initializeIfPrivacyConsentBecameReadable] || delayedInitializationForPrivacyConsent || !shouldRecover) {
                return;
            }
            [OneSignalLog onesignalLog:ONE_S_LL_DEBUG message:@"Device storage became readable; starting deferred OneSignal components"];
            [OneSignalUserManagerImpl.sharedInstance start];
            [OSNotificationsManager sendPushTokenToDelegate];
            [OneSignal startLiveActivitiesManager];
            [OneSignal startInAppMessages];
            StartFeatureFlagsRefresh();
            [OSDeviceGestureDetector start];
            [OneSignal startDeferredSession];
        };

        // Authoritative signal: the OS says protected data just became available.
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationProtectedDataDidBecomeAvailable
                            object:nil
                             queue:nil
                        usingBlock:^(NSNotification * _Nonnull note) {
            recoverIfDeferred();
        }];

        // Lifecycle signals: if init deferred while storage was actually readable,
        // the unlock notification never posts. Once UIApplicationMain has run,
        // `sharedApplication` exists and we can consult the real `isProtectedDataAvailable`.
        for (NSNotificationName name in @[UIApplicationDidFinishLaunchingNotification,
                                          UIApplicationDidBecomeActiveNotification]) {
            [NSNotificationCenter.defaultCenter addObserverForName:name
                                object:nil
                                 queue:NSOperationQueue.mainQueue
                            usingBlock:^(NSNotification * _Nonnull note) {
                if (UIApplication.sharedApplication.isProtectedDataAvailable) {
                    recoverIfDeferred();
                }
            }];
        }

        OneSignalConfig.isProtectedDataAvailableProvider = ^BOOL {
            return atomic_load(&gProtectedDataAvailable);
        };

        BOOL initialState = ComputeInitialStorageReadable();
        atomic_store(&gProtectedDataAvailable, initialState);
        atomic_store(&gObserverShouldRecover, !initialState);
    });
}

/*
 Called after setAppId and setLaunchOptions, depending on which one is called last (order does not matter)
 */
+ (void)init {
    [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:[NSString stringWithFormat:@"launchOptions is set and appId of %@ is set, initializing OneSignal...", OneSignalIdentifiers.currentAppId]];

    [self setupProtectedDataObserverOnce];

    // TODO: We moved this check to the top of this method, we should test this.
    if (initDone) {
        return;
    }
    
    [[OSMigrationController new] migrate];
    
    // Copied first so the consent check below does not read a stale copy.
    [OSPrivacyConsentController copyStoredStateToMirror];

    OSBackgroundTaskManager.taskHandler = [OSBackgroundTaskHandlerImpl new];

    [self registerForAPNsToken];

    // Wrapper SDK's call init twice and pass null as the appId on the first call
    //  the app ID is required to download parameters, so do not download params until the appID is provided
    if (!_didCallDownloadParameters && OneSignalIdentifiers.currentAppId && OneSignalIdentifiers.currentAppId != (id)[NSNull null])
        [self downloadIOSParamsWithAppId:OneSignalIdentifiers.currentAppId];
    
    // using classes as delegates is not best practice. We should consider using a shared instance of a class instead
    [OSSessionManager sharedSessionManager].delegate = (id<SessionStatusDelegate>)self;
        
    if ([OSPrivacyConsentController requiresUserPrivacyConsent]) {
        [self delayInitializationForPrivacyConsent];
        return;
    }
    
    // Now really initializing the SDK!
    
    // Invalid app ids reaching here will cause failure
    if (![self isValidAppId:OneSignalIdentifiers.currentAppId])
        return;

    // TODO: Consider the implications of `registerUserInternal` previously running on the main_queue
    // Some of its calls have been moved into `init` here below
    /*
     // Run on the main queue as it is possible for this to be called from multiple queues.
     // Also some of the code in the method is not thread safe such as _outcomeEventsController.
     [OneSignalHelper dispatch_async_on_main_queue:^{
         [self registerUserInternal];
     }];
     */
    
    [OSNotificationsManager clearBadgeCount:false fromClearAll:false];
    [self startOutcomes];
    [self startLocation];
    [self startTrackIAP];
    [self startTrackFirebaseAnalytics];
    [self startLifecycleObserver];
    //TODO: Should these be started in Dependency order? e.g. IAM depends on User Manager shared instance
    [self startUserManager]; // By here, app_id exists, and consent is granted.
    // Defer LA, IAM, and feature flags during prewarm: all three eagerly read UserDefaults at first access
    // and would overwrite the on-disk state with empty caches on the next save. The observer re-drives them
    // post-unlock. Feature flags are the least forgiving of the three: the first read also latches every
    // APP_STARTUP flag for the process, and that latch never reopens, so an empty prewarm read would pin
    // them off for the whole run.
    if (![OneSignalConfig shouldAwaitAppIdAndLogMissingPrivacyConsentForMethod:nil]) {
        [self startLiveActivitiesManager];
        [self startInAppMessages];
        StartFeatureFlagsRefresh();
        [OSDeviceGestureDetector start];
    }
    // Queued ahead of the session start, which also runs on the main queue.
    [OneSignalHelper dispatch_async_on_main_queue:^{
        [OneSignalTracker onInitWhileActive];
    }];
    [self startNewSession:YES];
    
    [OSSessionStartGate.shared recordInitialization];
    initDone = true;
}

+ (NSString *)appGroupKey {
    return [OneSignalUserDefaults appGroupName];
}

+ (void)handleAppIdChange:(NSString*)appId {
    // TODO: Maybe in the future we can make a file with add app ids and validate that way?
    if ([@"b2f7f966-d8cc-11e4-bed1-df8f05be55ba" isEqualToString:appId] ||
        [@"5eb5a37e-b458-11e3-ac11-000c2940e62c" isEqualToString:appId]) {
        [OneSignalLog onesignalLog:ONE_S_LL_WARN message:@"OneSignal Example AppID detected, please update to your app's id found on OneSignal.com"];
    }

    let standardUserDefaults = OneSignalUserDefaults.initStandard;
    NSString *prevAppId = OneSignalIdentifiers.storedAppId;

    // Handle changes to the app id, this might happen on a developer's device when testing
    if (appId && prevAppId && ![appId isEqualToString:prevAppId]) {
        initDone = false;
        _downloadedParameters = false;
        _didCallDownloadParameters = false;
        _downloadParametersAttempts = 0;
        [OSRemoteLoggingController reset];
        [OSFeatureFlagsRefreshService reset];
        [OSDeviceGestureDetector reset];
        // Flags are app-scoped but stored unscoped, and APP_STARTUP flags never unlatch
        // within a process, so both the cache and the latch have to go.
        [OSFeatureManager resetAndClearCachedFlags];
        [OSSessionService resetAndClearStoredRecord];
        [[OSRemoteParamController sharedController] saveRemoteParams:@{}];

        let sharedUserDefaults = OneSignalUserDefaults.initShared;

        // Remove player_id from both standard and shared NSUserDefaults
        [standardUserDefaults removeValueForKey:OSUD_PUSH_SUBSCRIPTION_ID];
        [sharedUserDefaults removeValueForKey:OSUD_PUSH_SUBSCRIPTION_ID];
        [standardUserDefaults removeValueForKey:OSUD_LEGACY_PLAYER_ID];
        [sharedUserDefaults removeValueForKey:OSUD_LEGACY_PLAYER_ID];
        [sharedUserDefaults removeValueForKey:OSUD_RECEIVE_RECEIPTS_ENABLED];
        [sharedUserDefaults removeValueForKey:OS_PUSH_SUBSCRIPTION_MODEL_STORE_KEY];

        [sharedUserDefaults removeValueForKey:OSUD_USE_IDENTITY_VERIFICATION];

        // Drop cached identifiers — a real app-id change invalidates them.
        [OSResilientStorage setStrings:@{
            OSResilientStorage.keySubscriptionId: @"",
            OSResilientStorage.keyReceiveReceiptsEnabled: @"",
            OSResilientStorage.keyHasPriorSession: @""
        }];

        // Clear all cached data, does not start User Module nor call logout.
        [OneSignalUserManagerImpl.sharedInstance clearAllModelsFromStores];
    }

    [OneSignalUserDefaults.initShared saveStringForKey:OSUD_APP_ID withValue:appId];
    [OSResilientStorage setString:appId forKey:OSResilientStorage.keyAppId];
}

+ (void)registerForAPNsToken {
    registeredWithApple = OSNotificationsManager.currentPermissionState.accepted;
    
    // Register with Apple's APNS server if we registed once before or if auto-prompt hasn't been disabled.
    if (registeredWithApple && !OSNotificationsManager.currentPermissionState.ephemeral) {
        [OSNotificationsManager requestPermission:nil];
    } else {
        [OSNotificationsManager checkProvisionalAuthorizationStatus];
        [OSNotificationsManager registerForAPNsToken];
    }
}

+ (void)setConsentRequired:(BOOL)required {
    BOOL wasMissing = [OSPrivacyConsentController requiresUserPrivacyConsent];
    [OSPrivacyConsentController setRequiresPrivacyConsent:required];
    [self notifyTrackerOfConsentChange];
    [self onConsentChangedFromMissing:wasMissing];
}

+ (void)setConsentGiven:(BOOL)granted {
    BOOL wasMissing = [OSPrivacyConsentController requiresUserPrivacyConsent];
    [OSPrivacyConsentController consentGranted:granted];
    
    if (!granted || !delayedInitializationForPrivacyConsent || _delayedInitParameters == nil) {
        [self notifyTrackerOfConsentChange];
        [self onConsentChangedFromMissing:wasMissing];
        return;
    }
    [self initializeWithDelayedParameters];
}

+ (void)initializeWithDelayedParameters {
    DelayedConsentInitializationParameters *parameters = _delayedInitParameters;
    // Cleared first, because an unlock skips the components it would start while this is set.
    delayedInitializationForPrivacyConsent = false;
    _delayedInitParameters = nil;
    [self initialize:parameters.appId withLaunchOptions:parameters.launchOptions];
}

/// A locked launch holds init when it cannot read the stored grant. Runs that init once the grant reads as given,
/// and returns YES if it did.
+ (BOOL)initializeIfPrivacyConsentBecameReadable {
    if (!delayedInitializationForPrivacyConsent || _delayedInitParameters == nil || [OSPrivacyConsentController requiresUserPrivacyConsent])
        return NO;
    [self initializeWithDelayedParameters];
    return YES;
}

+ (void)onConsentChangedFromMissing:(BOOL)wasMissing {
    if (!initDone)
        return;
    [OneSignalHelper dispatch_async_on_main_queue:^{
        BOOL isMissing = [OSPrivacyConsentController requiresUserPrivacyConsent];
        NSString *appId = OneSignalIdentifiers.currentAppId;
        if (isMissing == wasMissing || !appId)
            return;

        // OSRemoteLoggingController treats absent consent as disabled and stops
        // the active logger, so keep this call before the isMissing return.
        [OSRemoteLoggingController configureFromCacheForAppId:appId];
        if (isMissing)
            return;

        _downloadParametersAttempts = 0;
        [self downloadIOSParamsWithAppId:appId];

        // OneSignalConfig also checks isProtectedDataAvailableProvider, so skip
        // feature flags and IAMs until the device unlocks.
        if ([OneSignalConfig shouldAwaitAppIdAndLogMissingPrivacyConsentForMethod:nil])
            return;
        StartFeatureFlagsRefresh();
        let oneSignalInAppMessages = NSClassFromString(ONE_SIGNAL_IN_APP_MESSAGES_CLASS_NAME);
        if (oneSignalInAppMessages != nil && [oneSignalInAppMessages respondsToSelector:@selector(onPrivacyConsentGiven)]) {
            [oneSignalInAppMessages performSelector:@selector(onPrivacyConsentGiven)];
        }
    }];
}

/// A delayed `initialize` reports its own first focus, so only an initialized SDK is notified.
+ (void)notifyTrackerOfConsentChange {
    if (!initDone)
        return;
    [OneSignalHelper dispatch_async_on_main_queue:^{
        [OneSignalTracker onConsentChanged];
    }];
}

+ (void)downloadIOSParamsWithAppId:(NSString *)appId {
    if ([OSPrivacyConsentController requiresUserPrivacyConsent]) {
        [OneSignalLog onesignalLog:ONE_S_LL_DEBUG message:@"Not downloading iOS parameters until privacy consent is given"];
        return;
    }
    [OneSignalLog onesignalLog:ONE_S_LL_DEBUG message:@"Downloading iOS parameters for this application"];
    _didCallDownloadParameters = true;
    _downloadParametersAttempts++;
    // This will be nil unless we have a cached user
    // TODO: Commented out. This will init the User Manager too early, and userId is not needed anyway.
    // NSString *userId = OneSignalUserManagerImpl.sharedInstance.pushSubscriptionId;
    NSString *userId = nil;

    [OneSignalCoreImpl.sharedClient executeRequest:[OSRequestGetIosParams withUserId:userId appId:appId] onSuccess:^(NSDictionary *result) {

        // A response that omits the key means Identity Verification is off for this app; an empty
        // response answers nothing, so the cached requirement stands
        if (result != nil) {
            id jwtRequired = result[IOS_JWT_REQUIRED];
            BOOL requiresUserAuth = jwtRequired != (id)[NSNull null] && [jwtRequired boolValue];
            [OSUserJwtConfig.shared hydrateWithRequiresUserAuth:requiresUserAuth];
        }

        if (result[IOS_USES_PROVISIONAL_AUTHORIZATION] != (id)[NSNull null]) {
            [OneSignalUserDefaults.initStandard saveBoolForKey:OSUD_USES_PROVISIONAL_PUSH_AUTHORIZATION withValue:[result[IOS_USES_PROVISIONAL_AUTHORIZATION] boolValue]];

            [OSNotificationsManager checkProvisionalAuthorizationStatus];
        }

        if (result[IOS_RECEIVE_RECEIPTS_ENABLE] != (id)[NSNull null]) {
            BOOL enabled = [result[IOS_RECEIVE_RECEIPTS_ENABLE] boolValue];
            [OneSignalUserDefaults.initShared saveBoolForKey:OSUD_RECEIVE_RECEIPTS_ENABLED withValue:enabled];
            // Mirror to the unencrypted cache so the NSE can read this flag
            [OSResilientStorage setString:enabled ? @"1" : @"0" forKey:OSResilientStorage.keyReceiveReceiptsEnabled];
        }

        [[OSRemoteParamController sharedController] saveRemoteParams:result];
        [OSRemoteLoggingController configure];
        [OSSessionService onRemoteParamsUpdated];
        if ([[OSRemoteParamController sharedController] hasLocationKey]) {
            BOOL shared = [result[IOS_LOCATION_SHARED] boolValue];
            let oneSignalLocation = NSClassFromString(ONE_SIGNAL_LOCATION_CLASS_NAME);
            if (oneSignalLocation != nil && [oneSignalLocation respondsToSelector:@selector(startLocationSharedWithFlag:)]) {
                [OneSignalCoreHelper callSelector:@selector(startLocationSharedWithFlag:) onObject:oneSignalLocation withArg:shared];
            }
        }
        
        if ([[OSRemoteParamController sharedController] hasPrivacyConsentKey]) {
            BOOL required = [result[IOS_REQUIRES_USER_PRIVACY_CONSENT] boolValue];
            [[OSRemoteParamController sharedController] savePrivacyConsentRequired:required];
            [OSPrivacyConsentController setRequiresPrivacyConsent:required];
            [self notifyTrackerOfConsentChange];
        }

        if (result[OUTCOMES_PARAM] && result[OUTCOMES_PARAM][IOS_OUTCOMES_V2_SERVICE_ENABLE])
            [[OSOutcomeEventsCache sharedOutcomeEventsCache] saveOutcomesV2ServiceEnabled:[result[OUTCOMES_PARAM][IOS_OUTCOMES_V2_SERVICE_ENABLE] boolValue]];

        [[OSTrackerFactory sharedTrackerFactory] saveInfluenceParams:result];
        [OneSignalTrackFirebaseAnalytics updateFromDownloadParams:result];

        _downloadedParameters = true;

    } onFailure:^(OneSignalClientError *error) {
        _didCallDownloadParameters = false;
        if ([OSNetworkingUtils getResponseStatusType:error.code] == OSResponseStatusRetryable) {
            [self scheduleDownloadIOSParamsRetryWithAppId:appId];
        } else {
            [OneSignalLog onesignalLog:ONE_S_LL_WARN message:[NSString stringWithFormat:@"Could not download iOS parameters (HTTP %ld); not retrying this session.", (long)error.code]];
        }
    }];
}

+ (void)scheduleDownloadIOSParamsRetryWithAppId:(NSString *)appId {
    if (_downloadParametersAttempts >= MAX_DOWNLOAD_PARAMETERS_ATTEMPTS) {
        [OneSignalLog onesignalLog:ONE_S_LL_WARN message:@"Could not download iOS parameters; retrying on the next session. Operations that wait on the Identity Verification setting stay queued until then."];
        return;
    }

    // 5s, 10s, 20s, 40s across the remaining attempts
    NSTimeInterval delay = DOWNLOAD_PARAMETERS_RETRY_BASE_SECONDS * (1 << MAX(_downloadParametersAttempts - 1, 0));
    [OneSignalLog onesignalLog:ONE_S_LL_DEBUG message:[NSString stringWithFormat:@"Retrying the iOS parameters download in %.0f seconds", delay]];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        // A session start or a re-init may have already succeeded or have one in flight
        if (_downloadedParameters || _didCallDownloadParameters)
            return;

        [self downloadIOSParamsWithAppId:appId];
    });
}

//TODO: consolidate in one place. Where???
+ (void)launchWebURL:(NSString*)openUrl {
    
    NSString* toOpenUrl = [OneSignalCoreHelper trimURLSpacing:openUrl];
    
    if (toOpenUrl && [OneSignalCoreHelper verifyURL:toOpenUrl]) {
        NSURL *url = [NSURL URLWithString:toOpenUrl];
        // Give the app resume animation time to finish when tapping on a notification from the notification center.
        // Isn't a requirement but improves visual flow.
        [OneSignalHelper performSelector:@selector(displayWebView:) withObject:url afterDelay:0.5];
    }
    
}

// Called from the app's Notification Service Extension
+ (UNMutableNotificationContent*)didReceiveNotificationExtensionRequest:(UNNotificationRequest*)request withMutableNotificationContent:(UNMutableNotificationContent*)replacementContent {
    return [OneSignalNotificationServiceExtensionHandler
            didReceiveNotificationExtensionRequest:request
            withMutableNotificationContent:replacementContent];
}

// Called from the app's Notification Service Extension. Calls contentHandler() to display the notification
+ (UNMutableNotificationContent*)didReceiveNotificationExtensionRequest:(UNNotificationRequest*)request                              withMutableNotificationContent:(UNMutableNotificationContent*)replacementContent
                withContentHandler:(void (^)(UNNotificationContent * _Nonnull))contentHandler {
    return [OneSignalNotificationServiceExtensionHandler
            didReceiveNotificationExtensionRequest:request
            withMutableNotificationContent:replacementContent
            withContentHandler:contentHandler];
}

// Called from the app's Notification Service Extension
+ (UNMutableNotificationContent*)serviceExtensionTimeWillExpireRequest:(UNNotificationRequest*)request withMutableNotificationContent:(UNMutableNotificationContent*)replacementContent {
    return [OneSignalNotificationServiceExtensionHandler
            serviceExtensionTimeWillExpireRequest:request
            withMutableNotificationContent:replacementContent];
}
//
////TODO: move to sessions/onfocus
//+ (NSDate *)sessionLaunchTime {
//    return sessionLaunchTime;
//}

/*
 Start of outcome module
 */

+ (void)sendSessionEndOutcomes:(NSNumber*)totalTimeActive params:(OSFocusCallParams *)params onSuccess:(OSResultSuccessBlock _Nonnull)successBlock onFailure:(OSFailureBlock _Nonnull)failureBlock {
    if (![OSOutcomes sharedController]) {
        [OneSignalLog onesignalLog:ONE_S_LL_WARN message:@"Make sure OneSignal init is called first"];
        if (failureBlock) {
            failureBlock([NSError errorWithDomain:@"onesignal" code:0 userInfo:@{@"error" : @"Missing outcomes controller."}]);
        }
        return;
    }
    
    NSString* onesignalId = OneSignalUserManagerImpl.sharedInstance.onesignalId;
    NSString* pushSubscriptionId = OneSignalUserManagerImpl.sharedInstance.pushSubscriptionId;
    
    if (!onesignalId || !pushSubscriptionId) {
        if (failureBlock) {
            failureBlock([NSError errorWithDomain:@"onesignal" code:0 userInfo:@{@"error" : @"Missing onesignalId or pushSubscriptionId."}]);
        }
        return;
        
    }
    
    [OSOutcomes.sharedController sendSessionEndOutcomes:totalTimeActive
                                                  appId:OneSignalIdentifiers.currentAppId
                                     pushSubscriptionId:pushSubscriptionId
                                            onesignalId:onesignalId
                                        influenceParams:params.influenceParams
                                              onSuccess:successBlock
                                              onFailure:failureBlock];
}

@end

@implementation OneSignal (SessionStatusDelegate)

+ (void)onSessionEnding:(NSArray<OSInfluence *> *)lastInfluences {
    if ([OSOutcomes sharedController])
        [OSOutcomes.sharedController clearOutcomes];

    [OneSignalTracker onSessionEnded:lastInfluences];
}

@end
/*
 End of outcome module
 */

// Bootstraps notification swizzling through OSNotificationsManager, including UIApplicationDelegate
// and UNUserNotificationCenterDelegate selectors available on all supported iOS versions.
// Keep this category in this file so +load runs whenever OneSignal is linked.
// The oneSignalLoadedTagSelector: marker prevents swizzling when the SDK is loaded twice.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"
@implementation UIApplication (OneSignal)
+ (void)load {
    [OSPrivacyConsentMirror install];
    [OSDialogInstanceManager setSharedOSDialogInstance:[OneSignalDialogController sharedInstance]];
    [OSNotificationsManager registerLifecycleObserver];
    
    if ([OSNotificationsManager isSwizzlingDisabled]) {
        [OneSignalLog onesignalLog:ONE_S_LL_WARN message:@"OneSignal method swizzling is disabled via Info.plist. Developers must manually forward notification delegate methods to OneSignal."];
        return;
    }
    [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:@"UIApplication(OneSignal) LOADED!"];
    
    // Prevent Xcode storyboard rendering process from crashing with custom IBDesignable Views or from hostless unit tests or share-extension.
    // https://github.com/OneSignal/OneSignal-iOS-SDK/issues/160
    // https://github.com/OneSignal/OneSignal-iOS-SDK/issues/935
    // https://github.com/OneSignal/OneSignal-iOS-SDK/issues/1073
    NSProcessInfo *processInfo = [NSProcessInfo processInfo];
    NSString *processName = [processInfo processName];
    NSString *infoPath = [[processInfo arguments] objectAtIndex:0];

    if ([processName isEqualToString:@"IBDesignablesAgentCocoaTouch"] || [processName isEqualToString:@"IBDesignablesAgent-iOS"] || [processName isEqualToString:@"xctest"] || ([infoPath rangeOfString: @".appex"].location != NSNotFound))
        return;

    // Double loading of class detection.
    BOOL existing = injectSelector(
        self,
        @selector(oneSignalLoadedTagSelector:),
        [OneSignalAppDelegate class],
        @selector(oneSignalLoadedTagSelector:)
    );
    if (existing) {
        [OneSignalLog onesignalLog:ONE_S_LL_WARN message:@"Already swizzled UIApplication.setDelegate. Make sure the OneSignal library wasn't loaded into the runtime twice!"];
        return;
    }

    [OSNotificationsManager startSwizzling];

    [[OSMigrationController new] migrate];
//    sessionLaunchTime = [NSDate date];
    // TODO: sessionLaunchTime used to always be set in load
}

/*
    In order for the badge count to be consistent even in situations where the developer manually sets the badge number,
    We swizzle the 'setApplicationIconBadgeNumber()' to intercept these calls so we always know the latest count
*/
- (void)onesignalSetApplicationIconBadgeNumber:(NSInteger)badge {
    [OneSignalBadgeHelpers updateCachedBadgeValue:badge usePreviousBadgeCount:false];
    [self onesignalSetApplicationIconBadgeNumber:badge];
}

@end

#pragma clang diagnostic pop
#pragma clang diagnostic pop
#pragma clang diagnostic pop
