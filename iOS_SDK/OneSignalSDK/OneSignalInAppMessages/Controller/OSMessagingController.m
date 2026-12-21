/**
 * Modified MIT License
 *
 * Copyright 2024 OneSignal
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

#import "OSMessagingController.h"
#import "UIApplication+OneSignal.h"
#import "NSDateFormatter+OneSignal.h"
#import <OneSignalCore/OneSignalCore.h>
#import "OSMacros.h"
#import "OSInAppMessageClickResult.h"
#import "OSInAppMessageClickEvent.h"
#import "OSInAppMessageController.h"
#import "OSInAppMessagePrompt.h"
#import "OSInAppMessagingRequests.h"
#import "OneSignalWebViewManager.h"
#import "OneSignalTracker.h"
#import <OneSignalOutcomes/OneSignalOutcomes.h>
#import "OSSessionManager.h"
#import "OneSignalOSCore/OneSignalOSCore-Swift.h"

static NSInteger const DEFAULT_RETRY_AFTER_SECONDS = 1;     // Default 1 second retry delay
static NSInteger const DEFAULT_RETRY_LIMIT = 0;             // If not returned by backend, don't retry
static NSInteger const IAM_FETCH_DELAY_BUFFER = 0.5;        // Fallback value if ryw_delay is nil: delay by 500 ms to increase the probability of getting a 200 & not having to retry

@implementation OSInAppMessageWillDisplayEvent

- (OSInAppMessageWillDisplayEvent*)initWithInAppMessage:(OSInAppMessage *)message {
    _message = message;
    return self;
}

- (NSDictionary *)jsonRepresentation {
    NSMutableDictionary *json = [NSMutableDictionary new];
    json[@"message"] = [self.message jsonRepresentation];
    return json;
}

@end

@implementation OSInAppMessageDidDisplayEvent

- (OSInAppMessageDidDisplayEvent*)initWithInAppMessage:(OSInAppMessage *)message {
    _message = message;
    return self;
}

- (NSDictionary *)jsonRepresentation {
    NSMutableDictionary *json = [NSMutableDictionary new];
    json[@"message"] = [self.message jsonRepresentation];
    return json;
}

@end

@implementation OSInAppMessageWillDismissEvent

- (OSInAppMessageWillDismissEvent*)initWithInAppMessage:(OSInAppMessage *)message {
    _message = message;
    return self;
}

- (NSDictionary *)jsonRepresentation {
    NSMutableDictionary *json = [NSMutableDictionary new];
    json[@"message"] = [self.message jsonRepresentation];
    return json;
}

@end

@implementation OSInAppMessageDidDismissEvent

- (OSInAppMessageDidDismissEvent*)initWithInAppMessage:(OSInAppMessage *)message {
    _message = message;
    return self;
}

- (NSDictionary *)jsonRepresentation {
    NSMutableDictionary *json = [NSMutableDictionary new];
    json[@"message"] = [self.message jsonRepresentation];
    return json;
}

@end

@interface OSMessagingController ()

@property (strong, nonatomic, nullable) UIWindow *window;
@property (strong, nonatomic, nonnull) NSArray <OSInAppMessageInternal *> *messages;
@property (strong, nonatomic, nonnull) OSTriggerController *triggerController;
@property (strong, nonatomic, nonnull) NSMutableArray <OSInAppMessageInternal *> *messageDisplayQueue;

// Tracking already seen IAMs, used to prevent showing an IAM more than once after it has been dismissed
@property (strong, nonatomic, nonnull) NSMutableSet <NSString *> *seenInAppMessages;

// Tracking IAMs with redisplay, used to enable showing an IAM more than once after it has been dismissed
@property (strong, nonatomic, nonnull) NSMutableDictionary <NSString *, OSInAppMessageInternal *> *redisplayedInAppMessages;

// Tracking for click ids wihtin IAMs so that body, button, and image are only tracked on the dashboard once
// TODO:We should refactor this to be like redisplay logic, save clickId + IAM or by IAM
@property (strong, nonatomic, nonnull) NSMutableSet <NSString *> *clickedClickIds;

// Tracking for impessions so that an IAM is only tracked once and not several times if it is reshown
@property (strong, nonatomic, nonnull) NSMutableSet <NSString *> *impressionedInAppMessages;

// Tracking for impessions so that an IAM is only tracked once and not several times if it is reshown
@property (strong, nonatomic, nonnull) NSMutableSet <NSString *> *viewedPageIDs;

@property (nonatomic) NSMutableArray<NSObject<OSInAppMessageClickListener> *> *clickListeners;

@property (nonatomic) NSMutableArray<NSObject<OSInAppMessageLifecycleListener> *> *lifecycleListeners;

@property (strong, nullable) OSInAppMessageViewController *viewController;

@property (nonatomic, readwrite) NSTimeInterval (^dateGenerator)(void);

@property (nonatomic, nullable) NSObject<OSInAppMessagePrompt> *currentPromptAction;

@property (nonatomic, nullable) NSArray<NSObject<OSInAppMessagePrompt> *> *currentPromptActions;

@property (nonatomic, nullable) OSInAppMessageInternal *currentInAppMessage;

@property (nonatomic) BOOL isAppInactive;

@property (nonatomic) BOOL calledLoadTags;

/**
 Set when a fetch could not go out: no onesignal ID yet, or Identity Verification has not answered what
 the call should be addressed and signed with. Read through `takeDeferredFetchSubscriptionId`, since a
 user change, a hydration and a new token can all arrive at once and only one of them should refetch.
 */
@property (strong, nonatomic, nullable) NSString *deferredFetchSubscriptionId;

/// Bumped on login and logout while `newCodePathsRun`. A fetch carries the value it started with, so a
/// response that arrives after the user changed is discarded instead of showing one user's messages to another.
@property (nonatomic) NSUInteger userGeneration;

/// Tracks whether the first IAM fetch has completed since this cold start
@property (nonatomic) BOOL hasCompletedFirstFetch;

/// Tracks trigger keys added early on cold start (before first fetch completes), for redisplay logic
@property (strong, nonatomic, nonnull) NSMutableSet<NSString *> *earlySessionTriggers;

@end

@implementation OSMessagingController
@dynamic isInAppMessagingPaused;
// Maximum time decided to save IAM with redisplay on cache - current value: six months in seconds
static long OS_IAM_MAX_CACHE_TIME = 6 * 30 * 24 * 60 * 60;
static OSMessagingController *sharedInstance = nil;
static dispatch_once_t once;
+ (OSMessagingController *)sharedInstance {
    dispatch_once(&once, ^{
        if ([self doesDeviceSupportIAM]) {
            sharedInstance = [OSMessagingController new];
        } else {
            sharedInstance = [DummyOSMessagingController new];
        }
    });
    return sharedInstance;
}

/// Note: This method is used in tests only.
+ (void)removeInstance {
    sharedInstance = nil;
    once = 0;
}

+ (void)start {
    OSMessagingController *shared = OSMessagingController.sharedInstance;
    [OneSignalUserManagerImpl.sharedInstance.pushSubscriptionImpl addObserver:shared];
    [OneSignalUserManagerImpl.sharedInstance addObserver:shared];
}

static BOOL _isInAppMessagingPaused = false;
- (BOOL)isInAppMessagingPaused {
    return _isInAppMessagingPaused;
}

/// The message collections and trigger evaluation belong to the main queue. Entry points that can
/// arrive on any thread go through here, inline on the main thread and dispatched asynchronously from
/// anywhere else.
- (void)runOnMainQueue:(void (^)(void))block {
    if ([NSThread isMainThread]) {
        block();
    } else {
        dispatch_async(dispatch_get_main_queue(), block);
    }
}

- (void)setInAppMessagingPaused:(BOOL)pause {
    // Written on the calling thread so a read right after this call sees the new value.
    _isInAppMessagingPaused = pause;
    
    // If IAM are not paused, try to evaluate and show IAMs
    if (!pause) {
        [self runOnMainQueue:^{
            [self evaluateMessages];
        }];
    } else {
        [self runOnMainQueue:^{
            if (self.isInAppMessageShowing) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self.viewController dismissCurrentInAppMessage];
                });
            }
        }];
    }
}

