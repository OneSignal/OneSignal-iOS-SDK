/**
 * Modified MIT License
 *
 * Copyright 2026 OneSignal
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * 1. The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * 2. All copies of substantial portions of the Software may only be used in connection
 * with services provided by OneSignal.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
 * THE SOFTWARE.
 */

import SwiftUI

/// Login / switch-user dialog: external id required, JWT optional.
struct LoginUserDialog: View {
    let onLogin: (String, String?) -> Void
    let onCancel: () -> Void

    @State private var externalId: String = ""
    @State private var jwtToken: String = ""

    var body: some View {
        OSDialog(
            title: "Login User",
            confirmLabel: "Login",
            isConfirmEnabled: isValid,
            confirmAccessibilityID: "singleinput_confirm_button",
            cancelAccessibilityID: "singleinput_cancel_button",
            onConfirm: {
                let id = externalId.trimmingCharacters(in: .whitespacesAndNewlines)
                let token = jwtToken.trimmingCharacters(in: .whitespacesAndNewlines)
                onLogin(id, token.isEmpty ? nil : token)
            },
            onCancel: onCancel
        ) {
            VStack(spacing: 12) {
                OSTextField(
                    placeholder: "External User Id",
                    text: $externalId,
                    accessibilityID: "login_user_id_input"
                )
                OSTextField(
                    placeholder: "JWT Token (optional)",
                    text: $jwtToken,
                    lines: jwtLines,
                    accessibilityID: "login_user_jwt_input"
                )
            }
        }
    }

    private var isValid: Bool {
        !externalId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// JWTs run to hundreds of characters, so their fields start at 3 lines and grow to 5.
let jwtLines = 3...5
