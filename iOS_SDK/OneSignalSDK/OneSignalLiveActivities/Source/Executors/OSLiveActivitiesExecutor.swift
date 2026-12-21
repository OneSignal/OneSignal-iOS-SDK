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

import OneSignalCore
import OneSignalOSCore
import OneSignalUser

/**
 A request cache keeps track of all the current update token or start token requests.  There can only be one request
 per OSLiveActivityRequest.key, and each request has either been successfully sent to OneSignal or hasn't.  Requests
 that have been sent to OneSignal remain in the cache to avoid sending redundant reequests, as the update/start
 token updates are called frequently with the same information.
 
 The cache is persisted to disk via the `cacheKey`, and items will remain in the cache until explicitely removed or
 it has existed past the `ttl` provided.
 
 WARNING: This cache is **not** thread safe, synchronization required!
 */
class RequestCache {
    var items: [String: OSLiveActivityRequest]
    private var cacheKey: String
    private var ttl: TimeInterval

    init(cacheKey: String, ttl: TimeInterval) {
        self.cacheKey = cacheKey
        self.ttl = ttl
        let cached = OneSignalUserDefaults.initShared().getSavedCodeableData(forKey: cacheKey, defaultValue: nil)
        // for safe-casting to the protocol, the intermediary cast to AnyObject is necessary
        self.items = cached as? [String: AnyObject] as? [String: OSLiveActivityRequest] ?? [String: OSLiveActivityRequest]()
        OneSignalLog.onesignalLog(.LL_VERBOSE, message: "OneSignal.LiveActivities initialized token cache \(self): \(items)")
    }

    func add(_ request: OSLiveActivityRequest) {
        self.items.updateValue(request, forKey: request.key)
        self.save()
    }

    func remove(_ request: OSLiveActivityRequest) {
        if self.items.contains(where: { $0.1 == request}) {
            self.items.removeValue(forKey: request.key)
            self.save()
        }
    }

    func markAllUnsuccessful() {
        for (_, request) in self.items {
            request.requestSuccessful = false
        }
        self.save()
    }

    func markSuccessful(_ request: OSLiveActivityRequest) {
        if self.items.contains(where: { $0.1 == request}) {
            // Save the appropriate cache with the updated request for this request key.
            if request.shouldForgetWhenSuccessful {
                self.items.removeValue(forKey: request.key)
            } else {
                request.requestSuccessful = true
            }
            self.save()
        }
    }

    private func save() {
        // before saving, remove any stale requests from the cache.
        for (_, request) in self.items where -request.timestamp.timeIntervalSinceNow > ttl {
            OneSignalLog.onesignalLog(.LL_VERBOSE, message: "OneSignal.LiveActivities remove stale request from token cache \(self): \(request)")
            self.items.removeValue(forKey: request.key)
        }
        OneSignalLog.onesignalLog(.LL_VERBOSE, message: "OneSignal.LiveActivities saving token cache \(self): \(items)")
        OneSignalUserDefaults.initShared().saveCodeableData(forKey: self.cacheKey, withValue: self.items)
    }
}

class UpdateRequestCache: RequestCache {
    // An update token should not last longer than 8 hours, we keep for 24 hours to be safe.
    static let OneDayInSeconds = TimeInterval(60 * 60 * 24)

    init() {
        super.init(cacheKey: OS_LIVE_ACTIVITIES_EXECUTOR_UPDATE_TOKENS_KEY, ttl: UpdateRequestCache.OneDayInSeconds)
    }
}

class StartRequestCache: RequestCache {
    // A start token will exist for a year in the cache.
    static let OneYearInSeconds = TimeInterval(60 * 60 * 24 * 365)

    init() {
        super.init(cacheKey: OS_LIVE_ACTIVITIES_EXECUTOR_START_TOKENS_KEY, ttl: StartRequestCache.OneYearInSeconds)
    }
}

class ReceiveReceiptsRequestCache: RequestCache {
    // Sent receipts are kept as dedup markers, so bound retention: an active activity re-emits for at most
    // ~12h on relaunch, and updates arrive over the network, so a day covers dedup and retries without piling up.
    static let OneDayInSeconds = TimeInterval(60 * 60 * 24)

    init() {
        super.init(cacheKey: OS_LIVE_ACTIVITIES_EXECUTOR_RECEIVE_RECEIPTS_KEY, ttl: ReceiveReceiptsRequestCache.OneDayInSeconds)
    }
}

class ClickedRequestCache: RequestCache {
    // Keep click event requests for up to 30 days.
    static let OneMonthInSeconds = TimeInterval(60 * 60 * 24 * 30)