+ (BOOL)doesDeviceSupportIAM {
    // We do not support Mac Catalyst as it does not display correctly.
    // We could support in the future after we reslove the display issues.
    if ([@"Mac" isEqualToString:[OSDeviceUtils getDeviceVariant]])
        return false;

    return true;
}

- (instancetype)init {
    if (self = [super init]) {
        self.dateGenerator = ^ NSTimeInterval {
            return [[NSDate date] timeIntervalSince1970];
        };
        self.messages = [NSArray<OSInAppMessageInternal *> new];
        [self initializeTriggerController];
        self.messageDisplayQueue = [NSMutableArray new];
        self.clickListeners = [NSMutableArray new];
        self.lifecycleListeners = [NSMutableArray new];
        self.hasCompletedFirstFetch = NO;
        self.earlySessionTriggers = [NSMutableSet new];
        
        let standardUserDefaults = OneSignalUserDefaults.initStandard;
        
        // Get all cached IAM data from NSUserDefaults for shown, impressions, and clicks
        self.seenInAppMessages = [[NSMutableSet alloc] initWithSet:[standardUserDefaults getSavedSetForKey:OS_IAM_SEEN_SET_KEY defaultValue:nil]];
        self.redisplayedInAppMessages = [[NSMutableDictionary alloc] initWithDictionary:[standardUserDefaults getSavedCodeableDataForKey:OS_IAM_REDISPLAY_DICTIONARY defaultValue:[NSMutableDictionary new]]];
        [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:[NSString stringWithFormat:@"init redisplayedInAppMessages with: %@", [_redisplayedInAppMessages description]]];
        self.clickedClickIds = [[NSMutableSet alloc] initWithSet:[standardUserDefaults getSavedSetForKey:OS_IAM_CLICKED_SET_KEY defaultValue:nil]];
        self.impressionedInAppMessages = [[NSMutableSet alloc] initWithSet:[standardUserDefaults getSavedSetForKey:OS_IAM_IMPRESSIONED_SET_KEY defaultValue:nil]];
        self.viewedPageIDs = [[NSMutableSet alloc] initWithSet:[standardUserDefaults getSavedSetForKey:OS_IAM_PAGE_IMPRESSIONED_SET_KEY defaultValue:nil]];
        self.currentPromptAction = nil;
        self.isAppInactive = NO;
        // BOOL that controls if in-app messaging is paused or not (false by default)
        _isInAppMessagingPaused = false;
        
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(handleIAMPreview:) name:ONESIGNAL_POST_PREVIEW_IAM object:nil];
        // A deferred fetch waits on how to address it and what to sign it with; hydration answers the
        // first, a supplied token the second.
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(retryDeferredFetch) name:OS_ON_JWT_CONFIG_HYDRATED object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(retryDeferredFetch) name:OS_ON_USER_JWT_UPDATED object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(onUserWillChange) name:OS_ON_USER_WILL_CHANGE object:nil];
    }
    
    return self;
}

- (void)initializeTriggerController {
    self.triggerController = [OSTriggerController new];
    self.triggerController.delegate = self;
    NSString *timeSinceLastMessage = [OneSignalUserDefaults.initShared getSavedStringForKey:OS_IAM_TIME_SINCE_LAST_MESSAGE_KEY defaultValue:nil];
    [self.triggerController timeSinceLastMessage:[[NSDateFormatter iso8601DateFormatter]
                                                  dateFromString:timeSinceLastMessage]];
}

/**
 Fetches in-app messages for `subscriptionId`, addressed as whoever is the current user.

 Nothing checks that the server has those two paired — the subscription comes from the caller and can
 predate a login, while the alias is read here — so a well-formed fetch can still be refused. Pairing
 them would mean tracking subscription ownership, which the SDK does not do.
 */
- (void)getInAppMessagesFromServer:(NSString *)subscriptionId {
    NSUInteger generation = [self currentUserGeneration];
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:@"getInAppMessagesFromServer"];

        if (!subscriptionId) {
            return;
        }

        OSConsistencyManager *consistencyManager = [OSConsistencyManager shared];
        NSString *onesignalId = OneSignalUserManagerImpl.sharedInstance.onesignalId;

        // NOTE: Check for subscription ID above first, before checking for OneSignal ID next
        if (!onesignalId) {
            [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:@"Failed to get in app messages due to no OneSignal ID, will reattempt"];
            [self deferFetchWithSubscriptionId:subscriptionId];
            return;
        }

        // Park before the wait when the fetch cannot go out; attemptFetchWithRetries reads again after.
        if (![self authorizationForFetchOrDefer:subscriptionId]) {
            return;
        }

        OSIamFetchReadyCondition *condition = [OSIamFetchReadyCondition sharedInstanceWithId:onesignalId];
        OSReadYourWriteData *rywData = [consistencyManager getRywTokenFromAwaitableCondition:condition forId:onesignalId];
        
        // We need to delay the first request by however long the backend is telling us (`ryw_delay`)
        // This will help avoid unnecessary retries & can be easily adjusted from the backend
        NSTimeInterval rywDelayInSeconds;
        if (rywData.rywDelay) {
            rywDelayInSeconds = [rywData.rywDelay doubleValue] / 1000.0;
        } else {
            rywDelayInSeconds = IAM_FETCH_DELAY_BUFFER;
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(rywDelayInSeconds * NSEC_PER_SEC)), dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            
            // Initial request
            [self attemptFetchWithRetries:subscriptionId
                                 rywData:rywData
                                 attempts:@0 // Starting with 0 attempts
                               retryLimit:nil // Retry limit to be set dynamically on first failure
                          userGeneration:generation];
        });
    });
}

- (NSUInteger)currentUserGeneration {
    @synchronized (self) {
        return self.userGeneration;
    }
}

/// Whether a fetch that started in `generation` is still for the user it was addressed and signed for.
- (BOOL)isCurrentUserGeneration:(NSUInteger)generation {
    @synchronized (self) {
        return self.userGeneration == generation;
    }
}

/**
 Drops the outgoing user's in-app messages and invalidates any fetch still in flight for them, then
 queues one for whoever is signing in. Only while `newCodePathsRun`. The new user's fetch goes out
 from `onUserStateDidChange`, once there is a `onesignal_id` to address it by.
 */
- (void)onUserWillChange {
    if (!OneSignalUserManagerImpl.sharedInstance.newCodePathsRun) {
        return;
    }
    @synchronized (self) {
        self.userGeneration += 1;
    }
    [self deferFetchWithSubscriptionId:OneSignalUserManagerImpl.sharedInstance.pushSubscriptionId];
    // On main, where every other write to `messages` happens.
    dispatch_async(dispatch_get_main_queue(), ^{
        self.messages = @[];
        [self dismissOutgoingUserInAppMessages];
    });
}

/// Leaves preview IAMs; dismisses a showing non-preview so it cannot stay up under the next user.
- (void)dismissOutgoingUserInAppMessages {
    BOOL shouldDismiss = NO;
    @synchronized (self.messageDisplayQueue) {
        OSInAppMessageInternal *showing = nil;
        if (self.isInAppMessageShowing && self.messageDisplayQueue.count > 0) {
            OSInAppMessageInternal *first = self.messageDisplayQueue.firstObject;
            if (!first.isPreview) {
                showing = first;
            }
        }
        NSMutableArray<OSInAppMessageInternal *> *kept = [NSMutableArray new];
        if (showing) {
            [kept addObject:showing];
        }
        for (OSInAppMessageInternal *message in self.messageDisplayQueue) {
            if (message.isPreview) {
                [kept addObject:message];
            }
        }
        [self.messageDisplayQueue setArray:kept];
        shouldDismiss = showing != nil;
    }
    if (shouldDismiss) {
        [self.viewController dismissCurrentInAppMessage];
    }
}

- (void)deferFetchWithSubscriptionId:(NSString *)subscriptionId {
    @synchronized (self) {
        self.deferredFetchSubscriptionId = subscriptionId;
    }
}

/// The deferred subscription ID, if there is one, taken so that two signals arriving together refetch once.
- (NSString * _Nullable)takeDeferredFetchSubscriptionId {
    @synchronized (self) {
        NSString *subscriptionId = self.deferredFetchSubscriptionId;
        self.deferredFetchSubscriptionId = nil;
        return subscriptionId;
    }
}

