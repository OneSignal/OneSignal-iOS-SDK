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

/// Whether the SDK produced a failure locally or OneSignal's backend returned it.
@objc public enum OneSignalErrorSource: Int {
    case client
    case backend

    var wireName: String {
        switch self {
        case .client: return "CLIENT"
        case .backend: return "BACKEND"
        }
    }

    init?(wireName: String?) {
        switch wireName {
        case "CLIENT": self = .client
        case "BACKEND": self = .backend
        default: return nil
        }
    }
}

/**
 The failure codes shared by every OneSignal SDK. New codes will be added, so keep a default branch
 when switching over this enum.
 */
@objc public enum OneSignalErrorCode: Int {
    /// The SDK was used before initialization completed.
    case notInitialized
    /// Device storage was locked, so the SDK could not read or write its own preferences. `login` returns it while locked.
    case storageLocked
    /// A caller-supplied argument failed validation before any request was made.
    case invalidArgument
    /// OneSignal rejected the request. The catalog code is on `OneSignalErrorDetail.backendCode`.
    case backendError
    /// No more specific code applies. Surface `message`.
    case unknown

    var wireName: String {
        switch self {
        case .notInitialized: return "NOT_INITIALIZED"
        case .storageLocked: return "STORAGE_LOCKED"
        case .invalidArgument: return "INVALID_ARGUMENT"
        case .backendError: return "BACKEND_ERROR"
        case .unknown: return "UNKNOWN"
        }
    }

    var source: OneSignalErrorSource {
        return self == .backendError ? .backend : .client
    }

    init?(wireName: String?) {
        switch wireName {
        case "NOT_INITIALIZED": self = .notInitialized
        case "STORAGE_LOCKED": self = .storageLocked
        case "INVALID_ARGUMENT": self = .invalidArgument
        case "BACKEND_ERROR": self = .backendError
        case "UNKNOWN": self = .unknown
        default: return nil
        }
    }
}

/// One reason a call failed.
@objc public final class OneSignalErrorDetail: NSObject {
    /// A stable code, safe to branch on.
    @objc public let code: OneSignalErrorCode
    /// Who produced the failure. Kept as the backend on `.unknown` so a backend failure is not re-attributed.
    @objc public let source: OneSignalErrorSource
    /// OneSignal's catalog code, such as `user-1`. Present only for `.backendError`.
    @objc public let backendCode: String?
    /// The HTTP status of the backend response, when there was one.
    @objc public let httpStatus: NSNumber?
    /// A description for logs and diagnostics. Not for end users, never localized.
    @objc public let message: String?
    /// Structured detail the backend supplied, such as `conflicting_aliases` on a 409.
    @objc public let meta: [String: Any]?

    init(
        code: OneSignalErrorCode,
        backendCode: String? = nil,
        httpStatus: Int? = nil,
        message: String? = nil,
        source: OneSignalErrorSource? = nil,
        meta: [String: Any]? = nil
    ) {
        self.code = code
        self.source = source ?? code.source
        self.backendCode = backendCode
        self.httpStatus = httpStatus.map { NSNumber(value: $0) }
        self.message = message
        self.meta = (meta?.isEmpty ?? true) ? nil : meta
    }

    /// An unrecognized code becomes `.unknown` and the text it arrived with is kept on `message`.
    static func fromWire(_ raw: Any?) -> OneSignalErrorDetail {
        guard let map = raw as? [AnyHashable: Any] else {
            return OneSignalErrorDetail(code: .unknown, message: raw.map { "\($0)" })
        }
        let rawCode = map["code"] as? String
        let code = OneSignalErrorCode(wireName: rawCode) ?? .unknown
        var message = map["message"] as? String
        if let rawCode, !rawCode.isEmpty, OneSignalErrorCode(wireName: rawCode) == nil {
            let note = "Unrecognized error code \"\(rawCode)\""
            message = message.map { "\($0) (\(note))" } ?? note
        }
        return OneSignalErrorDetail(
            code: code,
            backendCode: nonEmpty(map["backendCode"]),
            httpStatus: (map["httpStatus"] as? NSNumber)?.intValue,
            message: message,
            source: OneSignalErrorSource(wireName: map["source"] as? String),
            meta: map["meta"] as? [String: Any]
        )
    }

    /// The cross-SDK wire shape. Every key is present, `NSNull` standing in for an absent value.
    @objc public func jsonRepresentation() -> NSDictionary {
        return [
            "code": code.wireName,
            "source": source.wireName,
            "backendCode": backendCode ?? NSNull(),
            "httpStatus": httpStatus ?? NSNull(),
            "message": message ?? NSNull(),
            "meta": meta ?? NSNull()
        ]
    }

