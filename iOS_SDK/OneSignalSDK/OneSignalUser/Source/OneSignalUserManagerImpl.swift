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

import OneSignalCore
import OneSignalOSCore
import OneSignalNotifications

/**
 Public-facing API to access the User Manager.
 */
@objc protocol OneSignalUserManager {
    // swiftlint:disable identifier_name
    var User: OSUser { get }
    func login(externalId: String, token: String?)
    func logout()
    func updateUserJwt(externalId: String, token: String)
    // Location
    func setLocation(latitude: Float, longitude: Float)
    // Purchase Tracking
    func sendPurchases(_ purchases: [[String: AnyObject]])
}

/**
 This is the user interface exposed to the public.
 */
@objc public protocol OSUser {
    var pushSubscription: OSPushSubscription { get }
    var onesignalId: String? { get }
    var externalId: String? { get }
    /**
     Add an observer to the user state, allowing the provider to be notified when the user state has changed. 
     Important: When using the observer to retrieve the `onesignalId`, check the `externalId` as well to confirm the values are associated with the expected user.
     */
    func addObserver(_ observer: OSUserStateObserver)
    func removeObserver(_ observer: OSUserStateObserver)
    // Aliases
    func addAlias(label: String, id: String)
    func addAliases(_ aliases: [String: String])
    func removeAlias(_ label: String)
    func removeAliases(_ labels: [String])
    // Tags
    func addTag(key: String, value: String)
    func addTags(_ tags: [String: String])
    func removeTag(_ tag: String)
    func removeTags(_ tags: [String])
    func getTags() -> [String: String]
    // Email
    func addEmail(_ email: String)
    func removeEmail(_ email: String)
    // SMS
    func addSms(_ number: String)
    func removeSms(_ number: String)
    /**
     Sets the language for this user.

     See [Supported Languages](https://documentation.onesignal.com/docs/en/multi-language-messaging#supported-languages).

     - Parameter language: A supported language code, or an empty string to use the device default.
     */
    func setLanguage(_ language: String)
    // Events
    /**
     Track an event performed by the current user.
     - Parameters:
        - name: Name of the event, e.g., 'Started Free Trial'
        - properties: Optional properties specific to the event. For example, an event with the name 'Started Free Trial' might have properties like promo code used or expiration date.
     */
    func trackEvent(name: String, properties: [String: Any]?)
    // ^ TODO: After alpha feedback, confirm value type for properties dict
}

/**
 This is the push subscription interface exposed to the public.
 */
@objc public protocol OSPushSubscription {
    var id: String? { get }
    var token: String? { get }
    /// The user's preference combined with OS permission. This is false while the app owner has the
    /// subscription disabled remotely, from the dashboard or the REST API; `optIn()` clears that
    /// suppression.
    var optedIn: Bool { get }

    func optIn()
    func optOut()
    func addObserver(_ observer: OSPushSubscriptionObserver)
    func removeObserver(_ observer: OSPushSubscriptionObserver)
}

@objc
public class OneSignalUserManagerImpl: NSObject, OneSignalUserManager {
    @objc public static let sharedInstance = OneSignalUserManagerImpl()

    /**
     Convenience accessor. We access the push subscription model via the model store instead of via`user.pushSubscriptionModel`.
     If privacy consent is set in a wrong order, we may have sent requests, but hydrate on a mock user.
     However, we want to set tokens and subscription ID on the actual push subscription model.
     */
    var pushSubscriptionModel: OSSubscriptionModel? {
        return pushSubscriptionModelStore.getModel(key: OS_PUSH_SUBSCRIPTION_MODEL_KEY)
    }

    @objc public var pushSubscriptionId: String? {
        return _user?.pushSubscriptionModel.subscriptionId
    }

    @objc public var language: String? {
        return _user?.propertiesModel.language ?? OSLanguageProviderDevice().language
    }

    @objc public let pushSubscriptionImpl: OSPushSubscriptionImpl

    var identityModelRepo = OSIdentityModelRepo()

    let newRecordsState = OSNewRecordsState()

    // Hydrated before this class is started, jwtConfig by remote params and featureManager by
    // OSFeatureFlagsRefreshService, so a fresh instance here would read none of it.
    let featureManager = OSFeatureManager.shared
    let jwtConfig = OSUserJwtConfig.shared
    let identityVerificationService: OSIdentityVerificationService

    private let startQueue = DispatchQueue(label: "com.onesignal.user.start")
    var hasCalledStart = false

    var user: OSUserInternal {
        guard !OneSignalConfig.shouldAwaitAppIdAndLogMissingPrivacyConsent(forMethod: nil) else {
            return _mockUser
        }
        start()
        if let user = _user {
            return user
        }

        // There is no user instance, initialize a "guest user"
        return createNewUser(externalId: nil, token: nil)
    }

    /// Guards `_user`. Held only across a single read or write; holding it while callers mutate
    /// models would re-enter the model stores and operation repo, and could deadlock.
    private let userLock = NSLock()

    private var _userStorage: OSUserInternal?

    var _user: OSUserInternal? {
        get { userLock.withLock { _userStorage } }
        set { userLock.withLock { _userStorage = newValue } }
    }

    // This is a user instance to operate on when there is no app_id and/or privacy consent yet, effectively no-op.
    // The models are not added to any model stores.
    private let _mockUser = OSUserInternalImpl(
        identityModel: OSIdentityModel(aliases: nil, changeNotifier: OSEventProducer()),
        propertiesModel: OSPropertiesModel(changeNotifier: OSEventProducer()),
        pushSubscriptionModel: OSSubscriptionModel(type: .push, address: nil, subscriptionId: nil, reachable: false, isDisabled: true, changeNotifier: OSEventProducer()))

