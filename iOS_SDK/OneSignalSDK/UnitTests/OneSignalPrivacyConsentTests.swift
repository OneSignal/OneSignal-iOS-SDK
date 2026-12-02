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

/// Drives the SDK's own `initialize` and consent setters against a mock client.
final class OneSignalPrivacyConsentTests: XCTestCase {
    private let appId = "0ba9c8a0-5d1c-4f2e-9a3b-7c1d2e3f4a5b"
    private var client = MockOneSignalClient()
    private var originalTaskHandler: OSBackgroundTaskHandler?

    override func setUpWithError() throws {
        OneSignalCoreMocks.clearUserDefaults()
        OneSignalUserMocks.reset()
        OneSignal.clearStatics()
        UIApplicationOverrider.setCurrentUIApplicationState(.active)

        client = MockOneSignalClient()
        MockUserRequests.setDefaultCreateAnonUserResponses(with: client)
        OneSignalCoreImpl.setSharedClient(client)
        originalTaskHandler = OSBackgroundTaskManager.taskHandler
    }

    override func tearDownWithError() throws {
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

    /// Lets the work that `initialize` and the consent setters queue on the main queue run.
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
}
