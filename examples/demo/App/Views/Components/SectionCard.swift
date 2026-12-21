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

/// Section container: a 15 semibold Title Case header above the section's cards and buttons.
/// Children supply their own card chrome.
struct SectionCard<Content: View>: View {
    let title: String
    let sectionKey: String
    let onInfoTap: (() -> Void)?
    @ViewBuilder let content: () -> Content

    init(
        title: String,
        sectionKey: String,
        onInfoTap: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.sectionKey = sectionKey
        self.onInfoTap = onInfoTap
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: OS.Spacing.gap) {
            HStack(alignment: .center, spacing: 0) {
                Text(title)
                    .font(OS.Font.sectionHeader)
                    .foregroundColor(OS.Color.ink)
                Spacer(minLength: 0)
                if let onInfoTap = onInfoTap {
                    Button(action: onInfoTap) {
                        Image(systemName: "info.circle")
                            .font(.system(size: OS.Layout.infoIconSize))
                            .foregroundColor(OS.Color.grey600)
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    // Lines the glyph up with the card's right edge.
                    .padding(.trailing, -(32 - OS.Layout.infoIconSize) / 2)
                    .frame(height: 24)
                    .accessibilityIdentifier("\(sectionKey)_info_icon")
                }
            }
            .frame(height: 24)

            content()
        }
        // SwiftUI does not promote a bare VStack to an accessibility element,
        // so a plain `.accessibilityIdentifier` here is invisible to XCUITest /
        // Appium queries (e.g. `scrollToEl('user_section')` would loop until it
        // hits the scroll cap). `.contain` makes the container queryable while
        // keeping every child (Texts, Buttons, toggles) individually accessible.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("\(sectionKey)_section")
    }
}
