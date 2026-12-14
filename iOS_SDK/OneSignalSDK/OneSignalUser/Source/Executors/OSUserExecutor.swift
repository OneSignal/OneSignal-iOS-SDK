/*
 Modified MIT License

 Copyright 2023 OneSignal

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
import OneSignalNotifications
import OneSignalOSCore

/**
 Involved in the login process and responsible for Identify User and Create User.
 Can execute `OSRequestCreateUser`, `OSRequestIdentifyUser`, `OSRequestFetchUser`, `OSRequestFetchIdentityBySubscription`.
 */
class OSUserExecutor {
    var userRequestQueue: [OSUserRequest] = []
    private let newRecordsState: OSNewRecordsState
    private let identityVerificationService: OSIdentityVerificationService
    private let auth: OSRequestAuthorizing
    private let retryBackoff: OSRequestRetryBackoff
    /// Only touched on `dispatchQueue`.
    private var awaitingRetry = false
    /// A Create User the server rejected, held until a new session. Only touched on `dispatchQueue`.
    private var rejectedCreateUsers: [OSRequestCreateUser] = []
    /// Only touched on `dispatchQueue`.
    private var sessionCount = 0
    /// Delay by the "cool down" period plus a buffer of a set amount of milliseconds
    private let flushDelayMilliseconds = Int(OP_REPO_POST_CREATE_DELAY_SECONDS * 1_000 + 200) // TODO: This could come from a config, plist, method, remote params

    /// The User executor dispatch queue, serial. This synchronizes access to the request queues.
    /// Non-private so test helpers can read the queues through it.
    let dispatchQueue = DispatchQueue(label: "OneSignal.OSUserExecutor", target: .global())

    init(
        newRecordsState: OSNewRecordsState,
        identityVerificationService: OSIdentityVerificationService,
        auth: OSRequestAuthorizing,
        retryBackoff: OSRequestRetryBackoff = OSRequestRetryBackoff()
    ) {
        self.newRecordsState = newRecordsState
        self.identityVerificationService = identityVerificationService
        self.auth = auth
        self.retryBackoff = retryBackoff
        uncacheUserRequests()
        migrateTransferSubscriptionRequests()
        createUserIfNeverCreated(OneSignalUserManagerImpl.sharedInstance._user)

        identityVerificationService.addOnJwtConfigHydratedHandler(for: .userExecutor) { [weak self] _ in
            // Including an unchanged value: Requests held while `requirement` was unknown wait on this.
            self?.executePendingRequests()
        }

        executePendingRequests()
    }

    /**
     Reshapes the queue once `requirement` is known, so nothing that cannot be signed is sent: a Create User
     with no `external_id` and every Fetch Identity By Subscription are dropped, and an Identify User — a
     `login` that promoted an anonymous user while the requirement was still unknown — becomes the Create
     User that login would have made, or is dropped if a later `login` has superseded it.

     Runs on every send rather than only when the requirement hydrates, and reads the live model: this
     executor sends nothing while `requirement` is unknown, so the queue is always judged against a known
     value, and the check is cheap.

     With the requirement off there is nothing to reshape, but a login kept at start while the requirement
     was still unknown may never become sendable; see `dropIdentifyUsersThatCanNeverPrepare`.
     */
    private func reshapeInvalidRequests() {
        guard identityVerificationService.ivBehaviorActive else {
            dropIdentifyUsersThatCanNeverPrepare()
            return
        }

        var reshaped: [OSUserRequest] = []
        var changed = false

        for request in userRequestQueue {
            if let identifyUser = request as? OSRequestIdentifyUser {
                changed = true
                if let createUser = promotionAsCreateUser(identifyUser) {
                    OneSignalLog.onesignalLog(.LL_DEBUG, message: "OSUserExecutor replaced \(identifyUser) with \(createUser), Identity Verification is required")
                    reshaped.append(createUser)
                } else {
                    OneSignalLog.onesignalLog(.LL_DEBUG, message: "OSUserExecutor dropped \(identifyUser), Identity Verification is required")
                }
            } else if isInvalidUnderIdentityVerification(request) {
                changed = true
                OneSignalLog.onesignalLog(.LL_DEBUG, message: "OSUserExecutor dropped \(request), Identity Verification is required")
            } else {
                reshaped.append(request)
            }
        }

        guard changed else {
            return
        }
        userRequestQueue = reshaped
        OneSignalUserDefaults.initShared().saveCodeableData(forKey: OS_USER_EXECUTOR_USER_REQUEST_QUEUE_KEY, withValue: userRequestQueue)
    }

    /// The Create User the promoting `login` would have made, or nil if that user is no longer the current one.
    private func promotionAsCreateUser(_ request: OSRequestIdentifyUser) -> OSRequestCreateUser? {
        guard let user = OneSignalUserManagerImpl.sharedInstance.currentUser(matching: request.identityModelToUpdate.modelId) else {
            return nil
        }
        return OSRequestCreateUser(
            identityModel: user.identityModel,
            propertiesModel: user.propertiesModel,
            pushSubscriptionModel: user.pushSubscriptionModel,
            originalPushToken: user.pushSubscriptionModel.address
        )
    }

    private func isInvalidUnderIdentityVerification(_ request: OSUserRequest) -> Bool {
        if let createUser = request as? OSRequestCreateUser {
            return createUser.identityModel.externalId == nil
        }
        return request is OSRequestFetchIdentityBySubscription
    }

