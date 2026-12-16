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

/// Decides whether a foreground starts a new session: the app must have been closed, and the SDK
/// initialized, at least `threshold` seconds ago.
@objc(OSSessionStartGate)
public final class OSSessionStartGate: NSObject {
    @objc public static let shared = OSSessionStartGate()
    static let threshold: TimeInterval = 30

    private let storage: OneSignalUserDefaults
    private let now: () -> TimeInterval
    private let lock = NSLock()
    private var initializationTime: TimeInterval = 0
    private var lastStartTime: TimeInterval?

    init(
        storage: OneSignalUserDefaults = .initStandard(),
        now: @escaping () -> TimeInterval = { Date().timeIntervalSince1970 }
    ) {
        self.storage = storage
        self.now = now
        super.init()
    }

    @objc public func recordInitialization() {
        let now = now()
        lock.withLock { initializationTime = now }
    }

    @objc public func shouldStartNewSession() -> Bool {
        let now = now()
        let lastClosedTime = storage.getSavedDouble(forKey: OSUD_APP_LAST_CLOSED_TIME, defaultValue: 0)
        let initializationTime = lock.withLock { self.initializationTime }
        let elapsed = min(now - lastClosedTime, now - initializationTime)
        OneSignalLog.onesignalLog(.LL_DEBUG, message: "OSSessionStartGate seconds since last closed or initialized: \(elapsed)")
        return elapsed >= Self.threshold
    }

    /// Records a session start, unless `deduplicate` is set and a session started within the threshold.
    /// Recovery from a prewarm and the foreground that triggered it each start a session, in either
    /// order, so both pass `deduplicate` and the later one is skipped. Returns whether to start.
    @objc public func beginSessionStart(deduplicate: Bool) -> Bool {
        let now = now()
        return lock.withLock {
            if deduplicate, let lastStartTime, now - lastStartTime < Self.threshold {
                return false
            }
            lastStartTime = now
            return true
        }
    }
}
