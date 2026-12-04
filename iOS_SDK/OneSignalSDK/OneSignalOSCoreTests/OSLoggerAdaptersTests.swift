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

final class OSLoggerAdaptersTests: XCTestCase {
    private var temporaryDirectory: URL!

    override func setUpWithError() throws {
        temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: temporaryDirectory)
    }

    func testLifecycleRejectsStartOnceShutdownHasBegun() {
        let lifecycle = OSRemoteLoggerLifecycle()

        XCTAssertTrue(lifecycle.beginShutdown())
        // The final drain is deferred, so `isShutdown` is still false at this point.
        // Starting anyway would register a crash handler that nothing unregisters,
        // permanently blocking every later logger from installing its own.
        XCTAssertFalse(lifecycle.start())
        XCTAssertFalse(lifecycle.isActive)
    }

    func testLifecycleShutdownWaitsForInFlightFlush() {
        let lifecycle = OSRemoteLoggerLifecycle()
        XCTAssertTrue(lifecycle.start())
        XCTAssertTrue(lifecycle.beginFlush())
        XCTAssertTrue(lifecycle.beginShutdown())

        // A flush admitted before shutdown began still holds its slot, so teardown
        // must not proceed to the drain while it is outstanding.
        let drained = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            lifecycle.waitForFlushesToDrain(timeout: 5)
            drained.signal()
        }
        XCTAssertEqual(drained.wait(timeout: .now() + 0.3), .timedOut)

        lifecycle.endFlush()
        XCTAssertEqual(drained.wait(timeout: .now() + 2), .success)
    }

    func testLifecycleRefusesNewFlushOnceShutdownBegins() {
        let lifecycle = OSRemoteLoggerLifecycle()
        XCTAssertTrue(lifecycle.start())
        XCTAssertTrue(lifecycle.beginShutdown())

        // Nothing new may cross into KMP, so the drain has a shrinking set to wait on.
        XCTAssertFalse(lifecycle.beginFlush())

        let drained = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            lifecycle.waitForFlushesToDrain(timeout: 5)
            drained.signal()
        }
        XCTAssertEqual(drained.wait(timeout: .now() + 2), .success)
    }

    func testLifecycleStopsAcceptingRecordsWhenShutdownBegins() {
        let lifecycle = OSRemoteLoggerLifecycle()

        XCTAssertTrue(lifecycle.start())
        XCTAssertTrue(lifecycle.isActive)

        // Gates emission, uploader start, and explicit flushes together, so nothing
        // new is accepted once the SDK has been told to stop.
        XCTAssertTrue(lifecycle.beginShutdown())
        XCTAssertFalse(lifecycle.isActive)
        XCTAssertFalse(lifecycle.start())
    }

    func testFileStoreSynchronouslySavesAndListsPayload() throws {
        let store = FileLogStore(rootPath: temporaryDirectory.path)
        let payload = makeKotlinBytes([1, 2, 3, 255])

        XCTAssertTrue(store.save(bytes: payload))
        let files = try FileManager.default.contentsOfDirectory(atPath: temporaryDirectory.path)
        XCTAssertEqual(files.count, 1)
        XCTAssertTrue(files[0].hasSuffix(".otlp"))

        let listed = expectation(description: "lists saved payload")
        store.listReadable(minAgeMillis: 0) { records, error in
            XCTAssertNil(error)
            XCTAssertEqual(records?.count, 1)
            XCTAssertEqual(records?.first?.id, files[0])
            XCTAssertEqual(records?.first?.bytes.bytes, [1, 2, 3, 255])
            listed.fulfill()
        }
        wait(for: [listed], timeout: 2)
    }

    func testFileStoreDeletesOnlyInterruptedTemporaryWrites() throws {
        let store = FileLogStore(rootPath: temporaryDirectory.path)
        XCTAssertTrue(store.save(bytes: makeKotlinBytes([1])))

        let temporaryURL = temporaryDirectory.appendingPathComponent("interrupted.otlp.tmp")
        try Data([2]).write(to: temporaryURL)
        let foreignURL = temporaryDirectory.appendingPathComponent("unowned")
        try Data([2]).write(to: foreignURL)

        let cleaned = expectation(description: "cleans interrupted write")
        store.deleteUnrecognizedEntries(minAgeMillis: 0) { count, error in
            XCTAssertNil(error)
            XCTAssertEqual(count?.int32Value, 1)
            XCTAssertFalse(FileManager.default.fileExists(atPath: temporaryURL.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: foreignURL.path))
            cleaned.fulfill()
        }
        wait(for: [cleaned], timeout: 2)

        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: temporaryDirectory.path)
                .filter { $0.hasSuffix(".otlp") }
                .count,
            1
        )
    }

    func testFileStoreRejectsEmptyPayload() {
        let store = FileLogStore(rootPath: temporaryDirectory.path)

        XCTAssertFalse(store.save(bytes: makeKotlinBytes([])))
    }

    func testHttpSenderPostsEncodedBytesAndPassesHeaders() {
        let sent = expectation(description: "sends payload")
        let sender = OneSignalLogHttpSender { request, completion in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/custom")
            XCTAssertEqual(request.value(forHTTPHeaderField: "SDK-Version"), "onesignal/ios/test")
            XCTAssertEqual(request.httpBody, Data([4, 5, 6]))
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 202,
                httpVersion: nil,
                headerFields: nil
            )!
            completion(nil, response, nil)
        }

        let request = LogHttpRequest(
            url: "https://example.com/sdk/log",
            headers: [
                "Content-Type": "application/custom",
                "SDK-Version": "onesignal/ios/test"
            ],
            contentType: "application/x-protobuf",
            body: makeKotlinBytes([4, 5, 6])
        )
        sender.send(request: request) { response, error in
            XCTAssertNil(error)
            XCTAssertEqual(response?.statusCode, 202)
            XCTAssertTrue(response?.success == true)
            sent.fulfill()
        }

        wait(for: [sent], timeout: 2)
    }

    func testHttpSenderReturnsAndLogsFailureBodyWhenDiagnosticsEnabled() {
        let logger = TestLogger()
        let sender = OneSignalLogHttpSender(
            requestSender: { request, completion in
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 403,
                    httpVersion: nil,
                    headerFields: nil
                )!
                completion(Data("denied".utf8), response, nil)
            },
            logger: logger,
            isDiagnosticsEnabled: { true }
        )
        let request = LogHttpRequest(
            url: "https://example.com/sdk/log",
            headers: [:],
            contentType: "application/x-protobuf",
            body: makeKotlinBytes([1])
        )
        let sent = expectation(description: "returns failed response")

        sender.send(request: request) { response, error in
            XCTAssertNil(error)
            XCTAssertEqual(response?.statusCode, 403)
            XCTAssertEqual(response?.message, "denied")
            XCTAssertEqual(logger.warnings.count, 1)
            sent.fulfill()
        }

        wait(for: [sent], timeout: 2)
    }

    func testHttpSenderDoesNotStartRequestWhenDisabled() {
        var requestStarted = false
        let sender = OneSignalLogHttpSender(
            requestSender: { _, _ in requestStarted = true },
            executeIfEnabled: { _ in false }
        )
        let request = LogHttpRequest(
            url: "https://example.com/sdk/log",
            headers: [:],
            contentType: "application/x-protobuf",
            body: makeKotlinBytes([1])
        )
        let sent = expectation(description: "returns disabled response")

        sender.send(request: request) { response, error in
            XCTAssertNil(error)
            XCTAssertFalse(response?.success == true)
            XCTAssertEqual(response?.statusCode, -2)
            XCTAssertEqual(response?.message, "Remote logging is disabled")
            sent.fulfill()
        }

        wait(for: [sent], timeout: 2)
        XCTAssertFalse(requestStarted)
    }

    func testLoggerDelegatesToOneSignalLog() {
        let listener = LoggerAdapterListener()
        OneSignalLog.debug().__add(listener)
        defer { OneSignalLog.debug().__remove(listener) }

        let logger = IOSLogger()
        logger.error(message: "error")
        logger.warn(message: "warn")
        logger.info(message: "info")
        logger.debug(message: "debug")

        XCTAssertEqual(listener.levels, [.LL_ERROR, .LL_WARN, .LL_INFO, .LL_DEBUG])
    }

    func testConsoleLoggerHonorsConsoleLogLevelWithoutOneSignalLog() {
        // The point of this logger: it must never reach OneSignalLog, whose listeners run
        // synchronously and would deadlock a caller holding the lifecycle lock, or feed the
        // export queue a record about the export.
        let listener = LoggerAdapterListener()
        OneSignalLog.debug().__add(listener)
        defer { OneSignalLog.debug().__remove(listener) }
        var lines: [String] = []
        let logger = OSConsoleLogger(
            consoleLogLevel: { .LL_WARN },
            write: { lines.append($0) }
        )

        logger.error(message: "error")
        logger.warn(message: "warn")
        logger.info(message: "info")
        logger.debug(message: "debug")

        // The prefix marks the console-only path; the component is named by the message the
        // caller passes, so this logger does not repeat it.
        XCTAssertEqual(
            lines,
            [
                "[OSConsoleLogger] ERROR: error",
                "[OSConsoleLogger] WARN: warn"
            ]
        )
        XCTAssertTrue(listener.levels.isEmpty)
    }

    func testConsoleLoggerSilentWhenConsoleLogLevelIsNone() {
        var lines: [String] = []
        let logger = OSConsoleLogger(
            consoleLogLevel: { .LL_NONE },
            write: { lines.append($0) }
        )

        logger.error(message: "error")
        logger.warn(message: "warn")
        logger.info(message: "info")
        logger.debug(message: "debug")

        XCTAssertTrue(lines.isEmpty)
    }

    /// KMP #15 set `objcExportSuspendFunctionLaunchThreadRestriction=none`, lifting
    /// Kotlin/Native's rule that exported `suspend` functions may only be called from
    /// the main thread. Asserts that actually holds for the framework we link, so the
    /// Swift side does not have to marshal every crossing onto main — and fails loudly
    /// if that flag is ever dropped.
    func testKmpSuspendCallSucceedsOffMainThread() {
        let store = FileLogStore(rootPath: temporaryDirectory.path)
        let telemetry = LoggerFactory.shared.createCrashLocalTelemetry(
            platformProvider: makePlatformProvider(),
            fileStore: store
        )
        let completed = expectation(description: "KMP suspend call completes off main")

        DispatchQueue.global().async {
            XCTAssertFalse(Thread.isMainThread)
            telemetry.forceFlush { _ in
                completed.fulfill()
            }
        }

        wait(for: [completed], timeout: 5)
    }

    func testKmpPipelineInvokesSwiftAdapters() throws {
        let listener = LoggerAdapterListener()
        OneSignalLog.debug().__add(listener)
        defer { OneSignalLog.debug().__remove(listener) }
        let store = FileLogStore(rootPath: temporaryDirectory.path)
        let logger = IOSLogger()
        let telemetry = LoggerFactory.shared.createCrashLocalTelemetry(
            platformProvider: makePlatformProvider(),
            fileStore: store
        )
        let reporter = LoggerFactory.shared.createCrashReporter(
            crashTelemetry: telemetry,
            logger: logger
        )
        let crash = CrashData(
            threadName: "test",
            exceptionType: "TestError",
            exceptionMessage: "test message",
            stacktrace: "test stack",
            attributed: true
        )

        _ = try reporter.saveNonFatal(crash: crash)

        XCTAssertEqual(listener.levels, [.LL_INFO, .LL_INFO])
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: temporaryDirectory.path)
                .filter { $0.hasSuffix(".otlp") }
                .count,
            1
        )
    }

    func testPlatformProviderAppIdFallsBackToStoredAppIdBeforeSetAppId() {
        let previous = OneSignalIdentifiers.currentAppId
        defer {
            OneSignalIdentifiers.currentAppId = previous
            OneSignalUserDefaults.initShared().removeValue(forKey: OSUD_APP_ID)
        }
        OneSignalIdentifiers.currentAppId = nil
        OneSignalUserDefaults.initShared().saveString(forKey: OSUD_APP_ID, withValue: "stored-app-id")

        XCTAssertEqual(makePlatformProvider().appId, "stored-app-id")
    }

    func testPlatformProviderReturnsInjectedIdentifiersAndPlatformMetadata() {
        let provider = makePlatformProvider()
        var firstInstallId: String?
        var secondInstallId: String?

        provider.getInstallId { value, _ in firstInstallId = value }
        provider.getInstallId { value, _ in secondInstallId = value }

        XCTAssertEqual(firstInstallId, "install-id")
        XCTAssertEqual(firstInstallId, secondInstallId)
        XCTAssertEqual(provider.onesignalId, "onesignal-id")
        XCTAssertEqual(provider.pushSubscriptionId, "subscription-id")
        XCTAssertEqual(provider.appState, "foreground")
        XCTAssertEqual(provider.enabledFeatureFlags, ["feature"])
        XCTAssertEqual(provider.remoteLogLevel, "WARN")
        XCTAssertTrue(provider.isExporterLoggingEnabled)
        XCTAssertEqual(provider.sdkBase, "ios")
        XCTAssertFalse(provider.appPackageId.isEmpty)
        XCTAssertFalse(provider.osVersion.isEmpty)
        XCTAssertGreaterThanOrEqual(provider.processUptime, 0)
    }

    func testProcessUptimeUsesProcessStartAndClampsClockMismatch() {
        XCTAssertEqual(
            OSLoggerPlatformProvider.processUptimeMillis(
                systemUptime: 100,
                processStartUptime: 95
            ),
            5_000
        )
        XCTAssertEqual(
            OSLoggerPlatformProvider.processUptimeMillis(
                systemUptime: 95,
                processStartUptime: 100
            ),
            0
        )
    }

    private func makePlatformProvider() -> OSLoggerPlatformProvider {
        OSLoggerPlatformProvider(
            installIdProvider: { "install-id" },
            onesignalIdProvider: { "onesignal-id" },
            pushSubscriptionIdProvider: { "subscription-id" },
            appStateProvider: { "foreground" },
            featureFlagsProvider: { ["feature"] },
            remoteLogLevelProvider: { "warn" },
            exporterLoggingEnabledProvider: { true }
        )
    }

    private func makeKotlinBytes(_ bytes: [UInt8]) -> KotlinByteArray {
        AppleByteArrayInterop.shared.toByteArray(data: Data(bytes))
    }
}