    /**
     An Identify User whose user has no `onesignal_id`, and no queued Create User or Fetch Identity By
     Subscription to supply one, can never prepare, so drop it rather than let it block the logins behind it.
     Runs on every send, so a handler that supplies an id must hydrate before it removes its Request from
     the queue; a pass between the two would see no supplier and drop the login.
     */
    private func dropIdentifyUsersThatCanNeverPrepare() {
        guard identityVerificationService.requirement == .off else {
            return
        }
        let modelIdsAwaitingAnId = Set(userRequestQueue.compactMap { request -> String? in
            if let createUser = request as? OSRequestCreateUser {
                return createUser.identityModel.modelId
            }
            if let fetchIdentity = request as? OSRequestFetchIdentityBySubscription {
                return fetchIdentity.identityModel.modelId
            }
            return nil
        })
        let kept = userRequestQueue.filter { request in
            guard let identifyUser = request as? OSRequestIdentifyUser,
                  identifyUser.identityModelToIdentify.onesignalId == nil,
                  !modelIdsAwaitingAnId.contains(identifyUser.identityModelToIdentify.modelId)
            else {
                return true
            }
            let reason = "its user never received an onesignal_id and nothing queued can supply one"
            OneSignalLog.onesignalLog(.LL_ERROR, message: "OSUserExecutor dropped \(identifyUser), \(reason)")
            return false
        }
        guard kept.count != userRequestQueue.count else {
            return
        }
        userRequestQueue = kept
        OneSignalUserDefaults.initShared().saveCodeableData(forKey: OS_USER_EXECUTOR_USER_REQUEST_QUEUE_KEY, withValue: userRequestQueue)
    }

    /// Read in requests from the cache, do not read in FetchUser requests as this is not needed.
    private func uncacheUserRequests() {
        var userRequestQueue: [OSUserRequest] = []

        // Read unfinished Create User + Identify User + Get Identity By Subscription requests from cache, if any...
        if let cachedRequestQueue = OneSignalUserDefaults.initShared().getSavedCodeableData(forKey: OS_USER_EXECUTOR_USER_REQUEST_QUEUE_KEY, defaultValue: [], maxBytes: UInt(OS_USER_DEFAULTS_MAX_VALUE_BYTES)) as? [OSUserRequest] {
            // Hook each uncached Request to the right model reference
            for request in cachedRequestQueue {
                if request.isKind(of: OSRequestFetchIdentityBySubscription.self), let req = request as? OSRequestFetchIdentityBySubscription {
                    if let identityModel = getIdentityModel(req.identityModel.modelId) {
                        // 1. The model exist in the repo, set it to be the Request's model
                        // It is the current user or the model has already been processed
                        req.identityModel = identityModel
                    } else {
                        // 2. The model do not exist, use the model on the request, and add to repo.
                        addIdentityModel(req.identityModel)
                    }
                    userRequestQueue.append(req)

                } else if request.isKind(of: OSRequestCreateUser.self), let req = request as? OSRequestCreateUser {
                    if let identityModel = getIdentityModel(req.identityModel.modelId) {
                        // 1. The model exist in the repo, set it to be the Request's model
                        req.identityModel = identityModel
                    } else {
                        // 2. The models do not exist, use the model on the request, and add to repo.
                        addIdentityModel(req.identityModel)
                    }
                    userRequestQueue.append(req)

                } else if request.isKind(of: OSRequestIdentifyUser.self), let req = request as? OSRequestIdentifyUser {
                    let identifyInRepo = getIdentityModel(req.identityModelToIdentify.modelId)
                    let updateInRepo = getIdentityModel(req.identityModelToUpdate.modelId)
                    if let identifyInRepo {
                        req.identityModelToIdentify = identifyInRepo
                    }
                    if let updateInRepo {
                        req.identityModelToUpdate = updateInRepo
                    }

                    // Keep the login when the user it identifies is known to the repo: a restored Create User
                    // ahead of it put the model there, and that response supplies the `onesignal_id` prepare
                    // needs. Keep it too while the requirement is not known to be off, since
                    // `reshapeInvalidRequests` decides what a login made under Identity Verification becomes
                    // once the requirement is known. Otherwise only a Request that can be sent as is stays:
                    // one that can never prepare would hold the queue and block the logins behind it.
                    if identifyInRepo != nil
                        || identityVerificationService.requirement != .off
                        || request.prepareForExecution(newRecordsState: newRecordsState, auth: auth) {
                        if identifyInRepo == nil {
                            addIdentityModel(req.identityModelToIdentify)
                        }
                        if updateInRepo == nil {
                            addIdentityModel(req.identityModelToUpdate)
                        }
                        userRequestQueue.append(req)
                    } else {
                        OneSignalLog.onesignalLog(.LL_WARN, message: "OSUserExecutor.start() dropped: \(request)")
                    }
                }
            }
        }
        self.userRequestQueue = userRequestQueue
        OneSignalUserDefaults.initShared().saveCodeableData(forKey: OS_USER_EXECUTOR_USER_REQUEST_QUEUE_KEY, withValue: self.userRequestQueue)
    }

    /**
     Read Transfer Subscription requests from cache, if any.
     As of `5.2.3`, the SDK will no longer send Transfer Subscription requests, so migrate the request into an equivalent Create User request.
     */
    private func migrateTransferSubscriptionRequests() {
        if let transferSubscriptionRequestQueue = OneSignalUserDefaults.initShared().getSavedCodeableData(forKey: OS_USER_EXECUTOR_TRANSFER_SUBSCRIPTION_REQUEST_QUEUE_KEY, defaultValue: nil) as? [OSRequestTransferSubscription] {
            OneSignalUserDefaults.initShared().removeValue(forKey: OS_USER_EXECUTOR_TRANSFER_SUBSCRIPTION_REQUEST_QUEUE_KEY)

            // Translate the last request into a Create User request, if the current user is the same
            if let request = transferSubscriptionRequestQueue.last,
               let userInstance = OneSignalUserManagerImpl.sharedInstance._user,
               userInstance.identityModel.externalId == request.aliasId {
                createUser(userInstance)
            }
        }
    }