    // User State Observer
    private var _userStateChangesObserver: OSObservable<OSUserStateObserver, OSUserChangedState>?
    var userStateChangesObserver: OSObservable<OSUserStateObserver, OSUserChangedState> {
        if let observer = _userStateChangesObserver {
            return observer
        }
        let userStateChangesObserver = OSObservable<OSUserStateObserver, OSUserChangedState>(change: #selector(OSUserStateObserver.onUserStateDidChange(state:)))
        _userStateChangesObserver = userStateChangesObserver

        return userStateChangesObserver
    }

    // The app's JWT listeners. Built in `init` rather than lazily: the ask path reaches them from the
    // executor queues while the app registers from its own thread, and a lazy getter with no lock could
    // build two and discard the one holding the app's listener.
    let userJwtInvalidatedListeners: OSUserJwtInvalidatedListeners

    // Model Stores
    let identityModelStore = OSModelStore<OSIdentityModel>(changeSubscription: OSEventProducer(), storeKey: OS_IDENTITY_MODEL_STORE_KEY).registerAsUserObserver()
    let propertiesModelStore = OSModelStore<OSPropertiesModel>(changeSubscription: OSEventProducer(), storeKey: OS_PROPERTIES_MODEL_STORE_KEY).registerAsUserObserver()
    // Holds email and sms subscription models
    let subscriptionModelStore = OSModelStore<OSSubscriptionModel>(changeSubscription: OSEventProducer(), storeKey: OS_SUBSCRIPTION_MODEL_STORE_KEY).registerAsUserObserver()
    // Holds a single push subscription model
    let pushSubscriptionModelStore = OSModelStore<OSSubscriptionModel>(changeSubscription: OSEventProducer(), storeKey: OS_PUSH_SUBSCRIPTION_MODEL_STORE_KEY)

    // These must be initialized in init()
    let userJwtRepo: OSUserJwtRepo
    let requestAuth: OSRequestAuthorizing
    let operationRepo: OSOperationRepo
    let identityModelStoreListener: OSIdentityModelStoreListener
    let propertiesModelStoreListener: OSPropertiesModelStoreListener
    let subscriptionModelStoreListener: OSSubscriptionModelStoreListener
    let pushSubscriptionModelStoreListener: OSSubscriptionModelStoreListener
    let retryBackoff = OSRequestRetryBackoff()
    let retryTrigger = OSOperationRetryTrigger()

    // Executors must be initialize after sharedInstance is initialized
    var userExecutor: OSUserExecutor?
    var propertyExecutor: OSPropertyOperationExecutor?
    var identityExecutor: OSIdentityOperationExecutor?
    var subscriptionExecutor: OSSubscriptionOperationExecutor?
    var customEventsExecutor: OSCustomEventsExecutor?
    var sessionExecutor: OSSessionOperationExecutor?

    private override init() {
        let identityVerificationService = OSIdentityVerificationService(featureManager: featureManager, jwtConfig: jwtConfig)
        let operationRepo = OSOperationRepo(identityVerificationService: identityVerificationService)
        let userJwtInvalidatedListeners = OSUserJwtInvalidatedListeners()
        // Captures the listeners, not self, so the closure is safe to build before init completes.
        let userJwtRepo = OSUserJwtRepo(identityModelRepo: identityModelRepo) { externalId in
            userJwtInvalidatedListeners.notify(externalId: externalId)
        }
        self.identityVerificationService = identityVerificationService
        self.userJwtInvalidatedListeners = userJwtInvalidatedListeners
        self.userJwtRepo = userJwtRepo
        self.requestAuth = OSRequestAuth(identityVerificationService: identityVerificationService, jwt: userJwtRepo)
        self.operationRepo = operationRepo
        self.identityModelStoreListener = OSIdentityModelStoreListener(store: identityModelStore, operationRepo: operationRepo)
        self.propertiesModelStoreListener = OSPropertiesModelStoreListener(store: propertiesModelStore, operationRepo: operationRepo)
        self.subscriptionModelStoreListener = OSSubscriptionModelStoreListener(store: subscriptionModelStore, operationRepo: operationRepo)
        self.pushSubscriptionModelStoreListener = OSSubscriptionModelStoreListener(store: pushSubscriptionModelStore, operationRepo: operationRepo)
        self.pushSubscriptionImpl = OSPushSubscriptionImpl(pushSubscriptionModelStore: pushSubscriptionModelStore)
        super.init()
        retryTrigger.onRetry = { [weak self] in
            self?.retryNow()
        }
    }

    @objc
    public func start() {
        guard !OneSignalConfig.shouldAwaitAppIdAndLogMissingPrivacyConsent(forMethod: nil) else {
            return
        }

        // Use a serial queue to make the start process atomic
        startQueue.sync {
            guard !hasCalledStart else {
                return
            }

            OneSignalLog.onesignalLog(.LL_VERBOSE, message: "OneSignalUserManager calling start")
            removeIdentityVerificationBetaCaches()

            // The model stores load their in-memory `models` dict once in their initializer.
            // If the singleton was first touched while protected data was unavailable (iOS app
            // prewarm), that read returned nil and the dicts are empty. The gate above ensures
            // `start()` only proceeds when protected data is available, but the stores need to
            // be refreshed here so Path 1's cache check can see what's on disk.
            identityModelStore.refresh()
            propertiesModelStore.refresh()
            subscriptionModelStore.refresh()
            pushSubscriptionModelStore.refresh()
            // Same prewarm gap as the stores: init may have read UserDefaults while it was locked.
            jwtConfig.refreshIfUnknown()
            operationRepo.refreshIfEmpty()

            OSNotificationsManager.delegate = self

            var hasCachedUser = false

            // Path 1. Load user from cache, if any
            // Corrupted state if any of these models exist without the others
            if let identityModel = identityModelStore.getModels()[OS_IDENTITY_MODEL_KEY],
               let propertiesModel = propertiesModelStore.getModels()[OS_PROPERTIES_MODEL_KEY],
               let pushSubscription = pushSubscriptionModelStore.getModels()[OS_PUSH_SUBSCRIPTION_MODEL_KEY] {
                hasCachedUser = true
                _user = OSUserInternalImpl(identityModel: identityModel, propertiesModel: propertiesModel, pushSubscriptionModel: pushSubscription)
                addIdentityModelToRepo(identityModel)
                OneSignalLog.onesignalLog(.LL_VERBOSE, message: "OneSignalUserManager.start called, loaded the user from cache.")

                // Backfill the mirror so SDK upgraders to v5.5.2 populate it on first normal launch.
                if let subId = pushSubscription.subscriptionId, !subId.isEmpty {
                    OSResilientStorage.setString(subId, forKey: OSResilientStorage.keySubscriptionId)
                }
            }

            // TODO: Update the push sub model with any new state from NotificationsManager

            /*
             Clears an internal disable that Identity Verification no longer needs: either the app turned
             the requirement off while logged out, or `logout` guessed on while it was still unknown.
             `login` is otherwise the only clear, and would leave the subscription silenced until the next
             one. Sends an update, unlike the login path: nothing else will tell the server.

             Registered before the User executor's handler so anything it sends on this hydration already
             carries the restored subscription — a Create User response hydrates `enabled` back onto the
             app's own opt-in, which would make the silencing permanent.
             */
            identityVerificationService.addOnJwtConfigHydratedHandler(for: .userManager) { [weak self] requirement in
                // Tells work that does not travel through the Repo, such as the in-app message fetch,
                // that how to address a user-scoped call is now decided.
                NotificationCenter.default.post(name: Notification.Name(OS_ON_JWT_CONFIG_HYDRATED), object: nil)
                guard requirement == .off else {
                    return
                }
                self?.pushSubscriptionModelStore.getModel(key: OS_PUSH_SUBSCRIPTION_MODEL_KEY)?._isDisabledInternally = false
            }

            // Before the executors, so a hydrate they cause can fill a session record left by the last process.
            OSSessionService.shared.setUserProvider(self)

            // Setup the executors
            // The OSUserExecutor has to run first, before other executors
            self.userExecutor = OSUserExecutor(
                newRecordsState: newRecordsState,
                identityVerificationService: identityVerificationService,
                auth: requestAuth,
                retryBackoff: retryBackoff
            )
            operationRepo.onEveryPoll { [weak self] in
                self?.userExecutor?.retryIfDue()
            }

            // Cannot initialize these executors in `init` as they reference the sharedInstance
            let propertyExecutor = OSPropertyOperationExecutor(newRecordsState: newRecordsState, auth: requestAuth, retryBackoff: retryBackoff)
            let identityExecutor = OSIdentityOperationExecutor(newRecordsState: newRecordsState, auth: requestAuth, retryBackoff: retryBackoff)
            let subscriptionExecutor = OSSubscriptionOperationExecutor(newRecordsState: newRecordsState, auth: requestAuth, retryBackoff: retryBackoff)
            let customEventsExecutor = OSCustomEventsExecutor(newRecordsState: newRecordsState, auth: requestAuth, retryBackoff: retryBackoff)
            let sessionExecutor = OSSessionOperationExecutor(newRecordsState: newRecordsState, auth: requestAuth, retryBackoff: retryBackoff)
            self.propertyExecutor = propertyExecutor
            self.identityExecutor = identityExecutor
            self.subscriptionExecutor = subscriptionExecutor
            self.customEventsExecutor = customEventsExecutor
            self.sessionExecutor = sessionExecutor
            operationRepo.addExecutor(identityExecutor)
            operationRepo.addExecutor(propertyExecutor)
            operationRepo.addExecutor(subscriptionExecutor)
            operationRepo.addExecutor(customEventsExecutor)
            operationRepo.addExecutor(sessionExecutor)

            // After the executors: a cached requirement makes `start()` flush right away, and the
            // Deltas restored at launch can only route once the map above is populated.
            operationRepo.start()

            // Path 2. There is a legacy player to migrate
            if let legacyPlayerId = OneSignalUserDefaults.initShared().getSavedString(forKey: OSUD_LEGACY_PLAYER_ID, defaultValue: nil) {
                OneSignalLog.onesignalLog(.LL_DEBUG, message: "OneSignalUserManager: creating user linked to legacy subscription \(legacyPlayerId)")
                createUserFromLegacyPlayer(legacyPlayerId)
                OneSignalUserDefaults.initShared().saveString(forKey: OSUD_PUSH_SUBSCRIPTION_ID, withValue: legacyPlayerId)
                OSResilientStorage.setString(legacyPlayerId, forKey: OSResilientStorage.keySubscriptionId)
                OneSignalUserDefaults.initStandard().removeValue(forKey: OSUD_LEGACY_PLAYER_ID)
                OneSignalUserDefaults.initShared().removeValue(forKey: OSUD_LEGACY_PLAYER_ID)
            } else {
                // Path 3. Creates an anonymous user if there isn't one in the cache nor a legacy player
                if _user == nil {
                    // There is no user instance, initialize a "guest user"
                    _ = createNewUser(externalId: nil, token: nil)
                }
            }

            // Model store listeners subscribe to their models
            identityModelStoreListener.start()
            propertiesModelStoreListener.start()
            subscriptionModelStoreListener.start()
            pushSubscriptionModelStoreListener.start()
            if hasCachedUser {
                _user?.update()
            }
            hasCalledStart = true
            // Mark this app install as having completed `start()` at least once — see
            // `OSResilientStorage.keyHasPriorSession`. The `snapshot()` below forces the
            // async write queue to drain before returning, so an OS kill in the
            // microsecond window can't lose the sentinel and cause the next prewarm
            // launch to misclassify us as a fresh install.
            OSResilientStorage.setString("1", forKey: OSResilientStorage.keyHasPriorSession)
            _ = OSResilientStorage.snapshot()
        }
    }

    func addIdentityModelToRepo(_ model: OSIdentityModel) {
        self.identityModelRepo.add(model: model)
    }

    func getIdentityModel(_ modelId: String) -> OSIdentityModel? {
        return identityModelRepo.get(modelId: modelId)
    }

    @objc
    public func login(externalId: String, token: String?) {
        guard !OneSignalConfig.shouldAwaitAppIdAndLogMissingPrivacyConsent(forMethod: nil) else {
            return
        }
        start()
        if OSInputGuard.isMissing(externalId, "login: externalId") { return }
        OneSignalLog.onesignalLog(.LL_VERBOSE, message: "OneSignal.User login called with externalId: \(externalId)")

        // Ungated: a subscription internally disabled by a previous logout has to come back even if
        // Identity Verification has since been turned off.
        pushSubscriptionModelStore.getModel(key: OS_PUSH_SUBSCRIPTION_MODEL_KEY)?.clearDisabledInternallyForLogin()

        // Logging into an identified user from an anonymous user
        if let user = _user, user.isAnonymous, canPromoteAnonymousUser {
            identifyUser(externalId: externalId, currentUser: user, token: token)
        } else {
            // Logging into identified -> anon, identified -> identified, or nil -> identified
            _ = createNewUser(externalId: externalId, token: token)
        }

    }

    /**
     Logs in and sends the profile in the same Create User request, then answers with the result of that request.

     Always a Create User and never Identify User, because Identify User cannot carry a profile. When the current
     user is an anonymous one the server already has, its `onesignal_id` goes along so the external ID is attached
     to it as `login(externalId:)` would, and a server that refuses that merge gets the request again without it.

     Nothing changes locally when the call is refused before a request: validation, a missing app ID, or missing
     consent. A request the server rejects for good puts the user back to anonymous.
     */
    @objc
    public func login(
        externalId: String,
        token: String?,
        profile: OneSignalUserProfile?,
        completion: @escaping (OneSignalLoginResult) -> Void
    ) {
        guard !OneSignalConfig.shouldAwaitAppIdAndLogMissingPrivacyConsent(forMethod: "login") else {
            if OneSignalIdentifiers.currentAppId == nil {
                completion(.failure(.notInitialized, "login was called before OneSignal.initialize."))
            } else if let provider = OneSignalConfig.isProtectedDataAvailableProvider, !provider() {
                completion(.failure(.storageLocked, "Device storage is not available yet."))
            } else {
                completion(.failure(.unknown, "Privacy consent has not been granted."))
            }
            return
        }
        start()
        if OSInputGuard.isMissing(externalId, "login: externalId") {
            completion(.failure(.invalidArgument, "externalId is required."))
            return
        }
        let profile = profile ?? OneSignalUserProfile()
        if let problem = profile.validationError() {
            completion(.failure(.invalidArgument, problem))
            return
        }
        OneSignalLog.onesignalLog(.LL_VERBOSE, message: "OneSignal.User login called with externalId: \(externalId) and a profile")
        if !profile.email.isNilOrBlank || !profile.sms.isNilOrBlank, !identityVerificationService.ivBehaviorActive {
            OneSignalLog.onesignalLog(.LL_WARN, message: "login was given an email or SMS number without Identity Verification. An address that already exists transfers to this user, so turn Identity Verification on.")
        }

        pushSubscriptionModelStore.getModel(key: OS_PUSH_SUBSCRIPTION_MODEL_KEY)?.clearDisabledInternallyForLogin()

        if let user = _user, user.identityModel.externalId == externalId {
            loginAgain(user: user, externalId: externalId, token: token, profile: profile, completion: completion)
            return
        }

        // The anonymous user is merged only when the server has it and nothing needs a signature.
        var mergeOnesignalId: String?
        if let user = _user, user.isAnonymous, canPromoteAnonymousUser, let anonymousId = user.identityModel.onesignalId {
            mergeOnesignalId = anonymousId
        }
        _ = createNewUser(externalId: externalId, token: token, profile: profile, mergeOnesignalId: mergeOnesignalId, completion: completion)
    }

    /// Logging into the user who is already current. An empty profile has nothing to send once the OneSignal ID is
    /// known; otherwise the request upserts onto that user.
    private func loginAgain(
        user: OSUserInternal,
        externalId: String,
        token: String?,
        profile: OneSignalUserProfile,
        completion: @escaping (OneSignalLoginResult) -> Void
    ) {
        if let token = token {
            storeJwt(externalId: externalId, token: token)
        }
        if !profile.hasFields, let onesignalId = user.identityModel.onesignalId {
            completion(.success(OneSignalLoginData(onesignalId: onesignalId, externalId: externalId)))
            return
        }
        userExecutor!.createUser(aliasLabel: OS_EXTERNAL_ID, aliasId: externalId, identityModel: user.identityModel, profile: profile, completion: completion)
    }

    /// The server refused a composite login for good. Leaves the user alone if another login already replaced it.
    func recoverFromFailedLogin(of identityModel: OSIdentityModel) {
        guard currentUser(matching: identityModel.modelId) != nil else {
            return
        }
        _logout()
    }

    /**
     Converting a 3.x player to a 5.x user. There is a cached legacy player, so we will create the user based on the legacy player ID.
     */
    private func createUserFromLegacyPlayer(_ playerId: String) {
        // 1. Create the Push Subscription Model
        let pushSubscriptionModel = createDefaultPushSubscription(subscriptionId: playerId)

        // 2. Set the internal user
        let newUser = setNewInternalUser(externalId: nil, pushSubscriptionModel: pushSubscriptionModel)

        // 3. Make the request
        userExecutor!.fetchIdentityBySubscription(newUser)

        // 4. Send any updates to sync the local state
        updateLegacyPlayer(newUser)
    }

    /**
     Migrating a legacy player does not result in a Create User call, but certain local data should be sent manually.
     */
    private func updateLegacyPlayer(_ user: OSUserInternal) {
        if let timezoneId = _user?.propertiesModel.timezoneId {
            updatePropertiesDeltas(property: .timezone_id, value: timezoneId)
        }
    }

    private func createNewUser(
        externalId: String?,
        token: String?,
        profile: OneSignalUserProfile? = nil,
        mergeOnesignalId: String? = nil,
        completion: ((OneSignalLoginResult) -> Void)? = nil
    ) -> OSUserInternal {
        guard !OneSignalConfig.shouldAwaitAppIdAndLogMissingPrivacyConsent(forMethod: nil) else {
            return _mockUser
        }

        // Check if the existing user is the same one being logged in. If so, return.
        if let user = _user {
            guard user.identityModel.externalId != externalId || externalId == nil else {
                OneSignalLog.onesignalLog(.LL_VERBOSE, message: "OneSignalUserManager.createNewUser: not creating new user due to logging into the same user.)")
                // Re-logging in is how an app hands over a replacement token, so take it and let anything
                // held for want of one go out.
                if let externalId = externalId, let token = token {
                    storeJwt(externalId: externalId, token: token)
                }
                return user
            }
        }

        let pushSubscriptionModel = pushSubscriptionModelStore.getModel(key: OS_PUSH_SUBSCRIPTION_MODEL_KEY)

        // prepareForNewUser may be already called by logout, so we don't want to call it again. Also, there should be no need to call this method if there is no user.
        if _user != nil {
            prepareForNewUser()
        }

        let newUser = setNewInternalUser(externalId: externalId, pushSubscriptionModel: pushSubscriptionModel, jwtBearerToken: token)
        if let externalId = externalId {
            storeJwtOrRearmAsk(externalId: externalId, token: token)
        }
        userExecutor!.createUser(newUser, profile: profile, mergeOnesignalId: mergeOnesignalId, completion: completion)
        return newUser
    }

    /**
     The current user in the SDK is an anonymous user, and we are logging in with an externalId.
     
     There are two scenarios addressed:
     1. This externalId already exists on another user. We create a new SDK user and fetch that user's information.
     2. This externalId doesn't exist on any users. We successfully identify the user, but we still create a new SDK user and fetch to update it.
     */
    private func identifyUser(externalId: String, currentUser: OSUserInternal, token: String?) {
        guard !OneSignalConfig.shouldAwaitAppIdAndLogMissingPrivacyConsent(forMethod: nil) else {
            return
        }

        // Get the identity model of the current user
        let identityModelToIdentify = currentUser.identityModel

        // Immediately drop the old user and set a new user in the SDK
        let pushSubscriptionModel = pushSubscriptionModelStore.getModel(key: OS_PUSH_SUBSCRIPTION_MODEL_KEY)
        prepareForNewUser()
        let newUser = setNewInternalUser(externalId: externalId, pushSubscriptionModel: pushSubscriptionModel, jwtBearerToken: token)
        // The token belongs on the model that carries `external_id`: the Fetch User this leads to is signed
        // with it, as is the Create User this becomes if the requirement turns out to be on.
        storeJwtOrRearmAsk(externalId: externalId, token: token)

        // Now proceed to identify the previous user
        userExecutor!.identifyUser(
            externalId: externalId,
            identityModelToIdentify: identityModelToIdentify,
            identityModelToUpdate: newUser.identityModel
        )
    }

    /**
     Act on the instance returned: the current user is read once here, so a concurrent
     `login()`/`logout()` can't land between the check and the use. Its identity and properties
     models are safe to mutate; the shared model stores are not scoped to a user.
     */
    func currentUser(matching modelId: String) -> OSUserInternal? {
        guard let user = _user, user.identityModel.modelId == modelId else {
            return nil
        }
        return user
    }

    /**
     Clears the passed-in user's data in preparation for hydration via a fetch user call.

     Operates on the given user so a concurrent login can't redirect the clear onto a different one.
     */
    func clearUserData(_ user: OSUserInternal) {
        // Identity and property models should still be the same instances, but with data cleared
        user.identityModel.clearData()
        user.propertiesModel.clearData()

        // Subscription model store should be cleared completely
        OneSignalUserManagerImpl.sharedInstance.subscriptionModelStore.clearModelsFromStore()
    }

    /**
     The SDK needs to have a user at all times, so this method will create a new anonymous user. If the current user is already anonymous, calling `logout` results in a no-op.
     */
    @objc
    public func logout() {
        guard !OneSignalConfig.shouldAwaitAppIdAndLogMissingPrivacyConsent(forMethod: "logout") else {
            return
        }
        guard user.identityModel.externalId != nil else {
            OneSignalLog.onesignalLog(.LL_DEBUG, message: "OneSignal.User logout called, but the user is currently anonymous, so not logging out.")
            return
        }
        /*
         The replacement anonymous user is never created on the server under Identity Verification, so two
         things it would otherwise have done have to happen here: stop reporting the push subscription, which
         still carries the logged-out user's subscription ID, and tell observers that nobody is signed in.

         Only the app's own `logout()`. `_logout()` also runs as 404 recovery, where the SDK is replacing a
         user the server no longer has and the subscription should keep reporting.

         While the requirement is still unknown, guess on: the wrong guess over-silences until hydrate-to-off
         restores reporting, and the other guess would keep delivering the logged-out user's pushes. Read
         once so hydration cannot flip the two sides mid-logout.
         */
        let shouldSilenceForLogout = identityVerificationService.requirement != .off

        if shouldSilenceForLogout {
            // Before the switch, so the unsubscribe is stamped with the outgoing user.
            user.pushSubscriptionModel._isDisabledInternally = true
        }

        _logout()

        if shouldSilenceForLogout {
            OSUserStateSnapshot.fireUserStateChanged(newOnesignalId: nil, newExternalId: nil)
        }
    }

    public func _logout() {
        prepareForNewUser()
        _user = nil
        createUserIfNil()
    }
}

// MARK: - User setup helpers

extension OneSignalUserManagerImpl {
    @objc
    public func clearAllModelsFromStores() {
        prepareForNewUser()
    }

