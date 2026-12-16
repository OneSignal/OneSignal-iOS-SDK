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
import OneSignalOSCore

/**
 What `OneSignal.login(externalId:profile:)` attaches to the user in the same request as the login.

 - An email or SMS address that is new to the app creates a subscription. One that already exists
   transfers to this user and keeps its ID.
 - An alias owned by another user fails the whole login. One malformed field fails the whole login.
 - `emailEnabled` and `smsEnabled` are the only thing that changes a subscription's status. Leave
   one nil and an address that already exists keeps the status it has. They are ignored without
   the matching address.
 - Treat Identity Verification as required in practice when passing an email or SMS number: without
   it, a login transfers the address away from whoever owns it.
 */
@objc(OneSignalUserProfile)
public final class OneSignalUserProfile: NSObject {
    /// Email to create or transfer onto this user at login.
    @objc public let email: String?
    /// Subscribes (true) or unsubscribes (false) the email. Nil sends no status.
    @objc public let emailEnabled: NSNumber?
    /// SMS number to create or transfer onto this user at login. E.164, such as `+14155552671`.
    @objc public let sms: String?
    /// Subscribes (true) or unsubscribes (false) the SMS number. Nil sends no status.
    @objc public let smsEnabled: NSNumber?
    /// Tags to apply at login.
    @objc public let tags: [String: String]
    /// Aliases to apply at login. `onesignal_id` and `external_id` are reserved and skipped.
    @objc public let aliases: [String: String]

    @objc public init(
        email: String?,
        emailEnabled: NSNumber?,
        sms: String?,
        smsEnabled: NSNumber?,
        tags: [String: String],
        aliases: [String: String]
    ) {
        self.email = email
        self.emailEnabled = emailEnabled
        self.sms = sms
        self.smsEnabled = smsEnabled
        self.tags = tags
        self.aliases = aliases
        super.init()
    }

    @nonobjc
    public convenience init(
        email: String? = nil,
        emailEnabled: Bool? = nil,
        sms: String? = nil,
        smsEnabled: Bool? = nil,
        tags: [String: String] = [:],
        aliases: [String: String] = [:]
    ) {
        self.init(
            email: email,
            emailEnabled: emailEnabled.map { NSNumber(value: $0) },
            sms: sms,
            smsEnabled: smsEnabled.map { NSNumber(value: $0) },
            tags: tags,
            aliases: aliases
        )
    }

    public override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? OneSignalUserProfile else {
            return false
        }
        return email == other.email && emailEnabled == other.emailEnabled
            && sms == other.sms && smsEnabled == other.smsEnabled
            && tags == other.tags && aliases == other.aliases
    }

    public override var hash: Int {
        var hasher = Hasher()
        hasher.combine(email)
        hasher.combine(emailEnabled)
        hasher.combine(sms)
        hasher.combine(smsEnabled)
        hasher.combine(tags)
        hasher.combine(aliases)
        return hasher.finalize()
    }

    /// Addresses are identity data, so they are never printed.
    public override var description: String {
        return "OneSignalUserProfile(email: \(email == nil ? "nil" : "<set>"), emailEnabled: \(emailEnabled.map { "\($0.boolValue)" } ?? "nil"), sms: \(sms == nil ? "nil" : "<set>"), smsEnabled: \(smsEnabled.map { "\($0.boolValue)" } ?? "nil"), tags: \(tags.count), aliases: \(aliases.count))"
    }
}

// MARK: - Login wire projection

extension OneSignalUserProfile {
    static let reservedAliasLabels: Set<String> = [OS_ONESIGNAL_ID, OS_EXTERNAL_ID]

    /// Whether the profile carries anything to send. A blank address is treated as absent.
    var hasFields: Bool {
        return !isBlank(email) || !isBlank(sms) || !tags.isEmpty || !sendableAliases.isEmpty
    }

    /// The reason the profile cannot be sent, found before any request so a bad field costs no round trip.
    func validationError() -> String? {
        if let email, !isBlank(email), !OneSignalUserProfile.isValidEmail(email) {
            return "Invalid email address"
        }
        if let sms, !isBlank(sms), !OneSignalUserProfile.isValidPhoneNumber(sms) {
            return "Invalid SMS number"
        }
        if tags.contains(where: { isBadKey($0.key) }) {
            return "Tag keys must be non-empty"
        }
        if sendableAliases.contains(where: { isBadKey($0.key) || isBadKey($0.value) }) {
            return "Alias labels and IDs must be non-empty"
        }
        return nil
    }

    /// Aliases the request can carry. Reserved labels are skipped, never sent.
    var sendableAliases: [String: String] {
        return aliases.filter { !OneSignalUserProfile.reservedAliasLabels.contains($0.key) }
    }

    /**
     The email and SMS subscription objects for Create User. Status is sent only when the caller stated
     it: `true` is `enabled` with `notification_types` 1, `false` is `enabled: false` with -2. Omitting
     both fields leaves an address that already exists as it is. The SDK never assumes a status.
     */
    func subscriptionObjects() -> [[String: Any]] {
        var objects: [[String: Any]] = []
        if let email, !isBlank(email) {
            objects.append(OneSignalUserProfile.subscriptionObject(type: .email, token: email, enabled: emailEnabled))
        }
        if let sms, !isBlank(sms) {
            objects.append(OneSignalUserProfile.subscriptionObject(type: .sms, token: sms, enabled: smsEnabled))
        }
        return objects
    }

    private static func subscriptionObject(type: OSSubscriptionType, token: String, enabled: NSNumber?) -> [String: Any] {
        var object: [String: Any] = ["type": type.rawValue, "token": token]
        if let enabled {
            object["enabled"] = enabled.boolValue
            object["notification_types"] = enabled.boolValue ? Self.notificationTypeSubscribed : Self.notificationTypeUnsubscribed
        }
        return object
    }

    private static let notificationTypeSubscribed = 1
    private static let notificationTypeUnsubscribed = -2

    private func isBlank(_ value: String?) -> Bool {
        return value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
    }

    private func isBadKey(_ value: String) -> Bool {
        return value.isEmpty || value.contains("\u{0000}")
    }

    // The same patterns as the Android SDK, so the same input passes on both.
    private static let emailPattern = "^[a-zA-Z0-9.!#$%&'*+/=?^_`{|}~-]+@((\\[[0-9]{1,3}\\.[0-9]{1,3}\\.[0-9]{1,3}\\.[0-9]{1,3}\\])|(([a-zA-Z\\-0-9]+\\.)+[a-zA-Z]{2,}))$"
    private static let phonePattern = "^\\+?[1-9]\\d{1,14}$"

    static func isValidEmail(_ value: String) -> Bool {
        return value.range(of: emailPattern, options: .regularExpression) != nil
    }

    static func isValidPhoneNumber(_ value: String) -> Bool {
        return value.range(of: phonePattern, options: .regularExpression) != nil
    }
}