    /// A cached user with no `onesignal_id` never reached the server, and only a Create User gets it there.
    /// Queue one unless a queued Request already exists. Skip an anonymous user under Identity
    /// Verification, where `reshapeInvalidRequests` would drop the Create User anyway. `cachedUser` is the
    /// user `start()` loaded from the cache, read in `init` before Path 2 or 3 can replace it. The check runs
    /// on the executor queue so it sees what `migrateTransferSubscriptionRequests` appended.
    private func createUserIfNeverCreated(_ cachedUser: OSUserInternal?) {
        guard let user = cachedUser else {
            return
        }
        dispatchQueue.async {
            guard user.identityModel.onesignalId == nil,
                  user.identityModel.externalId != nil || !self.identityVerificationService.ivBehaviorActive,
                  !self.queueSuppliesAnId(for: user.identityModel.modelId)
            else {
                return
            }
            OneSignalLog.onesignalLog(.LL_WARN, message: "OSUserExecutor queued a Create User for the cached user")
            let request = OSRequestCreateUser(
                identityModel: user.identityModel,
                propertiesModel: user.propertiesModel,
                pushSubscriptionModel: user.pushSubscriptionModel,
                originalPushToken: user.pushSubscriptionModel.address
            )
            self.userRequestQueue.append(request)
            OneSignalUserDefaults.initShared().saveCodeableData(forKey: OS_USER_EXECUTOR_USER_REQUEST_QUEUE_KEY, withValue: self.userRequestQueue)
        }
    }

    /// Whether a queued Request gives the identity model an `onesignal_id` when it completes.
    private func queueSuppliesAnId(for modelId: String) -> Bool {
        return userRequestQueue.contains { request in
            switch request {
            case let createUser as OSRequestCreateUser:
                return createUser.identityModel.modelId == modelId
            case let fetchIdentity as OSRequestFetchIdentityBySubscription:
                return fetchIdentity.identityModel.modelId == modelId
            case let identifyUser as OSRequestIdentifyUser:
                return identifyUser.identityModelToUpdate.modelId == modelId
            default:
                return false
            }
        }
    }

    private func getIdentityModel(_ modelId: String) -> OSIdentityModel? {
        return OneSignalUserManagerImpl.sharedInstance.getIdentityModel(modelId)
    }

    private func addIdentityModel(_ model: OSIdentityModel) {
        OneSignalUserManagerImpl.sharedInstance.addIdentityModelToRepo(model)
    }

    func appendToQueue(_ request: OSUserRequest) {
        self.dispatchQueue.async {
            self.userRequestQueue.append(request)
            OneSignalUserDefaults.initShared().saveCodeableData(forKey: OS_USER_EXECUTOR_USER_REQUEST_QUEUE_KEY, withValue: self.userRequestQueue)
        }
    }

    func removeFromQueue(_ request: OSUserRequest) {
        self.dispatchQueue.async {
            self.userRequestQueue.removeAll(where: { $0 == request})
            OneSignalUserDefaults.initShared().saveCodeableData(forKey: OS_USER_EXECUTOR_USER_REQUEST_QUEUE_KEY, withValue: self.userRequestQueue)
        }
    }

    /**
     Requests are flushed after a delay when they need to wait for the "cool down" period to access a user or subscription after its creation.
     */
    func executePendingRequests(withDelay: Bool = false) {
        if withDelay {
            self.dispatchQueue.asyncAfter(deadline: .now() + .milliseconds(flushDelayMilliseconds)) { [weak self] in
                self?._executePendingRequests()
            }
        } else {
            self.dispatchQueue.async {
                self._executePendingRequests()
            }
        }
    }

    /// Backs off, then `retryIfDue` re-sends. Requests behind this one keep waiting, so order is preserved.
    private func retryLater(_ request: OSUserRequest, error: OneSignalClientError) {
        retryBackoff.recordFailure(request, error: error)
        dispatchQueue.async {
            request.sentToClient = false
            self.awaitingRetry = true
        }
    }

    /// Called on the Operation Repo's poll rather than a timer of its own: the poll re-reads the backoff
    /// clock, which keeps counting while the device sleeps, so a wait that ended during sleep is not stranded.
    func retryIfDue() {
        dispatchQueue.async {
            guard self.awaitingRetry,
                  !self.userRequestQueue.contains(where: { self.retryBackoff.isWaiting($0) }) else {
                return
            }
            self.awaitingRetry = false
            self._executePendingRequests()
        }
    }

    func executePendingRequestsOnNewSession() {
        dispatchQueue.async {
            self.sessionCount += 1
            self.dropRejectedCreateUsersOfPastUsers()
            for request in self.rejectedCreateUsers {
                request.sentToClient = false
            }
            self.rejectedCreateUsers.removeAll()
            self._executePendingRequests()
        }
    }

    /// A logged-out user's rejected Create User would otherwise hold the next user's Requests behind it.
    private func dropRejectedCreateUsersOfPastUsers() {
        let pastUsers = rejectedCreateUsers.filter {
            OneSignalUserManagerImpl.sharedInstance.currentUser(matching: $0.identityModel.modelId) == nil
        }
        guard !pastUsers.isEmpty else {
            return
        }
        let isPastUser = { (request: OSUserRequest) in pastUsers.contains { $0 === request } }
        rejectedCreateUsers.removeAll(where: isPastUser)
        userRequestQueue.removeAll(where: isPastUser)
        OneSignalUserDefaults.initShared().saveCodeableData(forKey: OS_USER_EXECUTOR_USER_REQUEST_QUEUE_KEY, withValue: userRequestQueue)
        if rejectedCreateUsers.isEmpty {
            OneSignalUserManagerImpl.sharedInstance.operationRepo.paused = false
        }
    }

