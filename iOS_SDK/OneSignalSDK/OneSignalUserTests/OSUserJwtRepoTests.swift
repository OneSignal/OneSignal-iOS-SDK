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
import OneSignalOSCore
@testable import OneSignalUser

private final class RecordingListener: NSObject, OSUserJwtInvalidatedListener {
    private(set) var told: [String] = []
    var onTold: ((String) -> Void)?

    func onUserJwtInvalidated(event: OSUserJwtInvalidatedEvent) {
        told.append(event.externalId)
        onTold?(event.externalId)
    }
}

/// Covers when the app is asked for a replacement token. Parking of the models themselves is
/// `OSIdentityModelRepoTests`.
final class OSUserJwtRepoTests: XCTestCase {
    private var identityModelRepo: OSIdentityModelRepo!
    private var repo: OSUserJwtRepo!
    private var listener: RecordingListener!
    /// Deliveries the repo has dispatched and not yet run. Locked: concurrent tests dispatch from many threads.
    private var queued: [() -> Void] = []
    private let queuedLock = NSLock()
    private var deferDeliveries = false

    private var asked: [String] { listener.told }

    override func setUp() {
        super.setUp()
        identityModelRepo = OSIdentityModelRepo()
        queued = []
        deferDeliveries = false
        repo = OSUserJwtRepo(identityModelRepo: identityModelRepo) { [weak self] delivery in
            guard let self, self.deferDeliveries else {
                delivery()
                return
            }
            self.queuedLock.withLock { self.queued.append(delivery) }
        }
        listener = RecordingListener()
        repo.addListener(listener)
    }

    private func runQueuedDeliveries() {
        let deliveries = queuedLock.withLock { () -> [() -> Void] in
            defer { queued = [] }
            return queued
        }
        deliveries.forEach { $0() }
    }

    @discardableResult
    private func addModel(externalId: String, token: String?) -> OSIdentityModel {
        let model = OSIdentityModel(aliases: [OS_EXTERNAL_ID: externalId], changeNotifier: OSEventProducer())
        model.jwtBearerToken = token
        identityModelRepo.add(model: model)
        return model
    }

    // MARK: - validJwt

    func testValidJwtReadsThroughToTheIdentityModel() {
        addModel(externalId: "user-a", token: "token-a")

        XCTAssertEqual(repo.validJwt(externalId: "user-a"), "token-a")
        XCTAssertNil(repo.validJwt(externalId: "user-b"))
    }

    // MARK: - askForToken

    /// A Request that parks for want of a token has nothing to reject, so it asks directly.
    func testAskingForATokenAsksOncePerExternalId() {
        XCTAssertTrue(repo.askForToken(externalId: "user-a"))
        XCTAssertFalse(repo.askForToken(externalId: "user-a"))
        XCTAssertTrue(repo.askForToken(externalId: "user-b"))

        XCTAssertEqual(asked, ["user-a", "user-b"])
    }

    /// Whichever path asks first, the other stays quiet for the rest of the session.
    func testAParkedRequestAndARejectedTokenShareTheOneAsk() {
        addModel(externalId: "user-a", token: "token-a")

        XCTAssertTrue(repo.askForToken(externalId: "user-a"))
        XCTAssertFalse(repo.invalidateJwt(externalId: "user-a", rejectedToken: "token-a"))

        XCTAssertEqual(asked, ["user-a"])
    }

    /// A login that builds a new Identity Model for the user is a fresh chance to be asked.
    func testClearingAnAskLetsTheUserBeAskedAgain() {
        XCTAssertTrue(repo.askForToken(externalId: "user-a"))
        XCTAssertFalse(repo.askForToken(externalId: "user-a"))

        repo.clearAsk(externalId: "user-a")

        XCTAssertTrue(repo.askForToken(externalId: "user-a"))
        XCTAssertEqual(asked, ["user-a", "user-a"])
        XCTAssertEqual(repo.pendingTokenAsks(), ["user-a"])
    }

    // MARK: - invalidateJwt

    func testInvalidatingParksTheTokenAndAsksTheApp() {
        let model = addModel(externalId: "user-a", token: "token-a")

        XCTAssertTrue(repo.invalidateJwt(externalId: "user-a", rejectedToken: "token-a"))
        XCTAssertNil(model.getValidJwt())
        XCTAssertEqual(asked, ["user-a"])
    }

