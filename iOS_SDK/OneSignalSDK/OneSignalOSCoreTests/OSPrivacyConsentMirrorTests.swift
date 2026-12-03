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
import XCTest
import OneSignalCore
@testable import OneSignalOSCore

final class OSPrivacyConsentMirrorTests: XCTestCase {
    private var installedProvider: OSPrivacyConsentStateProvider?

    override func setUp() {
        super.setUp()
        installedProvider = OSPrivacyConsentController.stateProvider
        clearStoredValues()
    }

    override func tearDown() {
        OSPrivacyConsentMirror.isStoredConsentReadableOverride = nil
        OSPrivacyConsentController.stateProvider = installedProvider
        clearStoredValues()
        // The installed provider keeps its values in memory, so they are cleared through it as well.
        installedProvider?.mirrorConsentRequired(nil)
        installedProvider?.mirrorConsentGiven(nil)
        super.tearDown()
    }

    private func clearStoredValues() {
        OSResilientStorage.setStrings([
            OSResilientStorage.keyConsentRequired: "",
            OSResilientStorage.keyConsentGiven: ""
        ])
        _ = OSResilientStorage.snapshot()
    }

    func testHoldsNothingUntilAValueIsMirrored() {
        let mirror = OSPrivacyConsentMirror()

        XCTAssertNil(mirror.mirroredConsentRequired())
        XCTAssertNil(mirror.mirroredConsentGiven())
    }

    func testStoresTrueAndFalseInResilientStorage() {
        let mirror = OSPrivacyConsentMirror()

        mirror.mirrorConsentRequired(true)
        mirror.mirrorConsentGiven(false)

        XCTAssertEqual(OSResilientStorage.string(forKey: OSResilientStorage.keyConsentRequired), "1")
        XCTAssertEqual(OSResilientStorage.string(forKey: OSResilientStorage.keyConsentGiven), "0")
        XCTAssertEqual(mirror.mirroredConsentRequired(), true)
        XCTAssertEqual(mirror.mirroredConsentGiven(), false)
    }

    func testAnotherInstanceReadsWhatWasStored() {
        OSPrivacyConsentMirror().mirrorConsentRequired(true)
        OSPrivacyConsentMirror().mirrorConsentGiven(true)

        let reader = OSPrivacyConsentMirror()

        XCTAssertEqual(reader.mirroredConsentRequired(), true)
        XCTAssertEqual(reader.mirroredConsentGiven(), true)
    }

    func testNilRemovesTheValue() {
        let mirror = OSPrivacyConsentMirror()
        mirror.mirrorConsentGiven(true)

        mirror.mirrorConsentGiven(nil)

        XCTAssertNil(mirror.mirroredConsentGiven())
        XCTAssertNil(OSResilientStorage.string(forKey: OSResilientStorage.keyConsentGiven))
    }

    func testLeavesTheOtherStoredKeysAlone() {
        let otherKey = "consent_mirror_test_other_key"
        OSResilientStorage.setString("kept", forKey: otherKey)
        let mirror = OSPrivacyConsentMirror()

        mirror.mirrorConsentRequired(true)
        mirror.mirrorConsentRequired(nil)

        XCTAssertEqual(OSResilientStorage.string(forKey: otherKey), "kept")
        OSResilientStorage.setString(nil, forKey: otherKey)
        _ = OSResilientStorage.snapshot()
    }

    func testInstallKeepsAProviderThatIsAlreadyInstalled() {
        let existing = OSPrivacyConsentMirror()
        OSPrivacyConsentController.stateProvider = existing

        OSPrivacyConsentMirror.install()

        XCTAssertTrue(OSPrivacyConsentController.stateProvider === existing)
    }

    func testInstallProvidesTheMirrorWhenNoneIsInstalled() {
        OSPrivacyConsentController.stateProvider = nil

        OSPrivacyConsentMirror.install()

        XCTAssertTrue(OSPrivacyConsentController.stateProvider is OSPrivacyConsentMirror)
    }

    func testTheAppInstallsTheMirrorAtLoad() {
        XCTAssertTrue(installedProvider is OSPrivacyConsentMirror)
    }

    // MARK: - Readability of the shared UserDefaults file

    func testAMissingFileCountsAsReadable() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).plist")

        XCTAssertTrue(OSPrivacyConsentMirror.isReadable(fileAt: url))
    }

    func testAFileThatOpensIsReadable() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).plist")
        try Data("stored".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertTrue(OSPrivacyConsentMirror.isReadable(fileAt: url))
    }

    /// Stands in for a file locked by data protection, which a simulator cannot produce.
    func testAFileThatCannotBeOpenedIsUnreadable() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).plist")
        try Data("stored".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            try? FileManager.default.removeItem(at: url)
        }

        XCTAssertFalse(OSPrivacyConsentMirror.isReadable(fileAt: url))
    }

    func testTheSharedUserDefaultsFileIsReadableOnASimulator() {
        OneSignalUserDefaults.initShared().saveBool(forKey: "consent_mirror_test_probe", withValue: true)
        defer { OneSignalUserDefaults.initShared().removeValue(forKey: "consent_mirror_test_probe") }

        XCTAssertTrue(OSPrivacyConsentMirror().isStoredConsentReadable())
    }

    func testTheOverrideReplacesTheFileCheck() {
        OSPrivacyConsentMirror.isStoredConsentReadableOverride = { false }

        XCTAssertFalse(OSPrivacyConsentMirror().isStoredConsentReadable())
    }
}
