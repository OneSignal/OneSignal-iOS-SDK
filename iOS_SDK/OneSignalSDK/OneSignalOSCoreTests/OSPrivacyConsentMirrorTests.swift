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
        OSPrivacyConsentController.stateProvider = installedProvider
        clearStoredValues()
        // The installed provider keeps its values in memory, so they are cleared through it as well.
        installedProvider?.mirrorConsentRequired(false)
        installedProvider?.mirrorInfoPlistConsentRequired(false)
        installedProvider?.mirrorConsentGiven(nil)
        super.tearDown()
    }

    private func clearStoredValues() {
        OSResilientStorage.setStrings([
            OSResilientStorage.keyConsentRequired: "",
            OSResilientStorage.keyConsentRequiredByInfoPlist: "",
            OSResilientStorage.keyConsentGiven: ""
        ])
        _ = OSResilientStorage.snapshot()
    }

    func testHoldsNothingUntilAValueIsMirrored() {
        let mirror = OSPrivacyConsentMirror()

        XCTAssertFalse(mirror.mirroredConsentRequired())
        XCTAssertNil(mirror.mirroredConsentGiven())
    }

    func testStoresTheValuesInResilientStorage() {
        let mirror = OSPrivacyConsentMirror()

        mirror.mirrorConsentRequired(true)
        mirror.mirrorInfoPlistConsentRequired(true)
        mirror.mirrorConsentGiven(false)

        XCTAssertEqual(OSResilientStorage.string(forKey: OSResilientStorage.keyConsentRequired), "1")
        XCTAssertEqual(OSResilientStorage.string(forKey: OSResilientStorage.keyConsentRequiredByInfoPlist), "1")
        XCTAssertEqual(OSResilientStorage.string(forKey: OSResilientStorage.keyConsentGiven), "0")
        XCTAssertTrue(mirror.mirroredConsentRequired())
        XCTAssertEqual(mirror.mirroredConsentGiven(), false)
    }

    func testANotRequiredValueRemovesTheKey() {
        let mirror = OSPrivacyConsentMirror()
        mirror.mirrorConsentRequired(true)

        mirror.mirrorConsentRequired(false)

        XCTAssertFalse(mirror.mirroredConsentRequired())
        XCTAssertNil(OSResilientStorage.string(forKey: OSResilientStorage.keyConsentRequired))
    }

    func testEitherRequirementMakesConsentRequired() {
        let mirror = OSPrivacyConsentMirror()

        mirror.mirrorInfoPlistConsentRequired(true)
        mirror.mirrorConsentRequired(false)
        XCTAssertTrue(mirror.mirroredConsentRequired())

        mirror.mirrorInfoPlistConsentRequired(false)
        XCTAssertFalse(mirror.mirroredConsentRequired())
    }

    func testAnotherInstanceReadsWhatWasStored() {
        OSPrivacyConsentMirror().mirrorConsentRequired(true)
        OSPrivacyConsentMirror().mirrorConsentGiven(true)

        let reader = OSPrivacyConsentMirror()

        XCTAssertTrue(reader.mirroredConsentRequired())
        XCTAssertEqual(reader.mirroredConsentGiven(), true)
    }

    func testNilRemovesTheGrant() {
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
        mirror.mirrorConsentRequired(false)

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
}
