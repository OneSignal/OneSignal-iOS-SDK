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

import Foundation
import OneSignalCore
import OneSignalKMP
@testable import OneSignalOSCore
import XCTest

private final class FakeUserProvider: OSSessionUserProvider {
    var identityModelId: String?
    var onesignalIds: [String: String] = [:]
    var pushSubscriptionId: String?
    var externalId: String? = "external-a"
    var sessionIdentityVerification: OSRequiresUserAuth = .off

    var sessionCurrentUser: OSSessionUser {
        OSSessionUser(
            identityModelId: identityModelId,
            onesignalId: identityModelId.flatMap { onesignalIds[$0] },
            pushSubscriptionId: pushSubscriptionId,
            externalId: externalId
        )
    }

    func sessionOnesignalId(identityModelId: String) -> String? {
        onesignalIds[identityModelId]
    }
    func sessionHeartbeat(_ record: OSSessionRecord) {}
    func sessionCheckpoint(_ record: OSSessionRecord) {}

    private(set) var releasedCreates: [(sessionId: String, directAttributionId: String?)] = []
    func sessionCreate(_ record: OSSessionRecord) {
        releasedCreates.append((record.sessionId, record.directAttributionId))
    }

    private(set) var ends: [OSSessionRecord] = []
    func sessionEnd(_ record: OSSessionRecord) {
        ends.append(record)
    }
}

final class OSSessionServiceTests: XCTestCase {
    private let flagKey = FeatureFlag.sdkSessionsV2ApiCutover.key
    private var flagsStore: OSFeatureFlagsStore!
    private var featureManager: OSFeatureManager!
    private var monotonicNow: TimeInterval = 1_000
    private var wallNow: TimeInterval = 5_000
    private var user: FakeUserProvider!
    private var requiresPrivacyConsent = false

    override func setUp() {
        super.setUp()
        OneSignalUserDefaults.initStandard().removeValue(forKey: OSUD_SESSION_RECORD)
        OneSignalUserDefaults.initShared().removeValue(forKey: OSUD_SDK_REMOTE_FEATURE_FLAGS)
        flagsStore = OSFeatureFlagsStore()
        featureManager = nil
        monotonicNow = 1_000
        wallNow = 5_000
        requiresPrivacyConsent = false
        user = FakeUserProvider()
        user.identityModelId = "model-a"
        user.onesignalIds = ["model-a": "onesignal-a"]
        user.pushSubscriptionId = "subscription-a"
    }

    override func tearDown() {
        OSSessionService.reset()
        OneSignalUserDefaults.initStandard().removeValue(forKey: OSUD_SESSION_RECORD)
        OneSignalUserDefaults.initShared().removeValue(forKey: OSUD_SDK_REMOTE_FEATURE_FLAGS)
        super.tearDown()
    }

    private func makeService() -> OSSessionService {
        let manager = featureManager ?? OSFeatureManager(store: flagsStore)
        featureManager = manager
        return OSSessionService(
            featureManager: { manager },
            monotonicNow: { [unowned self] in self.monotonicNow },
            wallNow: { [unowned self] in self.wallNow },
            requiresPrivacyConsent: { [unowned self] in self.requiresPrivacyConsent }
        )
    }

    /// The tracker reports focus, then the session starts asynchronously on the main queue.
    private func makeForegroundSession() -> OSSessionService {
        let service = makeService()
        service.onFocus()
        service.startNewSession(userProvider: user)
        return service
    }

    // MARK: - Feature flag

    func testNewSessionUsesSessionsApiWhenFlagIsOn() {
        flagsStore.applyRemoteFlags([flagKey], metadata: nil)

        let service = makeForegroundSession()

        XCTAssertEqual(service.currentRecord?.usesSessionsApi, true)
    }

    func testNewSessionUsesLegacyPathWhenFlagIsOff() {
        let service = makeForegroundSession()

        XCTAssertEqual(service.currentRecord?.usesSessionsApi, false)
    }

