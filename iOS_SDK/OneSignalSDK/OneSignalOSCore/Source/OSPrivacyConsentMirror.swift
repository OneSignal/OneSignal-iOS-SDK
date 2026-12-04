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

/// Keeps the privacy consent values in `OSResilientStorage` for `OSPrivacyConsentController`.
@objc(OSPrivacyConsentMirror)
public final class OSPrivacyConsentMirror: NSObject, OSPrivacyConsentStateProvider {

    /// Makes this the provider `OSPrivacyConsentController` reads, unless one is already installed.
    @objc public static func install() {
        if OSPrivacyConsentController.stateProvider == nil {
            OSPrivacyConsentController.stateProvider = OSPrivacyConsentMirror()
        }
    }

    private static let keys = [
        OSResilientStorage.keyConsentRequired,
        OSResilientStorage.keyConsentRequiredByInfoPlist,
        OSResilientStorage.keyConsentGiven
    ]

    /// Only the app writes these values, so the app can keep what it last read or wrote.
    /// An extension reads the file every time, because the app may have changed it.
    private let keepsValuesInMemory = !Bundle.main.bundlePath.hasSuffix(".appex")
    private let lock = NSLock()
    private var valuesInMemory: [String: String]?

    // MARK: - OSPrivacyConsentStateProvider

    public func mirroredConsentRequired() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let values = loadValues()
        return values[OSResilientStorage.keyConsentRequired] == "1"
            || values[OSResilientStorage.keyConsentRequiredByInfoPlist] == "1"
    }

    public func mirroredConsentGiven() -> NSNumber? {
        lock.lock()
        defer { lock.unlock() }
        guard let value = loadValues()[OSResilientStorage.keyConsentGiven] else {
            return nil
        }
        return NSNumber(value: value == "1")
    }

    public func mirrorConsentRequired(_ required: Bool) {
        setValue(required ? "1" : nil, forKey: OSResilientStorage.keyConsentRequired)
    }

    public func mirrorInfoPlistConsentRequired(_ required: Bool) {
        setValue(required ? "1" : nil, forKey: OSResilientStorage.keyConsentRequiredByInfoPlist)
    }

    public func mirrorConsentGiven(_ given: NSNumber?) {
        setValue(given.map { $0.boolValue ? "1" : "0" }, forKey: OSResilientStorage.keyConsentGiven)
    }

    // MARK: - Internal

    private func setValue(_ newValue: String?, forKey key: String) {
        lock.lock()
        defer { lock.unlock() }
        guard loadValues()[key] != newValue else {
            return
        }
        OSResilientStorage.setString(newValue, forKey: key)
        // The storage writes on its own queue. This read returns after that write has finished.
        _ = OSResilientStorage.snapshot()
        valuesInMemory?[key] = newValue
    }

    /// The caller holds `lock`.
    private func loadValues() -> [String: String] {
        if let valuesInMemory {
            return valuesInMemory
        }
        let values = OSResilientStorage.snapshot().filter { Self.keys.contains($0.key) }
        if keepsValuesInMemory {
            valuesInMemory = values
        }
        return values
    }
}