final class OSLogHttpSenderPrivacyConsentTests: XCTestCase {
    override func setUp() {
        super.setUp()
        clearPrivacyConsent()
        OSPrivacyConsentController.setRequiresPrivacyConsent(true)
    }

    override func tearDown() {
        clearPrivacyConsent()
        super.tearDown()
    }

    private func clearPrivacyConsent() {
        OneSignalUserDefaults.initShared().removeValue(forKey: OSUD_REQUIRES_USER_PRIVACY_CONSENT)
        OneSignalUserDefaults.initShared().removeValue(forKey: GDPR_CONSENT_GRANTED)
        OSPrivacyConsentController.stateProvider?.mirrorConsentRequired(false)
        OSPrivacyConsentController.stateProvider?.mirrorConsentGiven(nil)
    }

    func testHttpSenderDoesNotStartRequestWhilePrivacyConsentIsMissing() {
        var requestsStarted = 0
        let sender = OneSignalLogHttpSender(requestSender: { _, completion in
            requestsStarted += 1
            completion(nil, nil, nil)
        })

        // KMP LogExportRetry classifies -2 as permanent and drops the batch.
        XCTAssertEqual(sendStatusCode(sender), -2)
        XCTAssertEqual(requestsStarted, 0)
    }

    func testHttpSenderFollowsPrivacyConsentAsItChanges() {
        var requestsStarted = 0
        let sender = OneSignalLogHttpSender(requestSender: { request, completion in
            requestsStarted += 1
            completion(nil, HTTPURLResponse(url: request.url!, statusCode: 202, httpVersion: nil, headerFields: nil), nil)
        })

        OSPrivacyConsentController.consentGranted(true)
        XCTAssertEqual(sendStatusCode(sender), 202)

        OSPrivacyConsentController.consentGranted(false)
        XCTAssertEqual(sendStatusCode(sender), -2)
        XCTAssertEqual(requestsStarted, 1)

        OSPrivacyConsentController.consentGranted(true)
        XCTAssertEqual(sendStatusCode(sender), 202)
        XCTAssertEqual(requestsStarted, 2)
    }

