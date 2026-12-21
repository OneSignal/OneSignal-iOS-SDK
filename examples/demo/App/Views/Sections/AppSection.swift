/**
 * Modified MIT License
 *
 * Copyright 2024 OneSignal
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

/// Guidance banner, App ID, and consent toggles.
struct AppSection: View {
    @EnvironmentObject var viewModel: OneSignalViewModel

    var body: some View {
        SectionCard(title: "App", sectionKey: "app") {
            // Builds configured with their own App ID, Appium runs included, hide it.
            if viewModel.appId == SecretsConfig.defaultAppId {
                GuidanceBanner()
            }

            VStack(spacing: 0) {
                CardKvRow(
                    label: "App ID",
                    value: viewModel.appId,
                    valueAccessibilityID: "app_id_value",
                    copyable: true
                )
                CardDivider()
                ToggleRow(
                    label: "Consent Required",
                    description: "Require consent before SDK processes data",
                    isOn: Binding(
                        get: { viewModel.consentRequired },
                        set: { viewModel.setConsentRequired($0) }
                    ),
                    accessibilityID: "consent_required_toggle"
                )

                if viewModel.consentRequired {
                    CardDivider()
                    ToggleRow(
                        label: "Privacy Consent",
                        description: "Consent given for data collection",
                        isOn: Binding(
                            get: { viewModel.consentGiven },
                            set: { viewModel.setConsentGiven($0) }
                        ),
                        accessibilityID: "privacy_consent_toggle"
                    )
                }
            }
            .osCard()
        }
    }
}

private struct GuidanceBanner: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle")
                .font(.system(size: 16))
                .foregroundColor(OS.Color.warningIcon)
            VStack(alignment: .leading, spacing: 4) {
                Text("Set your App ID and rebuild to test all features")
                    .font(OS.Font.bodySmall)
                    .foregroundColor(OS.Color.warningText)
                Button {
                    if let url = URL(string: "https://onesignal.com") { openURL(url) }
                } label: {
                    Text("Create an app at onesignal.com")
                        .font(OS.Font.sans(12, .semibold))
                        .foregroundColor(OS.Color.primary)
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(OS.Color.warningBackground, in: RoundedRectangle(cornerRadius: OS.Radius.card))
        .overlay(
            RoundedRectangle(cornerRadius: OS.Radius.card)
                .strokeBorder(OS.Color.warningBorder, lineWidth: 1)
        )
    }
}