    /// Several Requests can be rejected before the app answers; asking once is enough.
    func testInvalidatingTwiceAsksOnce() {
        addModel(externalId: "user-a", token: "token-a")

        XCTAssertTrue(repo.invalidateJwt(externalId: "user-a", rejectedToken: "token-a"))
        XCTAssertFalse(repo.invalidateJwt(externalId: "user-a", rejectedToken: "token-a"))
        XCTAssertEqual(asked, ["user-a"])
    }

    /// The replacement arrived while the rejected Request was in flight, so the retry can use it.
    func testInvalidatingAStaleTokenLeavesTheReplacementAndDoesNotAsk() {
        let model = addModel(externalId: "user-a", token: "token-b")

        XCTAssertFalse(repo.invalidateJwt(externalId: "user-a", rejectedToken: "token-a"))
        XCTAssertEqual(model.getValidJwt(), "token-b")
        XCTAssertTrue(asked.isEmpty)
    }

    func testInvalidatingAnUnknownExternalIdAsksNobody() {
        addModel(externalId: "user-a", token: "token-a")

        XCTAssertFalse(repo.invalidateJwt(externalId: "user-b", rejectedToken: "token-a"))
        XCTAssertTrue(asked.isEmpty)
    }

    /// A model restored from cache already holds the sentinel, so there is no transition left to make.
    /// The app still has to be told once this session that it owes a token.
    func testInvalidatingAnAlreadyParkedTokenStillAsksOnceThisSession() {
        addModel(externalId: "user-a", token: OS_JWT_TOKEN_INVALID)

        XCTAssertTrue(repo.invalidateJwt(externalId: "user-a", rejectedToken: "token-a"))
        XCTAssertEqual(asked, ["user-a"])
    }

    // MARK: - updateJwt

    func testANewTokenRearmsTheRequestForAnother() {
        addModel(externalId: "user-a", token: "token-a")
        _ = repo.invalidateJwt(externalId: "user-a", rejectedToken: "token-a")

        repo.updateJwt(externalId: "user-a", token: "token-b")
        XCTAssertEqual(repo.validJwt(externalId: "user-a"), "token-b")

        XCTAssertTrue(repo.invalidateJwt(externalId: "user-a", rejectedToken: "token-b"))
        XCTAssertEqual(asked, ["user-a", "user-a"])
    }

    /// An app answering with nothing usable must not be able to trade asks and replies with the SDK.
    func testAnEmptyTokenDoesNotRearmTheRequestForAnother() {
        addModel(externalId: "user-a", token: "token-a")
        _ = repo.invalidateJwt(externalId: "user-a", rejectedToken: "token-a")

        XCTAssertFalse(repo.updateJwt(externalId: "user-a", token: ""))

        XCTAssertFalse(repo.askForToken(externalId: "user-a"))
        XCTAssertEqual(asked, ["user-a"])
    }

    /// An app answering for an external ID the SDK has no model for stores nothing, so treating it as an
    /// answer would have the SDK and the app trade asks and replies on every flush.
    func testATokenForAnUnknownExternalIdIsNotStoredAndDoesNotRearmTheRequestForAnother() {
        addModel(externalId: "user-a", token: "token-a")
        _ = repo.invalidateJwt(externalId: "user-a", rejectedToken: "token-a")

        XCTAssertFalse(repo.updateJwt(externalId: "typo-id", token: "token-b"))

        XCTAssertNil(repo.validJwt(externalId: "user-a"))
        XCTAssertFalse(repo.askForToken(externalId: "user-a"))
        XCTAssertEqual(asked, ["user-a"])
    }

    /// A NUL can't go in an `Authorization` header, so storing one would replace a working token with one
    /// that can never be sent.
    func testATokenContainingANulIsIgnored() {
        let model = addModel(externalId: "user-a", token: "token-a")

        XCTAssertFalse(repo.updateJwt(externalId: "user-a", token: "token\0b"))

        XCTAssertEqual(model.getValidJwt(), "token-a")
    }