    init() {
        super.init(cacheKey: OS_LIVE_ACTIVITIES_EXECUTOR_CLICKED_KEY, ttl: ClickedRequestCache.OneMonthInSeconds)
    }
}

class OSLiveActivitiesExecutor: OSPushSubscriptionObserver {
    // The currently tracked update and start tokens (key) and their associated request (value). THESE ARE NOT THREAD SAFE
    let updateTokens: UpdateRequestCache = UpdateRequestCache()
    let startTokens: StartRequestCache = StartRequestCache()
    let receiveReceipts: ReceiveReceiptsRequestCache = ReceiveReceiptsRequestCache()
    let clickEvents: ClickedRequestCache = ClickedRequestCache()

    // The live activities request dispatch queue, serial.  This synchronizes access to `updateTokens` and `startTokens`.
    private var requestDispatch: OSDispatchQueue
    private var pollIntervalSeconds: Int
    private let retryBackoff: OSRequestRetryBackoff
    private let retryTrigger = OSOperationRetryTrigger()
    /// Only touched on `requestDispatch`.
    private var requestsInFlight = Set<ObjectIdentifier>()

    // Requests blocked on privacy consent all wait on one scheduled poll. Synchronized by `requestDispatch`.
    private var consentPollScheduled = false

    init(requestDispatch: OSDispatchQueue, pollIntervalSeconds: Int = 30, retryBackoff: OSRequestRetryBackoff = OSRequestRetryBackoff()) {
        self.requestDispatch = requestDispatch
        self.pollIntervalSeconds = pollIntervalSeconds
        self.retryBackoff = retryBackoff
        retryTrigger.onRetry = { [weak self] in
            self?.retryNow()
        }
    }

    func start() {
        OneSignalLog.onesignalLog(.LL_VERBOSE, message: "OneSignal.LiveActivities starting executor")
        OneSignalUserManagerImpl.sharedInstance.pushSubscriptionImpl.addObserver(self)

        // drive a poll in case there are any outstanding requests in the cache.
        self.pollPendingRequests()
    }

    func onFocus() {
        retryTrigger.onFocus()
    }

    func onUnfocus() {
        retryTrigger.onUnfocus()
    }

    func onPushSubscriptionDidChange(state: OneSignalUser.OSPushSubscriptionChangedState) {
        if state.previous.id == state.current.id {
            return
        }

        // when a push subscription id changes, we need to re-send up all update and start tokens with the new ID.
        self.requestDispatch.async {
            self.startTokens.markAllUnsuccessful()
            self.updateTokens.markAllUnsuccessful()

            self.executeDueRequests()
        }
    }

    func append(_ request: OSLiveActivityRequest) {
        self.requestDispatch.async {
            let cache = self.getCache(request)
            let existingRequest = cache.items[request.key]

            if existingRequest == nil || request.supersedes(existingRequest!) {
                cache.add(request)
                self.executeRequest(cache, request: request)
            } else if let existingRequest, self.isDue(existingRequest) {
                OneSignalLog.onesignalLog(.LL_VERBOSE, message: "OneSignal.LiveActivities re-sending unsent request: \(existingRequest)")
                self.executeRequest(cache, request: existingRequest)
            } else {
                OneSignalLog.onesignalLog(.LL_VERBOSE, message: "OneSignal.LiveActivities superseded request not saved/executed: \(request)")
            }
        }
    }

    func cachedUpdateToken(_ activityId: String) async -> String? {
        await withCheckedContinuation { continuation in
            self.requestDispatch.async {
                continuation.resume(returning: (self.updateTokens.items[activityId] as? OSRequestSetUpdateToken)?.token)
            }
        }
    }

    func pollPendingRequests() {
        OneSignalLog.onesignalLog(.LL_VERBOSE, message: "OneSignal.LiveActivities pollPendingRequests")

        self.requestDispatch.asyncAfterTime(deadline: .now() + .seconds(pollIntervalSeconds)) { [weak self] in
            self?.executeDueRequests()
        }
    }

    private func retryNow() {
        retryBackoff.retryNow()
        requestDispatch.async {
            self.executeDueRequests()
        }
    }

    private func executeDueRequests() {
        OneSignalLog.onesignalLog(.LL_VERBOSE, message: "OneSignal.LiveActivities executing outstanding requests")

        var due = [(RequestCache, OSLiveActivityRequest)]()
        caches { cache in
            due += cache.items.values.filter { isDue($0) }.map { (cache, $0) }
        }

        // Checked before consent so the poll for consent ends once nothing is left to send.
        if due.isEmpty {
            return
        }

        // One check covers the whole pass, so a blocked pass logs a single warning.
        if OSPrivacyConsentController.requiresUserPrivacyConsent() {
            pollUntilPrivacyConsent()
            return
        }

        for (cache, request) in due {
            executeRequest(cache, request: request)
        }
    }