- (void)retryDeferredFetch {
    NSString *subscriptionId = [self takeDeferredFetchSubscriptionId];
    if (subscriptionId) {
        [self getInAppMessagesFromServer:subscriptionId];
    }
}

/// How to address and sign this fetch. Nil means it is parked until hydration or a token.
- (OSUserRequestAuthorization *)authorizationForFetchOrDefer:(NSString *)subscriptionId {
    OSUserRequestAuthorization *authorization = [OneSignalUserManagerImpl.sharedInstance authorizationForCurrentUser];
    if (authorization) {
        return authorization;
    }
    [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:@"Failed to get in app messages due to Identity Verification, will reattempt"];
    [self deferFetchWithSubscriptionId:subscriptionId];
    // OS_ON_USER_JWT_UPDATED can fire before deferredFetchSubscriptionId is set.
    authorization = [OneSignalUserManagerImpl.sharedInstance authorizationForCurrentUser];
    if (authorization) {
        [self takeDeferredFetchSubscriptionId];
    }
    return authorization;
}

/**
 Parks the fetch for a later token to reattempt, without reporting the one it was signed with.

 A rejection here is ambiguous: the path names a user and a subscription the server may simply not have
 paired, and a replacement token would not change that. Invalidating is left to the user requests, which
 address a user alone; the token the app supplies after one of those releases what is parked here.
 */
- (void)handleUnauthorizedFetch:(OSUserRequestAuthorization *)authorization subscriptionId:(NSString *)subscriptionId {
    // An unsigned fetch has no token to replace, so there would be nothing different to reattempt with.
    if (!authorization.token) {
        return;
    }
    OSUserRequestAuthorization *current = [OneSignalUserManagerImpl.sharedInstance authorizationForCurrentUser];
    if (current.token.length && ![current.token isEqualToString:authorization.token]) {
        // OS_ON_USER_JWT_UPDATED already fired with nothing parked.
        [self getInAppMessagesFromServer:subscriptionId];
        return;
    }
    [self deferFetchWithSubscriptionId:subscriptionId];
}


- (void)attemptFetchWithRetries:(NSString *)subscriptionId
                       rywData:(OSReadYourWriteData *)rywData
                       attempts:(NSNumber *)attempts
                     retryLimit:(NSNumber *)retryLimit
                 userGeneration:(NSUInteger)generation {
    if (![self isCurrentUserGeneration:generation]) {
        [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:@"Abandoning an in app message fetch for a previous user"];
        return;
    }

    OSUserRequestAuthorization *authorization = [self authorizationForFetchOrDefer:subscriptionId];
    if (!authorization) {
        return;
    }

    NSNumber *sessionDuration = @([OSSessionManager.sharedSessionManager getTimeFocusedElapsed]);
    NSString *rywToken = rywData.rywToken;
    NSNumber *rywDelay = rywData.rywDelay;

    // Create the request with the current attempt count
    OSRequestGetInAppMessages *request = [OSRequestGetInAppMessages withSubscriptionId:subscriptionId
                                                                    withAlias:authorization.alias
                                                                    withUserHeaders:authorization.headers
                                                                    withSessionDuration:sessionDuration
                                                                    withRetryCount:attempts
                                                                    withRywToken:rywToken];

    __block NSNumber *blockRetryLimit = retryLimit;

    [OneSignalCoreImpl.sharedClient executeRequest:request
                                          onSuccess:^(NSDictionary *result) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:@"getInAppMessagesFromServer success"];
            if (![self isCurrentUserGeneration:generation]) {
                [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:@"Discarding in app messages fetched for a previous user"];
                return;
            }
            if (result[@"in_app_messages"]) {
                NSMutableArray *messages = [NSMutableArray new];
                
                for (NSDictionary *messageJson in result[@"in_app_messages"]) {
                    OSInAppMessageInternal *message = [OSInAppMessageInternal instanceWithJson:messageJson];
                    if (message) {
                        [messages addObject:message];
                    }
                }
                
                [self updateInAppMessagesFromServer:messages];
                return;
            }
        });
    }
    onFailure:^(OneSignalClientError *error) {
        NSDictionary* responseHeaders = error.responseHeaders;
        
        [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:[NSString stringWithFormat:@"getInAppMessagesFromServer failure: %@", error.description]];

        // A retry, and the token this was signed with, both belong to the user it started for.
        if (![self isCurrentUserGeneration:generation]) {
            return;
        }

        if (error.code == 425 || error.code == 429) { // 425 Too Early or 429 Too Many Requests
            NSInteger retryAfter = [responseHeaders[@"Retry-After"] integerValue] ?: DEFAULT_RETRY_AFTER_SECONDS;
            
            // Dynamically set the retry limit from the header, if not already set
            if (!blockRetryLimit) {
                blockRetryLimit = @([responseHeaders[@"OneSignal-Retry-Limit"] integerValue] ?: DEFAULT_RETRY_LIMIT);
            }

            if ([attempts integerValue] < [blockRetryLimit integerValue]) {
                NSInteger nextAttempt = [attempts integerValue] + 1; // Increment attempts
                [self retryAfterDelay:retryAfter
                         subscriptionId:subscriptionId
                                rywData:rywData
                               attempts:@(nextAttempt)
                             retryLimit:blockRetryLimit
                         userGeneration:generation];
            } else {
                // Final attempt without rywToken
                [self fetchInAppMessagesWithoutToken:subscriptionId userGeneration:generation];
            }
        } else if ([OSNetworkingUtils getResponseStatusType:error.code] == OSResponseStatusUnauthorized) {
            [self handleUnauthorizedFetch:authorization subscriptionId:subscriptionId];
        } else if (error.code >= 500 && error.code <= 599) {
            [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:@"Server error, skipping retries"];
        }
    }];
}

- (void)retryAfterDelay:(NSInteger)retryAfter
         subscriptionId:(NSString *)subscriptionId
               rywData:(OSReadYourWriteData *)rywData
               attempts:(NSNumber *)attempts
             retryLimit:(NSNumber *)retryLimit
         userGeneration:(NSUInteger)generation {

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(retryAfter * NSEC_PER_SEC)), dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        
        [self attemptFetchWithRetries:subscriptionId
                             rywData:rywData
                             attempts:attempts
                           retryLimit:retryLimit
                       userGeneration:generation];
    });
}

- (void)fetchInAppMessagesWithoutToken:(NSString *)subscriptionId
                        userGeneration:(NSUInteger)generation {
    if (![self isCurrentUserGeneration:generation]) {
        [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:@"Abandoning an in app message fetch for a previous user"];
        return;
    }

    OSUserRequestAuthorization *authorization = [self authorizationForFetchOrDefer:subscriptionId];
    if (!authorization) {
        return;
    }

    NSNumber *sessionDuration = @([OSSessionManager.sharedSessionManager getTimeFocusedElapsed]);
    
    OSRequestGetInAppMessages *request = [OSRequestGetInAppMessages withSubscriptionId:subscriptionId
                                                                        withAlias:authorization.alias
                                                                        withUserHeaders:authorization.headers
                                                                      withSessionDuration:sessionDuration
                                                                      withRetryCount:nil
                                                                      withRywToken:nil]; // No retries for the final attempt

    [OneSignalCoreImpl.sharedClient executeRequest:request
                                          onSuccess:^(NSDictionary *result) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:@"Final attempt without token success"];
            if (![self isCurrentUserGeneration:generation]) {
                [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:@"Discarding in app messages fetched for a previous user"];
                return;
            }
            if (result[@"in_app_messages"]) {
                NSMutableArray *messages = [NSMutableArray new];

                for (NSDictionary *messageJson in result[@"in_app_messages"]) {
                    OSInAppMessageInternal *message = [OSInAppMessageInternal instanceWithJson:messageJson];
                    if (message) {
                        [messages addObject:message];
                    }
                }

                [self updateInAppMessagesFromServer:messages];
                return;
            }
        });
    } onFailure:^(OneSignalClientError *error) {
        [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:[NSString stringWithFormat:@"getInAppMessagesFromServer failure: %@", error.description]];
        if (![self isCurrentUserGeneration:generation]) {
            return;
        }
        if ([OSNetworkingUtils getResponseStatusType:error.code] == OSResponseStatusUnauthorized) {
            [self handleUnauthorizedFetch:authorization subscriptionId:subscriptionId];
        }
    }];
}