    private func sendStatusCode(_ sender: OneSignalLogHttpSender) -> Int32? {
        let request = LogHttpRequest(
            url: "https://example.com/sdk/log",
            headers: [:],
            contentType: "application/x-protobuf",
            body: AppleByteArrayInterop.shared.toByteArray(data: Data([1]))
        )
        let responded = expectation(description: "sender responds")
        var statusCode: Int32?
        sender.send(request: request) { response, _ in
            statusCode = response?.statusCode
            responded.fulfill()
        }
        wait(for: [responded], timeout: 2)
        return statusCode
    }
}

/// Host build metadata read from the app's `Info.plist`, kept separate from the
/// adapter tests above so neither class outgrows the lint limit.
final class OSLoggerHostBuildAttributesTests: XCTestCase {
    func testDecodeXcodeVersionUnpacksDTXcodeDigits() {
        XCTAssertEqual(OSLoggerPlatformProvider.decodeXcodeVersion("2620"), "26.2")
        XCTAssertEqual(OSLoggerPlatformProvider.decodeXcodeVersion("1600"), "16.0")
        XCTAssertEqual(OSLoggerPlatformProvider.decodeXcodeVersion("0900"), "9.0")
        XCTAssertEqual(OSLoggerPlatformProvider.decodeXcodeVersion("1632"), "16.3.2")
        XCTAssertNil(OSLoggerPlatformProvider.decodeXcodeVersion(""))
        XCTAssertNil(OSLoggerPlatformProvider.decodeXcodeVersion("not-a-number"))
    }