    func testSessionsApiChoiceDoesNotChangeMidSession() {
        flagsStore.applyRemoteFlags([flagKey], metadata: nil)
        let service = makeForegroundSession()

        flagsStore.applyRemoteFlags([], metadata: nil)
        service.onUnfocus()
        service.onFocus()

        XCTAssertFalse(featureManager.isEnabled(featureKey: flagKey))
        XCTAssertEqual(service.currentRecord?.usesSessionsApi, true)
    }

    // MARK: - Record

    func testNewSessionPinsIds() {
        let service = makeForegroundSession()

        let record = service.currentRecord
        XCTAssertEqual(record?.onesignalId, "onesignal-a")
        XCTAssertEqual(record?.subscriptionId, "subscription-a")
        XCTAssertEqual(record?.startTime, 5_000)
        XCTAssertEqual(record?.activeDuration, 0)
    }

    func testEachNewSessionGetsANewSessionId() {
        let service = makeForegroundSession()
        let first = service.currentRecord?.sessionId

        service.startNewSession(userProvider: user)

        XCTAssertNotNil(first)
        XCTAssertNotEqual(service.currentRecord?.sessionId, first)
    }

    func testRecordSurvivesARestart() {
        flagsStore.applyRemoteFlags([flagKey], metadata: nil)
        let service = makeForegroundSession()
        monotonicNow += 10
        service.onUnfocus()
        let saved = service.currentRecord

        let restarted = makeService()

        XCTAssertNotNil(saved)
        XCTAssertEqual(restarted.currentRecord, saved)
    }

    func testIdsAreFilledInAfterARestartBeforeTheUserIsCreated() {
        user.onesignalIds = [:]
        user.pushSubscriptionId = nil
        _ = makeForegroundSession()

        let restarted = makeService()
        restarted.setUserProvider(user)
        user.onesignalIds["model-a"] = "onesignal-a"
        user.pushSubscriptionId = "subscription-a"
        restarted.refreshPinnedIds()

        XCTAssertEqual(restarted.currentRecord?.onesignalId, "onesignal-a")
        XCTAssertEqual(restarted.currentRecord?.subscriptionId, "subscription-a")
    }

    /// A record as stored by the first version. If this fails, a new field was not made Optional, and
    /// upgrading mid-session would drop the session.
    func testRecordStoredByTheFirstVersionStillDecodes() {
        let stored = """
        {"sessionId":"session-1","startTime":5000,"activeDuration":12,"usesSessionsApi":true,\
        "identityModelId":"model-a","onesignalId":"onesignal-a","subscriptionId":"subscription-a"}
        """
        OneSignalUserDefaults.initStandard().saveObject(forKey: OSUD_SESSION_RECORD, withValue: Data(stored.utf8))

        let record = makeService().currentRecord

        XCTAssertEqual(record?.sessionId, "session-1")
        XCTAssertEqual(record?.startTime, 5_000)
        XCTAssertEqual(record?.activeDuration, 12)
        XCTAssertEqual(record?.usesSessionsApi, true)
        XCTAssertEqual(record?.onesignalId, "onesignal-a")
        XCTAssertEqual(record?.subscriptionId, "subscription-a")
        XCTAssertNil(record?.lastUnfocusTime)
        XCTAssertNil(record?.lastFocusTime)
    }

    func testClearingTheStoredRecordDropsIt() {
        _ = makeForegroundSession()

        OSSessionService.resetAndClearStoredRecord()

        XCTAssertNil(makeService().currentRecord)
    }

    // MARK: - Pinned IDs

    func testPinnedIdsStayTheSameAfterLogin() {
        let service = makeForegroundSession()

        user.identityModelId = "model-b"
        user.onesignalIds["model-b"] = "onesignal-b"
        user.pushSubscriptionId = "subscription-b"
        service.onUnfocus()

        XCTAssertEqual(service.currentRecord?.onesignalId, "onesignal-a")
        XCTAssertEqual(service.currentRecord?.subscriptionId, "subscription-a")
    }