    private func pollUntilPrivacyConsent() {
        OneSignalLog.onesignalLog(.LL_WARN, message: "Cannot send live activity request when the user has not granted privacy permission")

        if self.consentPollScheduled {
            return
        }

        self.consentPollScheduled = true
        self.requestDispatch.asyncAfterTime(deadline: .now() + .seconds(pollIntervalSeconds)) { [weak self] in
            self?.consentPollScheduled = false
            self?.executeDueRequests()
        }
    }

    private func isDue(_ request: OSLiveActivityRequest) -> Bool {
        return !request.requestSuccessful
            && !requestsInFlight.contains(ObjectIdentifier(request))
            && !retryBackoff.isWaiting(request)
    }

    private func retryLater(_ cache: RequestCache, request: OSLiveActivityRequest, error: OneSignalClientError) {
        let delay = retryBackoff.recordFailure(request, error: error)
        requestDispatch.asyncAfterTime(deadline: .now() + delay) { [weak self] in
            // A superseded request carries an old token, which must not be bound again.
            guard let self, cache.items[request.key] === request, self.isDue(request) else {
                return
            }
            self.executeRequest(cache, request: request)
        }
    }

    private func sentWithOldSubscription(_ cache: RequestCache, _ subscriptionId: String?) -> Bool {
        return (cache === startTokens || cache === updateTokens) && OneSignalIdentifiers.subscriptionId != subscriptionId
    }

    private func caches(_ block: (RequestCache) -> Void) {
        block(self.startTokens)
        block(self.updateTokens)
        block(self.receiveReceipts)
        block(self.clickEvents)
    }

    private func getCache(_ request: OSLiveActivityRequest) -> RequestCache {
        if request is OSLiveActivityUpdateTokenRequest {
            return self.updateTokens
        } else if request is OSLiveActivityStartTokenRequest {
            return self.startTokens
        } else if request is OSRequestLiveActivityClicked {
            return self.clickEvents
        }

        return self.receiveReceipts
    }

    private func executeRequest(_ cache: RequestCache, request: OSLiveActivityRequest) {
        if OSPrivacyConsentController.requiresUserPrivacyConsent() {
            self.pollUntilPrivacyConsent()
            return
        }

        // Read before the request is built, so a change during the build is also caught when it completes.
        let subscriptionId = OneSignalIdentifiers.subscriptionId
        if !request.prepareForExecution() {
            return
        }

        let requestId = ObjectIdentifier(request)
        let backgroundTaskIdentifier = LIVE_ACTIVITIES_EXECUTOR_BACKGROUND_TASK + UUID().uuidString
        requestsInFlight.insert(requestId)
        OSBackgroundTaskManager.beginBackgroundTask(backgroundTaskIdentifier)

        OneSignalLog.onesignalLog(.LL_VERBOSE, message: "OneSignal.LiveActivities executing request: \(request)")
        OneSignalCoreImpl.sharedClient().execute(request) { _ in
            // NOTE: No longer running under `requestDispatch` DispatchQueue!
            OneSignalLog.onesignalLog(.LL_VERBOSE, message: "OneSignal.LiveActivities request succeeded: \(request)")
            self.requestDispatch.async {
                self.requestsInFlight.remove(requestId)
                if self.sentWithOldSubscription(cache, subscriptionId) {
                    self.executeDueRequests()
                } else {
                    cache.markSuccessful(request)
                }
                OSBackgroundTaskManager.endBackgroundTask(backgroundTaskIdentifier)
            }
        } onFailure: { error in
            // NOTE: No longer running under `requestDispatch` DispatchQueue!
            OneSignalLog.onesignalLog(.LL_VERBOSE, message: "OneSignal.LiveActivities request failed with error \(error.debugDescription)")
            self.requestDispatch.async {
                self.requestsInFlight.remove(requestId)
                if OSNetworkingUtils.getResponseStatusType(error.code) == .retryable {
                    self.retryLater(cache, request: request, error: error)
                } else if self.sentWithOldSubscription(cache, subscriptionId) {
                    self.executeDueRequests()
                } else {
                    // Failed, no retry. Remove the key from the cache entirely so we don't try again.
                    cache.remove(request)
                }
                OSBackgroundTaskManager.endBackgroundTask(backgroundTaskIdentifier)
            }
        }
    }
}