- (void)updateInAppMessagesFromServer:(NSArray<OSInAppMessageInternal *> *)newMessages {
    [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:@"updateInAppMessagesFromServer"];
    self.messages = newMessages;
    self.calledLoadTags = NO;
    [self resetRedisplayMessagesBySession];

    // Apply isTriggerChanged for messages that match triggers added too early on cold start
    if (self.earlySessionTriggers.count > 0) {
        [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:[NSString stringWithFormat:@"Processing triggers added early on cold start: %@", self.earlySessionTriggers]];
        for (OSInAppMessageInternal *message in self.messages) {
            if ([self.redisplayedInAppMessages objectForKey:message.messageId] &&
                [self.triggerController hasSharedTriggers:message newTriggersKeys:self.earlySessionTriggers.allObjects]) {
                [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:[NSString stringWithFormat:@"Setting isTriggerChanged=YES for message %@", message]];
                message.isTriggerChanged = YES;
            }
        }
        [self.earlySessionTriggers removeAllObjects];
    }

    // Mark that first fetch has completed
    self.hasCompletedFirstFetch = YES;

    [self evaluateMessages];
    [self deleteOldRedisplayedInAppMessages];
}

- (void)resetRedisplayMessagesBySession {
    [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:[NSString stringWithFormat:@"resetRedisplayMessagesBySession with redisplayedInAppMessages: %@", [_redisplayedInAppMessages description]]];

    for (NSString *messageId in _redisplayedInAppMessages) {
        [_redisplayedInAppMessages objectForKey:messageId].isDisplayedInSession = false;
    }
}

- (void)deleteInactiveMessage:(OSInAppMessageInternal *)message {
    let deleteMessage = [NSString stringWithFormat:@"Deleting inactive in-app message from cache: %@", message.messageId];
    [OneSignalLog onesignalLog:ONE_S_LL_DEBUG message:deleteMessage];
    NSMutableArray *newMessagesArray = [NSMutableArray arrayWithArray:self.messages];
    [newMessagesArray removeObject: message];
    self.messages = newMessagesArray;
}

/*
 Part of redisplay logic
 Remove IAMs that the last display time was six month ago
 */
- (void)deleteOldRedisplayedInAppMessages {
    NSMutableSet <NSString *> *messagesIdToRemove = [NSMutableSet new];

    let maxCacheTime = self.dateGenerator() - OS_IAM_MAX_CACHE_TIME;
    for (NSString *messageId in _redisplayedInAppMessages) {
        if ([_redisplayedInAppMessages objectForKey:messageId].displayStats.lastDisplayTime < maxCacheTime) {
            [messagesIdToRemove addObject:messageId];
        }
    }

    if ([messagesIdToRemove count] > 0) {
        NSMutableDictionary <NSString *, OSInAppMessageInternal *> * newRedisplayDictionary = [_redisplayedInAppMessages mutableCopy];
        for (NSString * messageId in messagesIdToRemove) {
            [newRedisplayDictionary removeObjectForKey:messageId];
        }

        [OneSignalUserDefaults.initStandard saveCodeableDataForKey:OS_IAM_REDISPLAY_DICTIONARY withValue:newRedisplayDictionary];
    }
}

- (void)addInAppMessageClickListener:(NSObject<OSInAppMessageClickListener> *_Nullable)listener {
    [_clickListeners addObject:listener];
}

- (void)removeInAppMessageClickListener:(NSObject<OSInAppMessageClickListener> *_Nullable)listener {
    [_clickListeners removeObject:listener];
}

- (void)addInAppMessageLifecycleListener:(NSObject<OSInAppMessageLifecycleListener> *_Nullable)listener {
    [_lifecycleListeners addObject:listener];
}

- (void)removeInAppMessageLifecycleListener:(NSObject<OSInAppMessageLifecycleListener> *_Nullable)listener {
    [_lifecycleListeners removeObject:listener];
}

- (void)onWillDisplayInAppMessage:(OSInAppMessageInternal *)message {
    for (NSObject<OSInAppMessageLifecycleListener> *listener in _lifecycleListeners) {
        if ([listener respondsToSelector:@selector(onWillDisplayInAppMessage:)]) {
            OSInAppMessageWillDisplayEvent *event = [[OSInAppMessageWillDisplayEvent alloc] initWithInAppMessage:message];
            [listener onWillDisplayInAppMessage:event];
        }
    }
}

- (void)onDidDisplayInAppMessage:(OSInAppMessageInternal *)message {
    for (NSObject<OSInAppMessageLifecycleListener> *listener in _lifecycleListeners) {
        if ([listener respondsToSelector:@selector(onDidDisplayInAppMessage:)]) {
            OSInAppMessageDidDisplayEvent *event = [[OSInAppMessageDidDisplayEvent alloc] initWithInAppMessage:message];
            [listener onDidDisplayInAppMessage:event];
        }
    }
}

- (void)onWillDismissInAppMessage:(OSInAppMessageInternal *)message {
    for (NSObject<OSInAppMessageLifecycleListener> *listener in _lifecycleListeners) {
        if ([listener respondsToSelector:@selector(onWillDismissInAppMessage:)]) {
            OSInAppMessageWillDismissEvent *event = [[OSInAppMessageWillDismissEvent alloc] initWithInAppMessage:message];
            [listener onWillDismissInAppMessage:event];
        }
    }
}

- (void)onDidDismissInAppMessage:(OSInAppMessageInternal *)message {
    for (NSObject<OSInAppMessageLifecycleListener> *listener in _lifecycleListeners) {
        if ([listener respondsToSelector:@selector(onDidDismissInAppMessage:)]) {
            OSInAppMessageDidDismissEvent *event = [[OSInAppMessageDidDismissEvent alloc] initWithInAppMessage:message];
            [listener onDidDismissInAppMessage:event];
        }
    }
}

- (void)handleIAMPreview:(NSNotification *)nsNotification {
    OSNotification *notification = [nsNotification.userInfo objectForKey:@"notification"];
    OSInAppMessageInternal *message = [OSInAppMessageInternal instancePreviewFromNotification:notification];
    [self presentInAppPreviewMessage:message];
}

- (void)presentInAppMessage:(OSInAppMessageInternal *)message {
    if (!message.variantId) {
        let errorMessage = [NSString stringWithFormat:@"Attempted to display a message with a nil variantId. Current preferred language is %@, supported message variants are %@", OneSignalUserManagerImpl.sharedInstance.language, message.variants];
        [OneSignalLog onesignalLog:ONE_S_LL_ERROR message:errorMessage];
        return;
    }
    
    @synchronized (self.messageDisplayQueue) {
        // Add the message to the messageDisplayQueue, if it hasn't been added yet
        if (![self isMessageInDisplayQueue:message.messageId])
            [self.messageDisplayQueue addObject:message];
        
        // Return early if an IAM is already showing
        if (self.isInAppMessageShowing) {
            return;
        }
        // Return early if the app is not active
        if (![UIApplication applicationIsActive]) {
            [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:@"Pause IAMs display due to app inactivity"];
            _isAppInactive = YES;
            return;
        }
        [self displayMessage:message];
    };
}

- (BOOL)isMessageInDisplayQueue:(NSString *)messageId {
    for (OSInAppMessageInternal *message in self.messageDisplayQueue) {
        if ([message.messageId isEqualToString:messageId]) {
            return true;
        }
    }
    return false;
}

/*
 If an IAM is currently showing add the preview right behind it in the messageDisplayQueue and then dismiss the current IAM
 Otherwise, Add it to the front of the messageDisplayQueue and call displayMessage
 */
- (void)presentInAppPreviewMessage:(OSInAppMessageInternal *)message {
    @synchronized (self.messageDisplayQueue) {
        if (self.isInAppMessageShowing) {
            // Add preview second in messageDisplayQueue
            [self.messageDisplayQueue insertObject:message atIndex:1];
            [self.viewController dismissCurrentInAppMessage];
        } else {
            // Add preview to front of messageDisplayQueue
            [self.messageDisplayQueue insertObject:message atIndex:0];
            [self displayMessage:message];
        }
    };
}