    private func _executePendingRequests() {
        dropRejectedCreateUsersOfPastUsers()
        // Hold until known: a Create User sent now would go out unsigned if `requirement` later becomes on.
        guard identityVerificationService.requirement != .unknown else {
            OneSignalLog.onesignalLog(.LL_DEBUG, message: "OSUserExecutor holding \(self.userRequestQueue.count) Requests until the Identity Verification requirement is known")
            return
        }
        reshapeInvalidRequests()

        OneSignalLog.onesignalLog(.LL_VERBOSE, message: "OSUserExecutor.executePendingRequests called with queue \(self.userRequestQueue)")

        var awaitingToken = false
        var executed = false

        for request in self.userRequestQueue {
            // Return as soon as we reach an un-executable request
            guard request.prepareForExecution(newRecordsState: self.newRecordsState, auth: self.auth)
            else {
                // Only the app can end this wait (`updateUserJwt` → `storeJwt`); do not poll for it.
                // A login for another user behind this one must not be stranded, so step over it.
                // Anything else that stops a prepare, the cool-down or an id still to arrive, resolves
                // on its own, and the delayed retry below is what picks it up.
                if self.auth.parkedForToken(request) {
                    awaitingToken = true
                    // The request stays queued and goes out once the app supplies a token, but the caller of
                    // an awaited login gets its one answer now rather than waiting on the app.
                    (request as? OSRequestCreateUser)?.completeLogin(.failure(.unknown, "Identity Verification requires a JWT for this external ID. Pass one to login or call updateUserJwt."))
                    continue
                }
                OneSignalLog.onesignalLog(.LL_WARN, message: "OSUserExecutor.executePendingRequests() is blocked by unexecutable request \(request)")
                executePendingRequests(withDelay: true)
                return
            }

            // One Request per pass; its response re-enters here for the next.
            executed = true
            if request.isKind(of: OSRequestFetchIdentityBySubscription.self), let fetchIdentityRequest = request as? OSRequestFetchIdentityBySubscription {
                self.executeFetchIdentityBySubscriptionRequest(fetchIdentityRequest)
                break
            } else if request.isKind(of: OSRequestCreateUser.self), let createUserRequest = request as? OSRequestCreateUser {
                self.executeCreateUserRequest(createUserRequest)
                break
            } else if request.isKind(of: OSRequestIdentifyUser.self), let identifyUserRequest = request as? OSRequestIdentifyUser {
                self.executeIdentifyUserRequest(identifyUserRequest)
                break
            } else if request.isKind(of: OSRequestFetchUser.self), let fetchUserRequest = request as? OSRequestFetchUser {
                self.executeFetchUserRequest(fetchUserRequest)
                break
            } else {
                OneSignalLog.onesignalLog(.LL_ERROR, message: "OSUserExecutor met incompatible Request type that cannot be executed.")
            }
        }

        // Wait-only pass: `storeJwt` / hydrate / a later enqueue wakes us. Do not reschedule.
        if awaitingToken, !executed {
            OneSignalLog.onesignalLog(.LL_DEBUG, message: "OSUserExecutor has Requests waiting for a token")
        }
    }
}

// MARK: - Execution
extension OSUserExecutor {
    // We will pass minimal properties to this request
    func createUser(
        _ user: OSUserInternal,
        profile: OneSignalUserProfile? = nil,
        mergeOnesignalId: String? = nil,
        completion: ((OneSignalLoginResult) -> Void)? = nil
    ) {
        let originalPushToken = user.pushSubscriptionModel.address
        let request = OSRequestCreateUser(
            identityModel: user.identityModel,
            propertiesModel: user.propertiesModel,
            pushSubscriptionModel: user.pushSubscriptionModel,
            originalPushToken: originalPushToken,
            profile: profile,
            mergeOnesignalId: mergeOnesignalId
        )
        request.loginCompletion = completion

        appendToQueue(request)

        executePendingRequests()
    }

    /**
     This Create User call expects an external ID and the Identity Model to hydrate with the OneSignal ID
     */
    func createUser(
        aliasLabel: String,
        aliasId: String,
        identityModel: OSIdentityModel,
        profile: OneSignalUserProfile? = nil,
        completion: ((OneSignalLoginResult) -> Void)? = nil
    ) {
        let request = OSRequestCreateUser(aliasLabel: aliasLabel, aliasId: aliasId, identityModel: identityModel, profile: profile)
        request.loginCompletion = completion
        appendToQueue(request)
        executePendingRequests()
    }

