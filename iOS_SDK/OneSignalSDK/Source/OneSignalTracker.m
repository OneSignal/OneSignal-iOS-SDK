/**
 * Modified MIT License
 *
 * Copyright 2016 OneSignal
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

#import <UIKit/UIKit.h>

#import "OneSignalInternal.h"
#import "OneSignalTracker.h"
#import "OneSignalWebView.h"
#import <OneSignalCore/OneSignalCore.h>
#import <OneSignalOSCore/OneSignalOSCore-Swift.h>
#import "OSMacros.h"
#import <OneSignalOutcomes/OneSignalOutcomes.h>
#import "OSFocusTimeProcessorFactory.h"
#import "OSFocusCallParams.h"
#import "OSFocusInfluenceParam.h"

@interface OneSignal ()

+ (BOOL)shouldStartNewSession;
+ (void)startNewSession:(BOOL)fromInit;
+ (BOOL)sendNotificationTypesUpdate;
+ (NSString*)mUserId;
+ (NSString *)mEmailUserId;
+ (NSString *)mEmailAuthToken;
+ (NSString *)mExternalIdAuthToken;

@end

@implementation OneSignalTracker

static BOOL lastOnFocusWasToBackground = YES;

+ (void)onFocus:(BOOL)toBackground {
    // return if the user has not granted privacy permissions
    if ([OSPrivacyConsentController requiresUserPrivacyConsent])
        return;
    
    // Prevent the onFocus to be called twice when app being terminated
    //    - Both WillResignActive and willTerminate
    if (lastOnFocusWasToBackground == toBackground)
        return;
    lastOnFocusWasToBackground = toBackground;
    
    if (toBackground) {
        [self applicationBackgrounded];
    } else {
        [self applicationBecameActive];
    }
}

+ (void)reset {
    lastOnFocusWasToBackground = YES;
}

/// `initialize` can run after the app became active (a wrapper's JS or Dart init, delayed consent),
/// so that activation was never observed. Must run on the main queue. `.inactive` is excluded:
/// during `didFinishLaunching` a launching notification tap is not delivered yet, and the session's
/// first focus must come after it.
+ (void)onInitWhileActive {
    UIApplication *app = UIApplication.sharedApplication;
    if (!app || app.applicationState != UIApplicationStateActive)
        return;
    // Each init has a new session service, including the one after an app-id change, which the
    // tracker may already have seen focused.
    [OSSessionService onFocus];
    if (!lastOnFocusWasToBackground)
        return;
    lastOnFocusWasToBackground = NO;
    [OneSignalUserManagerImpl.sharedInstance onFocus];
    [self liveActivitiesOnFocus];
}

/// Time without consent is not tracked, so losing consent while focused counts as leaving the
/// foreground and regaining it while active counts as returning. Focus changes are ignored while
/// consent is missing. Must run on the main queue.
+ (void)onConsentChanged {
    if ([OSPrivacyConsentController requiresUserPrivacyConsent]) {
        if (lastOnFocusWasToBackground)
            return;
        lastOnFocusWasToBackground = YES;
        [self applicationBackgrounded];
        return;
    }
    UIApplication *app = UIApplication.sharedApplication;
    if (!lastOnFocusWasToBackground || !app || app.applicationState != UIApplicationStateActive)
        return;
    lastOnFocusWasToBackground = NO;
    [self applicationBecameActive];
}

+ (void)applicationBecameActive {
    [OneSignalLog onesignalLog:ONE_S_LL_DEBUG message:@"Application Active started"];
    [OSFocusTimeProcessorFactory cancelFocusCall];
    
    if (OSSessionManager.sharedSessionManager.appEntryState != NOTIFICATION_CLICK)
        OSSessionManager.sharedSessionManager.appEntryState = APP_OPEN;
   
    [OSSessionManager.sharedSessionManager setLastOpenedTime:[[NSDate date] timeIntervalSince1970]];
    [OSSessionService onFocus];
    [OneSignalUserManagerImpl.sharedInstance onFocus];
    [self liveActivitiesOnFocus];
    
    // on_session tracking when resumming app.
    if ([OneSignal shouldStartNewSession])
        [OneSignal startNewSession:NO];
    else {
        [[OSSessionManager sharedSessionManager] attemptSessionUpgrade];
        // TODO: Here it used to call receivedInAppMessageJson with nil, this method no longer exists
        // [OneSignal receivedInAppMessageJson:nil];
    }
}

+ (void)applicationBackgrounded {
    [OneSignalLog onesignalLog:ONE_S_LL_DEBUG message:@"Application Backgrounded started"];
    [OneSignalUserManagerImpl.sharedInstance onUnfocus];
    [self liveActivitiesOnUnfocus];
    [self updateLastClosedTime];
    [OSSessionService onUnfocus];
    
    let timeElapsed = [OSSessionManager.sharedSessionManager getTimeFocusedElapsed];
    if (timeElapsed < -1)
        return;
    
    OSSessionManager.sharedSessionManager.appEntryState = APP_CLOSE;

    let influences = [[OSSessionManager sharedSessionManager] getSessionInfluences];
    let focusCallParams = [self createFocusCallParams:influences onSessionEnded:false];
    let timeProcessor = [OSFocusTimeProcessorFactory createTimeProcessorWithInfluences:influences focusEventType:BACKGROUND];
    
    // The sessions API reports this visit, so only time a legacy session left unsent is sent.
    // No open time is recorded for a visit whose activation came before `initialize`.
    if (OSSessionService.currentSessionUsesSessionsApi) {
        [timeProcessor sendUnsentActiveTime:focusCallParams];
    } else if (timeProcessor && timeElapsed >= 0) {
        [timeProcessor sendOnFocusCall:focusCallParams];
    }
    // user module let them know app is backgrounded
    [OneSignalUserManagerImpl.sharedInstance runBackgroundTasks];
}

/// Runs after `applicationBackgrounded`, which also runs for Control Center, the notification shade,
/// and system prompts, where the app does not leave the screen.
+ (void)applicationEnteredBackground {
    if ([OSPrivacyConsentController requiresUserPrivacyConsent])
        return;
    if ([OSSessionService onEnteredBackground])
        [OneSignalUserManagerImpl.sharedInstance runBackgroundTasks];
}

// Note: This is not from app backgrounding
// The on_focus call is made right away.
+ (void)onSessionEnded:(NSArray<OSInfluence *> *)lastInfluences {
    [OneSignalLog onesignalLog:ONE_S_LL_DEBUG message:@"onSessionEnded started"];
    let timeElapsed = [OSSessionManager.sharedSessionManager getTimeFocusedElapsed];
    let focusCallParams = [self createFocusCallParams:lastInfluences onSessionEnded:true];
    let timeProcessor = [OSFocusTimeProcessorFactory createTimeProcessorWithInfluences:lastInfluences focusEventType:END_SESSION];
    
    if (!timeProcessor) {
        [OneSignalLog onesignalLog:ONE_S_LL_DEBUG message:@"onSessionEnded no time processor to end"];
        return;
    }

    // Runs before a new session starts, so the record is still the ending session's. The sessions API
    // reports its visits, so only time a legacy session left unsent is sent.
    if (OSSessionService.currentSessionUsesSessionsApi || timeElapsed < -1)
        [timeProcessor sendUnsentActiveTime:focusCallParams];
    else
        [timeProcessor sendOnFocusCall:focusCallParams];
}

+ (OSFocusCallParams *)createFocusCallParams:(NSArray<OSInfluence *> *)lastInfluences onSessionEnded:(BOOL)onSessionEnded  {
    let timeElapsed = [OSSessionManager.sharedSessionManager getTimeFocusedElapsed];
    NSMutableArray<OSFocusInfluenceParam *> *focusInfluenceParams = [NSMutableArray new];

    for (OSInfluence *influence in lastInfluences) {
        NSString *channelString = [OS_INFLUENCE_CHANNEL_TO_STRING(influence.influenceChannel) lowercaseString];
        OSFocusInfluenceParam * focusInfluenceParam = [[OSFocusInfluenceParam alloc] initWithParamsInfluenceIds:influence.ids
                                                                                                   influenceKey:[NSString stringWithFormat:@"%@_%@", channelString, @"ids"]
                                                                                                directInfluence:influence.influenceType == DIRECT
                                                                                             influenceDirectKey:@"direct"];
        [focusInfluenceParams addObject:focusInfluenceParam];
    }

    return [[OSFocusCallParams alloc] initWithParamsAppId:OneSignalIdentifiers.currentAppId
                                              timeElapsed:timeElapsed
                                          influenceParams:focusInfluenceParams
                                           onSessionEnded:onSessionEnded];
}

+ (void)liveActivitiesOnFocus {
    let liveActivities = NSClassFromString(ONE_SIGNAL_LIVE_ACTIVITIES_CLASS_NAME);
    if ([liveActivities respondsToSelector:@selector(onFocus)])
        [liveActivities performSelector:@selector(onFocus)];
}

+ (void)liveActivitiesOnUnfocus {
    let liveActivities = NSClassFromString(ONE_SIGNAL_LIVE_ACTIVITIES_CLASS_NAME);
    if ([liveActivities respondsToSelector:@selector(onUnfocus)])
        [liveActivities performSelector:@selector(onUnfocus)];
}

+ (void)updateLastClosedTime {
    let now = [NSDate date].timeIntervalSince1970;
    [OneSignalUserDefaults.initStandard saveDoubleForKey:OSUD_APP_LAST_CLOSED_TIME withValue:now];
}

@end