- (void)displayMessage:(OSInAppMessageInternal *)message {
    // Check if the app disabled IAMs for this device before showing an IAM
    if (_isInAppMessagingPaused && !message.isPreview) {
        [self cleanUpInAppWindow];
        [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:@"In app messages will not show while paused"];
        return;
    }
    // Return before we set isInAppMessageShowing, so the message stays queued
    // for onPrivacyConsentGiven without a content request the client would refuse.
    if ([OSPrivacyConsentController requiresUserPrivacyConsent]) {
        [self cleanUpInAppWindow];
        [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:@"In app messages will not show while privacy consent is missing"];
        return;
    }
    self.isInAppMessageShowing = true;
    [self showMessage:message];
}

- (void)onPrivacyConsentGiven {
    [self runOnMainQueue:^{
        @synchronized (self.messageDisplayQueue) {
            // messageViewControllerWasDismissed: removes index 0, not its
            // message argument, so we must show firstObject first.
            if (!self.isInAppMessageShowing && self.messageDisplayQueue.count > 0 && [UIApplication applicationIsActive]) {
                [self displayMessage:self.messageDisplayQueue.firstObject];
                return;
            }
        }
        [self evaluateMessages];
    }];
}

- (void)showMessage:(OSInAppMessageInternal *)message {
    self.viewController = [[OSInAppMessageViewController alloc] initWithMessage:message delegate:self];
    if (message.hasLiquid && !self.calledLoadTags) {
        self.viewController.waitForTags = YES;
        [self loadTags];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [[self.viewController view] setNeedsLayout];
    });
}

- (void)sendMessageImpression:(OSInAppMessageInternal *)message {
    if ([self shouldSendImpression:message]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self messageViewImpressionRequest:message];
        });
    }
}

- (void)loadTags {
    self.calledLoadTags = YES;
    // TODO: should we always pull new tags?
    // For now we aren't pulling new tags and we are just using what is already on the user
    // I am leaving the logic for waiting for tags to be pulled in case this changes
    self.viewController.waitForTags = NO;
}
- (void)messageViewPageImpressionRequest:(OSInAppMessageInternal *)message withPageId:(NSString *)pageId {
    if (message.isPreview) {
        [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:[NSString stringWithFormat:@"Not sending page impression for preview message. ID: %@",pageId]];
        return;
    }
    
    if (!pageId) {
        [OneSignalLog onesignalLog:ONE_S_LL_ERROR message:[NSString stringWithFormat:@"Attempting to send page impression for nil page id"]];
        return;
    }
    
    NSString *messagePrefixedPageId = [message.messageId stringByAppendingString:pageId];
    
    if ([self.viewedPageIDs containsObject:messagePrefixedPageId]) {
        [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:[NSString stringWithFormat:@"Page Impression already sent. id: %@",pageId]];
        return;
    }

    [self.viewedPageIDs addObject:messagePrefixedPageId];
    
    [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:[NSString stringWithFormat:@"Page Impression Request page id: %@",pageId]];
    // Create the request and attach a payload to it
    let metricsRequest = [OSRequestInAppMessagePageViewed withAppId:OneSignalIdentifiers.currentAppId
                                                       withPlayerId:OneSignalUserManagerImpl.sharedInstance.pushSubscriptionId
                                                      withMessageId:message.messageId
                                                         withPageId:pageId
                                                       forVariantId:message.variantId];

    [OneSignalCoreImpl.sharedClient executeRequest:metricsRequest
                                       onSuccess:^(NSDictionary *result) {
        NSString *successMessage = [NSString stringWithFormat:@"In App Message with message id: %@ and page id: %@, successful POST page impression update with result: %@", message.messageId, pageId, result];
                                           [OneSignalLog onesignalLog:ONE_S_LL_DEBUG message:successMessage];
                                            // If the post was successful, save the updated viewedPageIds set
                                            [OneSignalUserDefaults.initStandard saveSetForKey:OS_IAM_PAGE_IMPRESSIONED_SET_KEY withValue:self.viewedPageIDs];
                                       }
                                       onFailure:^(OneSignalClientError *error) {
        NSString *errorMessage = [NSString stringWithFormat:@"In App Message with message id: %@ and page id: %@, failed POST page impression update with error: %@", message.messageId, pageId, error.message];
                                            [OneSignalLog onesignalLog:ONE_S_LL_INFO message:errorMessage];
                                            if (message) {
                                                [self.viewedPageIDs removeObject:messagePrefixedPageId];
                                            }
                                       }];
}

- (BOOL)shouldSendImpression:(OSInAppMessageInternal *)message {
    return !(message.isPreview || [self.impressionedInAppMessages containsObject:message.messageId]);
}

/*
 Make an impression POST to track that the IAM has been
 Request should only be made for IAMs that are not previews and have not been impressioned yet
 */
- (void)messageViewImpressionRequest:(OSInAppMessageInternal *)message {
    // Make sure no tracking is performed for previewed IAMs
    // If the messageId exists in cached impressionedInAppMessages return early so the impression is not tracked again
    if (![self shouldSendImpression:message])
        return;
    
    // Add messageId to impressionedInAppMessages
    [self.impressionedInAppMessages addObject:message.messageId];
    
    // Create the request and attach a payload to it
    let metricsRequest = [OSRequestInAppMessageViewed withAppId:OneSignalIdentifiers.currentAppId
                                                   withPlayerId:OneSignalUserManagerImpl.sharedInstance.pushSubscriptionId
                                                  withMessageId:message.messageId
                                                   forVariantId:message.variantId];
    
    [OneSignalCoreImpl.sharedClient executeRequest:metricsRequest
                                       onSuccess:^(NSDictionary *result) {
                                           NSString *successMessage = [NSString stringWithFormat:@"In App Message with id: %@, successful POST impression update with result: %@", message.messageId, result];
                                           [OneSignalLog onesignalLog:ONE_S_LL_DEBUG message:successMessage];
                                           
                                           // If the post was successful, save the updated impressionedInAppMessages set
                                           [OneSignalUserDefaults.initStandard saveSetForKey:OS_IAM_IMPRESSIONED_SET_KEY withValue:self.impressionedInAppMessages];
                                       }
                                       onFailure:^(OneSignalClientError *error) {
                                           NSString *errorMessage = [NSString stringWithFormat:@"In App Message with id: %@, failed POST impression update with error: %@", message.messageId, error.message];
                                           [OneSignalLog onesignalLog:ONE_S_LL_INFO message:errorMessage];
                                           
                                           // If the post failed, remove the messageId from the impressionedInAppMessages set
                                           [self.impressionedInAppMessages removeObject:message.messageId];
                                       }];
}

/*
 Checks to see if any messages should be shown now
 */
- (void)evaluateMessages {
    if (_isInAppMessagingPaused) {
        [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:@"Not evaluating in app messages while paused"];
        return;
    }
    [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:@"Evaluating in app messages"];
    for (OSInAppMessageInternal *message in self.messages) {
        if ([self.triggerController messageMatchesTriggers:message]) {
            // Make changes to IAM if redisplay available
            [self setDataForRedisplay:message];
            // Should we show the in app message
            if ([self shouldShowInAppMessage:message]) {
                [self presentInAppMessage:message];
            }
        }
    }
}

/*
 Part of redisplay logic

 In order to redisplay an IAM, the following conditions must be satisfied:
     1. IAM has redisplay property
     2. Time delay between redisplay satisfied
     3. Has more redisplays
     4. An IAM trigger was satisfied

 For redisplay, the message need to be removed from the arrays that track the display/impression
 For click counting, every message has it click id array
*/
- (void)setDataForRedisplay:(OSInAppMessageInternal *)message {
    if (!message.displayStats.isRedisplayEnabled) {
        return;
    }

    BOOL messageDismissed = [_seenInAppMessages containsObject:message.messageId];
    let redisplayMessageSavedData = [_redisplayedInAppMessages objectForKey:message.messageId];

    [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:[NSString stringWithFormat:@"Redisplay dismissed: %@ and data: %@", messageDismissed ? @"YES" : @"NO", redisplayMessageSavedData.jsonRepresentationInternal.description]];

    if (messageDismissed && redisplayMessageSavedData) {
        [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:[NSString stringWithFormat:@"Redisplay IAM: %@", message.jsonRepresentationInternal.description]];
        
        message.displayStats.displayQuantity = redisplayMessageSavedData.displayStats.displayQuantity;
        message.displayStats.lastDisplayTime = redisplayMessageSavedData.displayStats.lastDisplayTime;

        // Message that don't have triggers should display only once per session
        BOOL triggerHasChanged = [self hasMessageTriggerChanged:message];

        [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:[NSString stringWithFormat:@"setDataForRedisplay with message: %@ \ntriggerHasChanged: %@ \nno triggers: %@ \ndisplayed in session saved: %@", message, message.isTriggerChanged ? @"YES" : @"NO", [message.triggers count] == 0 ? @"YES" : @"NO", redisplayMessageSavedData.isDisplayedInSession  ? @"YES" : @"NO"]];
        // Check if conditions are correct for redisplay
        if (triggerHasChanged &&
            [message.displayStats isDelayTimeSatisfied:self.dateGenerator()] &&
            [message.displayStats shouldDisplayAgain]) {
            [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:@"setDataForRedisplay clear arrays"];

            [self.seenInAppMessages removeObject:message.messageId];
            [self.impressionedInAppMessages removeObject:message.messageId];
            [self.viewedPageIDs removeAllObjects];
            [OneSignalUserDefaults.initStandard saveSetForKey:OS_IAM_PAGE_IMPRESSIONED_SET_KEY withValue:self.viewedPageIDs];
            [message clearClickIds];
            return;
        }
    }
}