    func executeCreateUserRequest(_ request: OSRequestCreateUser) {
        guard !request.sentToClient, !retryBackoff.isWaiting(request) else {
            return
        }

        // The merge is for requests sent unsigned. By now the requirement is known.
        if request.mergedOnesignalId != nil, identityVerificationService.ivBehaviorActive {
            request.abandonMerge()
        }

        if OneSignalUserManagerImpl.sharedInstance.currentUser(matching: request.identityModel.modelId) != nil {
            // Refresh so a subscription_id / token that landed after enqueue is included.
            if let modelId = request.pushSubscriptionModel?.modelId,
               let pushSubscriptionModel = OneSignalUserManagerImpl.sharedInstance.pushSubscriptionModelStore.getModel(modelId: modelId) {
                request.pushSubscriptionModel = pushSubscriptionModel
                request.updatePushSubscriptionModel(pushSubscriptionModel)
            }
        } else if request.identityModel.externalId != nil {
            // Identified but not current: omit push so a parked Create User can't transfer the device
            // subscription after another login took it. Keep push for anonymous creates — the server
            // requires a subscription, and with IV off those requests don't sit behind a later user.
            request.removePushSubscription()
        }

        guard request.prepareForExecution(newRecordsState: newRecordsState, auth: auth)
        else {
            executePendingRequests(withDelay: true)
            return
        }

        request.sentToClient = true
        let sentInSession = sessionCount

        OneSignalCoreImpl.sharedClient().execute(request) { response in
            // Create User's response won't send us the user's complete info if this user already exists
            if let response = response {
                // Parse the response for any data we need to update
                self.parseFetchUserResponse(
                    response: response,
                    identityModel: request.identityModel,
                    originalPushToken: request.originalPushToken,
                    addNewRecords: request.addsNewRecords
                )
                // Must follow the hydrate; see `dropIdentifyUsersThatCanNeverPrepare`.
                self.removeFromQueue(request)
                request.completeLogin(self.loginResult(for: request, response: response))

                // If this user already exists and we logged into an external_id, fetch the user data
                // Fetch the user only if its the current user and non-anonymous
                if OneSignalUserManagerImpl.sharedInstance.currentUser(matching: request.identityModel.modelId) != nil,
                   let identity = request.parameters?["identity"] as? [String: String],
                   let onesignalId = request.identityModel.onesignalId,
                   identity[OS_EXTERNAL_ID] != nil {
                    self.fetchUser(aliasLabel: OS_ONESIGNAL_ID, aliasId: onesignalId, identityModel: request.identityModel)
                } else {
                    self.executePendingRequests()
                }

                if let onesignalId = request.identityModel.onesignalId {
                    // Filed even when the response has no ryw_token, so a fetch that registers after this write
                    // is not held for a token that never comes.
                    let rywData = OSReadYourWriteData(
                        rywToken: response["ryw_token"] as? String,
                        rywDelay: response["ryw_delay"] as? NSNumber
                    )
                    OSConsistencyManager.shared.setRywTokenAndDelay(id: onesignalId, key: OSIamFetchOffsetKey.userCreate, value: rywData)
                }
            } else {
                self.removeFromQueue(request)
            }
            OneSignalUserManagerImpl.sharedInstance.operationRepo.paused = false
        } onFailure: { error in
            let message = "OSUserExecutor create user request failed with error: \(error.debugDescription)"
            let responseType = OSNetworkingUtils.getResponseStatusType(error.code)
            if responseType == .unauthorized, self.auth.handleUnauthorized(request) {
                OneSignalLog.onesignalLog(.LL_INFO, message: message)
                // The request is held for a new token, so this answer is the awaited login's only one.
                request.completeLogin(.failure(self.loginError(from: error)))
                // Held rather than paused: `updateUserJwt` resumes work by flushing, which a paused Repo drops.
                // Ordering does not need the pause — every Request for this user waits on an `onesignal_id`.
                OneSignalLog.onesignalLog(.LL_DEBUG, message: "OSUserExecutor holding \(request) for a new token")
                // A replacement token supplied while this was in flight has already released what it could;
                // re-enter so that token is used now rather than waiting on another wake.
                self.executePendingRequests()
            } else if request.mergedOnesignalId != nil, self.serverRefusedMerge(error, responseType: responseType) {
                OneSignalLog.onesignalLog(.LL_INFO, message: "\(message). Retrying without the anonymous onesignal_id")
                request.abandonMerge()
                self.dispatchQueue.async {
                    request.sentToClient = false
                    self._executePendingRequests()
                }
            } else if request.profileLogin, responseType != .retryable {
                OneSignalLog.onesignalLog(.LL_ERROR, message: message)
                self.failComposite(request, error: error)
            } else if responseType != .retryable {
                OneSignalLog.onesignalLog(.LL_ERROR, message: message)
                // A failed create user request would leave the SDK in a bad state
                // Don't remove the request from cache and pause the operation repo
                // We will retry this request on a new session. Stays marked as sent until then, so other
                // flushes in this run skip it.
                OneSignalUserManagerImpl.sharedInstance.operationRepo.paused = true
                self.dispatchQueue.async {
                    if self.sessionCount != sentInSession {
                        // A session started while this was in flight, so this is that session's retry.
                        request.sentToClient = false
                        self._executePendingRequests()
                    } else {
                        self.rejectedCreateUsers.append(request)
                        // A logout or login while this was in flight stopped on it; re-enter so it is dropped.
                        self._executePendingRequests()
                    }
                }
            } else {
                OneSignalLog.onesignalLog(.LL_INFO, message: message)
                self.retryLater(request, error: error)
            }
        }
    }

    /// Only the anonymous id can be why Create User failed: a 404 means the server no longer has that user, and a
    /// 409 that names `onesignal_id` means another user already owns it. Any other 4xx is the payload, so a second
    /// request would fail the same way. A 409 with no readable detail is given the benefit of the doubt.
    func serverRefusedMerge(_ error: OneSignalClientError, responseType: OSResponseStatusType) -> Bool {
        switch responseType {
        case .missing:
            return true
        case .conflict:
            let details = OneSignalError.fromBackendResponse(httpStatus: error.code, response: error.response).details
                .filter { $0.backendCode != nil || !conflictingAliases(of: $0).isEmpty }
            return details.isEmpty || details.contains { conflictingAliases(of: $0)[OS_ONESIGNAL_ID] != nil }
        default:
            return false
        }
    }

    private func conflictingAliases(of detail: OneSignalErrorDetail) -> [String: Any] {
        return detail.meta?["conflicting_aliases"] as? [String: Any] ?? [:]
    }

    private func loginError(from error: OneSignalClientError) -> OneSignalError {
        return OneSignalError.fromBackendResponse(httpStatus: error.code, response: error.response, fallbackMessage: error.message)
    }

    /**
     A composite login the server rejected for good, such as a 409 on an alias another user owns. Retrying
     would fail forever, so it is dropped rather than held for the next session, and the user it was
     creating goes back to anonymous instead of staying half-logged-in under an `external_id` the server
     never accepted.
     */
    private func failComposite(_ request: OSRequestCreateUser, error: OneSignalClientError) {
        removeFromQueue(request)
        request.completeLogin(.failure(loginError(from: error)))
        OneSignalUserManagerImpl.sharedInstance.recoverFromFailedLogin(of: request.identityModel)
        executePendingRequests()
    }

