//
//  Use this file to import your target's public headers that you would like to expose to Swift.
//

#import "OSInAppMessageInternal.h"
#import "OSInAppMessageController.h"
#import "OSMessagingController.h"
#import "OSInAppMessagingRequests.h"
#import "OSInAppMessageInsets.h"
#import "OSInAppMessageScroll.h"

// Expose private properties and methods for testing
@interface OSMessagingController (Testing)
@property (nonatomic) BOOL hasCompletedFirstFetch;
@property (strong, nonatomic, nonnull) NSMutableArray <OSInAppMessageInternal *> *messageDisplayQueue;
@property (strong, nonatomic, nonnull) NSMutableSet<NSString *> *earlySessionTriggers;
@property (strong, nonatomic, nonnull) NSMutableDictionary *redisplayedInAppMessages;
@property (strong, nonatomic, nonnull) NSMutableArray <OSInAppMessageInternal *> *messages;
@property (strong, nonatomic, nonnull) OSTriggerController *triggerController;
@property (strong, nonatomic, nullable) NSString *deferredFetchSubscriptionId;
+ (void)start;
+ (void)removeInstance;
- (void)presentInAppPreviewMessage:(OSInAppMessageInternal *)message;
- (void)presentInAppMessage:(OSInAppMessageInternal *)message;
@end
