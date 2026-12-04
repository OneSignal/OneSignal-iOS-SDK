/*
 Modified MIT License
 
 Copyright 2025 OneSignal
 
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

import XCTest
@testable import OneSignalInAppMessages
@testable import OneSignalUser
import OneSignalOSCore
import OneSignalCoreMocks
import OneSignalOSCoreMocks
import OneSignalUserMocks
import OneSignalInAppMessagesMocks

/**
 These tests can include some Obj-C InAppMessagingIntegrationTests migrations.
 */
final class IAMIntegrationTests: XCTestCase {
    private let testOneSignalId = "test-onesignal-id-12345"

    override func setUpWithError() throws {
        OneSignalCoreMocks.clearUserDefaults()
        OneSignalUserMocks.reset()
        ConsistencyManagerTestHelpers.reset()
        OSMessagingController.removeInstance()
        // Temp. logging to help debug during testing
        OneSignalLog.setLogLevel(.LL_VERBOSE)
    }

    override func tearDownWithError() throws {
        OSMessagingController.removeInstance()
        OneSignalUserDefaults.initShared().removeValue(forKey: OSUD_REQUIRES_USER_PRIVACY_CONSENT)
        OneSignalUserDefaults.initShared().removeValue(forKey: GDPR_CONSENT_GRANTED)
        OSPrivacyConsentController.stateProvider?.mirrorConsentRequired(false)
        OSPrivacyConsentController.stateProvider?.mirrorConsentGiven(nil)
    }

    func testLanguageVariantSelection() throws {
        OneSignalIdentifiers.currentAppId = "test-app-id"
        _ = OneSignalUserMocks.setUserManagerInternalUser(onesignalId: testOneSignalId)

        var messageJson = IAMTestHelpers.testDefaultMessageJson()
        messageJson["variants"] = [
            "ios": [
                "default": "default-variant",
                "en": "english-variant",
                "zh-Hans": "simplified-chinese-variant",
                "zh-Hant": "traditional-chinese-variant"
            ],
            "all": [
                "zh-Hans": "lower-priority-variant"
            ]
        ]
        let message = try XCTUnwrap(OSInAppMessageInternal.instance(withJson: messageJson))

        let testCases = [
            ("zh-Hans", "simplified-chinese-variant"),
            ("zh-Hant", "traditional-chinese-variant"),
            ("en-US", "english-variant"),
            ("kl", "default-variant")
        ]

        for (language, expectedVariant) in testCases {
            OneSignalUserManagerImpl.sharedInstance.setLanguage(language)
            XCTAssertEqual(message.variantId(), expectedVariant, language)
        }
    }