    /// The receipt for one login. Subscription IDs are matched by the address that was sent, and there is no
    /// fallback to "the first subscription of that type": a user with several emails would be handed an
    /// arbitrary one as though it were the one just added.
    func loginResult(for request: OSRequestCreateUser, response: [AnyHashable: Any]) -> OneSignalLoginResult {
        let identity = parseIdentityObjectResponse(response)
        guard let onesignalId = identity?[OS_ONESIGNAL_ID] ?? request.identityModel.onesignalId,
              let externalId = request.identityModel.externalId ?? identity?[OS_EXTERNAL_ID] else {
            return .failure(.unknown, "Login response did not carry the OneSignal ID.")
        }
        let subscriptions = parseSubscriptionObjectResponse(response) ?? []
        return .success(OneSignalLoginData(
            onesignalId: onesignalId,
            externalId: externalId,
            emailSubscriptionId: subscriptionId(in: subscriptions, type: .email, address: request.profileEmail),
            smsSubscriptionId: subscriptionId(in: subscriptions, type: .sms, address: request.profileSms)
        ))
    }

    private func subscriptionId(in subscriptions: [[String: Any]], type: OSSubscriptionType, address: String?) -> String? {
        guard let address, !address.isEmpty else {
            return nil
        }
        let isCaseInsensitive = type == .email
        return subscriptions.first { subscription in
            guard subscription["type"] as? String == type.rawValue, let token = subscription["token"] as? String else {
                return false
            }
            return isCaseInsensitive ? token.caseInsensitiveCompare(address) == .orderedSame : token == address
        }?["id"] as? String
    }

    func fetchIdentityBySubscription(_ user: OSUserInternal) {
        let request = OSRequestFetchIdentityBySubscription(identityModel: user.identityModel, pushSubscriptionModel: user.pushSubscriptionModel)

        appendToQueue(request)
        executePendingRequests()
    }

    /**
     For migrating legacy players from 3.x to 5.x. This request will fetch the identity object for a subscription ID, and we will use the returned onesignalId to fetch and hydrate the local user.
     */
    func executeFetchIdentityBySubscriptionRequest(_ request: OSRequestFetchIdentityBySubscription) {
        guard !request.sentToClient, !retryBackoff.isWaiting(request) else {
            return
        }

        // newRecordsState is unused for this request
        guard request.prepareForExecution(newRecordsState: newRecordsState, auth: auth) else {
            executePendingRequests(withDelay: true)
            return
        }

        request.sentToClient = true

        OneSignalCoreImpl.sharedClient().execute(request) { response in
            if let identityObject = self.parseIdentityObjectResponse(response),
               let onesignalId = identityObject[OS_ONESIGNAL_ID] {
                request.identityModel.hydrate(identityObject)
                OSUserStateSnapshot.fireUserStateChangedIfCurrent(request.identityModel)
                // Must follow the hydrate; see `dropIdentifyUsersThatCanNeverPrepare`.
                self.removeFromQueue(request)

                // Fetch this user's data if it is the current user
                guard OneSignalUserManagerImpl.sharedInstance.currentUser(matching: request.identityModel.modelId) != nil
                else {
                    self.executePendingRequests()
                    return
                }

                self.fetchUser(aliasLabel: OS_ONESIGNAL_ID, aliasId: onesignalId, identityModel: request.identityModel)
            } else {
                self.removeFromQueue(request)
            }
        } onFailure: { error in
            let message = "OSUserExecutor executeFetchIdentityBySubscriptionRequest failed with error: \(error.debugDescription)"
            let responseType = OSNetworkingUtils.getResponseStatusType(error.code)
            if responseType != .retryable {
                OneSignalLog.onesignalLog(.LL_WARN, message: message)
                // Fail, no retry, remove the subscription_id but keep the same push subscription model
                OneSignalUserManagerImpl.sharedInstance.pushSubscriptionModel?.subscriptionId = nil
                self.removeFromQueue(request)
            } else {
                OneSignalLog.onesignalLog(.LL_INFO, message: message)
                self.retryLater(request, error: error)
            }
            self.executePendingRequests()
        }
    }

    func identifyUser(externalId: String, identityModelToIdentify: OSIdentityModel, identityModelToUpdate: OSIdentityModel) {
        let request = OSRequestIdentifyUser(
            aliasLabel: OS_EXTERNAL_ID,
            aliasId: externalId,
            identityModelToIdentify: identityModelToIdentify,
            identityModelToUpdate: identityModelToUpdate
        )

        appendToQueue(request)

        executePendingRequests()
    }

