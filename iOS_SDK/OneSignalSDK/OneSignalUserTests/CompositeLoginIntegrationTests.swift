import XCTest
import OneSignalCore
import OneSignalCoreMocks
import OneSignalOSCoreMocks
import OneSignalUserMocks
@testable import OneSignalOSCore
@testable import OneSignalUser

/// `login(externalId:token:profile:completion:)` through the shared manager, with the network mocked.
final class CompositeLoginIntegrationTests: XCTestCase {

    private var client = MockOneSignalClient()
    private var manager: OneSignalUserManagerImpl { OneSignalUserManagerImpl.sharedInstance }

    override func setUpWithError() throws {
        OneSignalCoreMocks.clearUserDefaults()
        OneSignalUserMocks.reset()
        OneSignalIdentifiers.currentAppId = "test-app-id"
        client = MockOneSignalClient()
        OneSignalCoreImpl.setSharedClient(client)
    }

    override func tearDownWithError() throws {
        OSCoreMocks.hydrateSharedJwtConfig(requiresUserAuth: false)
        OneSignalCoreMocks.clearUserDefaults()
    }

    // MARK: - Helpers

    private func startAnonymousUser() {
        MockUserRequests.setDefaultCreateAnonUserResponses(with: client)
        manager.start()
        OneSignalCoreMocks.waitUntil("Anonymous user creation did not complete") {
            self.client.hasCompletedRequestOfType(OSRequestCreateUser.self)
        }
    }

    private func createResponse(emailToken: String? = nil, smsToken: String? = nil) -> [String: Any] {
        var response = MockUserRequests.testDefaultFullCreateUserResponse(onesignalId: userA_OSID, externalId: userA_EUID, subscriptionId: nil)
        var subscriptions = response["subscriptions"] as? [[String: Any]] ?? []
        if let emailToken {
            subscriptions.append(["type": "Email", "id": "email-sub-id", "token": emailToken])
        }
        if let smsToken {
            subscriptions.append(["type": "SMS", "id": "sms-sub-id", "token": smsToken])
        }
        response["subscriptions"] = subscriptions
        return response
    }

    private func stubCreate(_ response: [String: Any]) {
        client.setMockResponseForRequest(request: "<OSRequestCreateUser with external_id: \(userA_EUID)>", response: response)
        client.setMockResponseForRequest(request: "<OSRequestFetchUser with onesignal_id: \(userA_OSID)>", response: response)
    }

    private func login(token: String? = nil, profile: OneSignalUserProfile?, file: StaticString = #filePath, line: UInt = #line) -> OneSignalLoginResult? {
        let done = expectation(description: "login completion")
        var captured: OneSignalLoginResult?
        manager.login(externalId: userA_EUID, token: token, profile: profile) { result in
            captured = result
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        return captured
    }

    private func createUserRequests(for externalId: String = userA_EUID) -> [OSRequestCreateUser] {
        client.executedRequests.compactMap { $0 as? OSRequestCreateUser }.filter { $0.identityModel.externalId == externalId }
    }

    // MARK: - Success

    func testLogin_sendsOneRequestAndReturnsTheReceipt() throws {
        startAnonymousUser()
        stubCreate(createResponse(emailToken: "a@example.com", smsToken: "+15555550100"))
        let profile = OneSignalUserProfile(
            email: "A@Example.com", emailEnabled: true, sms: "+15555550100", tags: ["plan": "pro"], aliases: ["crm": "9"]
        )

        let result = try XCTUnwrap(login(profile: profile))

        XCTAssertTrue(result.isSuccess)
        XCTAssertEqual(result.data?.onesignalId, userA_OSID)
        XCTAssertEqual(result.data?.externalId, userA_EUID)
        XCTAssertEqual(result.data?.emailSubscriptionId, "email-sub-id")
        XCTAssertEqual(result.data?.smsSubscriptionId, "sms-sub-id")

        let requests = createUserRequests()
        XCTAssertEqual(requests.count, 1, "the whole profile travels in one Create User")
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.additionalHeaders?[osApiMethodHeader], osApiMethodLoginWithProfile)
        let identity = try XCTUnwrap(request.parameters?["identity"] as? [String: String])
        XCTAssertEqual(identity[OS_ONESIGNAL_ID], anonUserOSID, "the anonymous user is merged, not abandoned")
        XCTAssertEqual(identity["crm"], "9")
        let properties = try XCTUnwrap(request.parameters?["properties"] as? [String: Any])
        XCTAssertEqual(properties["tags"] as? [String: String], ["plan": "pro"])
        let subscriptions = try XCTUnwrap(request.parameters?["subscriptions"] as? [[String: Any]])
        XCTAssertEqual(subscriptions.map { $0["type"] as? String }, ["iOSPush", "Email", "SMS"])
        XCTAssertEqual(subscriptions[1]["enabled"] as? Bool, true)
        XCTAssertNil(subscriptions[2]["enabled"], "SMS status was not stated, so none is sent")
    }