    private func createUserIfNil() {
        guard !OneSignalConfig.shouldAwaitAppIdAndLogMissingPrivacyConsent(forMethod: nil) else {
            return
        }
        _ = self.user
    }

    /**
     Notifies observers that the user will be changed. Responses include model stores clearing their User Defaults
     and the operation repo flushing the current (soon to be old) user's operations.
     */
    private func prepareForNewUser() {
        OneSignalLog.onesignalLog(.LL_VERBOSE, message: "OneSignalUserManagerImpl prepareForNewUser called")
        NotificationCenter.default.post(name: Notification.Name(OS_ON_USER_WILL_CHANGE), object: nil)

        // This store MUST be cleared, Identity and Properties do not.
        subscriptionModelStore.clearModelsFromStore()
    }

    /**
     Creates and sets a blank new SDK user with the provided externalId, if any.
     */
    func setNewInternalUser(externalId: String?, pushSubscriptionModel: OSSubscriptionModel?, jwtBearerToken: String? = nil) -> OSUserInternal {
        let aliases: [String: String]?
        if let externalIdToUse = externalId {
            aliases = [OS_EXTERNAL_ID: externalIdToUse]
        } else {
            aliases = nil
        }

        let identityModel = OSIdentityModel(aliases: aliases, changeNotifier: OSEventProducer())
        // Set before `_user` publishes the model: a caller on another queue that reads the current
        // user in between would otherwise find it without a token and ask the app for one.
        if let token = jwtBearerToken, !token.isEmpty, token != OS_JWT_TOKEN_INVALID {
            identityModel.jwtBearerToken = token
        }
        self.identityModelStore.add(id: OS_IDENTITY_MODEL_KEY, model: identityModel, hydrating: false)
        self.addIdentityModelToRepo(identityModel)

        let propertiesModel = OSPropertiesModel(changeNotifier: OSEventProducer())
        self.propertiesModelStore.add(id: OS_PROPERTIES_MODEL_KEY, model: propertiesModel, hydrating: false)

        // TODO: We will have to save subscription_id and push_token to user defaults when we get them

        let pushSubscription = pushSubscriptionModel ?? createDefaultPushSubscription(subscriptionId: nil)

        // Add pushSubscription to store if not present
        if !pushSubscriptionModelStore.getModels().keys.contains(OS_PUSH_SUBSCRIPTION_MODEL_KEY) {
            pushSubscriptionModelStore.add(id: OS_PUSH_SUBSCRIPTION_MODEL_KEY, model: pushSubscription, hydrating: false)
        }

        let newUser = OSUserInternalImpl(identityModel: identityModel, propertiesModel: propertiesModel, pushSubscriptionModel: pushSubscription)
        _user = newUser
        return newUser
    }