    /**
     Test IAMs should display even when IAMs are paused.
     */
    func testPreviewIAMIsDisplayedOnPause() throws {
        /* Setup */
        OneSignalCoreImpl.setSharedClient(MockOneSignalClient())
        // App ID is set because there are guards against nil App ID
        OneSignalIdentifiers.currentAppId = "test-app-id"

        // 1. Pause IAMs
        OneSignalInAppMessages.__paused(true)

        // 2. Create a preview message
        let messageJson = IAMTestHelpers.testMessagePreviewJson()
        let message = OSInAppMessageInternal.instance(withJson: messageJson)
        XCTAssertNotNil(message, "Preview message should be created successfully")

        // 3. Present the preview message
        OSMessagingController.sharedInstance().present(inAppPreviewMessage: message)

        // 4. Let anything the pause queued on the main queue run first
        let drained = expectation(description: "main queue drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 5)

        // 5. Verify that the preview IAM is showing even when paused
        XCTAssertTrue(OSMessagingController.sharedInstance().isInAppMessageShowing)
    }

    /**
     Pausing IAMs will not evaluate messages.
     */
    func testPausingIAMs_doesNotCreateMessageQueue() throws {
        /* Setup */

        let client = MockOneSignalClient()
        OneSignalCoreImpl.setSharedClient(client)

        // 1. App ID is set because there are guards against nil App ID
        OneSignalIdentifiers.currentAppId = "test-app-id"

        // 2. Set up mock responses for the anonymous user, as the user needs an OSID
        MockUserRequests.setDefaultCreateAnonUserResponses(
            with: client,
            onesignalId: testOneSignalId,
            subscriptionId: testPushSubId
        )

        // 3. Set up mock responses for fetching IAMs
        let message = IAMTestHelpers.testMessageJsonWithTrigger(kind: OS_DYNAMIC_TRIGGER_KIND_CUSTOM, property: "session_time", triggerId: "test_id1", type: 1, value: 10.0)
        let response = IAMTestHelpers.testFetchMessagesResponse(messages: [message])
        client.setMockResponseForRequest(
            request: "<OSRequestGetInAppMessages from apps/test-app-id/subscriptions/\(testPushSubId)/iams>",
            response: response)

        // 4. Pausing should prevent messages from being evaluated and shown
        OneSignalInAppMessages.__paused(true)

        // 5. Start the user manager to generate a user instance
        OneSignalUserManagerImpl.sharedInstance.start()
        OneSignalCoreMocks.waitUntil("Anonymous user creation did not complete") {
            client.hasCompletedRequestOfType(OSRequestCreateUser.self)
        }

        // 6. Unblock the Consistency Manager and fetch IAMs
        ConsistencyManagerTestHelpers.setDefaultRywToken(id: testOneSignalId)
        OneSignalInAppMessages.getFromServer(testPushSubId)
        OneSignalCoreMocks.waitUntil("IAM fetch did not complete") {
            client.hasCompletedRequestOfType(OSRequestGetInAppMessages.self)
        }

        // Make sure no IAM is showing, and the queue has no IAMs
        XCTAssertFalse(OSMessagingController.sharedInstance().isInAppMessageShowing)
        XCTAssertEqual(OSMessagingController.sharedInstance().messageDisplayQueue.count, 0)
    }

    func testMessageHeldWithoutPrivacyConsentIsDisplayedOnceConsentIsGiven() throws {
        let client = MockOneSignalClient()
        OneSignalCoreImpl.setSharedClient(client)
        OneSignalIdentifiers.currentAppId = "test-app-id"
        _ = OneSignalUserMocks.setUserManagerInternalUser(onesignalId: testOneSignalId)
        let controller = OSMessagingController.sharedInstance()
        let message = try XCTUnwrap(OSInAppMessageInternal.instance(withJson: IAMTestHelpers.testDefaultMessageJson()))

        OSPrivacyConsentController.setRequiresPrivacyConsent(true)
        controller.present(inAppMessage: message)
        drainMainQueue()

        XCTAssertFalse(controller.isInAppMessageShowing)
        XCTAssertEqual(controller.messageDisplayQueue.count, 1)
        XCTAssertEqual(client.startedRequestCount(ofType: OSRequestLoadInAppMessageContent.self), 0)

        OSPrivacyConsentController.consentGranted(true)
        OneSignalInAppMessages.onPrivacyConsentGiven()
        drainMainQueue()

        XCTAssertTrue(controller.isInAppMessageShowing)
        XCTAssertEqual(controller.messageDisplayQueue.count, 1)
    }

    func testMessagesHeldWithoutPrivacyConsentShowInTheOrderTheyWereQueued() throws {
        let client = MockOneSignalClient()
        OneSignalCoreImpl.setSharedClient(client)
        OneSignalIdentifiers.currentAppId = "test-app-id"
        _ = OneSignalUserMocks.setUserManagerInternalUser(onesignalId: testOneSignalId)
        let controller = OSMessagingController.sharedInstance()
        let queuedFirst = try XCTUnwrap(OSInAppMessageInternal.instance(withJson: IAMTestHelpers.testDefaultMessageJson()))
        let queuedSecond = try XCTUnwrap(OSInAppMessageInternal.instance(withJson: IAMTestHelpers.testDefaultMessageJson()))
        controller.messages = NSMutableArray(array: [queuedSecond, queuedFirst])

        OSPrivacyConsentController.setRequiresPrivacyConsent(true)
        controller.present(inAppMessage: queuedFirst)
        controller.present(inAppMessage: queuedSecond)

        OSPrivacyConsentController.consentGranted(true)
        OneSignalInAppMessages.onPrivacyConsentGiven()
        drainMainQueue()

        let contentRequests = client.startedRequests.compactMap { $0 as? OSRequestLoadInAppMessageContent }
        XCTAssertEqual(contentRequests.count, 1)
        XCTAssertTrue(contentRequests.first?.path.contains(queuedFirst.messageId) == true)
        XCTAssertEqual(controller.messageDisplayQueue.firstObject as? OSInAppMessageInternal, queuedFirst)
    }

    func testMessageRefusedAfterPrivacyConsentIsWithdrawnIsDisplayedOnceConsentIsGivenAgain() throws {
        // MockOneSignalClient starts every request, so the refusal has to come from the real client.
        OneSignalCoreImpl.setSharedClient(OneSignalClient())
        OneSignalIdentifiers.currentAppId = "test-app-id"
        _ = OneSignalUserMocks.setUserManagerInternalUser(onesignalId: testOneSignalId)
        let controller = OSMessagingController.sharedInstance()
        let message = try XCTUnwrap(OSInAppMessageInternal.instance(withJson: IAMTestHelpers.testDefaultMessageJson()))
        OSPrivacyConsentController.setRequiresPrivacyConsent(true)
        OSPrivacyConsentController.consentGranted(true)

        controller.present(inAppMessage: message)
        XCTAssertTrue(controller.isInAppMessageShowing)
        OSPrivacyConsentController.consentGranted(false)
        drainMainQueue()

        XCTAssertFalse(controller.isInAppMessageShowing)
        XCTAssertEqual(controller.messageDisplayQueue.firstObject as? OSInAppMessageInternal, message)

        let client = MockOneSignalClient()
        OneSignalCoreImpl.setSharedClient(client)
        OSPrivacyConsentController.consentGranted(true)
        OneSignalInAppMessages.onPrivacyConsentGiven()
        drainMainQueue()

        XCTAssertTrue(controller.isInAppMessageShowing)
        XCTAssertEqual(client.startedRequestCount(ofType: OSRequestLoadInAppMessageContent.self), 1)
    }

    func testContentThatArrivesAfterPrivacyConsentIsWithdrawnIsNotDisplayedUntilConsentIsGivenAgain() throws {
        let client = MockOneSignalClient()
        client.holdResponses = true
        OneSignalCoreImpl.setSharedClient(client)
        OneSignalIdentifiers.currentAppId = "test-app-id"
        _ = OneSignalUserMocks.setUserManagerInternalUser(onesignalId: testOneSignalId)
        let controller = OSMessagingController.sharedInstance()
        let message = try XCTUnwrap(OSInAppMessageInternal.instance(withJson: IAMTestHelpers.testDefaultMessageJson()))
        OSPrivacyConsentController.setRequiresPrivacyConsent(true)
        OSPrivacyConsentController.consentGranted(true)

        controller.present(inAppMessage: message)
        drainMainQueue()
        let contentRequest = try XCTUnwrap(client.startedRequests.last as? OSRequestLoadInAppMessageContent)

        OSPrivacyConsentController.consentGranted(false)
        client.setMockResponseForRequest(request: contentRequest.description, response: ["html": "<html></html>"])
        client.releaseHeldResponses()
        drainMainQueue()

        XCTAssertFalse(controller.isInAppMessageShowing)
        XCTAssertEqual(controller.messageDisplayQueue.firstObject as? OSInAppMessageInternal, message)

        OSPrivacyConsentController.consentGranted(true)
        OneSignalInAppMessages.onPrivacyConsentGiven()
        drainMainQueue()

        XCTAssertTrue(controller.isInAppMessageShowing)
        XCTAssertEqual(client.startedRequestCount(ofType: OSRequestLoadInAppMessageContent.self), 2)
    }

    private func drainMainQueue() {
        let drained = expectation(description: "main queue drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 5)
    }

    func testBlankTriggerKeysLeaveExistingTriggers() {
        let controller = OSMessagingController.sharedInstance()
        OneSignalInAppMessages.addTrigger("guard-kept", withValue: "yes")
        OneSignalInAppMessages.addTrigger("", withValue: "no")
        OneSignalInAppMessages.addTriggers(["": "y", "blank-batch": "x"])
        OneSignalInAppMessages.removeTrigger("")
        OneSignalInAppMessages.removeTriggers(["guard-kept", ""])

        let triggers = controller.triggerController.getTriggers()
        XCTAssertEqual(triggers["guard-kept"] as? String, "yes")
        XCTAssertNil(triggers[""])
        XCTAssertNil(triggers["blank-batch"])

        OneSignalInAppMessages.removeTrigger("guard-kept")
        controller.earlySessionTriggers.remove("guard-kept")
    }
}