    public override var description: String {
        return "OneSignalErrorDetail(code: \(code.wireName), source: \(source.wireName), backendCode: \(backendCode ?? "nil"), httpStatus: \(httpStatus.map { "\($0)" } ?? "nil"), message: \(message ?? "nil"))"
    }

    private static func nonEmpty(_ value: Any?) -> String? {
        guard let string = value as? String, !string.isEmpty else {
            return nil
        }
        return string
    }
}

/**
 Why a OneSignal call failed. One request can fail for several reasons, so this holds a list; every
 failure the SDK raises locally has exactly one, which `first` reads.
 */
@objc public final class OneSignalError: NSObject {
    /// Never empty.
    @objc public let details: [OneSignalErrorDetail]

    /// An empty list becomes one `.unknown` reason: an error that explains nothing would still claim failure.
    init(details: [OneSignalErrorDetail]) {
        self.details = details.isEmpty ? [OneSignalErrorDetail(code: .unknown)] : details
    }

    @objc public var first: OneSignalErrorDetail {
        return details[0]
    }

    static func of(
        _ code: OneSignalErrorCode,
        message: String? = nil,
        backendCode: String? = nil,
        httpStatus: Int? = nil,
        meta: [String: Any]? = nil
    ) -> OneSignalError {
        return OneSignalError(details: [
            OneSignalErrorDetail(code: code, backendCode: backendCode, httpStatus: httpStatus, message: message, meta: meta)
        ])
    }

