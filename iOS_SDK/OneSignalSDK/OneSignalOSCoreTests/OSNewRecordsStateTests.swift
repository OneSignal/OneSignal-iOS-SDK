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
@testable import OneSignalOSCore

final class OSNewRecordsStateTests: XCTestCase {
    private var monotonicNow: TimeInterval = 1_000
    private var state: OSNewRecordsState!

    override func setUp() {
        super.setUp()
        monotonicNow = 1_000
        state = OSNewRecordsState(postCreateDelay: 3)
        state.now = { [unowned self] in self.monotonicNow }
    }

    func testRetryWindowFollowsTheMonotonicClock() {
        state.add("id")

        monotonicNow += TimeInterval(OP_REPO_POST_CREATE_RETRY_UP_TO_SECONDS)
        XCTAssertTrue(state.isInMissingRetryWindow("id"))

        monotonicNow += 1
        XCTAssertFalse(state.isInMissingRetryWindow("id"))
    }

    func testAccessOpensOnceTheDelayPassesOnTheMonotonicClock() {
        state.add("id")

        monotonicNow += 2
        XCTAssertFalse(state.canAccess("id"))

        monotonicNow += 1
        XCTAssertTrue(state.canAccess("id"))
    }

    func testOverwriteRestartsTheWindow() {
        state.add("id")
        monotonicNow += TimeInterval(OP_REPO_POST_CREATE_RETRY_UP_TO_SECONDS)

        state.add("id", true)
        monotonicNow += 1

        XCTAssertTrue(state.isInMissingRetryWindow("id"))
    }
}