    func executeIdentifyUserRequest(_ request: OSRequestIdentifyUser) {
        guard !request.sentToClient, !retryBackoff.isWaiting(request) else {
            return
        }

        guard request.prepareForExecution(newRecordsState: newRecordsState, auth: auth) else {
            executePendingRequests(withDelay: true)
            return
        }

        request.sentToClient = true

        OneSignalCoreImpl.sharedClient().execute(request) { _ in
            guard let onesignalId = request.identityModelToIdentify.onesignalId else {
                OneSignalLog.onesignalLog(.LL_ERROR, message: "executeIdentifyUserRequest succeeded but is now missing OneSignal ID!")
                self.removeFromQueue(request)
                self.executePendingRequests()
                return
            }

            // Need to hydrate the identity model for current user or past user with pending requests
            let aliases = [
                OS_ONESIGNAL_ID: onesignalId,
                request.aliasLabel: request.aliasId
            ]
            request.identityModelToUpdate.hydrate(aliases)
            OSUserStateSnapshot.fireUserStateChangedIfCurrent(request.identityModelToUpdate)
            // Must follow the hydrate; see `dropIdentifyUsersThatCanNeverPrepare`.
            self.removeFromQueue(request)

            // the anonymous user has been identified, still need to Fetch User as we cleared local data
            if OneSignalUserManagerImpl.sharedInstance.currentUser(matching: request.identityModelToUpdate.modelId) != nil {
                // Add onesignal ID to new records because an immediate fetch may not return the newly-applied external ID
                self.newRecordsState.add(onesignalId, true)
                self.fetchUser(aliasLabel: OS_ONESIGNAL_ID, aliasId: onesignalId, identityModel: request.identityModelToUpdate)
            } else {
                self.executePendingRequests()
            }
        } onFailure: { error in
            let responseType = OSNetworkingUtils.getResponseStatusType(error.code)
            if responseType == .conflict {
                // Returns 409 if any provided (label, id) pair exists on another User, so the SDK will switch to this user.
                OneSignalLog.onesignalLog(.LL_DEBUG, message: "executeIdentifyUserRequest returned error code user-2. Now handling user-2 error response... switch to this user.")

                self.removeFromQueue(request)

                if let userInstance = OneSignalUserManagerImpl.sharedInstance.currentUser(matching: request.identityModelToUpdate.modelId) {
                    // Generate a Create User request, if it's still the current user
                    self.createUser(userInstance)
                } else {
                    // This will hydrate the OneSignal ID for any pending requests
                    self.createUser(aliasLabel: request.aliasLabel, aliasId: request.aliasId, identityModel: request.identityModelToUpdate)
                }
            } else if responseType == .invalid || responseType == .unauthorized {
                // Failed, no retry
                self.removeFromQueue(request)
                self.executePendingRequests()
            } else if responseType == .missing {
                self.removeFromQueue(request)
                self.executePendingRequests()
                // Logout only if this request's user is still current, so a concurrent login can't log out the wrong user.
                guard OneSignalUserManagerImpl.sharedInstance.currentUser(matching: request.identityModelToUpdate.modelId) != nil
                else {
                    return
                }
                // The subscription has been deleted along with the user, so remove the subscription_id but keep the same push subscription model
                OneSignalUserManagerImpl.sharedInstance.pushSubscriptionModel?.subscriptionId = nil
                OneSignalUserManagerImpl.sharedInstance._logout()
            } else if responseType == .retryable {
                self.retryLater(request, error: error)
            }
        }
    }

    func fetchUser(aliasLabel: String, aliasId: String, identityModel: OSIdentityModel, onNewSession: Bool = false) {
        let request = OSRequestFetchUser(identityModel: identityModel, aliasLabel: aliasLabel, aliasId: aliasId, onNewSession: onNewSession)

        appendToQueue(request)

        // User fetch will always be called after a delay unless it is to refresh the user state on a new session
        executePendingRequests(withDelay: !onNewSession)
    }

    func executeFetchUserRequest(_ request: OSRequestFetchUser) {
        guard !request.sentToClient, !retryBackoff.isWaiting(request) else {
            return
        }

        guard request.prepareForExecution(newRecordsState: newRecordsState, auth: auth) else {
            executePendingRequests(withDelay: true)
            return
        }

        request.sentToClient = true

        OneSignalCoreImpl.sharedClient().execute(request) { response in
            self.removeFromQueue(request)

            // A fetch for a user that is no longer current is stale. A login can land while this
            // response is in flight, so the clear must apply to the user the response is for.
            if let user = OneSignalUserManagerImpl.sharedInstance.currentUser(matching: request.identityModel.modelId),
               let response = response {
                // Clear local data in preparation for hydration
                OneSignalUserManagerImpl.sharedInstance.clearUserData(user)
                self.parseFetchUserResponse(response: response, identityModel: request.identityModel, originalPushToken: OneSignalUserManagerImpl.sharedInstance.pushSubscriptionImpl.token)

                // If this is a on-new-session's fetch user call, check that the subscription still exists.
                // A user with no subscriptions has no "subscriptions" key at all, so an absent key means none.
                if request.onNewSession,
                   let subId = OneSignalUserManagerImpl.sharedInstance.pushSubscriptionModel?.subscriptionId {
                    let subscriptionObjects = self.parseSubscriptionObjectResponse(response) ?? []
                    let subscriptionExists = subscriptionObjects.contains { $0["id"] as? String == subId }

                    if !subscriptionExists {
                        // This subscription probably has been deleted
                        OneSignalLog.onesignalLog(.LL_WARN, message: "OSUserExecutor.executeFetchUserRequest found this device's push subscription gone, now send the push subscription to server.")
                        OneSignalUserManagerImpl.sharedInstance.pushSubscriptionModel?.subscriptionId = nil
                        OneSignalUserManagerImpl.sharedInstance.createPushSubscriptionRequest()
                    }
                }
            }
            self.executePendingRequests()
        } onFailure: { error in
            let message = "OSUserExecutor executeFetchUserRequest failed with error: \(error.debugDescription)"
            let responseType = OSNetworkingUtils.getResponseStatusType(error.code)
            if responseType == .missing {
                self.removeFromQueue(request)
                // Logout only if this request's user is still current, so a concurrent login can't log out the wrong user.
                guard OneSignalUserManagerImpl.sharedInstance.currentUser(matching: request.identityModel.modelId) != nil
                else {
                    OneSignalLog.onesignalLog(.LL_INFO, message: message)
                    return
                }
                OneSignalLog.onesignalLog(.LL_WARN, message: message)
                // The subscription has been deleted along with the user, so remove the subscription_id but keep the same push subscription model
                OneSignalUserManagerImpl.sharedInstance.pushSubscriptionModel?.subscriptionId = nil
                OneSignalUserManagerImpl.sharedInstance._logout()
            } else if responseType == .unauthorized, self.auth.handleUnauthorized(request) {
                OneSignalLog.onesignalLog(.LL_INFO, message: message)
                OneSignalLog.onesignalLog(.LL_DEBUG, message: "OSUserExecutor holding \(request) for a new token")
            } else if responseType != .retryable {
                OneSignalLog.onesignalLog(.LL_WARN, message: message)
                // If the error is not retryable, remove from cache and queue
                self.removeFromQueue(request)
            } else {
                OneSignalLog.onesignalLog(.LL_INFO, message: message)
                self.retryLater(request, error: error)
            }
            self.executePendingRequests()
        }
    }
}

