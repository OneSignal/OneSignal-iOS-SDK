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
import OneSignalOSCore

/// Marks a Create User built by a composite login, so it can be counted. Carries no user data.
let osApiMethodHeader = "OneSignal-API-Method"
let osApiMethodLoginWithProfile = "login_with_profile"

/**
 This request will be made with the minimum information needed. The payload will contain an externalId or no identities.
 The push subscription may or may not have a token or suscriptionId already.
 This request is used for typical User Create, which will include properties and the push subscription,
 or to hydrate OneSignal ID for a given External ID, which will only contain the Identity object in the payload.
 */
class OSRequestCreateUser: OneSignalRequest, OSUserRequest {
    var sentToClient = false
    let stringDescription: String
    override var description: String {
        return stringDescription
    }

    var identityModel: OSIdentityModel
    var pushSubscriptionModel: OSSubscriptionModel?
    var originalPushToken: String?

    /**
     Whether the response's IDs should enter `newRecordsState`.

     `true` for a real create; `false` for the Identify-409 recovery Create, which only hydrates the
     `onesignal_id` of a user that already exists. Stamped at init so stripping push later cannot
     flip a real create into the recovery path.
     */
    let addsNewRecords: Bool

    /// Set when the request was built by `login(externalId:profile:)`, including an empty profile. It
    /// marks the request with `OneSignal-API-Method` and, unlike the completion, survives a relaunch.
    let profileLogin: Bool

    /// The email and SMS subscriptions of a composite login, appended after the push subscription.
    private(set) var profileSubscriptions: [[String: Any]] = []

    /// The addresses sent in this request, used to find their subscription IDs in the response.
    private(set) var profileEmail: String?
    private(set) var profileSms: String?

    /// The anonymous user this login merges into, read when the request is sent. Its `onesignal_id` can
    /// arrive after `login` is called, so it is not known at init.
    private(set) var anonymousModelId: String?

    /// The anonymous user's `onesignal_id`, sent so Create User attaches the external ID to that user.
    /// Cleared if the server refuses the merge, after which the request goes out without it.
    private(set) var mergedOnesignalId: String?

    /// False for a relogin, whose refusal leaves the user logged in; true when this request creates the identity.
    let createsIdentity: Bool

    /// Answers the awaited `login`. Not encoded: a relaunch still sends the request but nobody is waiting.
    var loginCompletion: ((OneSignalLoginResult) -> Void)?
    private let loginCompletionLock = NSLock()

    /// Answers the awaited `login` once. A later call, such as the response arriving after a token park
    /// already answered, finds nobody waiting.
    func completeLogin(_ result: OneSignalLoginResult) {
        let completion = loginCompletionLock.withLock { () -> ((OneSignalLoginResult) -> Void)? in
            defer { loginCompletion = nil }
            return loginCompletion
        }
        completion?(result)
    }

    /// See the ownership convention in `OSUserRequest.swift`.
    var ownerExternalId: String? { return identityModel.externalId }

    /// Checks if the subscription ID can be accessed, if a subscription is being included in the request
    func prepareForExecution(newRecordsState: OSNewRecordsState, auth: OSRequestAuthorizing) -> Bool {
        guard let appId = OneSignalIdentifiers.currentAppId else {
            OneSignalLog.onesignalLog(.LL_ERROR, message: "Cannot generate the create user request due to null app ID.")
            return false
        }

        if let subscriptionId = pushSubscriptionModel?.subscriptionId,
           !newRecordsState.canAccess(subscriptionId)
        {
            OneSignalLog.onesignalLog(.LL_DEBUG, message: "Cannot generate the create user request yet.")
            return false
        }

        // The path is app-scoped and the identity object already names the user, so there is no
        // alias to swap — only the token.
        guard auth.authorize(self) else {
            return false
        }

        _ = self.addPushSubscriptionIdToAdditionalHeaders()
        if profileLogin {
            var headers = self.additionalHeaders ?? [String: String]()
            headers[osApiMethodHeader] = osApiMethodLoginWithProfile
            self.additionalHeaders = headers
        }
        self.path = "apps/\(appId)/users"
        return true
    }

    // When reading from the cache, update the push subscription model, if appropriate
    func updatePushSubscriptionModel(_ pushSubscriptionModel: OSSubscriptionModel) {
        guard self.pushSubscriptionModel != nil else {
            return
        }
        self.pushSubscriptionModel = pushSubscriptionModel
        self.parameters?["subscriptions"] = [pushSubscriptionModel.jsonRepresentation()] + profileSubscriptions
        self.originalPushToken = pushSubscriptionModel.address
    }

    init(
        identityModel: OSIdentityModel,
        propertiesModel: OSPropertiesModel,
        pushSubscriptionModel: OSSubscriptionModel,
        originalPushToken: String?,
        profile: OneSignalUserProfile? = nil,
        mergeFromModelId: String? = nil
    ) {
        self.identityModel = identityModel
        self.pushSubscriptionModel = pushSubscriptionModel
        self.originalPushToken = originalPushToken
        self.addsNewRecords = true
        self.createsIdentity = true
        self.profileLogin = profile != nil
        self.profileSubscriptions = profile?.subscriptionObjects() ?? []
        self.profileEmail = profile?.email
        self.profileSms = profile?.sms
        self.anonymousModelId = mergeFromModelId
        self.stringDescription = "<OSRequestCreateUser with external_id: \(identityModel.externalId ?? "nil")>"
        super.init()

        var params: [String: Any] = [:]

        // Identity Object
        var identity: [String: String] = profile?.sendableAliases ?? [:]
        if let externalId = identityModel.externalId {
            identity[OS_EXTERNAL_ID] = externalId
        }
        params["identity"] = identity

        // Properties Object
        var propertiesObject: [String: Any] = [:]
        propertiesObject["language"] = propertiesModel.language
        propertiesObject["timezone_id"] = propertiesModel.timezoneId
        if let tags = profile?.tags, !tags.isEmpty {
            propertiesObject["tags"] = tags
        }
        params["properties"] = propertiesObject

        params["refresh_device_metadata"] = true
        self.parameters = params
        self.updatePushSubscriptionModel(pushSubscriptionModel)
        self.method = POST
    }

