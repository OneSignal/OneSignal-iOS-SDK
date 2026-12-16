import XCTest
import OneSignalCore
import OneSignalOSCore
import OneSignalCoreMocks
import OneSignalUserMocks
import OneSignalOSCoreMocks
@testable import OneSignalUser

final class OneSignalResultTests: XCTestCase {

    override func setUpWithError() throws {
        OneSignalCoreMocks.clearUserDefaults()
        OneSignalUserMocks.reset()
        OneSignalIdentifiers.currentAppId = "test-app-id"
    }

    // MARK: - Error wire

    func testErrorDetail_roundTripsEveryField() throws {
        let detail = OneSignalErrorDetail(
            code: .backendError,
            backendCode: "user-2",
            httpStatus: 409,
            message: "alias taken",
            source: .backend,
            meta: ["conflicting_aliases": ["external_id": "a"]]
        )

        let parsed = OneSignalErrorDetail.fromWire(detail.jsonRepresentation())

        XCTAssertEqual(parsed.code, .backendError)
        XCTAssertEqual(parsed.source, .backend)
        XCTAssertEqual(parsed.backendCode, "user-2")
        XCTAssertEqual(parsed.httpStatus, 409)
        XCTAssertEqual(parsed.message, "alias taken")
        XCTAssertNotNil(parsed.meta?["conflicting_aliases"])
    }

    func testErrorDetail_emitsEveryKeyWithNullForAbsentValues() {
        let json = OneSignalErrorDetail(code: .invalidArgument)
            .jsonRepresentation()

        for key in ["code", "source", "backendCode", "httpStatus", "message", "meta"] {
            XCTAssertNotNil(json[key], "\(key) must be present")
        }
        XCTAssertTrue(json["backendCode"] is NSNull)
        XCTAssertTrue(json["httpStatus"] is NSNull)
    }

    func testErrorDetail_unknownCodeDegradesToUnknownAndKeepsTheOriginalText() {
        let parsed = OneSignalErrorDetail.fromWire(["code": "SOMETHING_NEW", "source": "CLIENT", "message": "boom"])

        XCTAssertEqual(parsed.code, .unknown)
        XCTAssertTrue(parsed.message?.contains("SOMETHING_NEW") ?? false)
    }

    func testError_emptyListBecomesOneUnknown() {
        XCTAssertEqual(OneSignalError.fromWire([]).details.count, 1)
        XCTAssertEqual(OneSignalError.fromWire([]).first.code, .unknown)
    }

    func testError_fromBackendResponse_readsTheErrorsArray() {
        let error = OneSignalError.fromBackendResponse(
            httpStatus: 409,
            response: ["errors": [["code": "user-2", "title": "taken", "meta": ["conflicting_aliases": ["x": "y"]]]]]
        )

        XCTAssertEqual(error.first.code, .backendError)
        XCTAssertEqual(error.first.backendCode, "user-2")
        XCTAssertEqual(error.first.message, "taken")
        XCTAssertEqual(error.first.httpStatus, 409)
    }

    func testError_fromBackendResponse_withoutBodyKeepsTheStatus() {
        let error = OneSignalError.fromBackendResponse(httpStatus: 500, response: nil, fallbackMessage: "server")

        XCTAssertEqual(error.first.httpStatus, 500)
        XCTAssertEqual(error.first.message, "server")
    }

    // MARK: - Result

    func testLoginResult_successRoundTrips() throws {
        let result = OneSignalLoginResult.success(OneSignalLoginData(
            onesignalId: "os", externalId: "ext", emailSubscriptionId: "e1", smsSubscriptionId: nil
        ))

        let parsed = OneSignalLoginResult.fromWire(result.jsonRepresentation() as! [AnyHashable: Any])

        XCTAssertTrue(parsed.isSuccess)
        XCTAssertNil(parsed.error)
        XCTAssertEqual(parsed.data?.onesignalId, "os")
        XCTAssertEqual(parsed.data?.externalId, "ext")
        XCTAssertEqual(parsed.data?.emailSubscriptionId, "e1")
        XCTAssertNil(parsed.data?.smsSubscriptionId)
    }

    func testLoginResult_failureRoundTrips() {
        let result = OneSignalLoginResult.failure(.invalidArgument, "bad email")

        let parsed = OneSignalLoginResult.fromWire(result.jsonRepresentation() as! [AnyHashable: Any])

        XCTAssertFalse(parsed.isSuccess)
        XCTAssertNil(parsed.data)
        XCTAssertEqual(parsed.error?.first.code, .invalidArgument)
    }