    func testIdsAreFilledInOnceTheSessionUserIsCreated() {
        user.onesignalIds = [:]
        user.pushSubscriptionId = nil
        let service = makeForegroundSession()
        XCTAssertNil(service.currentRecord?.onesignalId)
        XCTAssertNil(service.currentRecord?.subscriptionId)

        user.onesignalIds["model-a"] = "onesignal-a"
        user.pushSubscriptionId = "subscription-a"

        XCTAssertEqual(service.currentRecord?.onesignalId, "onesignal-a")
        XCTAssertEqual(service.currentRecord?.subscriptionId, "subscription-a")
    }

    /// The push subscription is carried to the new user, so its ID is still this device's.
    func testSubscriptionIdIsFilledInAfterLoginToAnotherUser() {
        user.onesignalIds = [:]
        user.pushSubscriptionId = nil
        let service = makeForegroundSession()

        user.identityModelId = "model-b"
        user.onesignalIds = ["model-a": "onesignal-a", "model-b": "onesignal-b"]
        user.pushSubscriptionId = "subscription-a"

        XCTAssertEqual(service.currentRecord?.onesignalId, "onesignal-a")
        XCTAssertEqual(service.currentRecord?.subscriptionId, "subscription-a")
    }

    func testIdsRefreshedBeforeLoginToAnotherUserStayPinned() {
        user.onesignalIds = [:]
        user.pushSubscriptionId = nil
        let service = makeForegroundSession()

        user.onesignalIds["model-a"] = "onesignal-a"
        user.pushSubscriptionId = "subscription-a"
        service.refreshPinnedIds()
        user.identityModelId = "model-b"
        user.onesignalIds["model-b"] = "onesignal-b"

        XCTAssertEqual(service.currentRecord?.onesignalId, "onesignal-a")
        XCTAssertEqual(service.currentRecord?.subscriptionId, "subscription-a")
    }

    /// Identifying the anonymous user gives the new identity model the same backend user.
    func testSubscriptionIdIsFilledInAfterLoginIdentifiesTheSameUser() {
        user.onesignalIds = [:]
        user.pushSubscriptionId = nil
        let service = makeForegroundSession()

        user.identityModelId = "model-b"
        user.onesignalIds = ["model-a": "onesignal-a", "model-b": "onesignal-a"]
        user.pushSubscriptionId = "subscription-a"

        XCTAssertEqual(service.currentRecord?.onesignalId, "onesignal-a")
        XCTAssertEqual(service.currentRecord?.subscriptionId, "subscription-a")
    }

    // MARK: - Active duration

    func testActiveDurationAddsEachForegroundInterval() {
        let service = makeForegroundSession()

        monotonicNow += 10
        service.onUnfocus()
        monotonicNow += 100
        service.onFocus()
        monotonicNow += 5
        service.onUnfocus()

        XCTAssertEqual(service.currentRecord?.activeDuration, 15)
    }

    func testUnfocusRecordsTheWallClockTime() {
        let service = makeForegroundSession()
        wallNow = 6_000
        service.onUnfocus()
        wallNow = 7_000

        XCTAssertEqual(service.currentRecord?.lastUnfocusTime, 6_000)
        XCTAssertEqual(service.currentRecord?.endTime, 6_000)
    }

    /// Resuming past the new-session threshold: the visit that started the session counts from
    /// focus, not from when the session start ran on the main queue.
    func testNewSessionStartedAfterFocusCountsFromFocus() {
        let service = makeForegroundSession()
        monotonicNow += 10
        service.onUnfocus()
        let previousSessionId = service.currentRecord?.sessionId

        monotonicNow += 60
        service.onFocus()
        monotonicNow += 1
        service.startNewSession(userProvider: user)
        monotonicNow += 20
        service.onUnfocus()

        XCTAssertNotEqual(service.currentRecord?.sessionId, previousSessionId)
        XCTAssertEqual(service.currentRecord?.activeDuration, 21)
    }

    func testSessionStartedInTheBackgroundCountsFromFocus() {
        let service = makeService()
        service.startNewSession(userProvider: user)

        monotonicNow += 100
        service.onFocus()
        monotonicNow += 5
        service.onUnfocus()

        XCTAssertEqual(service.currentRecord?.activeDuration, 5)
    }

