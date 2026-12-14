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

// MARK: - Composite login
extension OneSignalUserManagerImpl {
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
    func loginAgain(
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
}

private extension Optional where Wrapped == String {
    var isNilOrBlank: Bool {
        return self?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
    }
}
