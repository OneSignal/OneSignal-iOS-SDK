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
extension OSUserExecutor {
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

    func conflictingAliases(of detail: OneSignalErrorDetail) -> [String: Any] {
        return detail.meta?["conflicting_aliases"] as? [String: Any] ?? [:]
    }

    func loginError(from error: OneSignalClientError) -> OneSignalError {
        return OneSignalError.fromBackendResponse(httpStatus: error.code, response: error.response, fallbackMessage: error.message)
    }

    /**
     A composite login the server rejected for good, such as a 409 on an alias another user owns. Retrying
     would fail forever, so it is dropped rather than held for the next session, and the user it was
     creating goes back to anonymous instead of staying half-logged-in under an `external_id` the server
     never accepted.
     */
    func failComposite(_ request: OSRequestCreateUser, error: OneSignalClientError) {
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

    func subscriptionId(in subscriptions: [[String: Any]], type: OSSubscriptionType, address: String?) -> String? {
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
}
