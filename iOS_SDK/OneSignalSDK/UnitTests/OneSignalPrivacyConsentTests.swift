/*
 Modified MIT License

 Copyright 2026 OneSignal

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
import OneSignalCore
import OneSignalCoreMocks
import OneSignalUserMocks
@testable import OneSignalOSCore
@testable import OneSignalUser

final class OneSignalPrivacyConsentTests: XCTestCase {
    private let appId = "0ba9c8a0-5d1c-4f2e-9a3b-7c1d2e3f4a5b"
    private var client = MockOneSignalClient()
    private var originalTaskHandler: OSBackgroundTaskHandler?
    /// False models a device that has not been unlocked since boot: shared UserDefaults returns nothing.
    private var storedConsentReadable = true

    override func setUpWithError() throws {
        OneSignalCoreMocks.clearUserDefaults()
        OneSignalUserMocks.reset()
        OneSignal.clearStatics()
        UIApplicationOverrider.setCurrentUIApplicationState(.active)

        client = MockOneSignalClient()
        MockUserRequests.setDefaultCreateAnonUserResponses(with: client)
        OneSignalCoreImpl.setSharedClient(client)
        originalTaskHandler = OSBackgroundTaskManager.taskHandler
        storedConsentReadable = true
        OSPrivacyConsentMirror.isStoredConsentReadableOverride = { [unowned self] in self.storedConsentReadable }
    }

    override func tearDownWithError() throws {
        OSPrivacyConsentMirror.isStoredConsentReadableOverride = nil
        drainMainQueue()
        OneSignalCoreMocks.waitUntil("A Request was still in flight at teardown") { self.client.isIdle }
        OneSignalLifecycleObserver.remove()
        OneSignal.clearStatics()
        OneSignalUserManagerImpl.sharedInstance.operationRepo.reset()
        OSFocusTimeProcessorFactory.cancelFocusCall()
        OSFocusTimeProcessorFactory.resetUnsentActiveTime()
        OSSessionManager.shared().setLastOpenedTime(0)
        OSBackgroundTaskManager.taskHandler = originalTaskHandler
        OneSignalUserMocks.reset()
        OneSignalCoreMocks.clearUserDefaults()
        OSFeatureFlagsStore.shared.clear()
    }

    private var paramsRequestCount: Int {
        client.startedRequestCount(ofType: OSRequestGetIosParams.self)
    }

    private func drainMainQueue() {
        let drained = expectation(description: "main queue drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 5)
    }

    func testParamsAreNotRequestedUntilPrivacyConsentIsGiven() {
        OneSignal.setConsentRequired(true)
        OneSignal.initialize(appId, withLaunchOptions: nil)
        drainMainQueue()
        XCTAssertEqual(paramsRequestCount, 0)

        OneSignal.setConsentGiven(true)
        drainMainQueue()

        XCTAssertEqual(paramsRequestCount, 1)
    }

    func testParamsAreNotRequestedWhilePrivacyConsentStaysWithheld() {
        OneSignal.setConsentRequired(true)
        OneSignal.setConsentGiven(false)

        OneSignal.initialize(appId, withLaunchOptions: nil)
        drainMainQueue()

        XCTAssertEqual(paramsRequestCount, 0)
        XCTAssertTrue(client.startedRequests.isEmpty)
    }

    func testGivingConsentAgainAfterAWithdrawalRefetchesParams() {
        OneSignal.setConsentRequired(true)
        OneSignal.setConsentGiven(true)
        OneSignal.initialize(appId, withLaunchOptions: nil)
        drainMainQueue()
        XCTAssertEqual(paramsRequestCount, 1)

        OneSignal.setConsentGiven(false)
        drainMainQueue()
        XCTAssertEqual(paramsRequestCount, 1)

        OneSignal.setConsentGiven(true)
        drainMainQueue()

        XCTAssertEqual(paramsRequestCount, 2)
    }

    func testRepeatingTheConsentAlreadyGivenDoesNotRefetchParams() {
        OneSignal.setConsentRequired(true)
        OneSignal.setConsentGiven(true)
        OneSignal.initialize(appId, withLaunchOptions: nil)
        drainMainQueue()

        OneSignal.setConsentGiven(true)
        OneSignal.setConsentRequired(true)
        drainMainQueue()

        XCTAssertEqual(paramsRequestCount, 1)
    }

    // MARK: - Stored consent that cannot be read

    private var mirror: OSPrivacyConsentStateProvider? {
        OSPrivacyConsentController.stateProvider
    }

    private func storeConsent(required: Bool?, given: Bool?) {
        if let required {
            OneSignalUserDefaults.initShared().saveBool(forKey: OSUD_REQUIRES_USER_PRIVACY_CONSENT, withValue: required)
        }
        if let given {
            OneSignalUserDefaults.initShared().saveBool(forKey: GDPR_CONSENT_GRANTED, withValue: given)
        }
    }

    /// The device is unlocked: UserDefaults returns `required` and `given` again and iOS posts its notification.
    private func unlockDevice(required: Bool?, given: Bool?) {
        storeConsent(required: required, given: given)
        storedConsentReadable = true
        NotificationCenter.default.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        drainMainQueue()
    }

    func testInitializeCopiesStoredConsentToTheMirror() {
        storeConsent(required: true, given: true)

        OneSignal.initialize(appId, withLaunchOptions: nil)
        drainMainQueue()

        XCTAssertEqual(mirror?.mirroredConsentRequired(), true)
        XCTAssertEqual(mirror?.mirroredConsentGiven(), true)
    }

    func testInitializeRecordsNotRequiredForAnAppThatNeverUsesConsent() {
        OneSignal.initialize(appId, withLaunchOptions: nil)
        drainMainQueue()

        XCTAssertEqual(mirror?.mirroredConsentRequired(), false)
        XCTAssertNil(mirror?.mirroredConsentGiven())
        XCTAssertEqual(paramsRequestCount, 1)
    }

    func testNothingIsSentWhileStoredConsentCannotBeReadAndTheMirrorIsEmpty() {
        storedConsentReadable = false

        OneSignal.initialize(appId, withLaunchOptions: nil)
        drainMainQueue()

        XCTAssertTrue(client.startedRequests.isEmpty)
        XCTAssertNil(mirror?.mirroredConsentRequired())
    }

    func testInitializeResumesOnceAnAppWithoutConsentBecomesReadable() {
        storedConsentReadable = false
        OneSignal.initialize(appId, withLaunchOptions: nil)
        drainMainQueue()
        XCTAssertEqual(paramsRequestCount, 0)

        unlockDevice(required: nil, given: nil)

        XCTAssertEqual(paramsRequestCount, 1)
        XCTAssertEqual(mirror?.mirroredConsentRequired(), false)
    }

    func testInitializeResumesOnceAStoredGrantBecomesReadable() {
        storedConsentReadable = false
        OneSignal.initialize(appId, withLaunchOptions: nil)
        drainMainQueue()

        unlockDevice(required: true, given: true)

        XCTAssertEqual(paramsRequestCount, 1)
        XCTAssertEqual(mirror?.mirroredConsentGiven(), true)
    }

    func testInitializeStaysDelayedWhenTheReadableStateHasNoGrant() {
        storedConsentReadable = false
        OneSignal.initialize(appId, withLaunchOptions: nil)
        drainMainQueue()

        unlockDevice(required: true, given: nil)
        XCTAssertTrue(client.startedRequests.isEmpty)
        XCTAssertEqual(mirror?.mirroredConsentRequired(), true)

        OneSignal.setConsentGiven(true)
        drainMainQueue()
        XCTAssertEqual(paramsRequestCount, 1)
    }

    func testAStoredRequirementHoldsWhileUnreadableThroughTheMirror() {
        mirror?.mirrorConsentRequired(true)
        storedConsentReadable = false

        OneSignal.initialize(appId, withLaunchOptions: nil)
        drainMainQueue()

        XCTAssertTrue(client.startedRequests.isEmpty)
    }

    func testAMirroredGrantLetsInitializeRunWhileUnreadable() {
        mirror?.mirrorConsentRequired(true)
        mirror?.mirrorConsentGiven(true)
        storedConsentReadable = false

        OneSignal.initialize(appId, withLaunchOptions: nil)
        drainMainQueue()

        XCTAssertEqual(paramsRequestCount, 1)
    }

    func testAMirroredRefusalHoldsWhileUnreadable() {
        mirror?.mirrorConsentRequired(true)
        mirror?.mirrorConsentGiven(false)
        storedConsentReadable = false

        OneSignal.initialize(appId, withLaunchOptions: nil)
        drainMainQueue()

        XCTAssertTrue(client.startedRequests.isEmpty)
    }

    func testAnAppWithoutConsentInitializesWhileUnreadableOnceTheMirrorSaysNotRequired() {
        mirror?.mirrorConsentRequired(false)
        storedConsentReadable = false

        OneSignal.initialize(appId, withLaunchOptions: nil)
        drainMainQueue()

        XCTAssertEqual(paramsRequestCount, 1)
    }

    func testARequirementSetInCodeHoldsWhileUnreadable() {
        storedConsentReadable = false
        OneSignal.setConsentRequired(true)
        // A write to an unreadable UserDefaults may not be kept.
        OneSignalUserDefaults.initShared().removeValue(forKey: OSUD_REQUIRES_USER_PRIVACY_CONSENT)

        OneSignal.initialize(appId, withLaunchOptions: nil)
        drainMainQueue()
        XCTAssertTrue(client.startedRequests.isEmpty)

        unlockDevice(required: nil, given: nil)

        XCTAssertTrue(client.startedRequests.isEmpty)
        XCTAssertTrue(OneSignalUserDefaults.initShared().getSavedBool(forKey: OSUD_REQUIRES_USER_PRIVACY_CONSENT, defaultValue: false))
    }

    func testAGrantGivenInCodeWhileUnreadableRunsInitialize() {
        storedConsentReadable = false
        OneSignal.setConsentRequired(true)
        OneSignal.initialize(appId, withLaunchOptions: nil)
        drainMainQueue()
        XCTAssertEqual(paramsRequestCount, 0)

        OneSignal.setConsentGiven(true)
        drainMainQueue()

        XCTAssertEqual(paramsRequestCount, 1)
    }

    func testBecomingReadableDoesNotInitializeASecondTime() {
        storedConsentReadable = false
        OneSignal.initialize(appId, withLaunchOptions: nil)
        drainMainQueue()
        unlockDevice(required: nil, given: nil)
        XCTAssertEqual(paramsRequestCount, 1)

        unlockDevice(required: nil, given: nil)

        XCTAssertEqual(paramsRequestCount, 1)
    }
}
