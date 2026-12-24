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

import Foundation
import OneSignalCore
import OneSignalOSCore
import OneSignalOSCoreMocks
@testable import OneSignalUser

@objc
public class OneSignalUserMocks: NSObject {

    // TODO: create mocked server responses to user requests
    @objc
    public static func reset() {
        OSResilientStorage.setStrings([
            OSResilientStorage.keyAppId: "",
            OSResilientStorage.keySubscriptionId: "",
            OSResilientStorage.keyReceiveReceiptsEnabled: "",
            OSResilientStorage.keyHasPriorSession: ""
        ])
        _ = OSResilientStorage.snapshot()
        // Drop the previous test's handlers before the hydrate below, or leftover Requests hydrate shared models.
        OneSignalUserManagerImpl.sharedInstance.identityVerificationService.removeOnJwtConfigHydratedHandler(for: .userExecutor)
        OneSignalUserManagerImpl.sharedInstance.identityVerificationService.removeOnJwtConfigHydratedHandler(for: .userManager)
        OneSignalUserManagerImpl.sharedInstance.operationRepo.reset()
        OSCoreMocks.resetSharedJwtConfig()
        // Hydrate `off` so the Operation Repo's unknown-requirement deferral does not stall non-IV tests.
        OSCoreMocks.hydrateSharedJwtConfig(requiresUserAuth: false)
        OneSignalUserManagerImpl.sharedInstance.reset()
    }

    public static func setUserManagerInternalUser(
        externalId: String = "test-external-id",
        onesignalId: String?,
        pushToken: String = ""
    ) -> OSUserInternal {
        let user = OneSignalUserManagerImpl.sharedInstance.setNewInternalUser(
            externalId: externalId,
            pushSubscriptionModel: OSSubscriptionModel(type: .push, address: pushToken, subscriptionId: testPushSubId, reachable: false, isDisabled: false, changeNotifier: OSEventProducer())
        )
        if let onesignalId = onesignalId {
            user.identityModel.addAliases([OS_ONESIGNAL_ID: onesignalId])
        }
        return user
    }
}

extension OSIdentityModelRepo {
    func reset() {
        self.models = [:]
    }
}

extension OSUserJwtRepo {
    /// Clears which external IDs have already been asked for a token, which lives for a session in
    /// production and would otherwise silence the invalidated event in the next test.
    func reset() {
        lock.withLock { askedForToken.removeAll() }
    }
}

extension OneSignalUserManagerImpl {
    /**
     User Manager needs to reset between tests until we dependency inject the User Manager.
     For example, executors it owns may have cached requests or deltas that would have carried over.
     This is adapting as more data needs to be considered and reset...
     */
    func reset() {
        identityModelRepo.reset()
        userJwtRepo.reset()

        // Model store listeners unsubscribe to their models
        // User Manager start() will subscribe them
        identityModelStoreListener.close()
        propertiesModelStoreListener.close()
        subscriptionModelStoreListener.close()
        pushSubscriptionModelStoreListener.close()

        // Executor instances do no need to be reset, they are initailized in start()

        identityModelStore.clearModelsFromStore()
        propertiesModelStore.clearModelsFromStore()
        subscriptionModelStore.clearModelsFromStore()
        pushSubscriptionModelStore.clearModelsFromStore()

        _user = nil
        hasCalledStart = false

        // A late response from the previous test can still report its user until `_user` is cleared above.
        // Left behind, that report would make the next login as the same user look unchanged.
        OneSignalUserDefaults.initShared().removeValue(forKey: OS_SNAPSHOT_ONESIGNAL_ID)
        OneSignalUserDefaults.initShared().removeValue(forKey: OS_SNAPSHOT_EXTERNAL_ID)
    }
}
