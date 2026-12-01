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

/// Dialog that adds multiple key/value pairs at once
/// (Add Multiple Aliases / Tags / Triggers).
struct MultiPairInputDialog: View {
    let type: MultiAddItemType
    let onAdd: ([(String, String)]) -> Void
    let onCancel: () -> Void

    @State private var rows: [Row] = [Row()]
    @State private var measuredContentHeight: CGFloat = 0

    struct Row: Identifiable {
        let id = UUID()
        var key: String = ""
        var value: String = ""
    }

    /// Upper bound for the rows ScrollView. Keeps the dialog from growing
    /// past a sensible point on small devices; content scrolls beyond this.
    private let maxRowsHeight: CGFloat = 320

    var body: some View {
        OSDialog(
            title: type.rawValue,
            confirmLabel: "Add All",
            isConfirmEnabled: isValid,
            confirmAccessibilityID: "multipair_confirm_button",
            cancelAccessibilityID: "multipair_cancel_button",
            onConfirm: {
                let pairs = rows.compactMap { row -> (String, String)? in
                    let key = row.key.trimmingCharacters(in: .whitespaces)
                    let value = row.value.trimmingCharacters(in: .whitespaces)
                    guard !key.isEmpty, !value.isEmpty else { return nil }
                    return (key, value)
                }
                onAdd(pairs)
            },
            onCancel: onCancel
        ) {
            // Always wrap in a ScrollView so the SwiftUI view hierarchy stays
            // stable as the keyboard appears. The earlier `ViewThatFits` swap
            // (VStack ↔ ScrollView) tore down the focused TextField when the
            // keyboard shrunk the safe area, dropping focus mid-typing — that
            // broke Appium input on the second row's value field. The frame
            // is sized to the measured rows height (clamped) so the dialog
            // still grows/shrinks with row count instead of always claiming
            // the maximum.
            ScrollView {
                rowsContent
                    .background(
                        GeometryReader { proxy in
                            Color.clear.preference(
                                key: RowsHeightPreferenceKey.self,
                                value: proxy.size.height
                            )
                        }
                    )
            }
            .frame(height: min(max(measuredContentHeight, 1), maxRowsHeight))
            .onPreferenceChange(RowsHeightPreferenceKey.self) { measuredContentHeight = $0 }
        }
    }

    private var rowsContent: some View {
        VStack(spacing: 12) {
            ForEach(rows.indices, id: \.self) { index in
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        OSTextField(
                            placeholder: type.keyPlaceholder,
                            text: $rows[index].key,
                            accessibilityID: "multipair_key_\(index)"
                        )
                        OSTextField(
                            placeholder: type.valuePlaceholder,
                            text: $rows[index].value,
                            accessibilityID: "multipair_value_\(index)"
                        )
                        if rows.count > 1 {
                            Button {
                                rows.remove(at: index)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: OS.Layout.infoIconSize, weight: .medium))
                                    .foregroundColor(OS.Color.grey600)
                                    .frame(width: 28, height: 28)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("multipair_remove_row_\(index)")
                        }
                    }
                    if index < rows.count - 1 {
                        Rectangle()
                            .fill(OS.Color.divider)
                            .frame(height: OS.Layout.dividerHeight)
                    }
                }
            }

            Button {
                rows.append(Row())
            } label: {
                Label("Add Row", systemImage: "plus")
                    .font(OS.Font.sans(14, .semibold))
                    .foregroundColor(OS.Color.primary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("multipair_add_row_button")
        }
    }

    private var isValid: Bool {
        guard !rows.isEmpty else { return false }
        return rows.allSatisfy { row in
            !row.key.trimmingCharacters(in: .whitespaces).isEmpty &&
            !row.value.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }
}

private struct RowsHeightPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