    func testLoginResult_errorWinsOverPayload() {
        let parsed = OneSignalLoginResult.fromWire([
            "success": true,
            "data": ["onesignalId": "os", "externalId": "ext"],
            "error": [["code": "BACKEND_ERROR", "source": "BACKEND"]]
        ])

        XCTAssertFalse(parsed.isSuccess)
        XCTAssertNil(parsed.data)
    }

    func testLoginResult_unreadablePayloadIsAnUnknownFailure() {
        let parsed = OneSignalLoginResult.fromWire(["success": true, "data": ["onesignalId": "os"]])

        XCTAssertFalse(parsed.isSuccess)
        XCTAssertEqual(parsed.error?.first.code, .unknown)
    }

    func testLoginResult_nonMapPayloadIsAnUnknownFailure() {
        let parsed = OneSignalLoginResult.fromWire(["success": true, "data": "oops"])

        XCTAssertFalse(parsed.isSuccess)
        XCTAssertEqual(parsed.error?.first.code, .unknown)
    }

    // MARK: - Profile

    func testProfile_statusIsOnlySentWhenStated() {
        let unset = OneSignalUserProfile(email: "a@example.com", sms: "+15555550100").subscriptionObjects()
        XCTAssertEqual(unset.count, 2)
        for object in unset {
            XCTAssertNil(object["enabled"])
            XCTAssertNil(object["notification_types"])
        }

        let on = OneSignalUserProfile(email: "a@example.com", emailEnabled: true).subscriptionObjects()[0]
        XCTAssertEqual(on["enabled"] as? Bool, true)
        XCTAssertEqual(on["notification_types"] as? Int, 1)

        let off = OneSignalUserProfile(sms: "+15555550100", smsEnabled: false).subscriptionObjects()[0]
        XCTAssertEqual(off["type"] as? String, "SMS")
        XCTAssertEqual(off["enabled"] as? Bool, false)
        XCTAssertEqual(off["notification_types"] as? Int, -2)
    }

    func testProfile_emailAndSmsFlagsAreIndependent() {
        let objects = OneSignalUserProfile(email: "a@example.com", emailEnabled: true, sms: "+15555550100").subscriptionObjects()

        XCTAssertEqual(objects[0]["enabled"] as? Bool, true)
        XCTAssertNil(objects[1]["enabled"])
    }

    func testProfile_validation() {
        XCTAssertNil(OneSignalUserProfile().validationError())
        XCTAssertNil(OneSignalUserProfile(email: "a@example.com", sms: "+15555550100", tags: ["k": "v"], aliases: ["a": "b"]).validationError())
        XCTAssertNotNil(OneSignalUserProfile(email: "not-an-email").validationError())
        XCTAssertNotNil(OneSignalUserProfile(sms: "555-0100").validationError())
        XCTAssertNotNil(OneSignalUserProfile(tags: ["": "v"]).validationError())
        XCTAssertNotNil(OneSignalUserProfile(aliases: ["a": ""]).validationError())
    }

    func testProfile_reservedAliasesAreNotSent() {
        let profile = OneSignalUserProfile(aliases: ["external_id": "x", "onesignal_id": "y", "crm": "1"])

        XCTAssertEqual(profile.sendableAliases, ["crm": "1"])
    }

    func testProfile_blankAddressesCountAsAbsent() {
        let profile = OneSignalUserProfile(email: "  ", sms: "")

        XCTAssertFalse(profile.hasFields)
        XCTAssertTrue(profile.subscriptionObjects().isEmpty)
    }

    func testProfile_blankAddressIsNotInvalid() {
        XCTAssertNil(OneSignalUserProfile(email: " ", sms: "").validationError())
    }

    func testProfile_reservedAliasWithAnEmptyValueIsNotInvalid() {
        let profile = OneSignalUserProfile(aliases: ["external_id": ""])

        XCTAssertNil(profile.validationError())
        XCTAssertFalse(profile.hasFields)
    }

    func testProfile_descriptionRedactsAddresses() {
        let text = OneSignalUserProfile(email: "secret@example.com", sms: "+15555550100").description

        XCTAssertFalse(text.contains("secret@example.com"))
        XCTAssertFalse(text.contains("+15555550100"))
    }

    // MARK: - Request

    private func makeRequest(profile: OneSignalUserProfile?, merge: String? = nil, anonymousModel: Bool = false) -> OSRequestCreateUser {
        let identity = OSIdentityModel(aliases: [OS_EXTERNAL_ID: userA_EUID], changeNotifier: OSEventProducer())
        let push = OSSubscriptionModel(type: .push, address: "token", subscriptionId: nil, reachable: false, isDisabled: false, changeNotifier: OSEventProducer())
        let request = OSRequestCreateUser(
            identityModel: identity,
            propertiesModel: OSPropertiesModel(changeNotifier: OSEventProducer()),
            pushSubscriptionModel: push,
            originalPushToken: "token",
            profile: profile,
            mergeFromModelId: merge == nil && !anonymousModel ? nil : "anonymous-model"
        )
        if let merge {
            request.attachMerge(onesignalId: merge)
        }
        return request
    }