    init(aliasLabel: String, aliasId: String, identityModel: OSIdentityModel, profile: OneSignalUserProfile? = nil) {
        self.identityModel = identityModel
        self.addsNewRecords = false
        self.createsIdentity = false
        self.profileLogin = profile != nil
        self.profileSubscriptions = profile?.subscriptionObjects() ?? []
        self.profileEmail = profile?.email
        self.profileSms = profile?.sms
        self.stringDescription = "<OSRequestCreateUser with \(aliasLabel): \(aliasId)>"
        super.init()
        var identity = profile?.sendableAliases ?? [:]
        identity[aliasLabel] = aliasId
        var params: [String: Any] = [
            "identity": identity,
            "refresh_device_metadata": true
        ]
        if let tags = profile?.tags, !tags.isEmpty {
            params["properties"] = ["tags": tags]
        }
        if !profileSubscriptions.isEmpty {
            params["subscriptions"] = profileSubscriptions
        }
        self.parameters = params
        self.method = POST
    }

    /// Puts the anonymous `onesignal_id` in the identity object. Once only: after `abandonMerge` there is nothing to attach.
    func attachMerge(onesignalId: String) {
        guard anonymousModelId != nil, mergedOnesignalId == nil else {
            return
        }
        mergedOnesignalId = onesignalId
        if var identity = parameters?["identity"] as? [String: String] {
            identity[OS_ONESIGNAL_ID] = onesignalId
            parameters?["identity"] = identity
        }
    }

    /// Takes the anonymous `onesignal_id` back out of the body once the server has refused the merge.
    func abandonMerge() {
        anonymousModelId = nil
        mergedOnesignalId = nil
        if var identity = parameters?["identity"] as? [String: String] {
            identity.removeValue(forKey: OS_ONESIGNAL_ID)
            parameters?["identity"] = identity
        }
    }

    /// Drops the push subscription from the body and keeps the composite login's own addresses.
    func removePushSubscription() {
        if profileSubscriptions.isEmpty {
            parameters?.removeValue(forKey: "subscriptions")
        } else {
            parameters?["subscriptions"] = profileSubscriptions
        }
        pushSubscriptionModel = nil
        originalPushToken = nil
    }

    func encode(with coder: NSCoder) {
        coder.encode(identityModel, forKey: "identityModel")
        coder.encode(pushSubscriptionModel, forKey: "pushSubscriptionModel")
        coder.encode(originalPushToken, forKey: "originalPushToken")
        coder.encode(addsNewRecords, forKey: "addsNewRecords")
        coder.encode(profileLogin, forKey: "profileLogin")
        coder.encode(profileSubscriptions, forKey: "profileSubscriptions")
        coder.encode(profileEmail, forKey: "profileEmail")
        coder.encode(profileSms, forKey: "profileSms")
        coder.encode(anonymousModelId, forKey: "anonymousModelId")
        coder.encode(mergedOnesignalId, forKey: "mergedOnesignalId")
        coder.encode(createsIdentity, forKey: "createsIdentity")
        coder.encode(parameters, forKey: "parameters")
        coder.encode(method.rawValue, forKey: "method") // Encodes as String
        coder.encode(timestamp, forKey: "timestamp")
    }

    required init?(coder: NSCoder) {
        guard
            let identityModel = coder.decodeObject(forKey: "identityModel") as? OSIdentityModel,
            let parameters = coder.decodeObject(forKey: "parameters") as? [String: Any],
            let rawMethod = coder.decodeObject(forKey: "method") as? UInt32,
            let timestamp = coder.decodeObject(forKey: "timestamp") as? Date
        else {
            // Log error
            return nil
        }
        self.identityModel = identityModel
        self.pushSubscriptionModel = coder.decodeObject(forKey: "pushSubscriptionModel") as? OSSubscriptionModel
        self.originalPushToken = coder.decodeObject(forKey: "originalPushToken") as? String
        // Safe if the key was never written: extra cool-down, not a skipped one.
        self.addsNewRecords = coder.containsValue(forKey: "addsNewRecords")
            ? coder.decodeBool(forKey: "addsNewRecords")
            : true
        // Absent in a cache written before composite login: an identity-only request.
        self.profileLogin = coder.containsValue(forKey: "profileLogin") && coder.decodeBool(forKey: "profileLogin")
        self.profileSubscriptions = coder.decodeObject(forKey: "profileSubscriptions") as? [[String: Any]] ?? []
        self.profileEmail = coder.decodeObject(forKey: "profileEmail") as? String
        self.profileSms = coder.decodeObject(forKey: "profileSms") as? String
        self.anonymousModelId = coder.decodeObject(forKey: "anonymousModelId") as? String
        self.mergedOnesignalId = coder.decodeObject(forKey: "mergedOnesignalId") as? String
        self.createsIdentity = coder.containsValue(forKey: "createsIdentity")
            ? coder.decodeBool(forKey: "createsIdentity")
            : true
        self.stringDescription = "<OSRequestCreateUser with external_id: \(identityModel.externalId ?? "nil")>"
        super.init()
        self.parameters = parameters
        self.method = HTTPMethod(rawValue: rawMethod)
        self.timestamp = timestamp
    }
}