// MARK: - Parsing
extension OSUserExecutor {
    /**
     Used to parse Create User and Fetch User responses. The `originalPushToken` is the push token when the request was created, which may be different from the push token currently in the SDK. For example, when the request was created, there may be no push token yet, but soon after, the SDK receives a push token. This is used to determine whether or not to hydrate the push subscription.
     */
    func parseFetchUserResponse(response: [AnyHashable: Any], identityModel: OSIdentityModel, originalPushToken: String?, addNewRecords: Bool = false) {

        // If this was a create user, it hydrates the onesignal_id of the request's identityModel
        // The model in the store may be different, and it may be waiting on the onesignal_id of this previous model
        // Only a current user is reported to the app; a parked Create User can complete after a switch.
        if let identityObject = parseIdentityObjectResponse(response) {
            identityModel.hydrate(identityObject)
            OSUserStateSnapshot.fireUserStateChangedIfCurrent(identityModel)
            if addNewRecords, let onesignalId = identityObject[OS_ONESIGNAL_ID] {
                newRecordsState.add(onesignalId)
            }
        }

        hydratePushSubscription(response: response, originalPushToken: originalPushToken, addNewRecords: addNewRecords)

        // Hydrate onto the user this response is for
        // If user has changed, don't hydrate, except for push subscription above
        guard let user = OneSignalUserManagerImpl.sharedInstance.currentUser(matching: identityModel.modelId) else {
            return
        }

        if let propertiesObject = parsePropertiesObjectResponse(response) {
            user.propertiesModel.hydrate(propertiesObject)
        }

        // Now parse email and sms subscriptions
        if let subscriptionObject = parseSubscriptionObjectResponse(response) {
            let models = OneSignalUserManagerImpl.sharedInstance.subscriptionModelStore.getModels()
            for subModel in subscriptionObject {
                if let address = subModel["token"] as? String,
                   let rawType = subModel["type"] as? String,
                   rawType != "iOSPush",
                   let type = OSSubscriptionType(rawValue: rawType)
                {
                    if let model = models[address] {
                        // This subscription exists in the store, hydrate
                        model.hydrate(subModel)

                    } else {
                        // This subscription does not exist in the store, add
                        OneSignalUserManagerImpl.sharedInstance.subscriptionModelStore.add(id: address, model: OSSubscriptionModel(
                            type: type,
                            address: address,
                            subscriptionId: subModel["id"] as? String,
                            reachable: true,
                            isDisabled: false,
                            changeNotifier: OSEventProducer()), hydrating: true
                        )
                    }
                }
            }
        }
    }

    /// Hydrates the push subscription from a fetch or create response: the whole object before a
    /// subscription ID exists, only the server's remote disable state once one does.
    // TODO: Determine how to hydrate the push subscription, which is still faulty.
    // Hydrate by token if sub_id exists?
    // Problem: a user can have multiple iOS push subscription, and perhaps missing token
    // Ideally we only get push subscription for this device in the response, not others
    private func hydratePushSubscription(response: [AnyHashable: Any], originalPushToken: String?, addNewRecords: Bool) {
        guard let subscriptionObject = parseSubscriptionObjectResponse(response) else {
            return
        }
        // The response's subscription ID is recorded as a new record even when the model is absent.
        let pushSubscriptionModel = OneSignalUserManagerImpl.sharedInstance.pushSubscriptionModel

        // Hydrate the push subscription if we don't already have a subscription ID AND token matches the original request
        guard let subscriptionId = pushSubscriptionModel?.subscriptionId else {
            for subModel in subscriptionObject {
                if subModel["type"] as? String == "iOSPush",
                   // response may have "" token or no token
                   areTokensEqual(tokenA: originalPushToken, tokenB: subModel["token"] as? String)
                {
                    pushSubscriptionModel?.hydrate(subModel)
                    if addNewRecords, let subId = subModel["id"] as? String {
                        newRecordsState.add(subId)
                    }
                    break
                }
            }
            return
        }

        // Only the remote disable state hydrates onto an existing push subscription; the device
        // owns the rest. Skipping it lets the next subscription payload re-enable a suppressed device.
        for subModel in subscriptionObject where subModel["id"] as? String == subscriptionId {
            pushSubscriptionModel?.hydrateRemoteDisableState(from: subModel)
            break
        }
    }

    /**
     Returns if 2 tokens are equal. This is needed as a nil token is equal to the empty string "".
     */
    func areTokensEqual(tokenA: String?, tokenB: String?) -> Bool {
        // They are both strings or both nil
        if tokenA == tokenB {
            return true
        }
        // One is nil and the other is ""
        if (tokenA == nil && tokenB == "") || (tokenA == "" && tokenB == nil) {
            return true
        }
        return false
    }

    func parseSubscriptionObjectResponse(_ response: [AnyHashable: Any]?) -> [[String: Any]]? {
        return response?["subscriptions"] as? [[String: Any]]
    }

    func parsePropertiesObjectResponse(_ response: [AnyHashable: Any]?) -> [String: Any]? {
        return response?["properties"] as? [String: Any]
    }

    func parseIdentityObjectResponse(_ response: [AnyHashable: Any]?) -> [String: String]? {
        return response?["identity"] as? [String: String]
    }
}