    /**
     Creates a default Push Subscription Model using the optionally passed in subscriptionId. An scenario where the subscriptionId will be passed in is when we are converting a legacy player's information from 3.x  into a Push Subscription Model.
     */
    func createDefaultPushSubscription(subscriptionId: String?) -> OSSubscriptionModel {
        let sharedUserDefaults = OneSignalUserDefaults.initShared()
        let reachable = OSNotificationsManager.currentPermissionState.reachable
        let token = sharedUserDefaults.getSavedString(forKey: OSUD_PUSH_TOKEN, defaultValue: nil)
        let subscriptionId = subscriptionId ?? OneSignalIdentifiers.subscriptionId

        return OSSubscriptionModel(type: .push,
                                   address: token,
                                   subscriptionId: subscriptionId,
                                   reachable: reachable,
                                   isDisabled: false,
                                   changeNotifier: OSEventProducer())
    }

    func createPushSubscriptionRequest() {
        // subscriptionExecutor should exist as this should be called after `start()` has been called
        if let subscriptionExecutor = self.subscriptionExecutor,
        let subscriptionModel = pushSubscriptionModel {
            subscriptionExecutor.createPushSubscription(subscriptionModel: subscriptionModel, identityModel: user.identityModel)
        } else {
            OneSignalLog.onesignalLog(.LL_ERROR, message: "OneSignalUserManagerImpl.createPushSubscriptionRequest cannot be executed due to missing subscriptionExecutor.")
        }
    }