    /// Parses a backend `errors` body. A body with none becomes one `.backendError` carrying `httpStatus`.
    static func fromBackendResponse(httpStatus: Int?, response: [AnyHashable: Any]?, fallbackMessage: String? = nil) -> OneSignalError {
        if let errors = response?["errors"] as? [[String: Any]] {
            let details = errors.map { item -> OneSignalErrorDetail in
                OneSignalErrorDetail(
                    code: .backendError,
                    backendCode: (item["code"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                    httpStatus: httpStatus,
                    message: (item["title"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                    meta: item["meta"] as? [String: Any]
                )
            }
            if !details.isEmpty {
                return OneSignalError(details: details)
            }
        }
        return of(.backendError, message: fallbackMessage, httpStatus: httpStatus)
    }

    /// Unreadable entries become `.unknown` rather than being dropped.
    static func fromWire(_ raw: Any?) -> OneSignalError {
        if let list = raw as? [Any] {
            return OneSignalError(details: list.map { OneSignalErrorDetail.fromWire($0) })
        }
        return OneSignalError(details: [OneSignalErrorDetail.fromWire(raw)])
    }

    /// The cross-SDK wire shape: the list sitting under the envelope's `error` key.
    @objc public func jsonRepresentation() -> NSArray {
        return details.map { $0.jsonRepresentation() } as NSArray
    }

    public override var description: String {
        return "OneSignalError(details: \(details))"
    }
}

/// A payload that can travel inside a result. Field names are the wire keys: additive-only.
@objc public class OneSignalResultData: NSObject {
    @objc public func jsonRepresentation() -> NSDictionary {
        return [:]
    }
}

/// The payload of a successful login. A receipt for one call, not a snapshot of the user.
@objc public final class OneSignalLoginData: OneSignalResultData {
    /// The OneSignal ID the external ID is now associated with.
    @objc public let onesignalId: String
    /// The external ID that was logged in.
    @objc public let externalId: String
    /// The subscription for the email passed in this call, when the backend returned one.
    @objc public let emailSubscriptionId: String?
    /// The subscription for the number passed in this call, when the backend returned one.
    @objc public let smsSubscriptionId: String?

    init(onesignalId: String, externalId: String, emailSubscriptionId: String? = nil, smsSubscriptionId: String? = nil) {
        self.onesignalId = onesignalId
        self.externalId = externalId
        self.emailSubscriptionId = emailSubscriptionId
        self.smsSubscriptionId = smsSubscriptionId
        super.init()
    }

    /// Nil when `onesignalId` or `externalId` is missing, empty, or not a string.
    static func fromWire(_ map: [AnyHashable: Any]) -> OneSignalLoginData? {
        guard let onesignalId = map["onesignalId"] as? String, !onesignalId.isEmpty,
              let externalId = map["externalId"] as? String, !externalId.isEmpty else {
            return nil
        }
        return OneSignalLoginData(
            onesignalId: onesignalId,
            externalId: externalId,
            emailSubscriptionId: (map["emailSubscriptionId"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            smsSubscriptionId: (map["smsSubscriptionId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        )
    }

    @objc public override func jsonRepresentation() -> NSDictionary {
        var json: [String: Any] = ["onesignalId": onesignalId, "externalId": externalId]
        if let emailSubscriptionId { json["emailSubscriptionId"] = emailSubscriptionId }
        if let smsSubscriptionId { json["smsSubscriptionId"] = smsSubscriptionId }
        return json as NSDictionary
    }

    public override var description: String {
        return "OneSignalLoginData(onesignalId: \(onesignalId), externalId: \(externalId), emailSubscriptionId: \(emailSubscriptionId ?? "nil"), smsSubscriptionId: \(smsSubscriptionId ?? "nil"))"
    }
}

/// The payload of a successful logout. No fields yet; a class so some can be added.
@objc public final class OneSignalLogoutData: OneSignalResultData {}

/// The payload of a successful user JWT update. No fields yet; a class so some can be added.
@objc public final class OneSignalUpdateUserJwtData: OneSignalResultData {}

/// The payload of a successful initialization. No fields yet; a class so some can be added.
@objc public final class OneSignalInitData: OneSignalResultData {}

/**
 The outcome of an asynchronous OneSignal call: a payload or an error, never both and never neither.
 `isSuccess` and the wire-level `success` are derived from `error`, so they cannot disagree with it.

 Every SDK returns the same envelope:
 ```
 { "success": true,  "data": { }, "error": null }
 { "success": false, "data": null, "error": [ { "code": "BACKEND_ERROR", ... } ] }
 ```
 */
@objc public class OneSignalResult: NSObject {
    /// The failure on failure, nil on success.
    @objc public let error: OneSignalError?
    let payload: OneSignalResultData?

    init(payload: OneSignalResultData) {
        self.payload = payload
        self.error = nil
        super.init()
    }

    init(error: OneSignalError) {
        self.payload = nil
        self.error = error
        super.init()
    }

    /// `true` when the call completed successfully. Equivalent to `error == nil`.
    @objc public var isSuccess: Bool {
        return error == nil
    }

    /// The cross-SDK wire shape consumed by the wrapper bridges.
    @objc public func jsonRepresentation() -> NSDictionary {
        return [
            "success": isSuccess,
            "data": payload?.jsonRepresentation() ?? NSNull(),
            "error": error?.jsonRepresentation() ?? NSNull()
        ]
    }

    public override var description: String {
        if let error {
            return "\(type(of: self))(failure, error: \(error))"
        }
        return "\(type(of: self))(success, data: \(payload.map { "\($0)" } ?? "nil"))"
    }

    /// Reads a wire envelope. `success` is ignored: `error` is the source of truth, so a malformed
    /// producer cannot yield a result that claims success while carrying an error. A payload that is
    /// present but unreadable is a failure, because a fabricated one is indistinguishable from a real one.
    static func parse<Data: OneSignalResultData>(
        _ raw: [AnyHashable: Any],
        data parser: ([AnyHashable: Any]) -> Data?
    ) -> (data: Data?, error: OneSignalError?) {
        let rawError = raw["error"]
        if rawError != nil, !(rawError is NSNull) {
            return (nil, OneSignalError.fromWire(rawError))
        }
        let rawData = raw["data"]
        let map: [AnyHashable: Any]
        switch rawData {
        case nil, is NSNull: map = [:]
        case let dictionary as [AnyHashable: Any]: map = dictionary
        default:
            let typeName = String(describing: type(of: rawData!))
            return (nil, OneSignalError.of(.unknown, message: "Result data could not be read: expected a map but received \(typeName)."))
        }
        guard let data = parser(map) else {
            return (nil, OneSignalError.of(.unknown, message: "Result data was missing required fields."))
        }
        return (data, nil)
    }
}

/// The outcome of `OneSignal.login(externalId:profile:)`.
@objc public final class OneSignalLoginResult: OneSignalResult {
    /// The payload on success, nil on failure.
    @objc public var data: OneSignalLoginData? {
        return payload as? OneSignalLoginData
    }

    static func success(_ data: OneSignalLoginData) -> OneSignalLoginResult {
        return OneSignalLoginResult(payload: data)
    }

    static func failure(_ error: OneSignalError) -> OneSignalLoginResult {
        return OneSignalLoginResult(error: error)
    }

    static func failure(_ code: OneSignalErrorCode, _ message: String? = nil, httpStatus: Int? = nil) -> OneSignalLoginResult {
        return failure(OneSignalError.of(code, message: message, httpStatus: httpStatus))
    }

    /// Never fails to produce a result: anything that is not a well-formed envelope becomes an `.unknown` failure.
    static func fromWire(_ raw: [AnyHashable: Any]) -> OneSignalLoginResult {
        let parsed = parse(raw, data: OneSignalLoginData.fromWire)
        if let data = parsed.data {
            return success(data)
        }
        return failure(parsed.error ?? OneSignalError.of(.unknown))
    }
}
