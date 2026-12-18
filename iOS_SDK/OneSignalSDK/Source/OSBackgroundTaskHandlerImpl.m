/*
 Modified MIT License

 Copyright 2022 OneSignal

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

#import "OSBackgroundTaskHandlerImpl.h"
#import <OneSignalOSCore/OneSignalOSCore-Swift.h>
#import <OneSignalCore/OneSignalCore.h>
#import <UIKit/UIKit.h>

@implementation OSBackgroundTaskHandlerImpl {
    // A name can begin again before its earlier task ends, so each name keeps every open task.
    NSMutableDictionary<NSString *, NSMutableArray<NSNumber *> *> *_tasks;
    UIBackgroundTaskIdentifier (^_beginTask)(NSString *taskIdentifier, void (^expirationHandler)(void));
    void (^_endTask)(UIBackgroundTaskIdentifier uiIdentifier);
}

- (instancetype)init {
    return [self initWithBeginTask:^UIBackgroundTaskIdentifier(NSString *taskIdentifier, void (^expirationHandler)(void)) {
                             return [UIApplication.sharedApplication beginBackgroundTaskWithName:taskIdentifier
                                                                               expirationHandler:expirationHandler];
                         }
                           endTask:^(UIBackgroundTaskIdentifier uiIdentifier) {
                               [UIApplication.sharedApplication endBackgroundTask:uiIdentifier];
                           }];
}

- (instancetype)initWithBeginTask:(UIBackgroundTaskIdentifier (^)(NSString *taskIdentifier, void (^expirationHandler)(void)))beginTask
                          endTask:(void (^)(UIBackgroundTaskIdentifier uiIdentifier))endTask {
    self = [super init];
    if (self) {
        _tasks = [NSMutableDictionary new];
        _beginTask = [beginTask copy];
        _endTask = [endTask copy];
    }
    return self;
}

- (void)beginBackgroundTask:(NSString * _Nonnull)taskIdentifier {
    [OneSignalLog onesignalLog:ONE_S_LL_DEBUG
                     message:[NSString stringWithFormat:
                              @"OSBackgroundTaskManagerImpl:beginBackgroundTask: %@", taskIdentifier]];
    __block UIBackgroundTaskIdentifier trackedIdentifier = UIBackgroundTaskInvalid;
    __block BOOL expired = NO;
    UIBackgroundTaskIdentifier uiIdentifier = _beginTask(taskIdentifier, ^{
        BOOL isOpen = NO;
        @synchronized (self->_tasks) {
            expired = YES;
            isOpen = [self removeOpenTaskLocked:trackedIdentifier named:taskIdentifier];
        }
        if (isOpen) {
            self->_endTask(trackedIdentifier);
        }
        [OneSignalLog onesignalLog:ONE_S_LL_DEBUG
                         message:[NSString stringWithFormat:
                                  @"OSBackgroundTaskManagerImpl: expirationHandler called for %@", taskIdentifier]];
        if (isOpen) {
            [self logEndedTask:trackedIdentifier named:taskIdentifier];
        }
    });
    if (uiIdentifier == UIBackgroundTaskInvalid) {
        [OneSignalLog onesignalLog:ONE_S_LL_WARN
                         message:[NSString stringWithFormat:
                                  @"OSBackgroundTaskManagerImpl: iOS did not start a background task for %@", taskIdentifier]];
        return;
    }

    BOOL alreadyExpired = NO;
    @synchronized (_tasks) {
        alreadyExpired = expired;
        if (!alreadyExpired) {
            trackedIdentifier = uiIdentifier;
            NSMutableArray<NSNumber *> *openTasks = _tasks[taskIdentifier];
            if (!openTasks) {
                openTasks = [NSMutableArray new];
                _tasks[taskIdentifier] = openTasks;
            }
            [openTasks addObject:@(uiIdentifier)];
        }
    }
    if (alreadyExpired) {
        _endTask(uiIdentifier);
        [self logEndedTask:uiIdentifier named:taskIdentifier];
    }
}

- (void)endBackgroundTask:(NSString * _Nonnull)taskIdentifier {
    NSArray<NSNumber *> *openTasks;
    @synchronized (_tasks) {
        openTasks = _tasks[taskIdentifier];
        [_tasks removeObjectForKey:taskIdentifier];
    }
    for (NSNumber *uiIdentifier in openTasks) {
        _endTask(uiIdentifier.unsignedIntegerValue);
    }
    for (NSNumber *uiIdentifier in openTasks) {
        [self logEndedTask:uiIdentifier.unsignedIntegerValue named:taskIdentifier];
    }
}

// A task that is forgotten while open can never end, so this ends it.
- (void)setTaskInvalid:(NSString * _Nonnull)taskIdentifier {
    [self endBackgroundTask:taskIdentifier];
}

/// Returns whether the task was still open. Call with `_tasks` locked.
- (BOOL)removeOpenTaskLocked:(UIBackgroundTaskIdentifier)uiIdentifier named:(NSString *)taskIdentifier {
    NSMutableArray<NSNumber *> *openTasks = _tasks[taskIdentifier];
    if (![openTasks containsObject:@(uiIdentifier)]) {
        return NO;
    }
    [openTasks removeObject:@(uiIdentifier)];
    if (openTasks.count == 0) {
        [_tasks removeObjectForKey:taskIdentifier];
    }
    return YES;
}

// Call only after every task has ended. Log listeners run synchronously and can wait on a stalled main thread.
- (void)logEndedTask:(UIBackgroundTaskIdentifier)uiIdentifier named:(NSString *)taskIdentifier {
    [OneSignalLog onesignalLog:ONE_S_LL_DEBUG
                     message:[NSString stringWithFormat:
                              @"OSBackgroundTaskManagerImpl:endBackgroundTask: %@ with UIBackgroundTaskIdentifier %lu",
                              taskIdentifier, (unsigned long)uiIdentifier]];
}

@end