    @objc
    public func getTagsInternal() -> [String: String]? {
        guard let user = _user else {
            return nil
        }
        return user.propertiesModel.tags
    }

    @objc
    public func setLocation(latitude: Float, longitude: Float) {
        guard !OneSignalConfig.shouldAwaitAppIdAndLogMissingPrivacyConsent(forMethod: "setLocation") else {
            return
        }
        guard let user = _user else {
            OneSignalLog.onesignalLog(ONE_S_LOG_LEVEL.LL_DEBUG, message: "Failed to set location because User is nil")
            return
        }
        user.setLocation(lat: latitude, long: longitude)
    }

    @objc
    public func sendPurchases(_ purchases: [[String: AnyObject]]) {
        guard !OneSignalConfig.shouldAwaitAppIdAndLogMissingPrivacyConsent(forMethod: "sendPurchases") else {
            return
        }
        updatePropertiesDeltas(property: .purchases, value: purchases)
    }
}

// MARK: - Sessions

extension OneSignalUserManagerImpl {
    /// This method accepts properties updates that not driven by model changes.
    /// It enqueues an OSDelta to the Operation Repo.
    /// 
    /// - Parameter property:Expected inputs are `.session_time"`, `.session_count"`, and `.purchases"`.
    /// May be `.timezone_id` or others if the SDK is sending an update for a legacy player.
    func updatePropertiesDeltas(property: OSPropertiesSupportedProperty, value: Any, flush: Bool = false) {
        guard !OneSignalConfig.shouldAwaitAppIdAndLogMissingPrivacyConsent(forMethod: "updatePropertiesDeltas") else {
            return
        }

        guard let user = _user else {
            return
        }

        // Get the identity and properties model of the current user
        let identityModel = user.identityModel
        let propertiesModel = user.propertiesModel

        let delta = OSDelta(
            name: OS_UPDATE_PROPERTIES_DELTA,
            identityModelId: identityModel.modelId,
            externalId: identityModel.externalId,
            model: propertiesModel,
            property: property.rawValue,
            value: value
        )
        operationRepo.enqueueDelta(delta, flush: flush)
    }