    func testUnfocusWithoutFocusAddsNothing() {
        let service = makeForegroundSession()
        monotonicNow += 10
        service.onUnfocus()

        monotonicNow += 50
        service.onUnfocus()

        XCTAssertEqual(service.currentRecord?.activeDuration, 10)
    }

    func testUnfocusInANewProcessDoesNotCountTimeFromThePreviousOne() {
        _ = makeForegroundSession()

        let restarted = makeService()
        monotonicNow += 10
        restarted.onUnfocus()

        XCTAssertEqual(restarted.currentRecord?.activeDuration, 0)
        XCTAssertNil(restarted.currentRecord?.lastUnfocusTime)
    }
}

// MARK: - Held create

extension OSSessionServiceTests {
    func testSessionStartedInTheForegroundDoesNotHoldItsCreate() {
        let service = makeForegroundSession()

        XCTAssertNil(service.currentRecord?.awaitingFocus)
        service.onUnfocus()
        service.onFocus()
        XCTAssertTrue(user.releasedCreates.isEmpty)
    }

    func testSessionStartedInTheBackgroundHoldsItsCreateUntilItsFirstFocus() {
        flagsStore.applyRemoteFlags([flagKey], metadata: nil)
        let service = makeService()
        let start = service.startNewSession(userProvider: user)
        XCTAssertEqual(start.started.awaitingFocus, true)
        XCTAssertTrue(user.releasedCreates.isEmpty)

        wallNow += 10
        service.onFocus()
        service.onUnfocus()
        service.onFocus()

        XCTAssertEqual(user.releasedCreates.map(\.sessionId), [start.started.sessionId])
        XCTAssertNil(user.releasedCreates.first?.directAttributionId)
        XCTAssertNil(service.currentRecord?.awaitingFocus)
    }

    func testBackgroundSessionThatNeverFocusesEndsNothing() {
        let service = makeService()
        service.startNewSession(userProvider: user)

        wallNow = 6_000
        service.onFocus()
        let start = service.startNewSession(userProvider: user)

        XCTAssertNil(start.ended)
        XCTAssertNil(start.started.awaitingFocus)
        XCTAssertEqual(start.started.lastFocusTime, 6_000)
        XCTAssertTrue(user.releasedCreates.isEmpty)
    }

    /// A kill during a background launch must not send the session later.
    func testBackgroundSessionKilledBeforeItsFocusEndsNothing() {
        makeService().startNewSession(userProvider: user)

        let restarted = makeService()
        restarted.setUserProvider(user)
        XCTAssertEqual(restarted.currentRecord?.awaitingFocus, true)
        restarted.onFocus()

        XCTAssertNil(restarted.startNewSession(userProvider: user).ended)
        XCTAssertTrue(user.releasedCreates.isEmpty)
    }

    // MARK: Anonymous

    private func makeAnonymousSession() -> OSSessionService {
        flagsStore.applyRemoteFlags([flagKey], metadata: nil)
        user.externalId = nil
        return makeForegroundSession()
    }

    func testAnonymousSessionHoldsItsCreateWithItsAttribution() {
        flagsStore.applyRemoteFlags([flagKey], metadata: nil)
        user.externalId = nil
        let service = makeService()
        service.onNotificationOpened("notification-1")
        service.onFocus()

        let start = service.startNewSession(userProvider: user)

        XCTAssertEqual(start.started.createHeld, true)
        XCTAssertNil(start.directAttributionId)
        XCTAssertEqual(start.started.directAttributionId, "notification-1")
        XCTAssertTrue(user.releasedCreates.isEmpty)
    }

    func testIdentifiedSessionDoesNotHoldItsCreate() {
        flagsStore.applyRemoteFlags([flagKey], metadata: nil)

        let start = makeForegroundSession().currentRecord

        XCTAssertNil(start?.createHeld)
    }

    func testAnonymousSessionStartedInTheBackgroundStillHoldsAfterItsFirstFocus() {
        flagsStore.applyRemoteFlags([flagKey], metadata: nil)
        user.externalId = nil
        let service = makeService()
        service.startNewSession(userProvider: user)

        service.onNotificationOpened("notification-1")
        service.onFocus()

        XCTAssertTrue(user.releasedCreates.isEmpty)
        XCTAssertEqual(service.currentRecord?.createHeld, true)
        XCTAssertEqual(service.currentRecord?.directAttributionId, "notification-1")
    }