    func testRequest_bodyCarriesProfile() throws {
        let request = makeRequest(
            profile: OneSignalUserProfile(email: "a@example.com", emailEnabled: false, tags: ["t": "1"], aliases: ["crm": "9", "external_id": "other"]),
            merge: anonUserOSID
        )

        let params = try XCTUnwrap(request.parameters)
        let identity = try XCTUnwrap(params["identity"] as? [String: String])
        XCTAssertEqual(identity["crm"], "9")
        XCTAssertEqual(identity[OS_EXTERNAL_ID], userA_EUID)
        XCTAssertEqual(identity[OS_ONESIGNAL_ID], anonUserOSID)
        let tags = (params["properties"] as? [String: Any])?["tags"] as? [String: String]
        XCTAssertEqual(tags, ["t": "1"])
        let subscriptions = try XCTUnwrap(params["subscriptions"] as? [[String: Any]])
        XCTAssertEqual(subscriptions.count, 2)
        XCTAssertEqual(subscriptions[0]["type"] as? String, "iOSPush")
        XCTAssertEqual(subscriptions[1]["type"] as? String, "Email")
        XCTAssertEqual(subscriptions[1]["notification_types"] as? Int, -2)
    }

    func testRequest_withoutProfileHasNoProfileState() throws {
        let request = makeRequest(profile: nil)

        XCTAssertFalse(request.profileLogin)
        XCTAssertNil(request.mergedOnesignalId)
        let identity = try XCTUnwrap(request.parameters?["identity"] as? [String: String])
        XCTAssertNil(identity[OS_ONESIGNAL_ID])
        XCTAssertEqual((request.parameters?["subscriptions"] as? [[String: Any]])?.count, 1)
    }

    func testRequest_headerIsSetOnlyForCompositeLogin() {
        let composite = makeRequest(profile: OneSignalUserProfile(tags: ["t": "1"]))
        let plain = makeRequest(profile: nil)
        let state = MockNewRecordsState()
        let auth = OneSignalUserManagerImpl.sharedInstance.requestAuth

        _ = composite.prepareForExecution(newRecordsState: state, auth: auth)
        _ = plain.prepareForExecution(newRecordsState: state, auth: auth)

        XCTAssertEqual(composite.additionalHeaders?[osApiMethodHeader], osApiMethodLoginWithProfile)
        XCTAssertNil(plain.additionalHeaders?[osApiMethodHeader])
    }

    func testRequest_abandonMergeDropsOnlyTheAnonymousId() throws {
        let request = makeRequest(profile: OneSignalUserProfile(tags: ["t": "1"], aliases: ["crm": "9"]), merge: anonUserOSID)

        request.abandonMerge()

        XCTAssertNil(request.mergedOnesignalId)
        let identity = try XCTUnwrap(request.parameters?["identity"] as? [String: String])
        XCTAssertNil(identity[OS_ONESIGNAL_ID])
        XCTAssertEqual(identity["crm"], "9")
        XCTAssertEqual(identity[OS_EXTERNAL_ID], userA_EUID)
    }

    func testRequest_mergeIsAttachedOnceAndNeverAfterAbandon() throws {
        let request = makeRequest(profile: OneSignalUserProfile(tags: ["t": "1"]), anonymousModel: true)
        XCTAssertNil(request.mergedOnesignalId, "nothing to merge into until the anonymous user has its ID")

        request.attachMerge(onesignalId: anonUserOSID)
        XCTAssertEqual(request.mergedOnesignalId, anonUserOSID)
        XCTAssertEqual((request.parameters?["identity"] as? [String: String])?[OS_ONESIGNAL_ID], anonUserOSID)

        request.abandonMerge()
        request.attachMerge(onesignalId: anonUserOSID)
        XCTAssertNil(request.mergedOnesignalId, "a refused merge is not retried with the ID")
    }

    func testRequest_removePushSubscriptionKeepsProfileAddresses() throws {
        let request = makeRequest(profile: OneSignalUserProfile(email: "a@example.com"))

        request.removePushSubscription()

        let subscriptions = try XCTUnwrap(request.parameters?["subscriptions"] as? [[String: Any]])
        XCTAssertEqual(subscriptions.map { $0["type"] as? String }, ["Email"])
    }

    func testRequest_removePushSubscriptionWithoutProfileDropsTheKey() {
        let request = makeRequest(profile: nil)

        request.removePushSubscription()

        XCTAssertNil(request.parameters?["subscriptions"])
    }