    /// Time processors forward the session time to this method.
    @objc
    public func sendSessionTime(_ sessionTime: NSNumber) {
        guard !OneSignalConfig.shouldAwaitAppIdAndLogMissingPrivacyConsent(forMethod: "sendSessionTime") else {
            return
        }
        updatePropertiesDeltas(property: .session_time, value: sessionTime.intValue)
    }

    /**
     App has been backgrounded. Run background tasks such to flush  the operation repo and hydrating models.
     Need to consider app killed vs app backgrounded and handle gracefully.
     */
    @objc
    public func runBackgroundTasks() {
        operationRepo.addFlushDeltaQueueToDispatchQueue(inBackground: true)
    }
}
extension OneSignalUserManagerImpl: OSUser {
    public var User: OSUser {
        start()
        return self
    }

    public var pushSubscription: OSPushSubscription {
        start()
        return pushSubscriptionImpl
    }

    public var externalId: String? {
        guard !OneSignalConfig.shouldAwaitAppIdAndLogMissingPrivacyConsent(forMethod: "externalId") else {
            return nil
        }
        return _user?.identityModel.externalId
    }

    public var onesignalId: String? {
        guard !OneSignalConfig.shouldAwaitAppIdAndLogMissingPrivacyConsent(forMethod: "onesignalId") else {
            return nil
        }
        return internalOnesignalId
    }