- (BOOL)hasMessageTriggerChanged:(OSInAppMessageInternal *)message {
    // Message that only have dynamic trigger should display only once per session
    BOOL messageHasOnlyDynamicTrigger = [self.triggerController messageHasOnlyDynamicTriggers:message];
    if (messageHasOnlyDynamicTrigger)
        return !message.isDisplayedInSession;

    // Message that don't have triggers should display only once per session
    BOOL shouldMessageDisplayInSession = !message.isDisplayedInSession && [message.triggers count] == 0;

    return message.isTriggerChanged || shouldMessageDisplayInSession;
}

/*
 Method to check whether or not to show an IAM
 Checks if the IAM matches any triggers or if it exists in cached seenInAppMessages set
 */
- (BOOL)shouldShowInAppMessage:(OSInAppMessageInternal *)message {
    return ![self.seenInAppMessages containsObject:message.messageId] &&
           [self.triggerController messageMatchesTriggers:message] &&
           ![message isFinished] &&
           OneSignalUserManagerImpl.sharedInstance.pushSubscriptionId != nil;
    return true;
}

- (void)handleMessageActionWithURL:(OSInAppMessageClickResult *)action {
    switch (action.urlTarget) {
        case OSInAppMessageActionUrlTypeSafari:
            [[UIApplication sharedApplication] openURL:[NSURL URLWithString:action.url] options:@{} completionHandler:^(BOOL success) {}];
            break;
        case OSInAppMessageActionUrlTypeWebview:
            [OneSignalWebViewManager displayWebView:[NSURL URLWithString:action.url]];
            break;
        case OSInAppMessageActionUrlTypeReplaceContent:
            // This case is handled by the in-app message view controller.
            break;
    }
}

/*
 * Part of redisplay logic
 *
 * Make all messages with redisplay available if:
 *   - Already displayed
 *   - At least one Trigger has changed
 */
- (void)evaluateRedisplayedInAppMessages:(NSArray<NSString *> *)newTriggersKeys {
    for (OSInAppMessageInternal *message in _messages) {
        if ([_redisplayedInAppMessages objectForKey:message.messageId] &&
            [self.triggerController hasSharedTriggers:message newTriggersKeys:newTriggersKeys]) {
              message.isTriggerChanged = true;
        }
    }
}

#pragma mark Trigger Methods
- (void)addTriggers:(NSDictionary<NSString *, id> *)triggers {
    NSDictionary<NSString *, id> *newTriggers = [triggers copy];
    [self runOnMainQueue:^{
        [self evaluateRedisplayedInAppMessages:newTriggers.allKeys];

        // Track triggers added early on cold start (before first fetch completes) for redisplay logic
        if (!self.hasCompletedFirstFetch) {
            [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:[NSString stringWithFormat:@"Tracking triggers added early on cold start: %@", newTriggers]];
            [self.earlySessionTriggers addObjectsFromArray:newTriggers.allKeys];
        }

        [self.triggerController addTriggers:newTriggers];
    }];
}

- (void)removeTriggersForKeys:(NSArray<NSString *> *)keys {
    NSArray<NSString *> *removedKeys = [keys copy];
    [self runOnMainQueue:^{
        [self evaluateRedisplayedInAppMessages:removedKeys];
        [self.triggerController removeTriggersForKeys:removedKeys];
    }];
}

- (void)clearTriggers {
    [self runOnMainQueue:^{
        // Read the keys on the main queue so a trigger queued before this call is cleared too.
        NSDictionary<NSString *, id> *allTriggers = [self getTriggers];
        [self removeTriggersForKeys:allTriggers.allKeys];
    }];
}

- (NSDictionary<NSString *, id> *)getTriggers {
    return self.triggerController.getTriggers;
}

#pragma mark OSInAppMessageViewControllerDelegate Methods
- (void)messageViewControllerDidDisplay:(OSInAppMessageInternal *)message {
    [self onDidDisplayInAppMessage:message];
}

- (void)messageViewControllerWillDismiss:(OSInAppMessageInternal *)message {
    [self onWillDismissInAppMessage:message];
}

- (void)messageViewControllerWasDismissed:(OSInAppMessageInternal *)message displayed:(BOOL)displayed {
    @synchronized (self.messageDisplayQueue) {
        [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:@"Dismissing IAM and preparing to show next IAM"];
        // Remove DIRECT influence due to ClickHandler of ClickAction outcomes
        [[OSSessionManager sharedSessionManager] onDirectInfluenceFromIAMClickFinished];

        // Add current dismissed messageId to seenInAppMessages set and save it to NSUserDefaults
        if (self.isInAppMessageShowing) {
            if (displayed) {
                [self onDidDismissInAppMessage:message];
            }
            OSInAppMessageInternal *showingIAM = self.messageDisplayQueue.firstObject;
            [self.seenInAppMessages addObject:showingIAM.messageId];
            [OneSignalUserDefaults.initStandard saveSetForKey:OS_IAM_SEEN_SET_KEY withValue:self.seenInAppMessages];
            [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:[NSString stringWithFormat:@"Dismissing IAM save seenInAppMessages: %@", _seenInAppMessages]];
            // Remove dismissed IAM from messageDisplayQueue
            [self.messageDisplayQueue removeObjectAtIndex:0];
            [self persistInAppMessageForRedisplay:showingIAM];
        }
        // Reset the IAM viewController to prepare for next IAM if one exists
        self.viewController = nil;
        // Reset time since last IAM
        [self setAndPersistTimeSinceLastMessage];

        if (!_currentPromptAction) {
            [self evaluateMessageDisplayQueue];
        } else { //do nothing prompt is handling the re-showing
            [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:@"Stop evaluateMessageDisplayQueue because prompt is currently displayed"];
        }
    }
}

- (void)cleanUpInAppWindow {
    self.viewController = nil;
    if (self.window) {
        /*
         Hide the top level IAM window
         After the IAM window is hidden, iOS will automatically promote the main window
         This also re-shows the keyboard automatically if it had focus in a text input
        */
        self.window.hidden = true;
        self.window = nil;
    }
}

- (void)setAndPersistTimeSinceLastMessage {
    NSDate *timeSinceLastMessage = [NSDate new];
    [self.triggerController timeSinceLastMessage:timeSinceLastMessage];
    NSString *stringTimeSinceLastMessage = [[NSDateFormatter iso8601DateFormatter]
                                            stringFromDate:timeSinceLastMessage];
    [OneSignalUserDefaults.initShared saveStringForKey:OS_IAM_TIME_SINCE_LAST_MESSAGE_KEY
                                             withValue:stringTimeSinceLastMessage];
}

- (void)evaluateMessageDisplayQueue {
    [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:@"Evaluating message display queue"];
    // No IAMs are showing currently
    self.isInAppMessageShowing = false;

    if (self.messageDisplayQueue.count > 0) {
        // Show next IAM in queue
        [self displayMessage:self.messageDisplayQueue.firstObject];
        return;
    } else {
        [self cleanUpInAppWindow];
        // Evaulate any IAMs (could be new IAM or added trigger conditions)
        [self evaluateMessages];
    }
}