    func testFirstBackgroundReleasesTheHeldCreateOnce() {
        let service = makeAnonymousSession()
        let sessionId = service.currentRecord?.sessionId

        service.onUnfocus()
        XCTAssertTrue(user.releasedCreates.isEmpty)
        XCTAssertTrue(service.onEnteredBackground())
        service.onFocus()
        service.onUnfocus()
        _ = service.onEnteredBackground()

        XCTAssertEqual(user.releasedCreates.map(\.sessionId), [sessionId].compactMap { $0 })
        XCTAssertNil(service.currentRecord?.createHeld)
        XCTAssertNil(service.currentRecord?.directAttributionId)
    }

    func testEndReleasesTheSessionCreate() {
        let service = makeAnonymousSession()
        let first = service.currentRecord
        service.onUnfocus()
        wallNow += 60
        service.onFocus()

        let start = service.startNewSession(userProvider: user)

        XCTAssertEqual(start.ended?.sessionId, first?.sessionId)
        XCTAssertTrue(start.endedCreateHeld)
        XCTAssertTrue(user.releasedCreates.isEmpty)
    }

    func testColdStartAfterAKillWhileHeldEndsWithTheCreate() {
        let first = makeAnonymousSession().currentRecord

        let restarted = makeService()
        restarted.onFocus()
        let start = restarted.startNewSession(userProvider: user)

        XCTAssertEqual(start.ended?.sessionId, first?.sessionId)
        XCTAssertTrue(start.endedCreateHeld)
    }

    func testAnonymousSessionUnderIdentityVerificationStaysHeldUntilItsUserIsCreated() {
        user.sessionIdentityVerification = .on
        user.onesignalIds = [:]
        let service = makeAnonymousSession()

        service.onUnfocus()
        XCTAssertFalse(service.onEnteredBackground())
        wallNow += 60
        service.onFocus()
        let start = service.startNewSession(userProvider: user)

        XCTAssertTrue(user.releasedCreates.isEmpty)
        XCTAssertNil(start.ended)
        XCTAssertFalse(start.endedCreateHeld)
    }

    func testHeldCreateWaitsForConsent() {
        let service = makeAnonymousSession()
        service.onUnfocus()
        requiresPrivacyConsent = true

        XCTAssertFalse(service.onEnteredBackground())

        XCTAssertTrue(user.releasedCreates.isEmpty)
        XCTAssertEqual(service.currentRecord?.createHeld, true)
    }

    func testHeldCreateWaitsForAnUnknownRequirementThenGoesOutOnceItIsOff() {
        user.sessionIdentityVerification = .unknown
        user.onesignalIds = [:]
        let service = makeAnonymousSession()
        service.onUnfocus()

        XCTAssertFalse(service.onEnteredBackground())
        XCTAssertEqual(service.currentRecord?.createHeld, true)

        user.sessionIdentityVerification = .off
        service.onFocus()
        service.onUnfocus()
        XCTAssertTrue(service.onEnteredBackground())
        XCTAssertEqual(user.releasedCreates.count, 1)
    }

    func testHeldCreateWaitsForAnUnknownRequirementThenStaysHeldOnceItIsOn() {
        user.sessionIdentityVerification = .unknown
        user.onesignalIds = [:]
        let service = makeAnonymousSession()
        service.onUnfocus()
        _ = service.onEnteredBackground()

        user.sessionIdentityVerification = .on
        service.onFocus()
        service.onUnfocus()

        XCTAssertFalse(service.onEnteredBackground())
        XCTAssertTrue(user.releasedCreates.isEmpty)
        XCTAssertEqual(service.currentRecord?.createHeld, true)
    }

    /// There is no later chance to send it, and the operation repo holds it until the requirement is known.
    func testSessionEndingWhileTheRequirementIsUnknownReportsItsHeldCreate() {
        user.sessionIdentityVerification = .unknown
        user.onesignalIds = [:]
        let first = makeAnonymousSession().currentRecord

        let restarted = makeService()
        restarted.onFocus()
        let start = restarted.startNewSession(userProvider: user)

        XCTAssertEqual(start.ended?.sessionId, first?.sessionId)
        XCTAssertTrue(start.endedCreateHeld)
    }

