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

    /// Replaces the file check in tests. A simulator has no data protection, so the file is always readable there.
    static var isStoredConsentReadableOverride: (() -> Bool)?

    private static let keys = [OSResilientStorage.keyConsentRequired, OSResilientStorage.keyConsentGiven]

    /// Only the app writes these values, so the app can keep what it last read or wrote.
    /// An extension reads the file every time, because the app may have changed it.
    private let keepsValuesInMemory = !Bundle.main.bundlePath.hasSuffix(".appex")
    private let lock = NSLock()
    private var valuesInMemory: [String: String]?

    // MARK: - OSPrivacyConsentStateProvider

    public func mirroredConsentRequired() -> NSNumber? {
        return value(forKey: OSResilientStorage.keyConsentRequired)
    }

    public func mirroredConsentGiven() -> NSNumber? {
        return value(forKey: OSResilientStorage.keyConsentGiven)
    }

    public func mirrorConsentRequired(_ required: NSNumber?) {
        setValue(required, forKey: OSResilientStorage.keyConsentRequired)
    }

    public func mirrorConsentGiven(_ given: NSNumber?) {
        setValue(given, forKey: OSResilientStorage.keyConsentGiven)
    }

    public func isStoredConsentReadable() -> Bool {
        if let override = Self.isStoredConsentReadableOverride {
            return override()
        }
        #if targetEnvironment(macCatalyst)
        return true
        #else
        Self.readableLock.lock()
        defer { Self.readableLock.unlock() }
        if Self.hasSeenStoredConsentReadable {
            return true
        }
        guard let url = Self.sharedUserDefaultsFileURL else {
            return true
        }
        Self.hasSeenStoredConsentReadable = Self.isReadable(fileAt: url)
        return Self.hasSeenStoredConsentReadable
        #endif
    }

    // MARK: - Internal

    private static let readableLock = NSLock()
    /// The file is checked on every consent read until it opens once. A file that has been
    /// readable stays readable for the life of the process, and the check is too slow to repeat.
    private static var hasSeenStoredConsentReadable = false

    /// The plist that backs `OneSignalUserDefaults.initShared()`.
    static let sharedUserDefaultsFileURL: URL? = {
        let fileManager = FileManager.default
        let suiteName = OneSignalUserDefaults.appGroupName()
        let library = fileManager.containerURL(forSecurityApplicationGroupIdentifier: suiteName)?
            .appendingPathComponent("Library")
            ?? fileManager.urls(for: .libraryDirectory, in: .userDomainMask).first
        return library?.appendingPathComponent("Preferences").appendingPathComponent("\(suiteName).plist")
    }()

    /// A file that does not exist counts as readable, because nothing stored can fail to read.
    static func isReadable(fileAt url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return true
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return false
        }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 1)) != nil
    }

    private func value(forKey key: String) -> NSNumber? {
        lock.lock()
        defer { lock.unlock() }
        guard let value = loadValues()[key] else {
            return nil
        }
        return NSNumber(value: value == "1")
    }

    private func setValue(_ value: NSNumber?, forKey key: String) {
        lock.lock()
        defer { lock.unlock() }
        let newValue = value.map { $0.boolValue ? "1" : "0" }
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