    func testHostBuildAttributesMapsInfoPlistKeys() {
        let attributes = OSLoggerPlatformProvider.hostBuildAttributes(infoDictionary: [
            "DTXcode": "2620",
            "DTXcodeBuild": "17C52",
            "MinimumOSVersion": "12.0",
            // Present in every built Info.plist but deliberately not emitted: each is
            // either constant across all apps or derivable from the fields above.
            "DTCompiler": "com.apple.compilers.llvm.clang.1_0",
            "DTPlatformName": "iphonesimulator",
            "DTPlatformVersion": "26.2",
            "DTPlatformBuild": "23C53",
            "DTSDKName": "iphonesimulator26.2",
            "DTSDKBuild": "23C53"
        ])

        XCTAssertEqual(attributes["xcode_version"], "26.2")
        XCTAssertEqual(attributes["xcode_build"], "17C52")
        // The host's declared deployment target, not the OS it happens to run on.
        XCTAssertEqual(attributes["minimum_os_version"], "12.0")
        XCTAssertEqual(attributes.count, 3)
    }

    func testHostBuildAttributesEmitsCatalystFloorAsMacOSVersion() {
        let attributes = OSLoggerPlatformProvider.hostBuildAttributes(infoDictionary: [
            "LSMinimumSystemVersion": "13.1"
        ])

        XCTAssertEqual(attributes["minimum_macos_version"], "13.1")
        XCTAssertNil(attributes["minimum_os_version"])
    }