    func testLogin_withoutAProfileFieldKeepsTheReceiptToIds() throws {
        startAnonymousUser()
        stubCreate(createResponse())

        let result = try XCTUnwrap(login(profile: OneSignalUserProfile(tags: ["plan": "pro"])))

        XCTAssertTrue(result.isSuccess)
        XCTAssertNil(result.data?.emailSubscriptionId)
        XCTAssertNil(result.data?.smsSubscriptionId)
    }

    func testLogin_theSameUserWithAnEmptyProfileCompletesWithoutARequest() throws {
        startAnonymousUser()
        stubCreate(createResponse())
        _ = try XCTUnwrap(login(profile: OneSignalUserProfile(tags: ["plan": "pro"])))
        let before = createUserRequests().count

        let again = try XCTUnwrap(login(profile: OneSignalUserProfile()))

        XCTAssertTrue(again.isSuccess)
        XCTAssertEqual(again.data?.externalId, userA_EUID)
        XCTAssertEqual(createUserRequests().count, before)
    }

    // MARK: - Local failures

    func testLogin_anInvalidEmailFailsLocallyAndSendsNothing() throws {
        startAnonymousUser()

        let result = try XCTUnwrap(login(profile: OneSignalUserProfile(email: "not-an-email")))

        XCTAssertFalse(result.isSuccess)
        XCTAssertEqual(result.error?.first.code, .invalidArgument)
        XCTAssertEqual(result.error?.first.source, .client)
        XCTAssertTrue(createUserRequests().isEmpty)
        XCTAssertNil(manager.user.identityModel.externalId, "the user is still anonymous")
    }

    func testLogin_anEmptyExternalIdFailsLocally() throws {
        startAnonymousUser()
        let done = expectation(description: "completion")
        var captured: OneSignalLoginResult?

        manager.login(externalId: "", token: nil, profile: OneSignalUserProfile(tags: ["a": "b"])) { result in
            captured = result
            done.fulfill()
        }
        wait(for: [done], timeout: 5)

        XCTAssertEqual(captured?.error?.first.code, .invalidArgument)
    }

    func testLogin_beforeInitializeFailsNotInitialized() throws {
        OneSignalIdentifiers.currentAppId = nil
        let done = expectation(description: "completion")
        var captured: OneSignalLoginResult?

        manager.login(externalId: userA_EUID, token: nil, profile: OneSignalUserProfile(tags: ["a": "b"])) { result in
            captured = result
            done.fulfill()
        }
        wait(for: [done], timeout: 5)

        XCTAssertEqual(captured?.error?.first.code, .notInitialized)
        XCTAssertTrue(client.executedRequests.isEmpty)
    }

    // MARK: - Server failures

    func testLogin_anAliasConflictFailsEverythingAndReturnsToAnonymous() throws {
        startAnonymousUser()
        let body: [String: Any] = ["errors": [["code": "user-2", "title": "alias taken", "meta": ["conflicting_aliases": ["crm": "9"]]]]]
        client.setMockFailureResponseForRequest(
            request: "<OSRequestCreateUser with external_id: \(userA_EUID)>",
            error: OneSignalClientError(code: 409, message: "conflict", responseHeaders: nil, response: body, underlyingError: nil)
        )

        let result = try XCTUnwrap(login(profile: OneSignalUserProfile(email: "a@example.com", aliases: ["crm": "9"])))

        XCTAssertFalse(result.isSuccess)
        XCTAssertNil(result.data)
        XCTAssertEqual(result.error?.first.code, .backendError)
        XCTAssertEqual(result.error?.first.source, .backend)
        XCTAssertEqual(result.error?.first.backendCode, "user-2")
        XCTAssertEqual(result.error?.first.httpStatus, 409)
        XCTAssertEqual(createUserRequests().count, 1, "a terminal 409 is not retried")
        OneSignalCoreMocks.waitUntil("User did not return to anonymous") {
            self.manager.user.identityModel.externalId == nil
        }
    }