    func testRequest_survivesArchiving() throws {
        let request = makeRequest(
            profile: OneSignalUserProfile(email: "a@example.com", emailEnabled: true, sms: "+15555550100"),
            merge: anonUserOSID
        )

        let data = try NSKeyedArchiver.archivedData(withRootObject: request, requiringSecureCoding: false)
        let unarchiver = try NSKeyedUnarchiver(forReadingFrom: data)
        unarchiver.requiresSecureCoding = false
        let decoded = try XCTUnwrap(unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? OSRequestCreateUser)

        XCTAssertTrue(decoded.profileLogin)
        XCTAssertEqual(decoded.profileEmail, "a@example.com")
        XCTAssertEqual(decoded.profileSms, "+15555550100")
        XCTAssertEqual(decoded.mergedOnesignalId, anonUserOSID)
        XCTAssertEqual(decoded.profileSubscriptions.count, 2)
    }

    func testRequest_aCacheWrittenBeforeCompositeLoginDecodesAsIdentityOnly() throws {
        let request = makeRequest(profile: nil)
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode(request.identityModel, forKey: "identityModel")
        archiver.encode(request.pushSubscriptionModel, forKey: "pushSubscriptionModel")
        archiver.encode(request.originalPushToken, forKey: "originalPushToken")
        archiver.encode(request.parameters, forKey: "parameters")
        archiver.encode(request.method.rawValue, forKey: "method")
        archiver.encode(request.timestamp, forKey: "timestamp")
        archiver.encode(true, forKey: "addsNewRecords")
        archiver.finishEncoding()
        let unarchiver = try NSKeyedUnarchiver(forReadingFrom: archiver.encodedData)
        unarchiver.requiresSecureCoding = false

        let decoded = try XCTUnwrap(OSRequestCreateUser(coder: unarchiver))

        XCTAssertFalse(decoded.profileLogin)
        XCTAssertNil(decoded.mergedOnesignalId)
        XCTAssertTrue(decoded.profileSubscriptions.isEmpty)
    }

    // MARK: - Executor helpers

    private func makeExecutor() -> OSUserExecutor {
        OneSignalCoreImpl.setSharedClient(MockOneSignalClient())
        return OSUserExecutor(
            newRecordsState: MockNewRecordsState(),
            identityVerificationService: OneSignalUserManagerImpl.sharedInstance.identityVerificationService,
            auth: OneSignalUserManagerImpl.sharedInstance.requestAuth
        )
    }

    private func clientError(_ code: Int, _ response: [String: Any]?) -> OneSignalClientError {
        OneSignalClientError(code: code, message: "m", responseHeaders: nil, response: response, underlyingError: nil)
    }

    func testMergeRefusal_404AndAnOnesignalIdConflictAreRefusals() {
        let executor = makeExecutor()
        let conflict = ["errors": [["code": "user-2", "title": "t", "meta": ["conflicting_aliases": ["onesignal_id": anonUserOSID]]]]]

        XCTAssertTrue(executor.serverRefusedMerge(clientError(404, nil), responseType: .missing))
        XCTAssertTrue(executor.serverRefusedMerge(clientError(409, conflict), responseType: .conflict))
    }

    func testMergeRefusal_anAliasConflictIsNotAMergeRefusal() {
        let executor = makeExecutor()
        let conflict = ["errors": [["code": "user-2", "title": "t", "meta": ["conflicting_aliases": ["crm": "9"]]]]]

        XCTAssertFalse(executor.serverRefusedMerge(clientError(409, conflict), responseType: .conflict))
        XCTAssertFalse(executor.serverRefusedMerge(clientError(400, nil), responseType: .invalid))
    }

    func testLoginResult_matchesSubscriptionsByTheAddressThatWasSent() throws {
        let executor = makeExecutor()
        let request = makeRequest(profile: OneSignalUserProfile(email: "Sent@Example.com", sms: "+15555550100"))
        request.identityModel.addAliases([OS_ONESIGNAL_ID: userA_OSID])
        let response: [String: Any] = [
            "identity": [OS_ONESIGNAL_ID: userA_OSID, OS_EXTERNAL_ID: userA_EUID],
            "subscriptions": [
                ["type": "Email", "id": "other-email", "token": "other@example.com"],
                ["type": "Email", "id": "sent-email", "token": "sent@example.com"],
                ["type": "SMS", "id": "other-sms", "token": "+15555550199"]
            ]
        ]

        let result = executor.loginResult(for: request, response: response)

        XCTAssertEqual(result.data?.emailSubscriptionId, "sent-email")
        XCTAssertNil(result.data?.smsSubscriptionId, "no fallback to another SMS subscription")
        XCTAssertEqual(result.data?.onesignalId, userA_OSID)
        XCTAssertEqual(result.data?.externalId, userA_EUID)
    }
}