    func testAnonymousSessionUnderIdentityVerificationWithBackendIdsIsReleasedOnTheFirstBackground() {
        user.sessionIdentityVerification = .on
        let service = makeAnonymousSession()

        service.onUnfocus()
        _ = service.onEnteredBackground()

        XCTAssertEqual(user.releasedCreates.count, 1)
    }
}

// MARK: - Notification attribution

extension OSSessionServiceTests {
    /// The app returns from the background past the threshold: the open comes before the focus, and
    /// the session starts after both.
    func testOpenFromTheBackgroundAttributesTheSessionItStarts() {
        let service = makeForegroundSession()
        service.onUnfocus()
        wallNow += 60

        service.onNotificationOpened("notification-1")
        service.onFocus()
        let start = service.startNewSession(userProvider: user)

        XCTAssertEqual(start.directAttributionId, "notification-1")
    }

    func testNormalOpenIsNotAttributed() {
        let service = makeForegroundSession()
        service.onUnfocus()
        wallNow += 60

        service.onFocus()

        XCTAssertNil(service.startNewSession(userProvider: user).directAttributionId)
    }

    func testOpenWithinTheThresholdDoesNotChangeTheSessionOrCarryOver() {
        let service = makeForegroundSession()
        let sessionId = service.currentRecord?.sessionId
        service.onUnfocus()
        wallNow += 10

        service.onNotificationOpened("notification-1")
        service.onFocus()

        XCTAssertEqual(service.currentRecord?.sessionId, sessionId)

        service.onUnfocus()
        wallNow += 60
        service.onFocus()
        XCTAssertNil(service.startNewSession(userProvider: user).directAttributionId)
    }

    func testOpenThatNeverFocusesIsNotAttributedToALaterSession() {
        let service = makeForegroundSession()
        service.onUnfocus()
        wallNow += 60

        service.onNotificationOpened("notification-1")
        service.onUnfocus()
        service.onFocus()

        XCTAssertNil(service.startNewSession(userProvider: user).directAttributionId)
    }

    /// A background action from Notification Center arrives after the unfocus, with no focus after it.
    func testOpenWithNoFocusAfterItExpires() {
        let service = makeForegroundSession()
        service.onUnfocus()

        service.onNotificationOpened("notification-1")
        wallNow += 60
        monotonicNow += 60
        service.onFocus()

        XCTAssertNil(service.startNewSession(userProvider: user).directAttributionId)
    }

    /// A cold start from a tap, or a tap after a background launch: init starts the session in the
    /// background, and iOS delivers the open before the focus it causes.
    func testOpenAfterABackgroundSessionStartsIsOnItsSessionCreate() {
        flagsStore.applyRemoteFlags([flagKey], metadata: nil)
        let service = makeService()
        let start = service.startNewSession(userProvider: user)

        wallNow += 20
        service.onNotificationOpened("notification-1")
        service.onFocus()

        XCTAssertEqual(user.releasedCreates.map(\.sessionId), [start.started.sessionId])
        XCTAssertEqual(user.releasedCreates.map(\.directAttributionId), ["notification-1"])
        service.onUnfocus()
        wallNow += 60
        service.onFocus()
        XCTAssertNil(service.startNewSession(userProvider: user).directAttributionId)
    }

    func testOpenBeforeABackgroundSessionStartsIsOnItsSessionCreate() {
        flagsStore.applyRemoteFlags([flagKey], metadata: nil)
        let service = makeService()

        service.onNotificationOpened("notification-1")
        let start = service.startNewSession(userProvider: user)
        service.onFocus()

        XCTAssertNil(start.directAttributionId)
        XCTAssertEqual(user.releasedCreates.map(\.directAttributionId), ["notification-1"])
    }