    @_spi(OneSignalInternal)
    public var internalOnesignalId: String? {
        _user?.identityModel.onesignalId
    }

    public func addObserver(_ observer: OSUserStateObserver) {
        // This is a method in the User namespace that doesn't require privacy consent first
        self.userStateChangesObserver.addObserver(observer)
    }

    public func removeObserver(_ observer: OSUserStateObserver) {
        self.userStateChangesObserver.removeObserver(observer)
    }

    public func addAlias(label: String, id: String) {
        guard !OneSignalConfig.shouldAwaitAppIdAndLogMissingPrivacyConsent(forMethod: "addAlias") else {
            return
        }
        if OSInputGuard.isMissing(label, "addAlias: label") || OSInputGuard.isMissing(id, "addAlias: id") { return }
        user.addAliases([label: id])
    }

    public func addAliases(_ aliases: [String: String]) {
        guard !OneSignalConfig.shouldAwaitAppIdAndLogMissingPrivacyConsent(forMethod: "addAliases") else {
            return
        }
        if OSInputGuard.hasMissingEntries(aliases, "addAliases", allowEmptyValue: false) { return }
        user.addAliases(aliases)
    }

    public func removeAlias(_ label: String) {
        guard !OneSignalConfig.shouldAwaitAppIdAndLogMissingPrivacyConsent(forMethod: "removeAlias") else {
            return
        }
        if OSInputGuard.isMissing(label, "removeAlias: label") { return }
        user.removeAliases([label])
    }

    public func removeAliases(_ labels: [String]) {
        guard !OneSignalConfig.shouldAwaitAppIdAndLogMissingPrivacyConsent(forMethod: "removeAliases") else {
            return
        }
        if OSInputGuard.isMissingAny(labels, "removeAliases: label") { return }
        user.removeAliases(labels)
    }

    public func addTag(key: String, value: String) {
        guard !OneSignalConfig.shouldAwaitAppIdAndLogMissingPrivacyConsent(forMethod: "addTag") else {
            return
        }
        if OSInputGuard.isMissing(key, "addTag: key") { return }
        user.addTags([key: value])
    }

    public func addTags(_ tags: [String: String]) {
        guard !OneSignalConfig.shouldAwaitAppIdAndLogMissingPrivacyConsent(forMethod: "addTags") else {
            return
        }
        if OSInputGuard.hasMissingEntries(tags, "addTags", allowEmptyValue: true) { return }
        user.addTags(tags)
    }