- (void)persistInAppMessageForRedisplay:(OSInAppMessageInternal *)message {
    // If the IAM doesn't have the re display prop or is a preview IAM there is no need to save it
    if (![message.displayStats isRedisplayEnabled] || message.isPreview) {
        [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:[NSString stringWithFormat:@"not persisting %@",message.displayStats]];
        return;
    }

    let displayTimeSeconds = self.dateGenerator();
    message.displayStats.lastDisplayTime = displayTimeSeconds;
    [message.displayStats incrementDisplayQuantity];
    message.isTriggerChanged = false;
    message.isDisplayedInSession = true;

    [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:[NSString stringWithFormat:@"redisplayedInAppMessages: %@", [_redisplayedInAppMessages description]]];

    // Update the data to enable future re displays
    // Avoid calling the userdefault data again
    [_redisplayedInAppMessages setObject:message forKey:message.messageId];

    [OneSignalUserDefaults.initStandard saveCodeableDataForKey:OS_IAM_REDISPLAY_DICTIONARY withValue:_redisplayedInAppMessages];
    [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:[NSString stringWithFormat:@"persistInAppMessageForRedisplay: %@ \nredisplayedInAppMessages: %@", [message description], _redisplayedInAppMessages]];

    let standardUserDefaults = OneSignalUserDefaults.initStandard;
    let redisplayedInAppMessages = [[NSMutableDictionary alloc] initWithDictionary:[standardUserDefaults getSavedCodeableDataForKey:OS_IAM_REDISPLAY_DICTIONARY defaultValue:[NSMutableDictionary new]]];

    [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:[NSString stringWithFormat:@"persistInAppMessageForRedisplay saved redisplayedInAppMessages: %@", [redisplayedInAppMessages description]]];
}

- (void)handlePromptActions:(NSArray<NSObject<OSInAppMessagePrompt> *> *)promptActions withMessage:(OSInAppMessageInternal *)inAppMessage {
    _currentPromptAction = nil;
    for (NSObject<OSInAppMessagePrompt> *promptAction in promptActions) {
        // Don't show prompt twice
        if (!promptAction.hasPrompted) {
            _currentPromptAction = promptAction;
            break;
        }
    }

    if (_currentPromptAction) {
        [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:[NSString stringWithFormat:@"IAM prompt to handle: %@", [_currentPromptAction description]]];
        _currentPromptAction.hasPrompted = YES;
        [_currentPromptAction handlePrompt:^(PromptActionResult result) {
            [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:[NSString stringWithFormat:@"IAM prompt to handle finished accepted: %u", result]];
            if (inAppMessage.isPreview && result == LOCATION_PERMISSIONS_MISSING_INFO_PLIST) {
                [self showAlertDialogMessage:inAppMessage promptActions:promptActions];
            } else {
                [self handlePromptActions:promptActions withMessage:inAppMessage];
            }
        }];
    } else if (!_viewController) { // IAM dismissed by action
        [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:@"IAM with prompt dismissed from actionTaken"];
        _currentInAppMessage = nil;
        _currentPromptActions = nil;
        [self evaluateMessageDisplayQueue];
    }
}

- (void)showAlertDialogMessage:(OSInAppMessageInternal *)inAppMessage
                 promptActions:(NSArray<NSObject<OSInAppMessagePrompt> *> *)promptActions  {
    _currentInAppMessage = inAppMessage;
    _currentPromptActions = promptActions;

    let message = NSLocalizedString(@"Looks like this app doesn't have location services configured. Please see OneSignal docs for more information.", @"An alert message indicating that the application is not configured to use have location services.");
    let title = NSLocalizedString(@"Location Not Available", @"An alert title indicating that the location service is unavailable.");
    let okAction = NSLocalizedString(@"OK", @"Allows the user to acknowledge and dismiss the alert");
    [[OSDialogInstanceManager sharedInstance] presentDialogWithTitle:title withMessage:message withActions:nil cancelTitle:okAction withActionCompletion:^(int tappedActionIndex) {
        //completion is called on the main thread
        [self handlePromptActions:_currentPromptActions withMessage:_currentInAppMessage];
    }];
}

- (void)messageViewDidSelectAction:(OSInAppMessageInternal *)message withAction:(OSInAppMessageClickResult *)action {
    // Assign firstClick BOOL based on message being clicked previously or not
    action.firstClick = [message takeActionAsUnique];
    
    if (action.url)
        [self handleMessageActionWithURL:action];
    
    if (action.promptActions && action.promptActions.count > 0)
        [self handlePromptActions:action.promptActions withMessage:message];
    
    if (_clickListeners.count > 0) {
        // Any outcome sent on the listener's callback should count as DIRECT from this IAM
        [[OSSessionManager sharedSessionManager] onDirectInfluenceFromIAMClick:message.messageId];
    }
    
    for (NSObject<OSInAppMessageClickListener> *listener in _clickListeners) {
        if ([listener respondsToSelector:@selector(onClickInAppMessage:)]) {
            OSInAppMessageClickEvent *event = [[OSInAppMessageClickEvent alloc] initWithInAppMessage:message clickResult:action];
            [listener onClickInAppMessage:event];
        }
    }

    if (message.isPreview) {
        [self processPreviewInAppMessage:message withAction:action];
        return;
    }

    // The following features are for non preview IAM
    // Make sure no click, outcome, tag tracking is performed for IAM previews
    [self sendClickRESTCall:message withAction:action];
    [self sendTagCallWithAction:action];
    [self sendOutcomes:action.outcomes forMessageId:message.messageId];
}

- (void)messageViewDidDisplayPage:(OSInAppMessageInternal *)message withPageId:(NSString *)pageId {
    dispatch_async(dispatch_get_main_queue(), ^{
           [self messageViewPageImpressionRequest:message withPageId:pageId];
    });
}

- (void)messageIsNotActive:(OSInAppMessageInternal *)message {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self deleteInactiveMessage:message];
        [self cleanUpInAppWindow];
    });
}

- (void)messageWasRefusedWithoutPrivacyConsent:(OSInAppMessageInternal *)message {
    [self runOnMainQueue:^{
        @synchronized (self.messageDisplayQueue) {
            // Not messageViewControllerWasDismissed:, which would mark the message
            // seen and drop it from the queue that onPrivacyConsentGiven resumes.
            self.isInAppMessageShowing = false;
            [self cleanUpInAppWindow];
        }
    }];
}

- (void)messageWillDisplay:(nonnull OSInAppMessageInternal *)message {
    [self onWillDisplayInAppMessage:message];
}

/*
* Show the developer what will happen with a non IAM preview
 */
- (void)processPreviewInAppMessage:(OSInAppMessageInternal *)message withAction:(OSInAppMessageClickResult *)action {
     if (action.tags)
        [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:[NSString stringWithFormat:@"Tags detected inside of the action click payload, ignoring because action came from IAM preview\nTags: %@", action.tags.jsonRepresentation]];

    if (action.outcomes.count > 0) {
        [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:[NSString stringWithFormat:@"Outcomes detected inside of the action click payload, ignoring because action came from IAM preview: %@", [action.outcomes description]]];
    }
}

/*
* Checks if a click being available:
* 1. Redisplay is enabled and click is available within message
* 2. Click clickId should not be inside of the clickedClickIds set
*/
- (BOOL)isClickAvailable:(OSInAppMessageInternal *)message withClickId:(NSString *)clickId {
    // If IAM has redisplay the clickId may be available
    return ([message.displayStats isRedisplayEnabled] && [message isClickAvailable:clickId]) || ![_clickedClickIds containsObject:clickId];
}