    /// The focus past the threshold starts a new session, which the open belongs to.
    func testOpenPastTheThresholdOfABackgroundSessionAttributesTheNextSession() {
        let service = makeService()
        service.startNewSession(userProvider: user)
        wallNow += 60

        service.onNotificationOpened("notification-1")
        service.onFocus()

        XCTAssertTrue(user.releasedCreates.isEmpty)
        XCTAssertEqual(service.startNewSession(userProvider: user).directAttributionId, "notification-1")
    }

    func testOpenForASessionFromAnEarlierProcessAttributesTheNextSession() {
        _ = makeForegroundSession()
        let restarted = makeService()
        restarted.setUserProvider(user)

        restarted.onNotificationOpened("notification-1")
        restarted.onFocus()

        XCTAssertEqual(restarted.startNewSession(userProvider: user).directAttributionId, "notification-1")
    }
}

// MARK: - Session end

extension OSSessionServiceTests {

    /// A foreground visit of `duration` seconds that leaves the foreground at `unfocusAt`.
    private func visit(_ service: OSSessionService, duration: TimeInterval, unfocusAt: TimeInterval) {
        service.onFocus()
        monotonicNow += duration
        wallNow = unfocusAt
        service.onUnfocus()
    }

    func testAClockSetBackMidSessionEndsNoEarlierThanStartPlusDuration() {
        let service = makeService()
        let first = service.startNewSession(userProvider: user).started
        visit(service, duration: 120, unfocusAt: first.startTime - 3_600 + 120)

        let ended = service.startNewSession(userProvider: user).ended

        XCTAssertEqual(ended?.endTime, first.startTime + 120)
    }

    func testFirstSessionEndsNothing() {
        XCTAssertNil(makeService().startNewSession(userProvider: user).ended)
    }

    func testNewSessionReturnsThePreviousOneWithItsFinalDurationAndLastUnfocus() {
        let service = makeService()
        let first = service.startNewSession(userProvider: user).started
        visit(service, duration: 30, unfocusAt: 6_000)
        visit(service, duration: 12, unfocusAt: 7_000)

        wallNow = 9_000
        let start = service.startNewSession(userProvider: user)

        XCTAssertEqual(start.ended?.sessionId, first.sessionId)
        XCTAssertEqual(start.ended?.activeDuration, 42)
        XCTAssertEqual(start.ended?.endTime, 7_000)
        XCTAssertEqual(start.started.startTime, 9_000)
        XCTAssertEqual(service.currentRecord, start.started)
    }

    func testSessionKilledInTheForegroundEndsAtItsStartTime() {
        let first = makeForegroundSession().currentRecord
        monotonicNow += 30

        wallNow = 9_000
        let ended = makeService().startNewSession(userProvider: user).ended

        XCTAssertEqual(ended?.sessionId, first?.sessionId)
        XCTAssertEqual(ended?.activeDuration, 0)
        XCTAssertEqual(ended?.endTime, first?.startTime)
    }

    func testSessionKilledAfterReturningToTheForegroundEndsAtItsLastFocus() {
        let service = makeService()
        let first = service.startNewSession(userProvider: user).started
        visit(service, duration: 30, unfocusAt: 6_000)
        wallNow = 6_020
        service.onFocus()
        monotonicNow += 60

        wallNow = 9_000
        let ended = makeService().startNewSession(userProvider: user).ended

        XCTAssertEqual(ended?.sessionId, first.sessionId)
        XCTAssertEqual(ended?.activeDuration, 30)
        XCTAssertEqual(ended?.endTime, 6_020)
    }

    func testKillBetweenAResumePastTheThresholdAndItsSessionDoesNotMoveTheEnd() {
        let service = makeService()
        service.startNewSession(userProvider: user)
        visit(service, duration: 30, unfocusAt: 6_000)
        wallNow = 9_000
        service.onFocus()

        let ended = makeService().startNewSession(userProvider: user).ended

        XCTAssertEqual(ended?.endTime, 6_000)
    }

    func testKillBetweenAColdStartFocusAndItsSessionDoesNotMoveTheEnd() {
        let service = makeService()
        service.startNewSession(userProvider: user)
        visit(service, duration: 30, unfocusAt: 6_000)
        wallNow = 9_000
        makeService().onFocus()

        let ended = makeService().startNewSession(userProvider: user).ended

        XCTAssertEqual(ended?.endTime, 6_000)
    }