    func testRelogin_aRefusedProfileKeepsTheUserLoggedIn() throws {
        startAnonymousUser()
        stubCreate(createResponse())
        _ = try XCTUnwrap(login(profile: OneSignalUserProfile(tags: ["plan": "pro"])))
        XCTAssertEqual(manager.user.identityModel.externalId, userA_EUID)

        let body: [String: Any] = ["errors": [["code": "user-2", "title": "alias taken", "meta": ["conflicting_aliases": ["crm": "9"]]]]]
        client.setMockFailureResponseForRequest(
            request: "<OSRequestCreateUser with external_id: \(userA_EUID)>",
            error: OneSignalClientError(code: 409, message: "conflict", responseHeaders: nil, response: body, underlyingError: nil)
        )
        let result = try XCTUnwrap(login(profile: OneSignalUserProfile(aliases: ["crm": "9"])))
        XCTAssertFalse(result.isSuccess)

        XCTAssertEqual(manager.user.identityModel.externalId, userA_EUID, "a refused profile must not log out the current user")
    }

    func testLogin_completionSeesTheUserBackAsAnonymousWhenTheServerRefusesIt() throws {
        startAnonymousUser()
        let body: [String: Any] = ["errors": [["code": "user-2", "title": "alias taken", "meta": ["conflicting_aliases": ["crm": "9"]]]]]
        client.setMockFailureResponseForRequest(
            request: "<OSRequestCreateUser with external_id: \(userA_EUID)>",
            error: OneSignalClientError(code: 409, message: "conflict", responseHeaders: nil, response: body, underlyingError: nil)
        )
        let done = expectation(description: "login completion")
        var completionRan = false
        var externalIdInCompletion: String?
        manager.login(externalId: userA_EUID, token: nil, profile: OneSignalUserProfile(aliases: ["crm": "9"])) { _ in
            completionRan = true
            externalIdInCompletion = self.manager.user.identityModel.externalId
            done.fulfill()
        }
        wait(for: [done], timeout: 10)

        XCTAssertTrue(completionRan)
        XCTAssertNil(externalIdInCompletion, "the caller must see the user already back to anonymous")
    }

    func testLogin_anEmptySuccessBodyStillCompletesTheLogin() throws {
        startAnonymousUser()
        client.setMockEmptySuccessForRequest(request: "<OSRequestCreateUser with external_id: \(userA_EUID)>")

        let result = login(profile: OneSignalUserProfile(tags: ["plan": "pro"]))

        XCTAssertNotNil(result, "an awaited login must answer even when the server returns an empty body")
        XCTAssertEqual(result?.isSuccess, false, "with no body the SDK cannot name the OneSignal ID, so it reports that")
    }

    func testLogin_mergesTheAnonymousUserWhoseIdArrivesAfterLoginWasCalled() throws {
        MockUserRequests.setDefaultCreateAnonUserResponses(with: client)
        stubCreate(createResponse())
        client.holdResponses = true
        manager.start()
        OneSignalCoreMocks.waitUntil("Anonymous user creation was not started") {
            self.client.startedRequests.contains { $0 is OSRequestCreateUser }
        }
        let done = expectation(description: "login completion")
        var captured: OneSignalLoginResult?
        manager.login(externalId: userA_EUID, token: nil, profile: OneSignalUserProfile(tags: ["plan": "pro"])) { result in
            captured = result
            done.fulfill()
        }
        client.holdResponses = false
        client.releaseHeldResponses()
        wait(for: [done], timeout: 10)

        XCTAssertTrue(captured?.isSuccess ?? false)
        let request = try XCTUnwrap(createUserRequests().first)
        let identity = try XCTUnwrap(request.parameters?["identity"] as? [String: String])
        XCTAssertEqual(identity[OS_ONESIGNAL_ID], anonUserOSID, "the anonymous user was created before login was sent, so it is merged")
    }

    func testLogin_aBadRequestIsTerminalAndReportedAsABackendError() throws {
        startAnonymousUser()
        client.setMockFailureResponseForRequest(
            request: "<OSRequestCreateUser with external_id: \(userA_EUID)>",
            error: OneSignalClientError(code: 400, message: "bad", responseHeaders: nil, response: nil, underlyingError: nil)
        )

        let result = try XCTUnwrap(login(profile: OneSignalUserProfile(tags: ["a": "b"])))

        XCTAssertEqual(result.error?.first.code, .backendError)
        XCTAssertEqual(result.error?.first.httpStatus, 400)
        XCTAssertEqual(createUserRequests().count, 1)
    }