    public func removeTag(_ tag: String) {
        guard !OneSignalConfig.shouldAwaitAppIdAndLogMissingPrivacyConsent(forMethod: "removeTag") else {
            return
        }
        if OSInputGuard.isMissing(tag, "removeTag: key") { return }
        user.removeTags([tag])
    }

    public func removeTags(_ tags: [String]) {
        guard !OneSignalConfig.shouldAwaitAppIdAndLogMissingPrivacyConsent(forMethod: "removeTags") else {
            return
        }
        if OSInputGuard.isMissingAny(tags, "removeTags: key") { return }
        user.removeTags(tags)
    }

    public func getTags() -> [String: String] {
        guard !OneSignalConfig.shouldAwaitAppIdAndLogMissingPrivacyConsent(forMethod: "getTags") else {
            return [:]
        }
        return user.propertiesModel.tags
    }

    public func addEmail(_ email: String) {
        guard !OneSignalConfig.shouldAwaitAppIdAndLogMissingPrivacyConsent(forMethod: "addEmail") else {
            return
        }
        if OSInputGuard.isMissing(email, "addEmail: email") { return }
        // Check if is valid email?
        // Check if this email already exists on this User?
        createUserIfNil()
        let model = OSSubscriptionModel(
            type: .email,
            address: email,
            subscriptionId: nil,
            reachable: true,
            isDisabled: false,
            changeNotifier: OSEventProducer()
        )
        self.subscriptionModelStore.add(id: email, model: model, hydrating: false)
    }

    /**
     If this email doesn't already exist on the user, it cannot be removed.
     This will be a no-op and no request will be made.
     Error handling needs to be implemented in the future.
     */
    public func removeEmail(_ email: String) {
        guard !OneSignalConfig.shouldAwaitAppIdAndLogMissingPrivacyConsent(forMethod: "removeEmail") else {
            return
        }
        if OSInputGuard.isMissing(email, "removeEmail: email") { return }
        // Check if is valid email?
        createUserIfNil()
        self.subscriptionModelStore.remove(email)
    }

    public func addSms(_ number: String) {
        guard !OneSignalConfig.shouldAwaitAppIdAndLogMissingPrivacyConsent(forMethod: "addSmsNumber") else {
            return
        }
        if OSInputGuard.isMissing(number, "addSms: smsNumber") { return }
        // Check if is valid SMS?
        // Check if this SMS already exists on this User?
        createUserIfNil()
        let model = OSSubscriptionModel(
            type: .sms,
            address: number,
            subscriptionId: nil,
            reachable: true,
            isDisabled: false,
            changeNotifier: OSEventProducer()
        )
        self.subscriptionModelStore.add(id: number, model: model, hydrating: false)
    }

    /**
     If this email doesn't already exist on the user, it cannot be removed.
     This will be a no-op and no request will be made.
     Error handling needs to be implemented in the future.
     */
    public func removeSms(_ number: String) {
        guard !OneSignalConfig.shouldAwaitAppIdAndLogMissingPrivacyConsent(forMethod: "removeSmsNumber") else {
            return
        }
        if OSInputGuard.isMissing(number, "removeSms: smsNumber") { return }
        // Check if is valid SMS?
        createUserIfNil()
        self.subscriptionModelStore.remove(number)
    }

    /**
     Sets the language for this user.

     See [Supported Languages](https://documentation.onesignal.com/docs/en/multi-language-messaging#supported-languages).

     - Parameter language: A supported language code, or an empty string to use the device default.
     */
    public func setLanguage(_ language: String) {
        guard !OneSignalConfig.shouldAwaitAppIdAndLogMissingPrivacyConsent(forMethod: "setLanguage") else {
            return
        }

        user.setLanguage(language.isEmpty ? OSLanguageProviderDevice().language : language)
    }

    public func trackEvent(name: String, properties: [String: Any]?) {
        guard !OneSignalConfig.shouldAwaitAppIdAndLogMissingPrivacyConsent(forMethod: "trackEvent") else {
            return
        }
        if OSInputGuard.isMissing(name, "trackEvent: name") { return }

        let processedProperties = properties ?? [:]

        // Make sure the properties are serializable as JSON object
        guard JSONSerialization.isValidJSONObject(processedProperties) else {
            OneSignalLog.onesignalLog(.LL_WARN, message: "trackEvent called with invalid properties \(processedProperties), dropping this event.")
            return
        }

        // Get the identity model of the current user
        let identityModel = user.identityModel

        let delta = OSDelta(
            name: OS_CUSTOM_EVENT_DELTA,
            identityModelId: identityModel.modelId,
            externalId: identityModel.externalId,
            model: identityModel,
            property: name,
            value: processedProperties
        )
        operationRepo.enqueueDelta(delta)
    }
}

extension OneSignalUserManagerImpl: OneSignalNotificationsDelegate {
    // While we await app_id and privacy consent, these methods are a no-op
    // Once the UserManager is started in `init`, it calls these to set the state of the pushSubscriptionModel

    public func setNotificationTypes(_ notificationTypes: Int32) {
        guard !OneSignalConfig.shouldAwaitAppIdAndLogMissingPrivacyConsent(forMethod: nil) else {
            return
        }
        user.pushSubscriptionModel.notificationTypes = Int(notificationTypes)
    }

    public func setPushToken(_ pushToken: String) {
        guard !OneSignalConfig.shouldAwaitAppIdAndLogMissingPrivacyConsent(forMethod: nil) else {
            return
        }
        user.pushSubscriptionModel.address = pushToken
    }
}

private extension Optional where Wrapped == String {
    var isNilOrBlank: Bool {
        return self?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
    }
}
