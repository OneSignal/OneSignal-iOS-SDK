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

/// Card row: 13 medium label on the left, trailing content right-aligned, at least 24 tall.
struct CardRow<Trailing: View>: View {
    let label: String
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(label)
                .font(OS.Font.rowLabel)
                .foregroundColor(OS.Color.ink)
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                trailing()
            }
        }
        .frame(minHeight: OS.Layout.rowMinHeight)
    }
}

/// A read-only value with an optional copy button. A nil or empty value shows "—".
struct CardKvRow: View {
    static let emptyValue = "—"

    let label: String
    let value: String?
    var valueAccessibilityID: String?
    var copyable: Bool = false

    var body: some View {
        let isSet = !(value ?? "").isEmpty
        CardRow(label: label) {
            Text(isSet ? value ?? "" : Self.emptyValue)
                .font(OS.Font.bodySmall)
                .foregroundColor(isSet ? OS.Color.grey700 : OS.Color.grey500)
                .lineLimit(1)
                .truncationMode(.middle)
                .accessibilityIdentifier(valueAccessibilityID ?? "")
            if copyable, isSet, let value {
                CopyButton(label: label, value: value)
                    .padding(.leading, 4)
            }
        }
    }
}

private struct CopyButton: View {
    @EnvironmentObject var toast: ToastPresenter

    let label: String
    let value: String

    private static let boxSize: CGFloat = 24
    private static let iconSize: CGFloat = 14

    var body: some View {
        Button {
            UIPasteboard.general.string = value
            // iOS shows no clipboard confirmation of its own.
            toast.show("Copied \(label)")
        } label: {
            Image(systemName: "doc.on.doc")
                .font(.system(size: Self.iconSize))
                .foregroundColor(OS.Color.grey600)
                .frame(width: Self.boxSize, height: Self.boxSize)
                // Kept at row height so the row doesn't grow; the hit area still reaches 48.
                .contentShape(Rectangle().inset(by: -(48 - Self.boxSize) / 2))
        }
        .buttonStyle(.plain)
        // Lines the glyph up with the card's right padding.
        .offset(x: (Self.boxSize - Self.iconSize) / 2)
        .accessibilityLabel("Copy \(label)")
    }
}