    func testHostBuildAttributesEmitsIOSAndMacOSFloorsIndependently() {
        let attributes = OSLoggerPlatformProvider.hostBuildAttributes(infoDictionary: [
            "MinimumOSVersion": "12.0",
            "LSMinimumSystemVersion": "13.1"
        ])

        XCTAssertEqual(attributes["minimum_os_version"], "12.0")
        XCTAssertEqual(attributes["minimum_macos_version"], "13.1")
    }

    func testHostBuildAttributesOmitsBlankAndMissingValues() {
        let attributes = OSLoggerPlatformProvider.hostBuildAttributes(infoDictionary: [
            "DTXcodeBuild": "",
            "MinimumOSVersion": "",
            "LSMinimumSystemVersion": ""
        ])

        XCTAssertTrue(attributes.isEmpty)
    }
}

private final class LoggerAdapterListener: NSObject, OSLogListener {
    var levels: [ONE_S_LOG_LEVEL] = []

    func onLogEvent(_ event: OneSignalLogEvent) {
        levels.append(event.level)
    }
}

private final class TestLogger: NSObject, ILogger {
    var warnings: [String] = []

    func error(message: String) {}

    func warn(message: String) {
        warnings.append(message)
    }

    func info(message: String) {}

    func debug(message: String) {}
}

private extension KotlinByteArray {
    var bytes: [UInt8] {
        Array(AppleByteArrayInterop.shared.toNSData(bytes: self))
    }
}
