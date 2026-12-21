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
import UIKit

/// Design tokens shared across the demo. Mirrors `sdk-shared/demo/styles.md`.
enum OS {

    // MARK: Colors

    enum Color {
        static let primary             = hex(0xE54B4D)
        static let ink                 = hex(0x1F2328)
        static let grey700             = hex(0x57606A)
        static let grey600             = hex(0x6E7781)
        static let grey500             = hex(0x9AA2AC)
        static let lightBackground     = hex(0xF7F7F7)
        static let cardBackground      = SwiftUI.Color.white
        static let cardBorder          = hex(0xE5E7EB)
        static let controlBorder       = hex(0xD5DAE1)
        static let divider             = hex(0xECEEF2)
        static let switchTrack         = hex(0xD0D5DD)
        static let neutralBackground   = hex(0xEEF0F3)
        static let warningBackground   = hex(0xFFF9E6)
        static let warningBorder       = hex(0xF2D68A)
        static let warningIcon         = hex(0xB7791F)
        static let warningText         = hex(0x6B4A12)
        static let backdrop            = SwiftUI.Color.black.opacity(0.54)
        static let logBackground       = hex(0x16181D)
        static let logHeader           = hex(0x1E2128)
        static let logBorder           = SwiftUI.Color.white.opacity(0.08)
        static let logBadge            = hex(0x2B303B)
        static let logMuted            = hex(0x7E8594)
        static let logText             = hex(0xD8DEE9)

        private static func hex(_ rgb: UInt32) -> SwiftUI.Color {
            SwiftUI.Color(
                red: Double((rgb >> 16) & 0xFF) / 255,
                green: Double((rgb >> 8) & 0xFF) / 255,
                blue: Double(rgb & 0xFF) / 255
            )
        }
    }

    // MARK: Spacing

    enum Spacing {
        static let gap: CGFloat                = 8
        static let sectionGap: CGFloat         = 20
        static let pagePadding: CGFloat        = 16
        static let cardPaddingHorizontal: CGFloat = 16
        static let cardPaddingVertical: CGFloat   = 12
    }

    // MARK: Radii

    enum Radius {
        static let card: CGFloat   = 12
        static let button: CGFloat = 10
        static let input: CGFloat  = 10
        static let modal: CGFloat  = 24
    }

    // MARK: Typography

    /// Google Sans Flex, bundled under `App/Fonts` and registered through `UIAppFonts`.
    enum Font {
        static let headline      = sans(20, .semibold)
        static let bodyLarge     = sans(16)
        static let bodyMedium    = sans(14)
        static let sectionHeader = sans(15, .semibold)
        static let rowLabel      = sans(13, .medium)
        static let button        = sans(13, .medium)
        static let bodySmall     = sans(12)

        static func sans(_ size: CGFloat, _ weight: SwiftUI.Font.Weight = .regular) -> SwiftUI.Font {
            .custom(postScriptName(weight), size: size)
        }

        static func uiSans(_ size: CGFloat, _ weight: SwiftUI.Font.Weight = .regular) -> UIFont {
            UIFont(name: postScriptName(weight), size: size) ?? .systemFont(ofSize: size)
        }

        private static func postScriptName(_ weight: SwiftUI.Font.Weight) -> String {
            switch weight {
            case .medium:   return "GoogleSansFlex-14ptMedium"
            case .semibold: return "GoogleSansFlex-14ptSemiBold"
            case .bold, .heavy, .black: return "GoogleSansFlex-14ptBold"
            default:        return "GoogleSansFlex-14pt"
            }
        }
    }

    // MARK: Layout constants

    enum Layout {
        static let buttonHeight: CGFloat        = 40
        static let buttonBorderWidth: CGFloat   = 1.5
        static let cardBorderWidth: CGFloat     = 1
        static let dividerHeight: CGFloat       = 1
        static let infoIconSize: CGFloat        = 18
        static let rowMinHeight: CGFloat        = 24
        static let inlineLabelMinWidth: CGFloat = 80
        static let listMaxVisible: Int          = 5
    }
}

// MARK: - Card chrome modifier

/// White card with a 12 radius, a 1 border, no shadow, and 16 x 12 padding.
struct CardChrome: ViewModifier {
    var background: Color = OS.Color.cardBackground
    var border: Color = OS.Color.cardBorder

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, OS.Spacing.cardPaddingHorizontal)
            .padding(.vertical, OS.Spacing.cardPaddingVertical)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(background)
            .clipShape(RoundedRectangle(cornerRadius: OS.Radius.card))
            .overlay(
                RoundedRectangle(cornerRadius: OS.Radius.card)
                    .strokeBorder(border, lineWidth: OS.Layout.cardBorderWidth)
            )
    }
}

extension View {
    func osCard() -> some View {
        modifier(CardChrome())
    }
}

/// Divider between rows inside a card, with the gap above and below.
struct CardDivider: View {
    var body: some View {
        Rectangle()
            .fill(OS.Color.divider)
            .frame(height: OS.Layout.dividerHeight)
            .padding(.vertical, OS.Spacing.gap)
    }
}
