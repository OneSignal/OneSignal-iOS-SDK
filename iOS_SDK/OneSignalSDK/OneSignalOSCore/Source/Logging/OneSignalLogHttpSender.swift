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
@_implementationOnly import OneSignalKMP

/// Sends the KMP logger's encoded OTLP requests using the native URL loading system.
final class OneSignalLogHttpSender: ILogHttpSender {
    private static let requestTimeout: TimeInterval = 10
    /// The request was sent and got no usable response — DNS, timeout, socket reset. The
    /// shared retry policy treats this as transient and will try again.
    private static let transportFailureStatusCode: Int32 = -1
    private static let disabledStatusCode: Int32 = -2
    /// The request could never be built, so retrying cannot help. Kept distinct from
    /// `transportFailureStatusCode` because the shared policy classifies anything it does not
    /// recognise as permanent — reusing -1 here would burn the whole retry budget, on every
    /// batch, against a misconfiguration that will not fix itself.
    private static let invalidRequestStatusCode: Int32 = -3
    private static let maximumDiagnosticBodyLength = 500
    private static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = requestTimeout
        return URLSession(configuration: configuration)
    }()

    typealias RequestSender = (
        URLRequest,
        @escaping (Data?, URLResponse?, Error?) -> Void
    ) -> Void

    init(
        session: URLSession = OneSignalLogHttpSender.defaultSession,
        logger: ILogger = IOSLogger(),
        isDiagnosticsEnabled: @escaping () -> Bool = { false },
        executeIfEnabled: @escaping (@escaping () -> Void) -> Bool = { work in
            work()
            return true
        }
    ) {
        self.requestSender = { request, completion in
            session.dataTask(with: request, completionHandler: completion).resume()
        }
        self.logger = logger
        self.isDiagnosticsEnabled = isDiagnosticsEnabled
        self.executeIfEnabled = executeIfEnabled
    }

    init(
        requestSender: @escaping RequestSender,
        logger: ILogger = IOSLogger(),
        isDiagnosticsEnabled: @escaping () -> Bool = { false },
        executeIfEnabled: @escaping (@escaping () -> Void) -> Bool = { work in
            work()
            return true
        }
    ) {
        self.requestSender = requestSender
        self.logger = logger
        self.isDiagnosticsEnabled = isDiagnosticsEnabled
        self.executeIfEnabled = executeIfEnabled
    }

    private let requestSender: RequestSender
    private let logger: ILogger
    private let isDiagnosticsEnabled: () -> Bool
    private let executeIfEnabled: (@escaping () -> Void) -> Bool

    func send(
        request: LogHttpRequest,
        completionHandler: @escaping (LogHttpResponse?, Error?) -> Void
    ) {
        // This sender has its own URL session, so no shared client checks privacy consent for it.
        guard !OSPrivacyConsentController.requiresUserPrivacyConsent() else {
            completionHandler(
                LogHttpResponse(
                    success: false,
                    statusCode: Self.disabledStatusCode,
                    message: "Privacy consent is required and not given"
                ),
                nil
            )
            return
        }

        guard let url = URL(string: request.url) else {
            completionHandler(
                LogHttpResponse(
                    success: false,
                    statusCode: Self.invalidRequestStatusCode,
                    message: "Invalid log request URL"
                ),
                nil
            )
            return
        }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.httpBody = request.body.data
        urlRequest.setValue(request.contentType, forHTTPHeaderField: "Content-Type")
        request.headers.forEach { urlRequest.setValue($0.value, forHTTPHeaderField: $0.key) }

        let didStart = executeIfEnabled {
            self.requestSender(urlRequest) { data, response, error in
                self.handleResponse(
                    data: data,
                    response: response,
                    error: error,
                    request: request,
                    completionHandler: completionHandler
                )
            }
        }
        if !didStart {
            completionHandler(
                LogHttpResponse(
                    success: false,
                    statusCode: Self.disabledStatusCode,
                    message: "Remote logging is disabled"
                ),
                nil
            )
        }
    }

    private func handleResponse(
        data: Data?,
        response: URLResponse?,
        error: Error?,
        request: LogHttpRequest,
        completionHandler: @escaping (LogHttpResponse?, Error?) -> Void
    ) {
        if let error = error {
            if isDiagnosticsEnabled() {
                logger.warn(
                    message: "OneSignalLogHttpSender: POST \(request.url) failed: \(error.localizedDescription)"
                )
            }
            completionHandler(
                LogHttpResponse(
                    success: false,
                    statusCode: Self.transportFailureStatusCode,
                    message: error.localizedDescription
                ),
                nil
            )
            return
        }

        guard let response = response as? HTTPURLResponse else {
            completionHandler(
                LogHttpResponse(
                    success: false,
                    statusCode: Self.transportFailureStatusCode,
                    message: "Missing HTTP response"
                ),
                nil
            )
            return
        }

        let success = (200...299).contains(response.statusCode)
        let responseBody = data.flatMap { String(data: $0, encoding: .utf8) }
        logDiagnostic(response: response, request: request, success: success, responseBody: responseBody)
        completionHandler(
            LogHttpResponse(
                success: success,
                statusCode: Int32(response.statusCode),
                message: success ? nil : responseBody
            ),
            nil
        )
    }

    private func logDiagnostic(
        response: HTTPURLResponse,
        request: LogHttpRequest,
        success: Bool,
        responseBody: String?
    ) {
        guard isDiagnosticsEnabled() else {
            return
        }
        if success {
            logger.debug(
                message: "OneSignalLogHttpSender: POST \(request.url) -> \(response.statusCode) OK "
                    + "(\(request.body.size)B)"
            )
        } else {
            logger.warn(
                message: "OneSignalLogHttpSender: POST \(request.url) -> \(response.statusCode) "
                    + "(ct=\(request.contentType), \(request.body.size)B) "
                    + "body=\(responseBody.map(Self.truncatedDiagnosticBody) ?? "nil")"
            )
        }
    }

    private static func truncatedDiagnosticBody(_ body: String) -> String {
        String(body.prefix(maximumDiagnosticBodyLength))
    }
}