    /// The sentinel is what a rejection writes, so storing it as an update would park a working token.
    func testTheInvalidSentinelIsIgnored() {
        let model = addModel(externalId: "user-a", token: "token-a")

        XCTAssertFalse(repo.updateJwt(externalId: "user-a", token: OS_JWT_TOKEN_INVALID))

        XCTAssertEqual(model.getValidJwt(), "token-a")
    }

    /// A usable replacement must reach a user whose token was already rejected.
    func testAReplacementTokenOverwritesTheParkedSentinel() {
        addModel(externalId: "user-a", token: "token-a")
        _ = repo.invalidateJwt(externalId: "user-a", rejectedToken: "token-a")

        repo.updateJwt(externalId: "user-a", token: "token-b")

        XCTAssertEqual(repo.validJwt(externalId: "user-a"), "token-b")
    }

    func testUsersAreAskedForIndependently() {
        addModel(externalId: "user-a", token: "token-a")
        addModel(externalId: "user-b", token: "token-b")

        _ = repo.invalidateJwt(externalId: "user-a", rejectedToken: "token-a")
        _ = repo.invalidateJwt(externalId: "user-b", rejectedToken: "token-b")

        XCTAssertEqual(asked, ["user-a", "user-b"])
    }

    // MARK: - listeners

    /// A listener added before the replay runs is removed again: it must hear nothing.
    func testAListenerRemovedBeforeItsReplayRunsIsNotTold() {
        repo.askForToken(externalId: "user-a")
        let late = RecordingListener()
        deferDeliveries = true

        repo.addListener(late)
        repo.removeListener(late)
        runQueuedDeliveries()

        XCTAssertTrue(late.told.isEmpty)
    }

    /// A live ask to a listener removed before the delivery runs is skipped too.
    func testAListenerRemovedBeforeALiveAskRunsIsNotTold() {
        deferDeliveries = true

        repo.askForToken(externalId: "user-a")
        repo.removeListener(listener)
        runQueuedDeliveries()

        XCTAssertTrue(asked.isEmpty)
    }

    /// The re-ask reaches the listener by its own delivery, so the replay of the old ask must stay quiet.
    func testAnAskAnsweredAndAskedAgainBeforeTheReplayRunsIsDeliveredOnce() {
        addModel(externalId: "user-a", token: nil)
        repo.askForToken(externalId: "user-a")
        let late = RecordingListener()
        deferDeliveries = true

        repo.addListener(late)
        repo.updateJwt(externalId: "user-a", token: "token-b")
        repo.invalidateJwt(externalId: "user-a", rejectedToken: "token-b")
        runQueuedDeliveries()

        XCTAssertEqual(late.told, ["user-a"])
    }

    /// Each ask is checked just before it is delivered, so one a callback answered is not delivered after it.
    func testAnAskAnsweredByAnEarlierCallbackInTheReplayIsSkipped() {
        addModel(externalId: "user-a", token: nil)
        addModel(externalId: "user-b", token: nil)
        repo.askForToken(externalId: "user-a")
        repo.askForToken(externalId: "user-b")
        let late = RecordingListener()
        late.onTold = { [unowned self] _ in
            self.repo.updateJwt(externalId: "user-b", token: "token-b")
        }

        repo.addListener(late)

        XCTAssertEqual(late.told, ["user-a"])
    }

    /// A listener that removes itself while several asks are replayed hears only the first.
    func testAListenerThatRemovesItselfMidReplayHearsNoMore() {
        repo.askForToken(externalId: "user-a")
        repo.askForToken(externalId: "user-b")
        let late = RecordingListener()
        late.onTold = { [unowned self, unowned late] _ in
            self.repo.removeListener(late)
        }

        repo.addListener(late)

        XCTAssertEqual(late.told, ["user-a"])
    }

    /// Racing adds, removes and asks leave one membership: once the last remove returns, nothing reaches the listener.
    func testConcurrentRemoveAndReAddEndingRemovedDeliversNothing() {
        repo.askForToken(externalId: "user-a")
        let late = RecordingListener()
        deferDeliveries = true

        DispatchQueue.concurrentPerform(iterations: 200) { iteration in
            repo.addListener(late)
            repo.askForToken(externalId: "user-\(iteration)")
            repo.removeListener(late)
        }
        repo.removeListener(late)
        runQueuedDeliveries()

        XCTAssertTrue(late.told.isEmpty)
    }
}