    // MARK: - Identity Verification

    func testLogin_withIdentityVerificationOnAndNoTokenFailsInsteadOfWaiting() throws {
        OSCoreMocks.hydrateSharedJwtConfig(requiresUserAuth: true)
        stubCreate(createResponse())

        let result = try XCTUnwrap(login(token: nil, profile: OneSignalUserProfile(email: "a@example.com")))

        XCTAssertFalse(result.isSuccess)
        XCTAssertEqual(result.error?.first.code, .unknown)
        XCTAssertTrue(result.error?.first.message?.contains("JWT") ?? false)
    }

    func testLogin_withIdentityVerificationOnAndNoTokenFailsEvenWhenTheRequestCannotBePreparedYet() throws {
        OSCoreMocks.hydrateSharedJwtConfig(requiresUserAuth: true)
        manager.start()
        manager.pushSubscriptionModelStore.getModel(key: OS_PUSH_SUBSCRIPTION_MODEL_KEY)?.subscriptionId = "push-sub-id"
        manager.newRecordsState.add("push-sub-id")
        manager.newRecordsState.now = { Date.distantPast }
        defer { manager.newRecordsState.now = { Date() } }
        let done = expectation(description: "login completion")
        var captured: OneSignalLoginResult?

        manager.login(externalId: userA_EUID, token: nil, profile: OneSignalUserProfile(email: "a@example.com")) { result in
            captured = result
            done.fulfill()
        }
        wait(for: [done], timeout: 3)

        XCTAssertTrue(captured?.error?.first.message?.contains("JWT") ?? false, "the answer must not wait for the request to become sendable")
    }

    // MARK: - Batching

    func testLogin_changesAfterwardsAreBatchedIntoOnePatchWithoutRepeatingTheProfile() throws {
        client.fireSuccessForAllRequests = true
        startAnonymousUser()
        stubCreate(createResponse())
        manager.operationRepo.paused = true
        _ = try XCTUnwrap(login(profile: OneSignalUserProfile(tags: ["plan": "pro"])))

        manager.addTag(key: "a", value: "1")
        manager.addTag(key: "b", value: "2")
        manager.setLanguage("fr")
        manager.operationRepo.paused = false
        manager.operationRepo.flushAndWait()

        let patchPath = "apps/test-app-id/users/by/onesignal_id/\(userA_OSID)"
        let patchesSent = {
            self.client.executedRequests.filter { $0.path == patchPath && $0.parameters?["properties"] != nil }
        }
        OneSignalCoreMocks.waitUntil("The batched update was not sent") {
            patchesSent().contains { ($0.parameters?["properties"] as? [String: Any])?["language"] != nil }
        }
        let patches = patchesSent()
        XCTAssertEqual(patches.count, 1)
        let properties = try XCTUnwrap(patches.first?.parameters?["properties"] as? [String: Any])
        XCTAssertEqual(properties["tags"] as? [String: String], ["a": "1", "b": "2"])
        XCTAssertEqual(properties["language"] as? String, "fr")
        XCTAssertEqual(createUserRequests().count, 1)
    }

    // MARK: - Superseded logins

    func testLogin_supersededByAnotherLoginStillCompletes() throws {
        startAnonymousUser()
        stubCreate(createResponse())
        MockUserRequests.setDefaultCreateUserResponses(with: client, externalId: userB_EUID)
        client.holdResponses = true
        let done = expectation(description: "first login completion")
        var captured: OneSignalLoginResult?
        manager.login(externalId: userA_EUID, token: nil, profile: OneSignalUserProfile(tags: ["a": "b"])) { result in
            captured = result
            done.fulfill()
        }

        manager.login(externalId: userB_EUID, token: nil)
        client.holdResponses = false
        client.releaseHeldResponses()

        wait(for: [done], timeout: 10)
        XCTAssertNotNil(captured)
    }

    func testLogin_followedByLogoutStillCompletes() throws {
        startAnonymousUser()
        stubCreate(createResponse())
        client.holdResponses = true
        let done = expectation(description: "login completion")
        var captured: OneSignalLoginResult?
        manager.login(externalId: userA_EUID, token: nil, profile: OneSignalUserProfile(tags: ["a": "b"])) { result in
            captured = result
            done.fulfill()
        }

        manager.logout()
        client.holdResponses = false
        client.releaseHeldResponses()

        wait(for: [done], timeout: 10)
        XCTAssertNotNil(captured)
    }
}