- (void)sendClickRESTCall:(OSInAppMessageInternal *)message withAction:(OSInAppMessageClickResult *)action {
    let clickId = action.clickId;
    // If the IAM clickId exists within the cached clickedClickIds return early so the click is not tracked
    // unless that click is from an IAM with redisplay
    // Handles body, button, or image clicks
    if (![self isClickAvailable:message withClickId:clickId])
        return;
    if (!clickId) {
        [OneSignalLog onesignalLog:ONE_S_LL_ERROR message:@"sendClickRESTCall:withAction: call could not be made because the click action does not have an id."];
        return;
    }
    // Add clickId to clickedClickIds
    [self.clickedClickIds addObject:clickId];
    // Track clickId per IAM
    [message addClickId:clickId];
    
    let metricsRequest = [OSRequestInAppMessageClicked withAppId:OneSignalIdentifiers.currentAppId
                                                    withPlayerId:OneSignalUserManagerImpl.sharedInstance.pushSubscriptionId
                                                   withMessageId:message.messageId
                                                    forVariantId:message.variantId
                                                      withAction:action];

   [OneSignalCoreImpl.sharedClient executeRequest:metricsRequest
                                      onSuccess:^(NSDictionary *result) {
                                          NSString *successMessage = [NSString stringWithFormat:@"In App Message with id: %@, successful POST click update for click id: %@, with result: %@", message.messageId, action.clickId,  result];
                                          [OneSignalLog onesignalLog:ONE_S_LL_DEBUG message:successMessage];

                                          // Save the updated clickedClickIds since click was tracked successfully
                                          [OneSignalUserDefaults.initStandard saveSetForKey:OS_IAM_CLICKED_SET_KEY withValue:self.clickedClickIds];
                                      }
                                      onFailure:^(OneSignalClientError *error) {
                                          NSString *errorMessage = [NSString stringWithFormat:@"In App Message with id: %@, failed POST click update for click id: %@, with error: %@", message.messageId, action.clickId, error.message];
                                          [OneSignalLog onesignalLog:ONE_S_LL_INFO message:errorMessage];

                                          // Remove clickId from local clickedClickIds since click was not tracked
                                          [self.clickedClickIds removeObject:action.clickId];
                                      }];
}

- (void)sendTagCallWithAction:(OSInAppMessageClickResult *)action {
    if (action.tags) {
        OSInAppMessageTag *tag = action.tags;
        if (tag.tagsToAdd)
            [OneSignalUserManagerImpl.sharedInstance addTags:tag.tagsToAdd];
        if (tag.tagsToRemove)
            [OneSignalUserManagerImpl.sharedInstance removeTags:tag.tagsToRemove];
    }
}

- (void)sendOutcomes:(NSArray<OSInAppMessageOutcome *>*)outcomes forMessageId:(NSString *) messageId {
    if (outcomes.count == 0)
        return;
    [[OSSessionManager sharedSessionManager] onDirectInfluenceFromIAMClick:messageId];
    [self sendClickActionOutcomes:outcomes];
}

- (void)sendClickActionOutcomes:(NSArray<OSInAppMessageOutcome *> *)outcomes {
    if (![OSOutcomes sharedController]) {
        [OneSignalLog onesignalLog:ONE_S_LL_WARN message:@"Make sure OneSignal init is called first"];
        return;
    }

    [OSOutcomes.sharedController sendClickActionOutcomes:outcomes appId:OneSignalIdentifiers.currentAppId deviceType:[NSNumber numberWithInt:DEVICE_TYPE_PUSH]];
}

/*
 This method must be called on the Main thread
 */
- (void)webViewContentFinishedLoading:(OSInAppMessageInternal *)message {
    if (!self.viewController) {
        [self evaluateMessages];
        return;
    }
    
    if (message) {
        [self sendMessageImpression:message];
    }
    
    if (!self.window) {
        self.window = [[UIWindow alloc] init];
        self.window.windowLevel = UIWindowLevelAlert;
        self.window.frame = [UIApplication displayBounds];
    }
    
    self.window.rootViewController = _viewController;
    self.window.backgroundColor = [UIColor clearColor];
    self.window.opaque = true;
    self.window.clipsToBounds = true;

    [self addKeySceneToWindow:self.window];

    [self.window makeKeyAndVisible];
}

// Required to display if the app is using a Scene
// See https://github.com/OneSignal/OneSignal-iOS-SDK/issues/648
- (void)addKeySceneToWindow:(UIWindow*)window {
    window.windowScene = UIApplication.sharedApplication.keyWindow.windowScene;
}

- (void)dynamicTriggerCompleted:(NSString *)triggerId {
    [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:[NSString stringWithFormat:@"messageDynamicTriggerCompleted called with triggerId: %@", triggerId]];
    [self makeRedisplayMessagesAvailableWithTriggers:@[triggerId]];
}

- (void)makeRedisplayMessagesAvailableWithTriggers:(NSArray<NSString *> *)triggerIds {
    for (OSInAppMessageInternal *message in self.messages) {
        if ([self.redisplayedInAppMessages objectForKey:message.messageId]
            && [_triggerController hasSharedTriggers:message newTriggersKeys:triggerIds]) {
            message.isTriggerChanged = YES;
        }
    }
}

#pragma mark OSTriggerControllerDelegate Methods

- (void)triggerConditionChanged {
    // We should re-evaluate all in-app messages
    [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:@"Trigger condition changed"];
    [self evaluateMessages];
}

#pragma mark OSMessagingControllerDelegate Methods
- (void)onApplicationDidBecomeActive {
    // To avoid excesive message evaluation
    // we should re-evaluate all in-app messages only if it was paused by inactive
    if (_isAppInactive) {
        [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:@"Evaluating messages due to inactive app"];
        _isAppInactive = NO;
        [self evaluateMessages];
    }
}

#pragma mark OSPushSubscriptionObserver Methods
- (void)onPushSubscriptionDidChangeWithState:(OSPushSubscriptionChangedState * _Nonnull)state {
    // Don't pull IAMs if the new subscription ID is nil
    if (state.current.id == nil) {
        [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:@"OSMessagingController onPushSubscriptionDidChange: changed to nil subscription id"];
        return;
    }
    // Don't pull IAMs if the subscription ID has not changed
    if (state.previous.id != nil &&
        [state.current.id isEqualToString:state.previous.id]) {
        [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:@"OSMessagingController onPushSubscriptionDidChange: changed to the same subscription id"];
        return;
    }

    // Pull new IAMs when the subscription id changes to a new valid subscription id
    [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:@"OSMessagingController onPushSubscriptionDidChange: changed to new valid subscription id"];
    [self getInAppMessagesFromServer:state.current.id];
}

- (void)onUserStateDidChangeWithState:(OSUserChangedState * _Nonnull)state {
    if (state.current.onesignalId != nil) {
        [OneSignalLog onesignalLog:ONE_S_LL_VERBOSE message:@"OSMessagingController onUserStateDidChangeWithState: changed to new valid onesignal id"];
        [self retryDeferredFetch];
    }
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

@end

@implementation DummyOSMessagingController

+ (OSMessagingController *)sharedInstance {return nil; }
- (instancetype)init { self = [super init]; return self; }
- (BOOL)isInAppMessagingPaused { return false; }
- (void)setInAppMessagingPaused:(BOOL)pause {}
- (void)onPrivacyConsentGiven {}
- (void)getInAppMessagesFromServer {}
- (void)addInAppMessageClickListener:(NSObject<OSInAppMessageClickListener> *)listener {}
- (void)removeInAppMessageClickListener:(NSObject<OSInAppMessageClickListener> *)listener {}
- (void)presentInAppMessage:(OSInAppMessageInternal *)message {}
- (void)presentInAppPreviewMessage:(OSInAppMessageInternal *)message {}
- (void)displayMessage:(OSInAppMessageInternal *)message {}
- (void)messageViewImpressionRequest:(OSInAppMessageInternal *)message {}
- (void)evaluateMessages {}
- (BOOL)shouldShowInAppMessage:(OSInAppMessageInternal *)message { return false; }
- (void)handleMessageActionWithURL:(OSInAppMessageClickResult *)action {}
#pragma mark Trigger Methods
- (void)addTriggers:(NSDictionary<NSString *, id> *)triggers {}
- (void)removeTriggersForKeys:(NSArray<NSString *> *)keys {}
- (void)clearTriggers {}
- (NSDictionary<NSString *, id> *)getTriggers { return @{}; }
#pragma mark OSInAppMessageViewControllerDelegate Methods
- (void)messageViewControllerWasDismissed {}
- (void)messageViewDidSelectAction:(OSInAppMessageInternal *)message withAction:(OSInAppMessageClickResult *)action {}
- (void)webViewContentFinishedLoading:(OSInAppMessageInternal *)message {}
#pragma mark OSTriggerControllerDelegate Methods
- (void)triggerConditionChanged {}
- (void)dynamicTriggerCompleted:(NSString *)triggerId {}

@end