    /// The tracker reports the focus that starts a new session before the session starts.
    func testResumePastTheThresholdDoesNotMoveThePreviousSessionsEnd() {
        let service = makeService()
        service.startNewSession(userProvider: user)
        visit(service, duration: 30, unfocusAt: 6_000)

        wallNow = 9_000
        service.onFocus()
        let start = service.startNewSession(userProvider: user)

        XCTAssertEqual(start.ended?.endTime, 6_000)
        XCTAssertEqual(start.started.lastFocusTime, 9_000)
        XCTAssertEqual(service.currentRecord?.lastFocusTime, 9_000)
    }

    func testColdStartDoesNotMoveThePreviousSessionsEnd() {
        let service = makeService()
        service.startNewSession(userProvider: user)
        visit(service, duration: 30, unfocusAt: 6_000)

        wallNow = 9_000
        let restarted = makeService()
        restarted.onFocus()
        let start = restarted.startNewSession(userProvider: user)

        XCTAssertEqual(start.ended?.endTime, 6_000)
        XCTAssertEqual(start.started.lastFocusTime, 9_000)
    }

    func testSessionStartedInTheBackgroundRecordsAFocusWithinTheThreshold() {
        let service = makeService()
        service.startNewSession(userProvider: user)

        wallNow = 5_020
        service.onFocus()

        XCTAssertEqual(service.currentRecord?.lastFocusTime, 5_020)
    }

    /// The previous process ended before the user was created.
    func testSessionFromAnEarlierProcessEndsWithTheIdsAssignedSince() {
        user.onesignalIds = [:]
        _ = makeForegroundSession()

        user.onesignalIds = ["model-a": "onesignal-a"]
        let restarted = makeService()
        restarted.setUserProvider(user)
        let ended = restarted.startNewSession(userProvider: user).ended

        XCTAssertEqual(ended?.onesignalId, "onesignal-a")
    }
}

final class OSSessionStartGateTests: XCTestCase {
    private var now: TimeInterval = 10_000
    private var gate: OSSessionStartGate!

    override func setUp() {
        super.setUp()
        now = 10_000
        OneSignalUserDefaults.initStandard().removeValue(forKey: OSUD_APP_LAST_CLOSED_TIME)
        gate = OSSessionStartGate(now: { [unowned self] in self.now })
    }

    override func tearDown() {
        OneSignalUserDefaults.initStandard().removeValue(forKey: OSUD_APP_LAST_CLOSED_TIME)
        super.tearDown()
    }

    private func closeApp() {
        OneSignalUserDefaults.initStandard().saveDouble(forKey: OSUD_APP_LAST_CLOSED_TIME, withValue: now)
    }

    func testResumingWithinTheThresholdDoesNotStartASession() {
        gate.recordInitialization()
        now += 60
        closeApp()

        now += 29
        XCTAssertFalse(gate.shouldStartNewSession())

        now += 1
        XCTAssertTrue(gate.shouldStartNewSession())
    }

    func testForegroundWithinTheThresholdOfInitializationDoesNotStartASession() {
        closeApp()
        now += 60
        gate.recordInitialization()

        now += 29
        XCTAssertFalse(gate.shouldStartNewSession())

        now += 1
        XCTAssertTrue(gate.shouldStartNewSession())
    }

    /// A prewarm's init start does nothing, so recovery and the foreground's gated start can both run.
    func testOnlyOneOfTwoDeduplicatedStartsWithinTheThresholdRuns() {
        XCTAssertTrue(gate.beginSessionStart(deduplicate: true))
        XCTAssertFalse(gate.beginSessionStart(deduplicate: true))

        now += 30
        XCTAssertTrue(gate.beginSessionStart(deduplicate: true))
    }

    func testStartFromInitIsNeverDeduplicated() {
        XCTAssertTrue(gate.beginSessionStart(deduplicate: false))
        XCTAssertTrue(gate.beginSessionStart(deduplicate: false))
        XCTAssertFalse(gate.beginSessionStart(deduplicate: true))
    }
}
